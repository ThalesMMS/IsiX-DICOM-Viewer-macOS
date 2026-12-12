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

/// Where the position of the image a view shows lies in that image, for who
/// converts a point of the view to the patient and back.
enum PlanePictureOrigin {
    /// Whether the position of the image `view` shows is the centre of its
    /// first pixel, as the position of an image read from a file is. A plane
    /// of the 3D MPR and of the curved MPR is a picture the camera places by
    /// its upper-left corner (MPRPlaneRules.originIsFirstPixelCentre): a
    /// conversion that takes that corner for a centre gives every point half
    /// a pixel of the plane before where it is, along the rows and the
    /// columns.
    static func isFirstPixelCentre(in view: DCMView?) -> Bool {
        view is MPRDCMView || view is CPRMPRDCMView ? MPRPlaneRules.originIsFirstPixelCentre : true
    }

    /// The point of a picture of `view`, counted from its top left in the
    /// pixels of that picture, in the patient, as the position of a pixel
    /// whose top-left corner is `corner` and which is `pixel` of those pixels
    /// wide: the position of an image is the centre of its first pixel, half
    /// a pixel in from the corner where the picture starts.
    static func firstPixelCentre(of view: DCMView, corner: NSPoint, pixel: CGFloat = 1, into position: UnsafeMutablePointer<Float>) {
        let centre = view.convert(fromUpLeftView2GL: NSPoint(x: corner.x + pixel / 2, y: corner.y + pixel / 2))
        view.curDCM?.convertX(Float(centre.x), pixY: Float(centre.y), toDICOMCoords: position, pixelCenter: isFirstPixelCentre(in: view))
    }
}
