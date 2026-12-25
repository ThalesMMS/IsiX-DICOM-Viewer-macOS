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

/// What a WADO request asks of an image the portal draws itself: the format,
/// the size it has to fit in (0 for no limit) and the frame.
struct WADOImageRendering {
    let contentType: String?
    let columns: Int32
    let rows: Int32
    let frame: Int32

    /// The encoded image through the window given, or through the one of the
    /// file when its width is zero; nil when it cannot be drawn or encoded, or
    /// when the file could not be read or lacks the pixels of the frame.
    /// `levelIsStored` says that the level is the one the database keeps,
    /// whose sign an image shown inverted (MONOCHROME1) changes.
    ///
    /// `held` is what the portal keeps of this image. The portal's threads
    /// share it, and a DCMPix has one window and one 8-bit picture, so the look
    /// for an answer, the window and the drawing are one step while it is held
    /// exclusively: two requests for the same image would otherwise draw
    /// through each other's window, or into a picture the other frees. Requests
    /// for other images have a lock of their own. The picture -image answers is a copy, which
    /// is resized and encoded with the lock released.
    func data(of held: WADOHeldImage, width windowWidth: Float, level windowLevel: Float, levelIsStored: Bool = false) -> Data? {
        let (key, answer, image) = held.exclusively { (pix, answers) -> (String, Data?, NSImage?) in
            var width = windowWidth, level = windowLevel
            if width == 0 {
                width = pix.savedWW
                level = pix.savedWL
            } else if levelIsStored {
                level = pix.calibratedWindowLevel(forStoredLevel: level)
            }
            let key = String(format: "%@ %f %f %d %d %d", (contentType ?? "") as NSString, Double(width), Double(level), columns, rows, frame)
            if let answer = answers[key], !answer.isEmpty { return (key, answer, nil) }

            // Once the DCMPix has an 8-bit representation,
            // -checkImageAvailble:: only stores the window it is given, as it
            // is: (0, 0), which a request without a window makes for a series
            // without one, became a window of width zero, and the second
            // rendering came out white wherever the first was not black.
            // -changeWLWW:: reads (0, 0) as "choose the window", which is
            // what the first rendering did through -allocate8bitRepresentation,
            // and without a representation it is -checkImageAvailble:: itself.
            pix.changeWLWW(level, width)
            return (key, nil, pix.lacksPixels ? nil : pix.image())
        }
        if let answer { return answer }
        guard let encoded = encoded(image) else { return nil }
        held.exclusively { $1[key] = encoded }
        return encoded
    }

    /// `image`, made smaller when it does not fit, in the format asked for.
    private func encoded(_ image: NSImage?) -> Data? {
        guard let image else { return nil }
        var width = Float(image.size.width)
        var height = Float(image.size.height)
        var resize = false

        if width > Float(columns) && columns > 0 {
            height = height * Float(columns) / width
            width = Float(columns)
            resize = true
        }
        if height > Float(rows) && rows > 0 {
            width = width * Float(rows) / height
            height = Float(rows)
            resize = true
        }

        let fitted = resize ? image.imageByScalingProportionally(toSize: NSSize(width: CGFloat(width), height: CGFloat(height))) : image
        let format: NSBitmapImageRep.FileType = switch contentType {
        case "image/gif": .gif
        case "image/png": .png
        case "image/jp2": .jpeg2000
        default: .jpeg
        }
        return fitted?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: format, properties: [.compressionFactor: NSNumber(value: Float(0.8))])
    }
}
