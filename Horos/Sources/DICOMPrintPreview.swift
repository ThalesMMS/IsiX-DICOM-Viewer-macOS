//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXDICOMNetwork

/// The film pages of a print job, where each image can be adjusted before it is
/// printed. The pictures are as large as the viewer: only those of the page on
/// screen are in memory, reduced to the size they are shown at.
// Main actor: the print preview window, run modally.
@MainActor
@objc(HorosDICOMPrintPreview)
public final class DICOMPrintPreview: NSObject, NSWindowDelegate {
    /// The picture of an image, without or with annotations.
    typealias Picture = (_ index: Int, _ annotated: Bool) -> NSImage?
    private let picture: Picture
    private let imageCount: Int
    private(set) var edits: DICOMPrintEdits
    /// The images of the page on screen, as they are shown.
    private var shown: [Int: NSImage] = [:]
    private let columns: Int
    private let rows: Int
    private let window: NSWindow
    private let tiles = NSView()
    private let selector = NSPopUpButton()
    private let zoom = NSSlider(value: 1, minValue: 0.25, maxValue: 4, target: nil, action: nil)
    private let annotation = NSButton(checkboxWithTitle: NSLocalizedString("Annotations", comment: ""), target: nil, action: nil)
    private let annotationsOfAll = NSButton(checkboxWithTitle: NSLocalizedString("Annotations on all images", comment: "DICOM Print Preview; checkbox"), target: nil, action: nil)
    private let pageLabel = NSTextField(labelWithString: "")
    /// What the user has to know of the film before printing it.
    private let notice = NSTextField(wrappingLabelWithString: "")
    /// Whether an image was in color in the viewer: its film is gray.
    private let hadColor: Bool
    private var accepted = false
    private var page = 0
    private var selected = 0
    private var tileButtons: [NSButton] = []

    /// The pictures of `images`, held by the caller.
    @objc(initWithImages:annotatedImages:columns:rows:filmSize:landscape:)
    public convenience init(images: [NSImage], annotatedImages: [NSImage], columns: Int, rows: Int, filmSize: String, landscape: Bool) {
        self.init(imageCount: images.count == annotatedImages.count ? images.count : 0, annotated: false, hadColor: false, columns: columns, rows: rows,
                  filmSize: filmSize, landscape: landscape) { $1 ? annotatedImages[$0] : images[$0] }
    }

    /// The pictures of a print job, read from its files; `annotated`: the
    /// preview opens with the annotations on, as the viewer shows them.
    convenience init(captures: DICOMPrintCaptures, annotated: Bool, columns: Int, rows: Int, filmSize: String, landscape: Bool) {
        self.init(imageCount: captures.count, annotated: annotated, hadColor: captures.hadColor, columns: columns, rows: rows, filmSize: filmSize, landscape: landscape,
                  picture: DICOMPrintPreview.picture(from: captures))
    }

    private init(imageCount: Int, annotated: Bool, hadColor: Bool, columns: Int, rows: Int, filmSize: String, landscape: Bool, picture: @escaping Picture) {
        self.picture = picture
        self.imageCount = imageCount
        self.hadColor = hadColor
        edits = DICOMPrintEdits(imageCount: imageCount, annotated: annotated)
        self.columns = max(1, columns)
        self.rows = max(1, rows)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 760), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = NSLocalizedString("DICOM Print Preview", comment: "")
        window.isReleasedWhenClosed = false
        window.delegate = self
        guard let content = window.contentView else { return }
        let note = NSTextField(labelWithString: NSLocalizedString("Select an image to adjust it. Changes apply only to this print job.", comment: ""))
        note.frame = NSRect(x: 20, y: 720, width: 880, height: 22)
        content.addSubview(note)
        let aspect = Self.filmAspectRatio(filmSize, landscape: landscape)
        let tileHeight = min(CGFloat(570), CGFloat(880) / aspect)
        let tileWidth = tileHeight * aspect
        tiles.frame = NSRect(x: 20 + (880 - tileWidth) / 2, y: 140 + (570 - tileHeight) / 2, width: tileWidth, height: tileHeight)
        content.addSubview(tiles)
        selector.addItems(withTitles: (0..<imageCount).map { String(format: NSLocalizedString("Image %d", comment: ""), $0 + 1) })
        selector.frame = NSRect(x: 20, y: 94, width: 155, height: 28)
        selector.target = self; selector.action = #selector(selectImage)
        selector.setAccessibilityLabel(NSLocalizedString("Print image", comment: "")); content.addSubview(selector)
        let zoomLabel = NSTextField(labelWithString: NSLocalizedString("Zoom", comment: ""))
        zoomLabel.frame = NSRect(x: 190, y: 97, width: 50, height: 22); content.addSubview(zoomLabel)
        zoom.frame = NSRect(x: 245, y: 94, width: 180, height: 28)
        zoom.target = self; zoom.action = #selector(changeZoom)
        zoom.setAccessibilityLabel(NSLocalizedString("Print image zoom", comment: "")); content.addSubview(zoom)
        addButton(NSLocalizedString("Rotate 90°", comment: "DICOM Print Preview; button"), frame: NSRect(x: 440, y: 94, width: 120, height: 28), action: #selector(rotate))
        annotation.frame = NSRect(x: 570, y: 94, width: 160, height: 28)
        annotation.target = self; annotation.action = #selector(changeAnnotations); content.addSubview(annotation)
        addButton(NSLocalizedString("Reset image", comment: "DICOM Print Preview; button, takes one image back to how the preview opened"), frame: NSRect(x: 755, y: 94, width: 145, height: 28), action: #selector(resetImage))
        addButton(NSLocalizedString("Previous page", comment: "DICOM Print Preview; button"), frame: NSRect(x: 20, y: 36, width: 140, height: 30), action: #selector(previousPage))
        addButton(NSLocalizedString("Next page", comment: "DICOM Print Preview; button"), frame: NSRect(x: 165, y: 36, width: 140, height: 30), action: #selector(nextPage))
        pageLabel.frame = NSRect(x: 320, y: 39, width: 230, height: 24); content.addSubview(pageLabel)
        addButton(NSLocalizedString("Cancel", comment: ""), frame: NSRect(x: 650, y: 36, width: 115, height: 30), action: #selector(cancel))
        addButton(NSLocalizedString("Print", comment: ""), frame: NSRect(x: 775, y: 36, width: 125, height: 30), action: #selector(confirm))
        annotationsOfAll.frame = NSRect(x: 570, y: 67, width: 330, height: 24)
        annotationsOfAll.allowsMixedState = true
        annotationsOfAll.target = self; annotationsOfAll.action = #selector(changeAnnotationsOfAll); content.addSubview(annotationsOfAll)
        // Two lines at most, between the two rows of controls.
        notice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        notice.frame = NSRect(x: 20, y: 65, width: 540, height: 29); content.addSubview(notice)
        refreshPage()
    }

    private func addButton(_ title: String, frame: NSRect, action: Selector) {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded; button.frame = frame; window.contentView?.addSubview(button)
    }
    private var perPage: Int { columns * rows }
    private var pageCount: Int { max(1, (imageCount + perPage - 1) / perPage) }

    /// The images as the user left them, or nil when the print was cancelled.
    @objc public func runModal() -> [NSImage]? {
        guard let edits = run() else { return nil }
        return (0..<imageCount).compactMap { Self.image(at: $0, edits: edits, picture: picture) }
    }

    /// What the user wants of each image, or nil when the print was cancelled.
    func run() -> DICOMPrintEdits? {
        guard imageCount > 0 else { return nil }
        window.center(); window.makeKeyAndOrderFront(nil)
        NSApp.runModal(for: window)
        window.orderOut(nil)
        return accepted ? edits : nil
    }
    public func windowShouldClose(_ sender: NSWindow) -> Bool { cancel(); return false }
    @objc private func cancel() { accepted = false; NSApp.stopModal() }
    @objc private func confirm() { accepted = true; NSApp.stopModal() }
    @objc private func previousPage() { page = max(0, page - 1); selected = page * perPage; refreshPage() }
    @objc private func nextPage() { page = min(pageCount - 1, page + 1); selected = page * perPage; refreshPage() }
    @objc private func selectImage() { selected = max(0, selector.indexOfSelectedItem); page = selected / perPage; refreshPage() }
    @objc private func selectTile(_ sender: NSButton) { selected = sender.tag; refreshPage() }
    @objc private func changeZoom() { edits[selected].zoom = zoom.doubleValue; renderSelected() }
    @objc private func rotate() { edits[selected].quarterTurns = (edits[selected].quarterTurns + 1) % 4; renderSelected() }
    @objc private func changeAnnotations() { edits[selected].annotations = annotation.state == .on; renderSelected() }
    /// On for all of them unless they all have them: from the mixed state too.
    @objc private func changeAnnotationsOfAll() { edits.setAnnotationsOfAll(edits.annotatedCount < imageCount); shown.removeAll(); refreshPage() }
    @objc private func resetImage() { edits.reset(selected); renderSelected() }
    private func renderSelected() {
        shown[selected] = nil
        refreshPage()
    }
    /// The image of a tile, made once while its page is on screen.
    private func tile(_ index: Int, width: CGFloat, height: CGFloat) -> NSImage? {
        if let image = shown[index] { return image }
        let scale = window.backingScaleFactor
        let image = autoreleasepool {
            Self.image(at: index, edits: edits, picture: picture).map { Self.reduced($0, width: width * scale, height: height * scale) }
        }
        shown[index] = image
        return image
    }
    private func refreshPage() {
        shown = shown.filter { $0.key / perPage == page }
        tileButtons.forEach { $0.removeFromSuperview() }; tileButtons.removeAll()
        let width = tiles.bounds.width / CGFloat(columns)
        let height = tiles.bounds.height / CGFloat(rows)
        for cell in 0..<perPage {
            let index = page * perPage + cell
            let button = NSButton()
            button.frame = NSRect(x: CGFloat(cell % columns) * width + 2, y: tiles.bounds.height - CGFloat(cell / columns + 1) * height + 2, width: width - 4, height: height - 4)
            button.imageScaling = .scaleProportionallyUpOrDown
            button.imagePosition = .imageOnly
            button.bezelStyle = .regularSquare
            if index < imageCount {
                button.image = tile(index, width: button.frame.width, height: button.frame.height); button.title = "\(index + 1)"
                button.tag = index; button.target = self; button.action = #selector(selectTile(_:))
                button.setAccessibilityLabel(String(format: NSLocalizedString("Print image %d", comment: ""), index + 1))
                button.state = index == selected ? .on : .off
            } else { button.title = NSLocalizedString("Empty", comment: ""); button.isEnabled = false }
            tiles.addSubview(button); tileButtons.append(button)
        }
        pageLabel.stringValue = String(format: NSLocalizedString("Page %d of %d · %d images", comment: ""), page + 1, pageCount, imageCount)
        let notices = [
            hadColor ? NSLocalizedString("Some images are in color: the film is printed in grayscale.", comment: "DICOM Print Preview; shown when an image of the job has colors") : nil,
            edits.annotatedCount == 0 ? NSLocalizedString("No image has annotations: the film will show no side letters, patient data or measurements.", comment: "DICOM Print Preview; the side letters are the R and L of the orientation") : nil,
        ]
        notice.stringValue = notices.compactMap { $0 }.joined(separator: "\n")
        annotationsOfAll.state = edits.annotatedCount == 0 ? .off : edits.annotatedCount == imageCount ? .on : .mixed
        if selected < imageCount {
            selector.selectItem(at: selected); zoom.doubleValue = edits[selected].zoom
            annotation.state = edits[selected].annotations ? .on : .off
        }
    }

    static func filmAspectRatio(_ size: String, landscape: Bool) -> CGFloat {
        let normalized = size.uppercased().replacingOccurrences(of: "_", with: ".")
        let dimensions = normalized.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted).compactMap(Double.init)
        let ratio: Double
        if normalized == "A4" || normalized == "A3" { ratio = 1 / sqrt(2) }
        else if dimensions.count == 2, dimensions[0] > 0, dimensions[1] > 0 { ratio = dimensions[0] / dimensions[1] }
        else { ratio = 14.0 / 17.0 }
        return CGFloat(landscape ? 1 / ratio : ratio)
    }

    /// The image at `index` as it is printed: the picture itself, or that
    /// picture zoomed and turned.
    static func image(at index: Int, edits: DICOMPrintEdits, picture: Picture) -> NSImage? {
        let edit = edits[index]
        guard let source = picture(index, edit.annotations) else { return nil }
        return edit.zoom == 1 && edit.quarterTurns == 0 ? source : render(source, zoom: edit.zoom, quarterTurns: edit.quarterTurns)
    }

    /// Whether a capture of the viewer shows color. A few levels between the
    /// channels are what the conversions of a gray image can leave.
    static func hasColor(_ image: NSImage?) -> Bool {
        guard let bitmap = image?.representations.first as? NSBitmapImageRep, !bitmap.isPlanar, bitmap.bitsPerSample == 8,
              bitmap.samplesPerPixel == 3, let data = bitmap.bitmapData else { return false }
        let stride = bitmap.bitsPerPixel / 8, tolerance = 4
        for row in 0..<bitmap.pixelsHigh {
            var pixel = data + row * bitmap.bytesPerRow
            for _ in 0..<bitmap.pixelsWide {
                let red = Int(pixel[0]), green = Int(pixel[1]), blue = Int(pixel[2])
                if max(red, green, blue) - min(red, green, blue) > tolerance { return true }
                pixel += stride
            }
        }
        return false
    }

    static func picture(from captures: DICOMPrintCaptures) -> Picture {
        { index, annotated in (try? captures.capture(at: index, annotated: annotated)).flatMap { image(of: $0) } }
    }

    /// The picture of a film image, each pixel with the gray it is printed in.
    static func image(of capture: DICOMPrintCapture) -> NSImage? {
        let width = capture.width, height = capture.height
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .calibratedRGB,
                                            bytesPerRow: width * 3, bitsPerPixel: 24), let target = bitmap.bitmapData else { return nil }
        capture.pixels.withUnsafeBytes { gray in
            for pixel in 0..<gray.count {
                target[pixel * 3] = gray[pixel]
                target[pixel * 3 + 1] = gray[pixel]
                target[pixel * 3 + 2] = gray[pixel]
            }
        }
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(bitmap)
        return image
    }

    /// `image` no larger than `width` by `height` pixels.
    static func reduced(_ image: NSImage, width: CGFloat, height: CGFloat) -> NSImage {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let scale = min(width / CGFloat(source.width), height / CGFloat(source.height))
        guard scale < 1, let context = CGContext(data: nil, width: max(1, Int(CGFloat(source.width) * scale)),
                                                 height: max(1, Int(CGFloat(source.height) * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: source.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let result = context.makeImage() else { return image }
        return NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height))
    }

    /// Render offscreen at source pixel resolution; never mutate the source image.
    @objc public static func render(_ source: NSImage, zoom: Double, quarterTurns: Int) -> NSImage {
        guard let cgImage = (source.representations.first as? NSBitmapImageRep)?.cgImage ?? source.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: cgImage.width, height: cgImage.height, bitsPerComponent: 8, bytesPerRow: cgImage.width * 4, space: cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return source }
        let width = CGFloat(cgImage.width), height = CGFloat(cgImage.height)
        let turns = ((quarterTurns % 4) + 4) % 4
        let factor = CGFloat(zoom.isFinite ? min(4, max(0.25, zoom)) : 1)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: width / 2, y: height / 2)
        context.rotate(by: CGFloat(turns) * .pi / 2)
        let fit = turns % 2 == 0 ? CGFloat(1) : min(width / height, height / width)
        context.interpolationQuality = fit * factor == 1 ? .none : .high
        context.scaleBy(x: fit * factor, y: fit * factor)
        context.draw(cgImage, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
        guard let result = context.makeImage() else { return source }
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(NSBitmapImageRep(cgImage: result))
        return image
    }
}
