//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXImaging

/// Flatten Fused Image: a new viewer with the image a view shows and the series
/// fused over it in one, every slice when both are volumes, in place of the
/// view's viewer.
@MainActor struct FusedImageFlattening {
    let view: DCMView

    /// Whether the fused images can be merged: neither is a colour image.
    var isPossible: Bool {
        view.blending?.curDCM?.isRGB == false && view.curDCM?.isRGB == false
    }

    /// Opens the new viewer and closes the view's; an alert, and the view's
    /// viewer as it was, when the images cannot be merged.
    func run() {
        let shown = view.curImage
        guard let merged = series(),
              let opened = ViewerController.newWindow(NSMutableArray(array: merged.images), NSMutableArray(array: merged.files), merged.data) else {
            refuse(backTo: shown)
            return
        }
        // +newWindow::: hands over the +1 of the viewer's alloc, which the viewer
        // releases itself when its window closes: keep it, as the former code did.
        _ = Unmanaged.passRetained(opened)
        // The colours of a picture are no file's: they are not read again from
        // the files its images name.
        if merged.images.first?.isRGB == true { opened.setPostprocessed(true) }

        // Only now that the new viewer is open.
        (view.windowController() as? NSWindowController)?.close()
    }

    private func refuse(backTo shown: Int) {
        if view.curImage != shown { show(shown) }
        HorosAlertPanel.run(title: NSLocalizedString("Flatten Fused Image", comment: ""),
                            message: NSLocalizedString("The fused images could not be merged into a new series. Color images cannot be merged, and grayscale images need enough free memory.", comment: "Alert of Flatten Fused Image: no new series was made and the viewer stays open"),
                            defaultButton: nil, alternateButton: nil, otherButton: nil)
    }

    /// Shows image `index`, and the fused series at its place.
    private func show(_ index: Int) {
        view.setIndex(index)
        view.sendSyncMessage(1)
        (view.windowController() as? ViewerController)?.propagateSettings()
    }

    /// The images of the new viewer, their files and the one buffer that holds
    /// their pixels; nil when one of them cannot be merged. Images of one scale
    /// are merged by their values. Others become the colour picture the view
    /// shows of them, in the pixels of its own image and at their place: the
    /// same area for the whole series.
    private func series() -> (images: [DCMPix], files: [Any], data: NSMutableData)? {
        var images: [DCMPix] = [], files: [Any] = []
        let data = NSMutableData(), sharesScale = self.sharesScale
        var area: NSRect?
        func image() -> DCMPix? {
            guard isPossible else { return nil }
            if sharesScale { return mergedImage() }
            let shown = area ?? pictureArea
            area = shown
            let image = autoreleasepool { picture(of: shown).flatMap { view.curDCM?.picture(ofBGRA: $0, area: shown) } }
            image?.overlayLayer = overlays(in: shown)
            return image
        }
        let isSeries = view.blending?.volumicSeries == true && view.volumicSeries
        for index in 0..<(isSeries ? view.dcmPixList?.count ?? 0 : 1) {
            if isSeries { show(index) }
            guard let merged = image() else { return nil }
            images.append(merged)
            files.append(merged.imageObj() as Any)
            data.append(merged.fImage, length: merged.pheight * merged.pwidth * MemoryLayout<Float>.size)
        }

        // The buffer moves while it grows: the images point into it once it is whole.
        var offset = 0
        for pix in images {
            pix.relocatePixels(to: data.mutableBytes.advanced(by: offset).assumingMemoryBound(to: Float.self))
            pix.freefImage(whenDone: false)
            offset += pix.pheight * pix.pwidth * MemoryLayout<Float>.size
        }
        return images.isEmpty ? nil : (images, files, data)
    }

    // MARK: - By their values

    /// Whether the fused images hold values of one scale and are merged by
    /// them, as two parts of a radiograph; a PET over a CT is not.
    private var sharesScale: Bool {
        func unit(_ pix: DCMPix?) -> String? { pix?.suvConverted == true ? "SUV" : pix?.rescaleType }
        let image = view.curDCM, fused = view.blending?.curDCM
        return FusionBlend.sharesScale(modality: image?.modalityString, unit: unit(image),
                                       fusedModality: fused?.modalityString, fusedUnit: unit(fused))
    }

    /// The view's image with the fused one over it, both as shown, at the full
    /// resolution of the first; the image alone where no layer is drawn.
    private func mergedImage() -> DCMPix? {
        guard let blending = view.blending else { return nil }
        let scaleRatio = Float(1.0 / Double(view.scaleValue))
        let fusedPix = blending.curDCM?.render(withRotation: blending.rotation, scale: blending.scaleValue * scaleRatio,
                                               xFlipped: blending.xFlipped, yFlipped: blending.yFlipped)
        // The image at its full resolution.
        let originalPix = view.curDCM?.render(withRotation: view.rotation, scale: 1, xFlipped: view.xFlipped, yFlipped: view.yFlipped)
        if view.fusedViewShown == nil { fusedPix?.empty() }

        func placement(_ view: DCMView) -> FusionBlend.Placement {
            FusionBlend.Placement(origin: view.origin, rotation: view.rotation, xFlipped: view.xFlipped, yFlipped: view.yFlipped)
        }
        let offset = FusionBlend.mergeOffset(image: placement(view), fused: placement(blending), scaleRatio: scaleRatio,
                                             deg2rad: DCMView.horos_static_deg2rad)
        return originalPix?.merge(with: fusedPix, offset: offset)
    }

    // MARK: - As the view shows them

    /// The pixel of the fused series' image under pixel `point` of the view's.
    private func fusedPixel(under point: NSPoint) -> NSPoint {
        view.blending?.horosPixel(at: view.convert(fromGL2NSView: point), drawnIn: view) ?? .zero
    }

    /// The pixels of the view's image, and beside it, that hold the image and
    /// all of the one fused over it.
    private var pictureArea: NSRect {
        guard let image = view.curDCM, let fused = view.blending?.curDCM else { return .zero }
        let size = NSSize(width: CGFloat(image.pwidth), height: CGFloat(image.pheight))
        return FusionBlend.pictureArea(image: size, fused: NSSize(width: CGFloat(fused.pwidth), height: CGFloat(fused.pheight)),
                                       topLeft: fusedPixel(under: .zero), topRight: fusedPixel(under: NSPoint(x: size.width, y: 0)),
                                       bottomLeft: fusedPixel(under: NSPoint(x: 0, y: size.height)))
    }

    /// The DICOM overlays of the image and of the one fused over it, where the
    /// picture of `area` shows each. They stay beside its colours, as those of
    /// any image, and are shown or not as the preference says.
    private func overlays(in area: NSRect) -> OverlayLayer? {
        let toArea = CGAffineTransform(translationX: -area.minX, y: -area.minY)
        var layers: [(layer: OverlayLayer?, placement: CGAffineTransform)] = [(view.curDCM?.overlayLayer, toArea)]
        if let image = view.curDCM, let fused = view.fusedViewShown?.curDCM?.overlayLayer {
            let size = NSSize(width: CGFloat(image.pwidth), height: CGFloat(image.pheight))
            if let place = FusionBlend.fusedPlacement(image: size, topLeft: fusedPixel(under: .zero),
                                                      topRight: fusedPixel(under: NSPoint(x: size.width, y: 0)),
                                                      bottomLeft: fusedPixel(under: NSPoint(x: 0, y: size.height))) {
                layers.append((fused, place.concatenating(toArea)))
            }
        }
        return OverlayLayer(placing: layers, width: Int(area.width), height: Int(area.height))
    }

    /// The picture the view shows, one pixel for each pixel of its image: BGRA,
    /// rows from the top, of `area`, whole pixels of the image or beside it. The
    /// image and the series fused over it are drawn as on the screen (window,
    /// CLUT, opacity, blending); the masks and overlays laid over them are not:
    /// `overlays` gives the overlays.
    private func picture(of area: NSRect) -> Data? {
        guard var picture = view.horosPlanarSnapshot() as? [String: Any], picture["error"] == nil else { return nil }
        let corners = [NSPoint(x: area.minX, y: area.minY), NSPoint(x: area.maxX, y: area.minY), NSPoint(x: area.minX, y: area.maxY)]
        func place(_ layer: inout [String: Any], _ pixels: [NSPoint]) {
            layer["screenToPixel"] = pixels.flatMap { [$0.x, $0.y] }
            layer["viewSize"] = [area.width, area.height]
        }
        place(&picture, corners)
        picture["masks"] = nil
        if var fusion = picture["fusion"] as? [String: Any] {
            place(&fusion, corners.map { fusedPixel(under: $0) })
            picture["fusion"] = fusion
        }
        return view.horosPlanarRenderer().render(snapshot: picture as NSDictionary, session: view.planarSession,
                                                 width: Int(area.width), height: Int(area.height), inverted: false)
    }
}
