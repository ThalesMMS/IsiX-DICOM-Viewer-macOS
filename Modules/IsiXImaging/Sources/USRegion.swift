/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

/// One region of the Sequence of Ultrasound Regions (0018,6011), as the image
/// keeps it (UltrasoundRegion is what the reader parsed): where it is
/// in the image and how its pixels map to physical units. The image reader
/// fills it by key, with the names of these properties.
///
/// It is the DCMUSRegion of the Horos and OsiriX plugin SDK, under that name
/// for the runtime: the objects -[DCMPix usRegions] hands a plugin are of the
/// class its binary looks up, and answer the eighteen properties and
/// -toString with the types that SDK declared (int, double, BOOL). The
/// eighteen stored properties are also the instance variables the SDK
/// declared, under the same names and with the same types: the application
/// exports the offset of each under the name a plugin's binary binds when it
/// loads, so that none may change its name, its type, or stop being stored.
/// A plugin's Objective-C subclass of a Swift class has none of its metadata:
/// no known plugin makes one of this class, and one that did would have to
/// be checked.
@objc(DCMUSRegion)
public final class USRegion: NSObject {
    // DICOM TAGS
    @objc public var regionSpatialFormat: Int32 = 0        // (0018,6012) [0000H...0005H]
    @objc public var regionDataType: Int32 = 0             // (0018,6014) [0000H...0012H]
    @objc public var regionFlags: Int32 = 0                // (0018,6016) [0,1]

    @objc public var regionLocationMinX0: Int32 = 0        // (0018,6018)
    @objc public var regionLocationMinY0: Int32 = 0        // (0018,601A)
    @objc public var regionLocationMaxX1: Int32 = 0        // (0018,601C)
    @objc public var regionLocationMaxY1: Int32 = 0        // (0018,601E)

    @objc public var referencePixelX0: Int32 = 0           // (0018,6020) [optional]
    @objc public var referencePixelY0: Int32 = 0           // (0018,6022) [optional]

    @objc public var physicalUnitsXDirection: Int32 = 0    // (0018,6024) [0000H...000CH]
    @objc public var physicalUnitsYDirection: Int32 = 0    // (0018,6026) [0000H...000CH]

    @objc public var refPixelPhysicalValueX: Double = 0    // (0018,6028)
    @objc public var refPixelPhysicalValueY: Double = 0    // (0018,602A)

    @objc public var physicalDeltaX: Double = 0            // (0018,602C)
    @objc public var physicalDeltaY: Double = 0            // (0018,602E) [<0:dir=up, >0:dir=down]

    @objc public var dopplerCorrectionAngle: Double = 0    // (0018,6034)

    // Optional Tags
    @objc public var isReferencePixelX0Present = false
    @objc public var isReferencePixelY0Present = false

    /// Each tag as name=value, in the order above, each followed by a space;
    /// the presence flags are not written.
    @objc public func toString() -> String {
        let integers: [(String, Int32)] = [
            ("regionSpatialFormat", regionSpatialFormat), ("regionDataType", regionDataType), ("regionFlags", regionFlags),
            ("regionLocationMinX0", regionLocationMinX0), ("regionLocationMinY0", regionLocationMinY0),
            ("regionLocationMaxX1", regionLocationMaxX1), ("regionLocationMaxY1", regionLocationMaxY1),
            ("referencePixelX0", referencePixelX0), ("referencePixelY0", referencePixelY0),
            ("physicalUnitsXDirection", physicalUnitsXDirection), ("physicalUnitsYDirection", physicalUnitsYDirection),
        ]
        let reals: [(String, Double)] = [
            ("refPixelPhysicalValueX", refPixelPhysicalValueX), ("refPixelPhysicalValueY", refPixelPhysicalValueY),
            ("physicalDeltaX", physicalDeltaX), ("physicalDeltaY", physicalDeltaY),
            ("dopplerCorrectionAngle", dopplerCorrectionAngle),
        ]
        return integers.map { "\($0.0)=\(NSNumber(value: $0.1).stringValue) " }.joined()
            + reals.map { "\($0.0)=\(NSNumber(value: $0.1).stringValue) " }.joined()
    }
}

// MARK: - Measuring in a region

extension USRegion {
    /// Whether the pixel lies in the region, its edges included.
    public func holds(x: Int32, y: Int32) -> Bool {
        x >= regionLocationMinX0 && x <= regionLocationMaxX1 && y >= regionLocationMinY0 && y <= regionLocationMaxY1
    }

    /// The region the reader parsed.
    public convenience init(_ values: UltrasoundRegion) {
        self.init()
        regionSpatialFormat = values.regionSpatialFormat
        regionDataType = values.regionDataType
        regionFlags = values.regionFlags
        regionLocationMinX0 = values.regionLocationMinX0
        regionLocationMinY0 = values.regionLocationMinY0
        regionLocationMaxX1 = values.regionLocationMaxX1
        regionLocationMaxY1 = values.regionLocationMaxY1
        referencePixelX0 = values.referencePixelX0
        isReferencePixelX0Present = values.isReferencePixelX0Present
        referencePixelY0 = values.referencePixelY0
        isReferencePixelY0Present = values.isReferencePixelY0Present
        physicalUnitsXDirection = values.physicalUnitsXDirection
        physicalUnitsYDirection = values.physicalUnitsYDirection
        refPixelPhysicalValueX = values.refPixelPhysicalValueX
        refPixelPhysicalValueY = values.refPixelPhysicalValueY
        physicalDeltaX = values.physicalDeltaX
        physicalDeltaY = values.physicalDeltaY
        dopplerCorrectionAngle = values.dopplerCorrectionAngle
    }

    /// The region as the reader parses it.
    public var values: UltrasoundRegion {
        var values = UltrasoundRegion()
        values.regionSpatialFormat = regionSpatialFormat
        values.regionDataType = regionDataType
        values.regionFlags = regionFlags
        values.regionLocationMinX0 = regionLocationMinX0
        values.regionLocationMinY0 = regionLocationMinY0
        values.regionLocationMaxX1 = regionLocationMaxX1
        values.regionLocationMaxY1 = regionLocationMaxY1
        values.referencePixelX0 = referencePixelX0
        values.isReferencePixelX0Present = isReferencePixelX0Present
        values.referencePixelY0 = referencePixelY0
        values.isReferencePixelY0Present = isReferencePixelY0Present
        values.physicalUnitsXDirection = physicalUnitsXDirection
        values.physicalUnitsYDirection = physicalUnitsYDirection
        values.refPixelPhysicalValueX = refPixelPhysicalValueX
        values.refPixelPhysicalValueY = refPixelPhysicalValueY
        values.physicalDeltaX = physicalDeltaX
        values.physicalDeltaY = physicalDeltaY
        values.dopplerCorrectionAngle = dopplerCorrectionAngle
        return values
    }

    /// A region to measure in (`UltrasoundRegion.measures`).
    public var measures: Bool { values.measures }

    /// A 2D region in centimetres both ways (`UltrasoundRegion.isTwoDimensionalInCentimetres`).
    public var isTwoDimensionalInCentimetres: Bool { values.isTwoDimensionalInCentimetres }

    /// The pixel spacing of the region, in mm (`UltrasoundRegion.pixelSpacing`).
    public var pixelSpacing: (x: Double, y: Double)? { values.pixelSpacing }

    /// The reference pixel is relative to the region's origin. Its value is
    /// already in physical units, so only the pixel offset takes the signed
    /// delta. Either axis may lack its reference pixel.
    public func physicalPosition(x: Double, y: Double) -> (x: Double?, y: Double?) {
        let dx = x - Double(regionLocationMinX0) - Double(referencePixelX0)
        let dy = y - Double(regionLocationMinY0) - Double(referencePixelY0)
        return (isReferencePixelX0Present ? refPixelPhysicalValueX + dx * physicalDeltaX : nil,
                isReferencePixelY0Present ? refPixelPhysicalValueY + dy * physicalDeltaY : nil)
    }

    /// The region a line from one pixel to another is measured in: the first
    /// of `regions` that holds both ends and measures. nil when no region
    /// holds both, as for a line that crosses from one to another.
    public static func region(holding a: (x: Int32, y: Int32), _ b: (x: Int32, y: Int32), in regions: [USRegion]) -> USRegion? {
        regions.first { $0.measures && $0.holds(x: a.x, y: a.y) && $0.holds(x: b.x, y: b.y) }
    }
}
