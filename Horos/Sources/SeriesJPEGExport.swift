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
import UniformTypeIdentifiers

/// Export to JPEG of a view that shows one image of a volume at a time: the
/// image shown, or all of them, each in a file of its own, name.1.jpg,
/// name.2.jpg, … For all of them the user chooses a folder and a name: a save
/// panel would ask about a file that is never written, and in a sandbox it
/// would let the app write that one alone.
@MainActor
struct SeriesJPEGExport {
    /// The name proposed, the series'.
    let name: String
    /// How many images the view has.
    let count: Int
    /// The window the images are of.
    let window: NSWindow?
    /// The view as it is shown.
    let capture: () -> NSImage?
    /// Shows the image at an index from 0.
    let show: (Int) -> Void
    /// Shows again what the view showed before.
    let restore: () -> Void

    private enum Choice { case currentImage, allImages }

    /// Asks for the images and the files and writes them. The first image
    /// written; nil when the user cancelled or none was.
    func run() -> URL? {
        guard let choice = askForImages() else { return nil }
        switch choice {
        case .currentImage: return exportCurrentImage()
        case .allImages: return exportAllImages()
        }
    }

    // MARK: - The questions

    private func askForImages() -> Choice? {
        guard count > 1 else { return .currentImage }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Export to JPEG", comment: "")
        alert.informativeText = String(format: NSLocalizedString("Export only the current image, or all %d images of this view?", comment: "PET-CT window, Export to JPEG"), count)
        alert.addButton(withTitle: NSLocalizedString("Current Image", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("All Images", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "")).keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .currentImage
        case .alertSecondButtonReturn: return .allImages
        default: return nil
        }
    }

    // MARK: - The files

    private func exportCurrentImage() -> URL? {
        let panel = NSSavePanel()
        panel.canSelectHiddenExtension = true
        panel.allowedContentTypes = [UTType(filenameExtension: "jpg")!]
        panel.nameFieldStringValue = ["jpg", "jpeg"].contains((name as NSString).pathExtension.lowercased()) ? name : name + ".jpg"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            guard let data = jpeg() else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            NSLog("Export to JPEG: %@", error as NSError)
            tell(NSLocalizedString("Failed to export this file.", comment: ""))
            return nil
        }
    }

    private func exportAllImages() -> URL? {
        guard let (files, replacing) = ExportFolderQuestion.ask(name: name, count: count, files: { folder, name in
            NumberedExportFiles(folder: folder, name: name, fileExtension: "jpg", count: count)
        }) else { return nil }

        let splash = Wait(string: NSLocalizedString("Exporting...", comment: ""))
        splash?.setCancel(true)
        splash?.showWindow(window?.windowController)
        splash?.progress()?.maxValue = Double(count)

        var firstImage: URL?
        var failures = 0
        var cancelled = false
        for index in 0..<count {
            autoreleasepool {
                do {
                    // An image that cannot be drawn must not leave the
                    // progress window, which is modal, over the app.
                    var picture: Data?
                    try HorosObjCException.perform {
                        show(index)
                        picture = jpeg()
                    }
                    guard let data = picture else { throw CocoaError(.fileWriteUnknown) }
                    try files.write(data, number: index + 1, replacing: replacing)
                    if firstImage == nil { firstImage = files.url(index + 1) }
                } catch {
                    if failures == 0 { NSLog("Export to JPEG: %@", error as NSError) }
                    failures += 1
                }
            }
            splash?.increment(by: 1)
            if splash?.pollCancellation() ?? false {
                cancelled = true
                break
            }
        }
        restore()
        splash?.close()

        if failures > 0 {
            tell(String(format: NSLocalizedString("%d of %d images could not be exported. Check the destination folder and its free space.", comment: "Export of several images: how many failed, how many there were"), failures, count))
        }
        return cancelled ? nil : firstImage
    }

    private func jpeg() -> Data? {
        NSBitmapImageRep.representationOfImageReps(in: capture()?.representations ?? [], using: .jpeg,
                                                   properties: [.compressionFactor: NSDecimalNumber(value: Float(0.9))])
    }

    private func tell(_ message: String) {
        HorosAlertPanel.run(title: NSLocalizedString("Export", comment: ""), message: message,
                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }
}
