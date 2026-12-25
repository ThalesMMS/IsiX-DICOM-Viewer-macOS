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

// 2D Viewer > Reorient All Images to Current Image, an item of
// ViewerStudyCommands: a new viewer in which every image of the series has the
// orientation of the image on screen. The images that already have it are
// copied as they are; the others are resampled onto the plane parallel to the
// image on screen through their own centre, with its matrix and pixel spacing,
// by ITKTransform.reorient2Dimage, the resampling of the gantry tilt
// correction. The geometry and the parameters are IsiXImaging's
// ImagePlaneReorientation. The new viewer has copies of the slices in a volume
// of its own, as a reduced or duplicated series does: the series and its viewer
// are unchanged, and nothing is written.

/// Reorients the series of a 2D viewer to the image it shows, in a new viewer.
@MainActor struct ViewerSeriesReorientation {

    let viewer: ViewerController

    private var title: String {
        NSLocalizedString("Reorient All Images to Current Image", comment: "Title of the alerts of 2D Viewer > Reorient All Images to Current Image")
    }

    /// Whether there is an image on screen to take the orientation of.
    var isPossible: Bool {
        !viewer.windowWillClose() && viewer.horos_imageView?.curDCM != nil && !viewer.horos_pixArray(0).isEmpty
    }

    func run() {
        let movie = viewer.horos_curMovieIndex
        guard let model = viewer.horos_imageView?.curDCM else {
            NSSound.beep()
            return
        }
        ViewerLoadingWait(viewer: viewer, computesInterval: false).waitUntilLoaded()
        guard !viewer.windowWillClose(), !viewer.horos_requestLoadingCancel else { return }
        let movies = (0..<viewer.horos_movieCount).map { viewer.horos_pixArray($0) }
        guard movies.indices.contains(Int(movie)), !movies.contains(where: { $0.isEmpty }),
              let shown = movies[Int(movie)].firstIndex(where: { $0 === model }) else {
            fail(NSLocalizedString("Check the series geometry and selection.", comment: ""))
            return
        }
        let reference = Self.plane(of: model)
        var resampled: [DCMPix] = []
        for image in movies.joined() {
            let plane = Self.plane(of: image)
            switch ImagePlaneReorientation.geometryIssue(of: plane, originDefined: image.isOriginDefined,
                                                         frameOfReferenceUID: image.frameofReferenceUID, referenceUID: model.frameofReferenceUID) {
            case .missingPosition:
                fail(NSLocalizedString("An image position is missing or invalid. Every image needs a position for reorientation.", comment: ""))
                return
            case .incompatibleFrame:
                fail(NSLocalizedString("All images must have the same frame of reference UID for reorientation.", comment: ""))
                return
            case nil:
                if ImagePlaneReorientation.needsResampling(plane.orientation, reference: reference.orientation) { resampled.append(image) }
            }
        }
        guard !resampled.isEmpty else {
            inform(NSLocalizedString("Every image of this series already has the orientation of the current image.", comment: ""))
            return
        }
        guard !model.isRGB, !resampled.contains(where: { $0.isRGB }) else {
            fail(NSLocalizedString("Color images cannot be resampled to another orientation.", comment: ""))
            return
        }

        guard let frames = copies(of: movies, model: model, reference: reference, count: resampled.count),
              let target = frames[Int(movie)].pixels.object(at: shown) as? DCMPix,
              present(frames, movie: movie, target: target, model: model) else {
            fail(NSLocalizedString("An image of this series could not be resampled to the orientation of the current image: there may not be enough memory.", comment: ""))
            return
        }
    }

    private typealias Frame = (volume: NSData, pixels: NSMutableArray, files: NSMutableArray)

    /// Prepare every phase before opening a window that can synchronize with the source.
    private func copies(of movies: [[DCMPix]], model: DCMPix, reference: ImagePlane, count: Int) -> [Frame]? {
        let wait = viewer.startWaitProgressWindow(title, count)
        defer { viewer.endWaitWindow(wait) }
        var frames: [Frame] = []
        for (movie, slices) in movies.enumerated() {
            guard let copy = reorientedCopy(of: slices, files: viewer.horos_fileList(at: movie) as? [Any] ?? [],
                                            model: model, reference: reference, progress: { viewer.waitIncrement(by: wait, 1) })
            else { return nil }
            frames.append(copy)
        }
        return frames
    }

    /// The geometry of a slice, as the rules read it.
    private static func plane(of pix: DCMPix) -> ImagePlane {
        var orientation = [Double](repeating: 0, count: 9)
        pix.orientationDouble(&orientation)
        return ImagePlane(origin: [pix.originX, pix.originY, pix.originZ], orientation: orientation,
                          width: pix.pwidth, height: pix.pheight, spacingX: pix.pixelSpacingX, spacingY: pix.pixelSpacingY)
    }

    /// A copy of the slices of a time point in a volume of its own, each slice
    /// in the orientation of `model`: a volume of their pixels, a copy of each
    /// slice pointing into it, and their files. Nil when the volume cannot be
    /// allocated or a slice cannot be resampled.
    private func reorientedCopy(of slices: [DCMPix], files: [Any], model: DCMPix, reference: ImagePlane,
                                progress: () -> Void) -> Frame? {
        let planes = slices.map { Self.plane(of: $0) }
        let targets = planes.map { ImagePlaneReorientation.target(of: $0, reference: reference) }
        // Each pixel is a 32-bit float (or ARGB value, for a color slice kept as it is).
        let sizes = targets.map { $0.width &* $0.height &* 4 }
        let length = sizes.reduce(0, &+)
        guard length > 0, let buffer = malloc(length)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let volume = NSData(bytesNoCopy: buffer, length: length, freeWhenDone: true)

        let pixels = NSMutableArray(), copiedFiles = NSMutableArray()
        var offset = 0
        for (index, source) in slices.enumerated() {
            guard let pix = source.copy() as? DCMPix else { return nil }
            let destination = buffer + offset
            offset += sizes[index]

            let resampled = ImagePlaneReorientation.needsResampling(planes[index].orientation, reference: reference.orientation)
            if resampled {
                var parameters = ImagePlaneReorientation.parameters(image: planes[index], reference: reference)
                var resampledLength = 0
                guard let result = ITKTransform.reorient2Dimage(&parameters, firstObject: model, firstObjectOriginal: source,
                                                                length: &resampledLength) else { return nil }
                memcpy(destination, result, min(resampledLength, sizes[index]))
                if resampledLength < sizes[index] { memset(destination + resampledLength, 0, sizes[index] - resampledLength) }
                free(result)

                let target = targets[index]
                pix.pwidth = target.width
                pix.pheight = target.height
                pix.pixelSpacingX = target.spacingX
                pix.pixelSpacingY = target.spacingY
                var orientation = target.orientation
                pix.setOrientationDouble(&orientation)
                var origin = target.origin
                pix.setOriginDouble(&origin)
                pix.computeSliceLocation()
                // The viewer measures the interval again from the new positions.
                pix.sliceInterval = 0
                pix.takeAnnotations(from: source, placed: true)
                progress()
            } else if let image = source.fImage {
                memcpy(destination, image, sizes[index])
            } else {
                memset(destination, 0, sizes[index])
            }

            pix.fImage = UnsafeMutableRawPointer(destination).assumingMemoryBound(to: Float.self)
            if !resampled { pix.overlayLayer = source.overlayLayer }
            pix.id = index
            pix.tot = slices.count
            pixels.add(pix)

            if index < files.count {
                copiedFiles.add(files[index])
            } else if let first = files.first {
                copiedFiles.add(first)
            }
        }
        return (volume, pixels, copiedFiles)
    }

    /// Shows the new viewer at the image the series was reoriented to, with
    /// the window, colour table and opacity of this viewer.
    private func present(_ frames: [Frame], movie: Int16, target: DCMPix, model: DCMPix) -> Bool {
        // Opening and selecting a phase sends intermediate slice positions.
        let dictionary = Thread.current.threadDictionary
        let key = "org.isix.viewer.independentNavigation"
        let previous = dictionary[key]
        dictionary[key] = true
        defer {
            // Window placement and colour table changes can also propagate the phase.
            if !viewer.windowWillClose() { _ = select(model, movie: movie, in: viewer) }
            dictionary[key] = previous
        }
        let first = frames[0]
        guard let opened = ViewerController.newWindow(first.pixels, first.files, first.volume) else { return false }
        // +newWindow::: hands over the +1 of the viewer's alloc. The viewer
        // releases itself when its window closes.
        _ = Unmanaged.passRetained(opened)
        for frame in frames.dropFirst() { opened.addMovieSerie(frame.pixels, frame.files, frame.volume) }
        opened.setPostprocessed(true)
        opened.computeInterval()
        guard select(target, movie: movie, in: opened) else {
            opened.window?.close()
            return false
        }
        opened.setWindowTitle(viewer)
        opened.window?.subtitle = NSLocalizedString("Reoriented to the current image", comment: "Subtitle of the viewer of 2D Viewer > Reorient All Images to Current Image")
        opened.setWL(model.wl, ww: model.ww)
        opened.applyCLUTString(viewer.horos_curCLUTMenu)
        opened.applyOpacityString(viewer.horos_curOpacityMenu)
        opened.window?.makeKeyAndOrderFront(viewer)
        return true
    }

    /// Interval calculation can reorder the copied slices. Follow the object
    /// and use its storage index even if the viewer displays a flipped stack.
    private func select(_ image: DCMPix, movie: Int16, in window: ViewerController) -> Bool {
        guard movie >= 0, Int(movie) < window.horos_movieCount,
              let index = window.horos_pixArray(Int(movie)).firstIndex(where: { $0 === image }) else { return false }
        if window.horos_curMovieIndex != movie { window.setMovieIndex(movie) }
        guard let view = window.horos_imageView else { return false }
        if view.curDCM !== image { view.setIndex(index) }
        window.adjustSlider()
        return view.curDCM === image
    }

    private func inform(_ message: String) {
        HorosAlertPanel.runInformational(title: title, message: message,
                                         defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    private func fail(_ message: String) {
        HorosAlertPanel.runCritical(title: title, message: message,
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }
}
