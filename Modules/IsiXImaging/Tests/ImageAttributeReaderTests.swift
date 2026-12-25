//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Testing
@testable import IsiXImaging

/// A data set held in a dictionary: a name maps to its values, or to items
/// when it is a sequence. Keys like `6000,3000` are names too.
final class FakeDataset: NSObject, DICOMAttributeSource {
    var values: [String: [Any]] = [:]
    var sequences: [String: [FakeDataset]] = [:]
    /// Attributes that are there but are not sequences, where one is asked for.
    var plainAttributes: Set<String> = []

    init(_ values: [String: Any] = [:], sequences: [String: [FakeDataset]] = [:]) {
        for (name, value) in values {
            self.values[name] = (value as? [Any]) ?? [value]
        }
        self.sequences = sequences
    }

    func attributeValue(withName name: String) -> Any? { values[name]?.first ?? sequences[name]?.first }
    func attributeArray(withName name: String) -> [Any]? { values[name] ?? sequences[name] }
    func attributeValue(forKey key: String) -> Any? { values[key]?.first }
    func attributeArray(forKey key: String) -> [Any]? { values[key] }
    func sequenceItems(withName name: String) -> Any? {
        if let items = sequences[name] { return items as NSArray }
        if plainAttributes.contains(name) || values[name] != nil { return NSObject() }
        return nil
    }
}

/// A DA/TM value, as the parser's date type answers.
final class FakeDate: NSObject {
    @objc let dateString: String?
    @objc let timeString: String?
    init(date: String? = nil, time: String? = nil) {
        dateString = date
        timeString = time
    }
}

func freshAttributes() -> ImageAttributes {
    var attributes = ImageAttributes()
    attributes.geometry.orientation = ImagePlaneGeometry.identityOrientation
    attributes.geometry.pixelRatio = 1
    attributes.rescale.slope = 1
    attributes.rescale.rescaleType = ""
    attributes.suv.decayFactor = 1
    return attributes
}

func read(_ dataset: FakeDataset, context: ImageAttributeReadingContext = ImageAttributeReadingContext()) throws -> ImageAttributeReader {
    var reader = ImageAttributeReader(attributes: freshAttributes(), context: context)
    try reader.readImage(from: dataset)
    return reader
}

@Suite struct ImagePlaneGeometryTests {
    @Test func identityHasAnAxialNormal() {
        #expect(ImagePlaneGeometry.identityOrientation == [1, 0, 0, 0, 1, 0, 0, 0, 1])
    }

    @Test func normalIsTheCrossProduct() {
        var geometry = ImagePlaneGeometry()
        geometry.orientation = [0, 1, 0, 0, 0, -1, 0, 0, 0]   // sagittal
        geometry.computeNormal()
        #expect(Array(geometry.orientation[6...]) == [-1, 0, 0])
        #expect(geometry.is3DPlane)
    }

    @Test func sliceLocationFollowsTheDominantAxis() {
        var geometry = ImagePlaneGeometry()
        geometry.orientation = ImagePlaneGeometry.identityOrientation
        geometry.originX = -100; geometry.originY = -50; geometry.originZ = 12.5
        geometry.pixelSpacingX = 0.5; geometry.pixelSpacingY = 0.5
        geometry.computeSliceLocation(width: 512, height: 512)
        #expect(geometry.sliceLocation == 12.5)

        geometry.orientation = [0, 1, 0, 0, 0, -1, 0, 0, 0]
        geometry.computeNormal()
        geometry.computeSliceLocation(width: 512, height: 512)
        // The centre pixel is (255.5, 255.5) from the origin along x; x is not moved by the cosines.
        #expect(geometry.sliceLocation == -100)
    }

    @Test func theDominantAxisIsTheSameForEqualComponents() {
        let half = 0.5.squareRoot()
        #expect(ImagePlaneGeometry.dominantAxis(ofNormal: -half, half, 0) == 1)
        #expect(ImagePlaneGeometry.dominantAxis(ofNormal: half, 0, -half) == 2)
        #expect(ImagePlaneGeometry.dominantAxis(ofNormal: 0, half, half) == 2)
        #expect(ImagePlaneGeometry.dominantAxis(ofNormal: 1, 1, 1) == 2)
        #expect(ImagePlaneGeometry.dominantAxis(ofNormal: 0.707107, 0.707106, 0) == 1)
        // Away from a tie the largest component decides, by however little.
        #expect(ImagePlaneGeometry.dominantAxis(ofNormal: 0.7072, 0.7070, 0) == 0)
        #expect(ImagePlaneGeometry.dominantAxis(ofNormal: 0.6, -0.61, 0.5) == 1)
        #expect(ImagePlaneGeometry.dominantAxis(ofNormal: 0, 0, 0) == nil)
        #expect(ImagePlaneGeometry.dominantAxis(ofNormal: .nan, 0, 1) == nil)
    }

    @Test func aPlaneWithoutANormalKeepsItsSliceLocation() {
        var geometry = ImagePlaneGeometry()
        geometry.orientation = [Double](repeating: 0, count: 9)
        geometry.originZ = 40
        geometry.sliceLocation = 7
        geometry.computeSliceLocation(width: 2, height: 2)
        #expect(geometry.sliceLocation == 7)
    }

    @Test func orientationIsNormalised() {
        let o = ImagePlaneGeometry.normalizedOrientation([2, 0, 0, 0, 0, 3])
        #expect(o == [1, 0, 0, 0, 0, 1, 0, -1, 0])
    }

    @Test func spacingIsSettled() {
        var geometry = ImagePlaneGeometry()
        geometry.pixelSpacingX = -0.4; geometry.pixelSpacingY = 0.8
        geometry.estimatedRadiographicMagnificationFactor = 2
        geometry.settlePixelSpacing()
        #expect(geometry.pixelSpacingX == 0.2 && geometry.pixelSpacingY == 0.4 && geometry.pixelRatio == 2)

        geometry.pixelSpacingX = 1e-6; geometry.pixelSpacingY = 1
        geometry.estimatedRadiographicMagnificationFactor = 0
        geometry.settlePixelSpacing()
        #expect(geometry.pixelSpacingX == 1 && geometry.pixelSpacingY == 1 && geometry.pixelRatio == 1)
    }
}

@Suite struct ImageAttributeReaderTests {
    @Test func measurementScaleKeepsTheAppliedDecision() throws {
        let data = FakeDataset(["Modality": "DX", "ImagerPixelSpacing": ["0.2", "0.4"]])
        func check(_ source: ImageScaleSource, x: Double, y: Double) throws {
            var geometry = try read(data).attributes.geometry
            geometry.settlePixelSpacing()
            #expect(geometry.scaleSource == source)
            #expect(geometry.pixelSpacingX == x && geometry.pixelSpacingY == y)
        }
        try check(.detector, x: 0.4, y: 0.2)
        data.values["EstimatedRadiographicMagnificationFactor"] = ["2"]
        try check(.magnification, x: 0.2, y: 0.1)
        data.values["PixelSpacing"] = ["0.1", "0.2"]
        try check(.adjusted, x: 0.2, y: 0.1)
        data.values["0028,0A02"] = ["FIDUCIAL"]
        try check(.calibrated, x: 0.2, y: 0.1)
        data.values["0028,0A02"] = nil
        data.values["ImagerPixelSpacing"] = nil
        try check(.unknown, x: 0.2, y: 0.1)
        data.values["PixelSpacing"] = nil
        try check(.pixels, x: 0, y: 0)

        func region(_ x: String) -> FakeDataset {
            FakeDataset(["RegionSpatialFormat": "1", "PhysicalUnitsXDirection": "3", "PhysicalUnitsYDirection": "3",
                         "PhysicalDeltaX": x, "PhysicalDeltaY": "0.1"])
        }
        var context = ImageAttributeReadingContext()
        context.readsUltrasoundRegions = true
        let us = FakeDataset(["Modality": "US"], sequences: ["SequenceofUltrasoundRegions": [region("-0.05"), region("0.1")]])
        var reader = try read(us, context: context)
        #expect(reader.attributes.geometry.scaleSource == .ultrasound)
        #expect(reader.attributes.ultrasoundRegions?.map(\.physicalDeltaX) == [-0.05, 0.1])
        reader.attributes.geometry.scaleSource = .manual
        try reader.readImage(from: FakeDataset(["PixelSpacing": ["0.25", "0.5"]]))
        #expect(reader.attributes.geometry.scaleSource == .unknown)
        #expect(reader.attributes.geometry.pixelSpacingX == 0.5)
    }

    @Test func radiofluoroscopyUsesCalibratedSpacingOnBothAxes() throws {
        let data = FakeDataset(["Modality": "RF", "EstimatedRadiographicMagnificationFactor": "2",
                                "ImagerPixelSpacing": ["0.2", "0.4"]])
        func check(_ pixel: [String]?, type: String? = nil, source: ImageScaleSource, x: Double, y: Double) throws {
            data.values["PixelSpacing"] = pixel
            data.values["0028,0A02"] = type.map { [$0] }
            var geometry = try read(data).attributes.geometry
            geometry.settlePixelSpacing()
            #expect(geometry.scaleSource == source)
            #expect(geometry.pixelSpacingX == x && geometry.pixelSpacingY == y)
            #expect(geometry.pixelRatio == y / x)
        }
        try check(nil, source: .magnification, x: 0.2, y: 0.1)
        try check(["0.2", "0.4"], source: .magnification, x: 0.2, y: 0.1)
        try check(["0.1", "0.2"], source: .adjusted, x: 0.2, y: 0.1)
        try check(["0.1", "0.4"], source: .adjusted, x: 0.4, y: 0.1)
        try check(["0.1", "0.2"], type: "GEOMETRY", source: .calibrated, x: 0.2, y: 0.1)
        try check(["0.075", "0.15"], type: "FIDUCIAL", source: .calibrated, x: 0.15, y: 0.075)
        try check(["0.2", "0.4"], type: "FIDUCIAL", source: .calibrated, x: 0.4, y: 0.2)
        data.values["ImagePositionPatient"] = ["0", "0", "0"]
        try check(["0.2", "0.4"], type: "GEOMETRY", source: .calibrated, x: 0.4, y: 0.2)
    }

    @Test func radiographSpacingIsCorrectedOnlyAtTheDetector() throws {
        for modality in ["DX", "MG", "IO"] {
            func measured(_ pixel: [String]?, detector: [String]? = ["0.25", "0.5"],
                          type: String? = nil, positioned: Bool = false) throws -> Double {
                let data = FakeDataset(["Modality": modality, "EstimatedRadiographicMagnificationFactor": "2"])
                data.values["PixelSpacing"] = pixel
                data.values["ImagerPixelSpacing"] = detector
                if let type { data.values["0028,0A02"] = [type] }
                if positioned { data.values["ImagePositionPatient"] = ["0", "0", "0"] }
                var geometry = try read(data).attributes.geometry
                geometry.settlePixelSpacing()
                return geometry.pixelSpacingX
            }
            #expect(try measured(nil) == 0.25)
            #expect(try measured(["0.25", "0.5"]) == 0.25)
            #expect(try measured(["0.25000001", "0.5"]) == 0.25)
            #expect(try measured(["0.125", "0.5"]) == 0.5)
            #expect(try measured(["0.125", "0.25"]) == 0.25)
            #expect(try measured(["0.25", "0.5"], type: "FIDUCIAL") == 0.5)
            #expect(try measured(["0.25", "0.5"], type: "GEOMETRY") == 0.5)
            #expect(try measured(["0.25", "0.5"], detector: nil) == 0.5)
            #expect(try measured(["0.25", "0.5"], type: "GEOMETRY", positioned: true) == 0.25)
        }
    }

    let ct = FakeDataset([
        "Rows": NSNumber(value: 512), "Columns": NSNumber(value: 256),
        "BitsAllocated": NSNumber(value: 16), "BitsStored": NSNumber(value: 12), "PixelRepresentation": NSNumber(value: 1),
        "RescaleIntercept": "-1024", "RescaleSlope": "1", "RescaleType": "houndsfield unit",
        "WindowCenter": "40", "WindowWidth": "-400",
        "PixelSpacing": ["0.7", "0.6"], "SliceThickness": "1.25",
        "ImagePositionPatient": ["-120", "-100", "33.5"],
        "ImageOrientationPatient": ["1", "0", "0", "0", "1", "0"],
        "FrameofReferenceUID": "1.2.3",
        "PhotometricInterpretation": "MONOCHROME2",
    ])

    /// PS 3.3 C.8.8.3: the dose is the stored value times Dose Grid Scaling.
    @Test func aDoseGridIsScaledToItsDose() throws {
        let grid: [String: Any] = [
            "Modality": "RTDOSE", "Rows": NSNumber(value: 32), "Columns": NSNumber(value: 32),
            "BitsAllocated": NSNumber(value: 16), "BitsStored": NSNumber(value: 16), "PixelRepresentation": NSNumber(value: 0),
            "PhotometricInterpretation": "MONOCHROME2", "DoseGridScaling": "0.001", "DoseUnits": "GY",
        ]
        let gray = try read(FakeDataset(grid)).attributes
        #expect(gray.rescale.slope == 0.001 && gray.rescale.intercept == 0 && gray.rescale.rescaleType == "Gy")

        // A relative dose is scaled the same and has no unit.
        let relative = try read(FakeDataset(grid.merging(["DoseUnits": "RELATIVE", "DoseGridScaling": "0.5"]) { $1 })).attributes
        #expect(relative.rescale.slope == 0.5 && relative.rescale.rescaleType == "")

        // A scaling that is not one leaves the values as stored.
        for scaling in ["0", "-2", "nan"] {
            let unscaled = try read(FakeDataset(grid.merging(["DoseGridScaling": scaling]) { $1 })).attributes
            #expect(unscaled.rescale.slope == 1, "Dose Grid Scaling \(scaling)")
        }

        // An image with no dose grid keeps its own rescale.
        let image = try read(ct).attributes
        #expect(image.rescale.slope == 1 && image.rescale.intercept == -1024 && image.rescale.rescaleType == "HU")
    }

    @Test func ctGeometryAndPixels() throws {
        let attributes = try read(ct).attributes
        #expect(attributes.pixels.height == 512 && attributes.pixels.width == 256)
        #expect(attributes.pixels.bitsStored == 12 && attributes.pixels.isSigned)
        #expect(attributes.rescale.intercept == -1024 && attributes.rescale.slope == 1 && attributes.rescale.rescaleType == "HU")
        #expect(attributes.storedWindow.level == 40 && attributes.storedWindow.width == 400)
        #expect(attributes.geometry.pixelSpacingY == 0.7 && attributes.geometry.pixelSpacingX == 0.6)
        #expect(attributes.geometry.pixelRatio == 0.7 / 0.6)
        #expect(attributes.geometry.originZ == 33.5 && attributes.geometry.isOriginDefined)
        #expect(attributes.geometry.orientation == [1, 0, 0, 0, 1, 0, 0, 0, 1])
        #expect(attributes.geometry.sliceLocation == 33.5)
        #expect(attributes.acquisition.frameOfReferenceUID == "1.2.3")
        #expect(!attributes.pixels.isRGB)
    }

    /// A CT Image as a scanner writes it, with the Rescale Type `type`, or
    /// none when nil, and `changes` over it (a nil value removes an attribute).
    private func ctImage(rescaleType type: String?, _ changes: [String: Any?] = [:]) -> FakeDataset {
        var values: [String: Any] = [
            "SOPClassUID": "1.2.840.10008.5.1.4.1.1.2", "ImageType": ["ORIGINAL", "PRIMARY", "AXIAL"],
            "Rows": NSNumber(value: 512), "Columns": NSNumber(value: 512), "BitsAllocated": NSNumber(value: 16), "BitsStored": NSNumber(value: 12),
            "RescaleIntercept": "-1024", "RescaleSlope": "1", "PhotometricInterpretation": "MONOCHROME2",
        ]
        if let type { values["RescaleType"] = type }
        for (name, value) in changes { values[name] = value }
        return FakeDataset(values)
    }

    /// The rescale type the reading leaves an image that held `held` before.
    private func rescaleType(of dataset: FakeDataset, held: String? = nil) throws -> String? {
        var attributes = freshAttributes()
        attributes.rescale.rescaleType = held
        var reader = ImageAttributeReader(attributes: attributes, context: ImageAttributeReadingContext())
        reader.readIdentification(from: dataset)
        try reader.readImage(from: dataset)
        return reader.attributes.rescale.rescaleType
    }

    /// Rescale Type is optional in a CT Image whose values are Hounsfield
    /// units (PS 3.3 C.8.2.1), and scanners leave it out: such an image has
    /// its unit all the same.
    @Test func aCTImageThatStatesNoRescaleTypeIsInHounsfieldUnits() throws {
        #expect(try rescaleType(of: ctImage(rescaleType: nil)) == "HU", "missing")
        #expect(try rescaleType(of: ctImage(rescaleType: "")) == "HU", "empty")
        #expect(try rescaleType(of: ctImage(rescaleType: "HU")) == "HU")
        #expect(try rescaleType(of: ctImage(rescaleType: "houndsfield unit")) == "HU")
        // Another unit stated stays the image's.
        #expect(try rescaleType(of: ctImage(rescaleType: "MGML")) == "MGML")
    }

    /// US says the values are unspecified: the image has no unit, and its
    /// rescale type is an empty text whatever it held before, never nil.
    @Test func aRescaleTypeOfUnspecifiedIsNoUnit() throws {
        #expect(try rescaleType(of: ctImage(rescaleType: "US")) == "")
        #expect(try rescaleType(of: ctImage(rescaleType: "US"), held: "") == "")
        #expect(try rescaleType(of: ctImage(rescaleType: "US"), held: "HU") == "")
        // A secondary capture of a CT, which is not a CT Image, as well.
        #expect(try rescaleType(of: ctImage(rescaleType: "US", ["SOPClassUID": "1.2.840.10008.5.1.4.1.1.7", "Modality": "CT"])) == "")
    }

    /// Hounsfield is implied only where the standard says so: not for a
    /// localizer, a multi-energy acquisition, an object without a rescale or
    /// an object of another kind.
    @Test func noRescaleTypeIsHounsfieldOnlyForACTImageWithARescale() throws {
        #expect(try rescaleType(of: ctImage(rescaleType: nil, ["ImageType": ["ORIGINAL", "PRIMARY", "LOCALIZER"]])) == "")
        #expect(try rescaleType(of: ctImage(rescaleType: nil, ["0018,9361": "YES"])) == "")
        #expect(try rescaleType(of: ctImage(rescaleType: nil, ["0018,9361": "NO"])) == "HU")
        #expect(try rescaleType(of: ctImage(rescaleType: nil, ["RescaleIntercept": nil])) == "")
        #expect(try rescaleType(of: ctImage(rescaleType: nil, ["RescaleSlope": nil])) == "")
        #expect(try rescaleType(of: ctImage(rescaleType: nil, ["SOPClassUID": "1.2.840.10008.5.1.4.1.1.7", "Modality": "CT"])) == "",
                "a secondary capture of a CT")
        #expect(try rescaleType(of: ctImage(rescaleType: nil, ["SOPClassUID": "1.2.840.10008.5.1.4.1.1.4"])) == "", "an MR image")
        #expect(try rescaleType(of: ctImage(rescaleType: nil, ["SOPClassUID": nil])) == "")
        // A multi-energy image that states its unit keeps it.
        #expect(try rescaleType(of: ctImage(rescaleType: "HU", ["0018,9361": "YES"])) == "HU")
    }

    /// An Enhanced CT of three frames: the shared Pixel Value Transformation
    /// item states the Rescale Type `shared`, or none when nil, and each
    /// frame's item is `frame` beside its Plane Position.
    private func enhancedCT(shared: String?, frame: [String: [FakeDataset]] = [:], _ values: [String: Any] = [:]) -> FakeDataset {
        var transformation: [String: Any] = ["RescaleIntercept": "-1024", "RescaleSlope": "1"]
        if let shared { transformation["RescaleType"] = shared }
        let sharedGroups = FakeDataset(sequences: [
            "PlaneOrientationSequence": [FakeDataset(["ImageOrientationPatient": ["1", "0", "0", "0", "1", "0"]])],
            "PixelMeasuresSequence": [FakeDataset(["PixelSpacing": ["0.5", "0.5"], "SliceThickness": "2"])],
            "FrameVOILUTSequence": [FakeDataset(["WindowCenter": "40", "WindowWidth": "400"])],
            "PixelValueTransformationSequence": [FakeDataset(transformation)],
        ])
        let frames = ["10", "12", "14"].map { z in
            FakeDataset(sequences: frame.merging(
                ["PlanePositionSequence": [FakeDataset(["ImagePositionPatient": ["0", "0", z]])]]) { stated, _ in stated })
        }
        let object: [String: Any] = [
            "SOPClassUID": "1.2.840.10008.5.1.4.1.1.2.1", "ImageType": ["ORIGINAL", "PRIMARY", "VOLUME", "NONE"],
            "Rows": NSNumber(value: 64), "Columns": NSNumber(value: 64), "BitsAllocated": NSNumber(value: 16), "BitsStored": NSNumber(value: 12),
            "PhotometricInterpretation": "MONOCHROME2",
        ]
        return FakeDataset(object.merging(values) { $1 },
                           sequences: ["SharedFunctionalGroupsSequence": [sharedGroups], "Per-frameFunctionalGroupsSequence": frames])
    }

    /// The rescale type of each frame of an enhanced object of three frames.
    private func rescaleTypes(of object: FakeDataset, held: String? = "") throws -> [String?] {
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = 3
        return try (0..<3).map { frame in
            context.frame = frame
            var attributes = freshAttributes()
            attributes.rescale.rescaleType = held
            var reader = ImageAttributeReader(attributes: attributes, context: context)
            reader.readIdentification(from: object)
            try reader.readImage(from: object)
            return reader.attributes.rescale.rescaleType
        }
    }

    /// An enhanced object states its Rescale Type once, in the shared Pixel
    /// Value Transformation item. The items of a frame that are read after it
    /// (plane position, pixel measures, the frame's window) carry none, and
    /// reading them leaves the shared one standing.
    @Test func anEnhancedFrameKeepsTheSharedRescaleType() throws {
        #expect(try rescaleTypes(of: enhancedCT(shared: "HU")) == ["HU", "HU", "HU"])
        #expect(try rescaleTypes(of: enhancedCT(shared: "houndsfield unit")) == ["HU", "HU", "HU"])
        #expect(try rescaleTypes(of: enhancedCT(shared: "MGML")) == ["MGML", "MGML", "MGML"])

        // Whatever else the frame's item holds.
        let groups: [String: [FakeDataset]] = [
            "PixelMeasuresSequence": [FakeDataset(["PixelSpacing": ["0.5", "0.5"]])],
            "FrameVOILUTSequence": [FakeDataset(["WindowCenter": "50", "WindowWidth": "350"])],
            "PixelValueTransformationSequence": [FakeDataset(["RescaleIntercept": "-1000", "RescaleSlope": "2"])],
        ]
        #expect(try rescaleTypes(of: enhancedCT(shared: "HU", frame: groups)) == ["HU", "HU", "HU"])
        // A frame whose own item states an empty one states none.
        let empty = ["PixelValueTransformationSequence": [FakeDataset(["RescaleIntercept": "-1000", "RescaleSlope": "2", "RescaleType": ""])]]
        #expect(try rescaleTypes(of: enhancedCT(shared: "HU", frame: empty)) == ["HU", "HU", "HU"])
    }

    /// The Rescale Type a frame's own item states is the frame's.
    @Test func anEnhancedFramesOwnRescaleTypeWins() throws {
        func stating(_ type: String) -> [String: [FakeDataset]] {
            ["PixelValueTransformationSequence": [FakeDataset(["RescaleIntercept": "0", "RescaleSlope": "1", "RescaleType": type])]]
        }
        #expect(try rescaleTypes(of: enhancedCT(shared: "HU", frame: stating("MGML"))) == ["MGML", "MGML", "MGML"])
        #expect(try rescaleTypes(of: enhancedCT(shared: "US", frame: stating("HU"))) == ["HU", "HU", "HU"])
        #expect(try rescaleTypes(of: enhancedCT(shared: nil, frame: stating("HU"))) == ["HU", "HU", "HU"])
        // Unspecified in the frame's item: no unit, though the shared one names one.
        #expect(try rescaleTypes(of: enhancedCT(shared: "HU", frame: stating("US"))) == ["", "", ""])
    }

    /// An enhanced object that states no Rescale Type, or says its values are
    /// unspecified, has no unit: none is implied for it, and none is left
    /// over from what the image held before the reading.
    @Test func anEnhancedObjectThatStatesNoRescaleTypeHasNoUnit() throws {
        for held in ["", "HU", nil] as [String?] {
            #expect(try rescaleTypes(of: enhancedCT(shared: nil), held: held) == ["", "", ""], "held \(held ?? "nil")")
            #expect(try rescaleTypes(of: enhancedCT(shared: "US"), held: held) == ["", "", ""], "held \(held ?? "nil")")
        }
        // The one the object states at its top level stands where no item states another.
        #expect(try rescaleTypes(of: enhancedCT(shared: nil, ["RescaleType": "HU"])) == ["HU", "HU", "HU"])
    }

    /// The laterality of each frame of an enhanced object of two frames.
    private func lateralities(object: [String: Any] = [:], shared: [String: [FakeDataset]] = [:],
                              frames: [[String: [FakeDataset]]] = [[:], [:]]) throws -> [String?] {
        let spacing = FakeDataset(["PixelSpacing": ["0.1", "0.1"]])
        let dataset = FakeDataset(object, sequences: [
            "SharedFunctionalGroupsSequence": [FakeDataset(sequences: shared.merging(["PixelMeasuresSequence": [spacing]]) { $1 })],
            "Per-frameFunctionalGroupsSequence": frames.map { FakeDataset(sequences: $0) },
        ])
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = frames.count
        return try frames.indices.map { frame in
            context.frame = frame
            let attributes = try read(dataset, context: context).attributes
            #expect(attributes.geometry.pixelSpacingX == 0.1, "the groups after the anatomy were not read")
            return attributes.acquisition.laterality
        }
    }

    private func anatomy(_ values: [String: Any]) -> [String: [FakeDataset]] { ["FrameAnatomySequence": [FakeDataset(values)]] }

    /// A breast tomosynthesis states its side in the anatomy of its frames.
    @Test func theAnatomyOfTheFramesGivesTheLaterality() throws {
        for side in ["R", "L", "B"] {
            #expect(try lateralities(shared: anatomy(["FrameLaterality": side])) == [side, side])
        }
        #expect(try lateralities(frames: [anatomy(["FrameLaterality": "R"]), anatomy(["FrameLaterality": "L"])]) == ["R", "L"])
        // The frame's own over the shared one, and that over the object's.
        #expect(try lateralities(object: ["ImageLaterality": "L"], shared: anatomy(["FrameLaterality": "R"]),
                                 frames: [[:], anatomy(["FrameLaterality": "L"])]) == ["R", "L"])
    }

    /// An anatomy that names no side leaves the one the object states, or none.
    @Test func anUnpairedOrMissingFrameLateralityChangesNothing() throws {
        let silent: [[String: [FakeDataset]]] = [anatomy(["FrameLaterality": "U"]), anatomy(["FrameLaterality": ""]), anatomy([:]),
                                                 ["FrameAnatomySequence": []], [:]]
        for groups in silent {
            #expect(try lateralities(shared: groups, frames: [groups, groups]) == [nil, nil])
            #expect(try lateralities(object: ["ImageLaterality": "R"], shared: groups, frames: [groups, groups]) == ["R", "R"])
            #expect(try lateralities(object: ["Laterality": "L"], shared: groups, frames: [groups, groups]) == ["L", "L"])
        }
        #expect(try read(FakeDataset(["ImageLaterality": "U"])).attributes.acquisition.laterality == "U")
    }

    /// VOI LUT Function goes with the window it is stated beside.
    @Test func theFunctionOfAWindowIsReadWithIt() throws {
        let window = ["WindowCenter": "2048", "WindowWidth": "1024"]
        func isSigmoid(_ object: [String: Any], frame: [String: Any]? = nil) throws -> Bool {
            let groups = frame.map { [FakeDataset(sequences: ["FrameVOILUTSequence": [FakeDataset($0)]])] }
            return try read(FakeDataset(object, sequences: groups.map { ["SharedFunctionalGroupsSequence": $0] } ?? [:]))
                .attributes.storedWindow.isSigmoid
        }
        #expect(try isSigmoid(window.merging(["VOILUTFunction": "SIGMOID"]) { $1 }))
        #expect(try isSigmoid([:], frame: window.merging(["VOILUTFunction": "SIGMOID"]) { $1 }))
        #expect(try !isSigmoid(window.merging(["VOILUTFunction": "SIGMOID"]) { $1 }, frame: window))
        for function in ["LINEAR", "LINEAR_EXACT", ""] {
            #expect(try !isSigmoid(window.merging(["VOILUTFunction": function]) { $1 }))
        }
        #expect(try !isSigmoid(window))
        #expect(try !isSigmoid(["VOILUTFunction": "SIGMOID"]))
        // What another reading of the image held is not this object's.
        var held = freshAttributes()
        held.storedWindow.isSigmoid = true
        var reader = ImageAttributeReader(attributes: held, context: ImageAttributeReadingContext())
        try reader.readImage(from: FakeDataset(window))
        #expect(!reader.attributes.storedWindow.isSigmoid)
    }

    @Test func missingBitsStoredIsTheAllocatedWidth() throws {
        let attributes = try read(FakeDataset(["BitsAllocated": "16"])).attributes
        #expect(attributes.pixels.bitsStored == 16)
    }

    @Test func noPhotometricInterpretationIsNotPalette() throws {
        let attributes = try read(FakeDataset(["Rows": "4"])).attributes
        #expect(!attributes.pixels.isRGB)
        #expect(try read(FakeDataset(["PhotometricInterpretation": "PALETTE COLOR"])).attributes.pixels.isRGB)
    }

    @Test func mistypedValuesAreRefusedNotRaised() throws {
        let bytes = Data([1, 2, 3, 4]) as NSData
        let attributes = try read(FakeDataset(["WindowCenter": bytes, "RepetitionTime": bytes,
                                               "ImagePositionPatient": [bytes, bytes, bytes]])).attributes
        #expect(attributes.storedWindow.level == 0)
        #expect(attributes.acquisition.repetitionTime == nil)
        #expect(attributes.geometry.originX == 0 && attributes.geometry.isOriginDefined)
    }

    @Test func enhancedFrameKeepsItsOwnPosition() throws {
        func frame(_ z: String) -> FakeDataset {
            FakeDataset(sequences: ["PlanePositionSequence": [FakeDataset(["ImagePositionPatient": ["0", "0", z]])]])
        }
        let shared = FakeDataset(sequences: [
            "PlaneOrientationSequence": [FakeDataset(["ImageOrientationPatient": ["1", "0", "0", "0", "0", "-1"]])],
            "PixelMeasuresSequence": [FakeDataset(["PixelSpacing": ["0.5", "0.5"], "SliceThickness": "2"])],
            "FrameVOILUTSequence": [FakeDataset(["WindowCenter": "300", "WindowWidth": "1500"])],
            "PixelValueTransformationSequence": [FakeDataset(["RescaleIntercept": "-1000", "RescaleSlope": "2", "RescaleType": "US"])],
        ])
        let object = FakeDataset(["ImagePositionPatient": ["9", "9", "9"], "Rows": "64", "Columns": "64"],
                                 sequences: ["SharedFunctionalGroupsSequence": [shared],
                                             "Per-frameFunctionalGroupsSequence": [frame("10"), frame("20"), frame("30")]])
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = 3
        context.frame = 2
        let attributes = try read(object, context: context).attributes
        #expect(attributes.geometry.originZ == 30 && attributes.geometry.originX == 0)
        #expect(attributes.geometry.orientation == [1, 0, 0, 0, 0, -1, 0, 1, 0])
        #expect(attributes.geometry.sliceThickness == 2 && attributes.geometry.pixelSpacingX == 0.5)
        #expect(attributes.storedWindow.level == 300 && attributes.storedWindow.width == 1500)
        #expect(attributes.rescale.intercept == -1000 && attributes.rescale.slope == 2)
        // The coronal normal points along y: the slice location is the centre's y.
        #expect(attributes.geometry.sliceLocation == 0)
    }

    @Test func enhancedFrameKeepsTheObjectsFrameOfReference() throws {
        let shared = FakeDataset(sequences: [
            "PlaneOrientationSequence": [FakeDataset(["ImageOrientationPatient": ["1", "0", "0", "0", "1", "0"]])],
        ])
        let frame = FakeDataset(sequences: [
            "PlanePositionSequence": [FakeDataset(["ImagePositionPatient": ["0", "0", "5"]])],
            "PlaneOrientationSequence": [FakeDataset(["ImageOrientationPatient": ["1", "0", "0", "0", "1", "0"]])],
        ])
        let object = FakeDataset(["FrameofReferenceUID": "1.2.3.4", "Rows": "8", "Columns": "8"],
                                 sequences: ["SharedFunctionalGroupsSequence": [shared], "Per-frameFunctionalGroupsSequence": [frame]])
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = 1
        let attributes = try read(object, context: context).attributes
        #expect(attributes.acquisition.frameOfReferenceUID == "1.2.3.4")
        #expect(attributes.geometry.originZ == 5)

        // A nested item that does carry one still states it.
        let stating = FakeDataset(sequences: [
            "PlanePositionSequence": [FakeDataset(["ImagePositionPatient": ["0", "0", "5"], "FrameofReferenceUID": "5.6"])],
        ])
        let restated = FakeDataset(["FrameofReferenceUID": "1.2.3.4"], sequences: ["Per-frameFunctionalGroupsSequence": [stating]])
        #expect(try read(restated, context: context).attributes.acquisition.frameOfReferenceUID == "5.6")
    }

    @Test func sharedMRTimingGivesTheAcquisitionParameters() throws {
        let shared = FakeDataset(sequences: [
            "MRTimingAndRelatedParametersSequence": [FakeDataset(["RepetitionTime": "8.2", "FlipAngle": "15"])],
        ])
        let frame = FakeDataset(sequences: ["MREchoSequence": [FakeDataset(["EchoTime": "4.5"])]])
        let object = FakeDataset(["Rows": "8", "Columns": "8"],
                                 sequences: ["SharedFunctionalGroupsSequence": [shared], "Per-frameFunctionalGroupsSequence": [frame]])
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = 1
        let acquisition = try read(object, context: context).attributes.acquisition
        #expect(acquisition.repetitionTime == "8.2" && acquisition.flipAngle == "15" && acquisition.echoTime == "4.5")
    }

    @Test func enhancedEchoTimeIsTheFramesEffectiveEchoTime() throws {
        func echo(_ value: Double) -> FakeDataset {
            FakeDataset(sequences: ["MREchoSequence": [FakeDataset(["EffectiveEchoTime": NSNumber(value: value)])]])
        }
        let shared = FakeDataset(sequences: ["MREchoSequence": [FakeDataset(["EffectiveEchoTime": NSNumber(value: 99.5)])]])
        let object = FakeDataset(["Rows": "8", "Columns": "8"],
                                 sequences: ["SharedFunctionalGroupsSequence": [shared],
                                             "Per-frameFunctionalGroupsSequence": [echo(10), echo(20.5), FakeDataset()]])
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = 3
        var echoes: [String?] = []
        for frame in 0..<3 {
            context.frame = frame
            echoes.append(try read(object, context: context).attributes.acquisition.echoTime)
        }
        // The frame's own, and the shared one where the frame states none.
        #expect(echoes == ["10", "20.5", "99.5"])

        // A classic object keeps Echo Time.
        #expect(try read(FakeDataset(["EchoTime": "12"])).attributes.acquisition.echoTime == "12")
    }

    @Test func ophthalmicFrameReadsAllItsReferenceCoordinates() throws {
        let location = FakeDataset(["ReferencedSOPInstanceUID": "1.2.3.9", "ReferenceCoordinates": ["1.5", "2", "3", NSNumber(value: 4)]])
        let frame = FakeDataset(sequences: ["OphthalmicFrameLocationSequence": [location]])
        let object = FakeDataset(["Rows": "8", "Columns": "8"], sequences: ["Per-frameFunctionalGroupsSequence": [frame]])
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = 1
        let attributes = try read(object, context: context).attributes
        #expect(attributes.acquisition.referenceCoordinates == [1.5, 2, 3, 4])
        #expect(attributes.acquisition.referencedSOPInstanceUID == "1.2.3.9")

        // Fewer than four values are not coordinates; nothing is taken, and nothing raises.
        let short = FakeDataset(sequences: ["Per-frameFunctionalGroupsSequence": [FakeDataset(sequences: [
            "OphthalmicFrameLocationSequence": [FakeDataset(["ReferenceCoordinates": ["1", "2"]])]])]])
        #expect(try read(short, context: context).attributes.acquisition.referenceCoordinates == [0, 0, 0, 0])
    }

    @Test func frame32768ReadsItsOwnItem() throws {
        let empty = FakeDataset()
        var frames = [FakeDataset](repeating: empty, count: 32_769)
        frames[32_768] = FakeDataset(sequences: ["PlanePositionSequence": [FakeDataset(["ImagePositionPatient": ["0", "0", "77"]])]])
        let object = FakeDataset(["Rows": "1", "Columns": "1"], sequences: ["Per-frameFunctionalGroupsSequence": frames])
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = 32_769
        context.frame = 32_768
        #expect(try read(object, context: context).attributes.geometry.originZ == 77)
    }

    @Test func emptyFunctionalGroupRaisesAsBefore() {
        let shared = FakeDataset(sequences: ["PixelMeasuresSequence": []])
        let object = FakeDataset(sequences: ["SharedFunctionalGroupsSequence": [shared]])
        #expect(throws: AttributeReadException.self) { try read(object) }
    }

    @Test func overlayIsUnpacked() throws {
        var bits = Data(count: 8)
        bits[0] = 0b0000_0101   // pixels 0 and 2
        bits[3] = 0b1000_0000   // pixel 31
        let object = FakeDataset(["6002,3000": bits as NSData, "6002,0010": NSNumber(value: 2), "6002,0011": NSNumber(value: 32),
                                  "6002,0040": "G", "6002,0100": NSNumber(value: 1), "6002,0102": NSNumber(value: 0)])
        let reader = try read(object)
        let plane = reader.attributes.overlays[1]
        #expect(plane.isOn && plane.rows == 2 && plane.columns == 32 && plane.type == Int32(UInt8(ascii: "G")))
        guard case .some(.some(let pixels)) = plane.unpackedReplacement else {
            Issue.record("no bitmap")
            return
        }
        #expect(pixels.count == 64)
        #expect(pixels.indices.filter { pixels[$0] == 0xFF } == [0, 2, 31])
        #expect(!reader.attributes.overlays[0].isOn)
    }

    @Test func overlayFramesAreContiguousAndIndependent() throws {
        let object = FakeDataset()
        func plane(_ group: String, size: Int, bytes: [UInt8], first: Int? = nil, count: String? = nil) {
            object.values[group + ",0010"] = [size]
            object.values[group + ",0011"] = [size]
            object.values[group + ",0100"] = [1]
            object.values[group + ",0102"] = [0]
            object.values[group + ",3000"] = [Data(bytes) as NSData]
            if let first { object.values[group + ",0051"] = [first] }
            if let count { object.values[group + ",0015"] = [count] }
        }
        plane("6000", size: 4, bytes: [1, 0, 0, 128], first: 2, count: "2")
        plane("6002", size: 4, bytes: [0, 128])
        plane("6004", size: 4, bytes: [1, 0], first: 3, count: "1")
        // The second 3 × 3 frame starts at bit 9. Bit 17 is its last pixel.
        plane("6006", size: 3, bytes: [1, 0, 2, 255], first: 2, count: "2 ")
        plane("6008", size: 3, bytes: [64, 2, 0, 0], count: "2")
        let marks: [[Int?]] = [[nil, 0, 15, nil], [15, 15, 15, 15], [nil, nil, 0, nil],
                               [nil, 0, 8, nil], [6, 0, nil, nil]]
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = 4
        for frame in 0..<4 {
            context.frame = frame
            let planes = try read(object, context: context).attributes.overlays
            for index in marks.indices {
                let plane = planes[index]
                if let mark = marks[index][frame] {
                    #expect(plane.isOn)
                    let size = index < 3 ? 16 : 9
                    var expected = [UInt8](repeating: 0, count: size)
                    expected[mark] = 255
                    #expect(plane.unpackedReplacement == .some(expected))
                } else {
                    #expect(!plane.isOn)
                    #expect(plane.unpackedReplacement == .some(nil))
                }
            }
        }
    }

    @Test func overlayUsesTheLastPartialWordAndIgnoresPadding() throws {
        let object = FakeDataset(["6000,0010": 3, "6000,0011": 3, "6000,0100": 1, "6000,0102": 0,
                                  "6000,3000": Data([255, 255]) as NSData,
                                  "6002,0010": 5, "6002,0011": 5, "6002,0100": 1, "6002,0102": 0,
                                  "6002,3000": Data([1, 0, 31, 255]) as NSData])
        let planes = try read(object).attributes.overlays
        #expect(planes[0].unpackedReplacement == .some([UInt8](repeating: 255, count: 9)))
        var expected = [UInt8](repeating: 0, count: 25)
        for bit in [0, 16, 17, 18, 19, 20, 24] { expected[bit] = 255 }
        #expect(planes[1].unpackedReplacement == .some(expected))
    }

    @Test func overlayRejectsIncompleteDataAndInvalidFrameRanges() {
        let object = FakeDataset(["6000,0010": 3, "6000,0011": 3, "6000,0100": 1, "6000,0102": 0,
                                  "6000,3000": Data([255, 1]) as NSData])
        var context = ImageAttributeReadingContext()
        context.numberOfFrames = 4
        var reader = ImageAttributeReader(attributes: freshAttributes(), context: context)
        reader.readOverlays(from: object)
        #expect(reader.attributes.overlays[0].isOn)
        // The first frame fits, but the stream must also contain the second.
        for (count, origin) in [(2, 1), (0, 1), (1, 0), (1, 5), (Int.max, 1)] {
            object.values["6000,0015"] = [count]
            object.values["6000,0051"] = [origin]
            reader.readOverlays(from: object)
            #expect(!reader.attributes.overlays[0].isOn)
            #expect(reader.attributes.overlays[0].unpackedReplacement == .some(nil))
        }
        object.values["6000,0015"] = nil
        object.values["6000,0051"] = nil
        for size in [5, 65_535] {
            object.values["6000,0010"] = [size]
            object.values["6000,0011"] = [size]
            reader.readOverlays(from: object)
            #expect(!reader.attributes.overlays[0].isOn)
            #expect(reader.attributes.overlays[0].unpackedReplacement == .some(nil))
        }
    }

    @Test func overlayOriginPlacesTheOverlay() throws {
        // Two rows of sixteen: pixel 0 (row 0, column 0) and pixel 17 (row 1, column 1).
        var bits = Data(count: 4)
        bits[0] = 0b0000_0001
        bits[2] = 0b0000_0010
        // Overlay Origin is row then column, one-based: row 3, column 7.
        let object = FakeDataset(["6000,3000": bits as NSData, "6000,0010": NSNumber(value: 2), "6000,0011": NSNumber(value: 16),
                                  "6000,0040": "G", "6000,0050": [NSNumber(value: 3), NSNumber(value: 7)],
                                  "6000,0100": NSNumber(value: 1), "6000,0102": NSNumber(value: 0)])
        let plane = try read(object).attributes.overlays[0]
        #expect(plane.origin == [6, 2])
        guard case .some(.some(let bitmap)) = plane.unpackedReplacement else {
            Issue.record("no bitmap")
            return
        }

        // Laid over a 16 x 16 image, the overlay starts at that row and column.
        let image = try bitmap.withUnsafeBufferPointer { pixels in
            try #require(OverlayLayer([OverlayBitmap(pixels: pixels.baseAddress!, rows: plane.rows, columns: plane.columns,
                                                     originX: plane.origin[0], originY: plane.origin[1])], width: 16, height: 16)).labels
        }
        let set = (0..<256).filter { image[$0] != 0 }
        #expect(set == [2 * 16 + 6, 3 * 16 + 7])
    }

    @Test func suvTimesFollowThePreference() throws {
        let radiopharmaceutical = FakeDataset(["RadionuclideTotalDose": "370000000", "RadionuclideHalfLife": "6586",
                                               "RadiopharmaceuticalStartTime": FakeDate(time: "090000.000000")])
        let object = FakeDataset(["PatientsWeight": "70", "Units": "BQML", "DecayCorrection": "START",
                                  "SeriesDate": FakeDate(date: "20260101"), "SeriesTime": FakeDate(time: "100000"),
                                  "AcquisitionDate": FakeDate(date: "20260102"), "AcquisitionTime": FakeDate(time: "110000")],
                                 sequences: ["RadiopharmaceuticalInformationSequence": [radiopharmaceutical]])
        var context = ImageAttributeReadingContext()
        context.suvAcquisitionTimeField = 1
        let reader = try read(object, context: context)
        let suv = reader.attributes.suv
        #expect(suv.patientsWeight == 70 && suv.units == "BQML" && suv.decayCorrection == "START")
        #expect(suv.radionuclideTotalDose == 370_000_000 && suv.halflife == 6586)
        #expect(suv.acquisitionDateTime == "20260102110000")
        #expect(suv.radiopharmaceuticalStartDateTime == "20260102090000.000000")
        #expect(reader.needsTotalDoseCorrection)
        context.suvAcquisitionTimeField = 0
        let explicit = try read(object, context: context).attributes.suv
        #expect(explicit.acquisitionDateTime == "20260102110000")
        #expect(explicit.acquisitionSource == "AcquisitionTime")
    }

    @Test func bodyWeightReferenceMustBeUnambiguous() throws {
        let radio = FakeDataset(["RadionuclideTotalDose": "370000000", "RadionuclideHalfLife": "6586",
                                 "RadiopharmaceuticalStartTime": FakeDate(time: "090000")])
        let fields: [String: Any] = ["PatientsWeight": "70", "Units": "BQML", "DecayCorrection": "START",
                                     "SeriesDate": FakeDate(date: "20260101"), "SeriesTime": FakeDate(time: "100000")]
        let missing = try read(FakeDataset(fields, sequences: ["RadiopharmaceuticalInformationSequence": [radio]])).attributes.suv
        #expect(missing.acquisitionDateTime == nil)
        let multiple = try read(FakeDataset(fields, sequences: ["RadiopharmaceuticalInformationSequence": [radio, radio]])).attributes.suv
        #expect(multiple.multipleAdministrations && multiple.radionuclideTotalDose == 0)
        #expect(try read(FakeDataset(["Units": "GML"])).attributes.suv.alreadyNormalized)
        #expect(try read(FakeDataset(["Units": "GML", "0054,1006": "BW"])).attributes.suv.alreadyNormalized)
        #expect(try !read(FakeDataset(["Units": "GML", "0054,1006": "LBM"])).attributes.suv.alreadyNormalized)
    }

    @Test func detectorPlacesTheFrame() throws {
        let detector = FakeDataset(["ImagePositionPatient": ["1", "2", "3"], "ImageOrientationPatient": ["0", "0", "0", "0", "0", "0"]])
        let object = FakeDataset(["SpacingBetweenSlices": "4"], sequences: ["DetectorInformationSequence": [detector]])
        var context = ImageAttributeReadingContext()
        context.frame = 5
        let geometry = try read(object, context: context).attributes.geometry
        #expect(geometry.originZ == 23)
        #expect(geometry.orientation == [1, 0, 0, 0, 1, 0, 0, 0, 1])
    }

    /// The factor comes as text from an Explicit VR file that declares the
    /// element DS, and as bytes from an Implicit VR one or one marked UN.
    @Test func philipsFactorIsReadAsTextOrAsBytes() throws {
        func suv(_ factor: Any) throws -> (factor: Float, hasSUV: Bool) {
            let read = try read(FakeDataset(["Units": "CNTS", "DecayCorrection": "START", "7053,1000": factor])).attributes.suv
            return (read.philipsFactor, SUVComputation.availability(
                units: read.units, decayCorrection: read.decayCorrection, philipsFactor: read.philipsFactor, decayFactor: read.decayFactor,
                halflife: read.halflife, hasInjectionAndAcquisition: false, dose: 0, isRGB: false).hasSUV)
        }
        for factor: Any in ["0.000561", NSNumber(value: 0.000561), Data("0.000561".utf8), Data("0.000561 ".utf8), Data("0.0005610\0".utf8)] {
            #expect(try suv(factor) == (0.000561, true), "\(factor)")
        }
        for factor: Any in ["0", "-0.5", "none", Data("0".utf8), Data("-0.5".utf8), Data("nan".utf8), Data("factor".utf8), Data([0xFF, 0xFE]), Data()] {
            #expect(try suv(factor) == (0, false), "\(factor)")
        }
    }

    /// The geometry of each frame of an NM object whose detectors state a
    /// position and an orientation each.
    private func nuclearFrames(_ count: Int, _ values: [String: Any] = [:],
                               detectors: [(position: [String], orientation: [String]?)]) throws -> [ImagePlaneGeometry] {
        let items = detectors.map { detector in
            var item: [String: Any] = ["ImagePositionPatient": detector.position]
            item["ImageOrientationPatient"] = detector.orientation
            return FakeDataset(item)
        }
        let object = FakeDataset(values, sequences: ["DetectorInformationSequence": items])
        return try (0..<count).map { frame in
            var context = ImageAttributeReadingContext()
            context.frame = frame
            return try read(object, context: context).attributes.geometry
        }
    }

    private func origins(_ planes: [ImagePlaneGeometry]) -> [[Double]] { planes.map { [$0.originX, $0.originY, $0.originZ] } }

    /// The frames of a reconstruction were stacked along the z axis whatever
    /// their orientation: those of a coronal one slid within their own plane.
    @Test func theFramesOfAReconstructionLieAlongTheNormal() throws {
        let position = ["-200", "-100", "200"]
        func stack(_ orientation: [String], spacing: String) throws -> [[Double]] {
            origins(try nuclearFrames(3, ["SpacingBetweenSlices": spacing], detectors: [(position, orientation)]))
        }
        let coronal = ["1", "0", "0", "0", "0", "-1"], axialDown = ["1", "0", "0", "0", "-1", "0"]
        #expect(try stack(coronal, spacing: "4") == [[-200, -100, 200], [-200, -96, 200], [-200, -92, 200]])
        #expect(try stack(coronal, spacing: "-4") == [[-200, -100, 200], [-200, -104, 200], [-200, -108, 200]])
        #expect(try stack(axialDown, spacing: "4") == [[-200, -100, 200], [-200, -100, 196], [-200, -100, 192]])
        #expect(try stack(axialDown, spacing: "-4") == [[-200, -100, 200], [-200, -100, 204], [-200, -100, 208]])

        // Row (0.6, 0.8, 0) and column (0, 0, -1): the normal is (-0.8, 0.6, 0).
        for (spacing, sign) in [("5", 1.0), ("-5", -1.0)] {
            for (frame, origin) in try stack(["0.6", "0.8", "0", "0", "0", "-1"], spacing: spacing).enumerated() {
                let step = Double(frame) * sign
                for (value, expected) in zip(origin, [-200 - 4 * step, -100 + 3 * step, 200]) { #expect(abs(value - expected) < 1e-9) }
            }
        }
    }

    @Test func aDetectorWithoutOrientationLeavesTheObjectsOwn() throws {
        let coronal = ["1", "0", "0", "0", "0", "-1"]
        let values: [String: Any] = ["SpacingBetweenSlices": "4", "ImageOrientationPatient": coronal]
        for stated in [nil, ["0", "0", "0", "0", "0", "0"]] {
            let plane = try nuclearFrames(2, values, detectors: [(["1", "2", "3"], stated)])[1]
            #expect(plane.orientation == [1, 0, 0, 0, 0, -1, 0, 1, 0])
            #expect(origins([plane]) == [[1, 6, 3]])
        }
        // The detector's own still wins over the object's.
        let axial = try nuclearFrames(2, values, detectors: [(["1", "2", "3"], ["1", "0", "0", "0", "1", "0"])])[1]
        #expect(axial.orientation == [1, 0, 0, 0, 1, 0, 0, 0, 1] && origins([axial]) == [[1, 2, 7]])
    }

    /// A whole-body exam has an anterior and a posterior frame, each of a
    /// detector of its own; both took the orientation of the first.
    @Test func eachFrameTakesTheDetectorThatMadeIt() throws {
        let anterior = (position: ["-200", "-100", "900"], orientation: ["1", "0", "0", "0", "0", "-1"] as [String]?)
        let posterior = (position: ["200", "150", "900"], orientation: ["-1", "0", "0", "0", "0", "-1"] as [String]?)
        let detectors = [anterior, posterior]
        func rows(_ planes: [ImagePlaneGeometry]) -> [Double] { planes.map { $0.orientation[0] } }

        var views = try nuclearFrames(2, ["0028,0008": "2", "0054,0020": [1, 2], "SliceThickness": "5"], detectors: detectors)
        #expect(rows(views) == [1, -1])
        #expect(origins(views) == [[-200, -100, 900], [200, 150, 900]])
        views = try nuclearFrames(2, ["0028,0008": "2", "0054,0020": [2, 1]], detectors: detectors)
        #expect(rows(views) == [-1, 1] && origins(views) == [[200, 150, 900], [-200, -100, 900]])
        // Without the vector, a detector per frame is the frame's own.
        views = try nuclearFrames(2, ["0028,0008": "2"], detectors: detectors)
        #expect(rows(views) == [1, -1] && origins(views) == [[-200, -100, 900], [200, 150, 900]])
        // The frames of a detector are counted apart.
        views = try nuclearFrames(4, ["0028,0008": "4", "0054,0020": [1, 1, 2, 2], "SpacingBetweenSlices": "4"], detectors: detectors)
        #expect(origins(views) == [[-200, -100, 900], [-200, -96, 900], [200, 150, 900], [200, 146, 900]])
    }

    @Test func anUnknownDetectorGivesNoOrientation() throws {
        let anterior = (position: ["1", "2", "3"], orientation: ["1", "0", "0", "0", "0", "-1"] as [String]?)
        let posterior = (position: ["4", "5", "6"], orientation: ["-1", "0", "0", "0", "0", "-1"] as [String]?)
        let undefined: [(frames: Int, vector: [Int]?)] = [(2, [1, 3]), (2, [0, 1]), (2, [1]), (3, [1, 2]), (3, nil), (1, nil)]
        for (frames, vector) in undefined {
            var values: [String: Any] = ["0028,0008": String(frames), "ImageOrientationPatient": ["1", "0", "0", "0", "1", "0"]]
            values["0054,0020"] = vector
            for plane in try nuclearFrames(frames, values, detectors: [anterior, posterior]) {
                #expect(plane.orientation[0..<6] == [0, 0, 0, 0, 0, 0], "\(frames) frames, \(String(describing: vector))")
            }
            // Detectors of one orientation leave no doubt about it.
            for plane in try nuclearFrames(frames, values, detectors: [posterior, posterior]) {
                #expect(plane.orientation[0..<6] == [-1, 0, 0, 0, 0, -1])
            }
        }
        // One detector is that of every frame, whatever a vector says.
        for vector in [[1, 1, 1], [1, 2, 3], [1]] {
            let planes = try nuclearFrames(3, ["0028,0008": "3", "0054,0020": vector, "SpacingBetweenSlices": "4"], detectors: [anterior])
            #expect(planes.allSatisfy { $0.orientation[0] == 1 } && origins(planes) == [[1, 2, 3], [1, 6, 3], [1, 10, 3]])
        }
    }

    /// The phases of a gated reconstruction were stacked one above the other.
    @Test func thePhasesOfAGatedReconstructionLieInOnePlace() throws {
        let slices = 24, phases = 2, count = slices * phases
        let detector = (position: ["-200", "-100", "50"], orientation: ["1", "0", "0", "0", "1", "0"] as [String]?)
        func values(_ slice: (Int) -> Int, _ phase: (Int) -> Int) -> [String: Any] {
            ["0028,0008": String(count), "0054,0081": slices, "0054,0080": (0..<count).map { slice($0) + 1 },
             "0054,0070": (0..<count).map { phase($0) + 1 }, "SpacingBetweenSlices": "4.8"]
        }
        // Every slice of a phase and then the next phase, or every phase of a slice.
        let orders: [(slice: (Int) -> Int, phase: (Int) -> Int)] = [({ $0 % slices }, { $0 / slices }), ({ $0 / phases }, { $0 % phases })]
        for order in orders {
            let object = FakeDataset(values(order.slice, order.phase), sequences: ["DetectorInformationSequence": [
                FakeDataset(["ImagePositionPatient": detector.position, "ImageOrientationPatient": detector.orientation!])]])
            let frames = try nuclearFrames(count, values(order.slice, order.phase), detectors: [detector])
            #expect(origins(frames) == (0..<count).map { [-200, -100, 50 + Double(order.slice($0)) * 4.8] })
            for phase in 0..<phases {
                let heights = (0..<count).filter { order.phase($0) == phase }.map { frames[$0].originZ }
                #expect(heights.count == slices && abs(heights.max()! - heights.min()! - 110.4) < 1e-9)
            }

            // The import files the same places, and the 4D player cuts the series
            // into its phases by them, sorted by instance or by location.
            let imported = try #require(NuclearMedicineFrames.planes(of: object))
            #expect(origins(imported) == origins(frames))
            let locations = imported.map { Float($0.originZ) }
            let upwards = (0..<count).sorted { (locations[$0], $0) < (locations[$1], $1) }
            let downwards = (0..<count).sorted { (-locations[$0], $0) < (-locations[$1], $1) }
            for sorted in [Array(0..<count), upwards, downwards] {
                let times = SeriesSplitting.movieGroups(sliceLocations: sorted.map { locations[$0] })
                #expect(times.map(\.count) == [slices, slices])
                for time in times { #expect(Set(time.map { order.phase(sorted[$0]) }).count == 1) }
            }
        }
    }

    @Test func aFrameIsTheNextSliceWithoutAValidSliceVector() throws {
        let detector = (position: ["1", "2", "3"], orientation: ["1", "0", "0", "0", "1", "0"] as [String]?)
        let vectors: [[Any]?] = [nil, [1, 2], [1, 2, 1, 2, 1], [0, 1, 2, 3], [1, 2, 3, 5], [1, 2, 1, "x"]]
        for vector in vectors {
            var values: [String: Any] = ["0028,0008": "4", "SpacingBetweenSlices": "4"]
            values["0054,0080"] = vector
            #expect(origins(try nuclearFrames(4, values, detectors: [detector])) == [[1, 2, 3], [1, 2, 7], [1, 2, 11], [1, 2, 15]])
            let object = FakeDataset(values, sequences: ["DetectorInformationSequence": [FakeDataset(["ImagePositionPatient": detector.position])]])
            #expect(NuclearMedicineFrames.planes(of: object) == nil)
        }
        // A number of slices smaller than the vector's; and a reconstruction
        // that is not gated, whose vector says what the order already does.
        let values: [String: Any] = ["0028,0008": "4", "0054,0081": 2, "0054,0080": [1, 2, 3, 4], "SpacingBetweenSlices": "4"]
        #expect(origins(try nuclearFrames(4, values, detectors: [detector])).map { $0[2] } == [3, 7, 11, 15])
        let plain = values.filter { $0.key != "0054,0081" }
        #expect(origins(try nuclearFrames(4, plain, detectors: [detector])).map { $0[2] } == [3, 7, 11, 15])
    }

    /// A malformed Number of Frames is read as one frame, not as a range that
    /// ends before it begins.
    @Test func aNumberOfFramesThatNoObjectHasIsOne() throws {
        let detector = (position: ["1", "2", "3"], orientation: ["1", "0", "0", "0", "1", "0"] as [String]?)
        for stated in ["-1", "0", "x"] {
            let values: [String: Any] = ["0028,0008": stated, "0054,0020": [1], "0054,0080": [1], "SpacingBetweenSlices": "4"]
            for detectors in [[detector], [detector, detector]] {
                #expect(origins(try nuclearFrames(1, values, detectors: detectors)) == [[1, 2, 3]])
            }
        }
    }

    @Test func shuttersAreReadWhenAsked() throws {
        let object = FakeDataset(["ShutterShape": ["RECTANGULAR", "POLYGONAL"], "Rows": "100", "Columns": "200",
                                  "ShutterLeftVerticalEdge": "10", "ShutterRightVerticalEdge": "110",
                                  "ShutterUpperHorizontalEdge": "5", "ShutterLowerHorizontalEdge": "55",
                                  "VerticesofthePolygonalShutter": ["1", "2", "3", "4"]])
        #expect(try read(object).attributes.shutter.enabled == false)
        var context = ImageAttributeReadingContext()
        context.useShutter = true
        let shutter = try read(object, context: context).attributes.shutter
        #expect(shutter.enabled && shutter.rect == CGRect(x: 9, y: 4, width: 101, height: 51))
        #expect(shutter.polygon == [CGPoint(x: 1, y: 0), CGPoint(x: 3, y: 2)], "row 1, column 2 and row 3, column 4")
    }

    /// What a shutter read from an object keeps of a picture of `width` by
    /// `height`, as the screen masks it: true for a pixel that stays.
    private func kept(_ shutter: DisplayShutter, width: Int, height: Int) -> [Bool] {
        var picture = [UInt8](repeating: 1, count: width * height)
        picture.withUnsafeMutableBufferPointer { pixels in
            func mask(_ polygon: UnsafePointer<CGPoint>?) {
                ShutterMask.maskGrey(pixels.baseAddress!, width: width, height: height,
                                     rect: ShutterMask.heldRect(shutter.rect, width: width, height: height), black: 0,
                                     circleCentre: shutter.circularCenter, circleRadius: shutter.circularRadius,
                                     polygon: polygon, polygonCount: shutter.polygon?.count ?? 0)
            }
            if let polygon = shutter.polygon {
                polygon.withUnsafeBufferPointer { mask($0.baseAddress) }
            } else {
                mask(nil)
            }
        }
        return picture.map { $0 == 1 }
    }

    /// The edges of a rectangular shutter are one-based columns and rows, and
    /// the pixels on them are visible.
    @Test func rectangularShutterShowsItsEdges() throws {
        var context = ImageAttributeReadingContext()
        context.useShutter = true
        let width = 50, height = 30
        // Left, right, upper, lower: the whole image, a smaller part, a single
        // pixel, and edges beyond the image, as a crop of it leaves them.
        for (left, right, upper, lower) in [(1, 50, 1, 30), (5, 45, 3, 27), (7, 7, 9, 9), (-3, 60, 0, 12), (-9, 0, 1, 30)] {
            let object = FakeDataset(["ShutterShape": ["RECTANGULAR"], "Rows": height, "Columns": width,
                                      "ShutterLeftVerticalEdge": left, "ShutterRightVerticalEdge": right,
                                      "ShutterUpperHorizontalEdge": upper, "ShutterLowerHorizontalEdge": lower])
            #expect(kept(try read(object).attributes.shutter, width: width, height: height).allSatisfy { $0 }, "not asked for")
            let shutter = try read(object, context: context).attributes.shutter
            let expected = (0..<width * height).map { pixel in
                (left...right).contains(pixel % width + 1) && (upper...lower).contains(pixel / width + 1)
            }
            #expect(shutter.enabled && kept(shutter, width: width, height: height) == expected,
                    "columns \(left) to \(right), rows \(upper) to \(lower)")
        }

        // An edge that is not stated hides nothing.
        let open = FakeDataset(["ShutterShape": ["RECTANGULAR"], "Rows": height, "Columns": width])
        #expect(try read(open, context: context).attributes.shutter.rect == CGRect(x: 0, y: 0, width: width, height: height))
        let half = FakeDataset(["ShutterShape": ["RECTANGULAR"], "Rows": height, "Columns": width,
                                "ShutterLeftVerticalEdge": 11, "ShutterLowerHorizontalEdge": 20])
        let inHalf = kept(try read(half, context: context).attributes.shutter, width: width, height: height)
        #expect(inHalf == (0..<width * height).map { $0 % width >= 10 && $0 / width < 20 })

        // Zeros are edges left unfilled: they hide nothing either.
        let unfilled = FakeDataset(["ShutterShape": ["RECTANGULAR"], "Rows": height, "Columns": width,
                                    "ShutterLeftVerticalEdge": 0, "ShutterRightVerticalEdge": 0,
                                    "ShutterUpperHorizontalEdge": 0, "ShutterLowerHorizontalEdge": 0])
        #expect(try read(unfilled, context: context).attributes.shutter.rect == CGRect(x: 0, y: 0, width: width, height: height))

        // One drawn by the user is not read from the object: its rectangle is
        // zero-based already, and is used as it is.
        var drawn = DisplayShutter()
        drawn.rect = CGRect(x: 5, y: 3, width: 40, height: 24)
        #expect(kept(drawn, width: width, height: height)
                == (0..<width * height).map { (5..<45).contains($0 % width) && (3..<27).contains($0 / width) })
    }

    @Test func circularShutterUsesOneBasedImageCoordinates() throws {
        var context = ImageAttributeReadingContext()
        context.useShutter = true
        for (row, column) in [(32, 64), (64, 32), (32, 40), (1, 1)] {
            let object = FakeDataset(["ShutterShape": ["CIRCULAR"], "Rows": 64, "Columns": 64,
                                      "CenterofCircularShutter": [row, column], "RadiusofCircularShutter": 8])
            let off = try read(object).attributes.shutter
            #expect(!off.enabled && off.circularRadius == 0)
            #expect(kept(off, width: 64, height: 64).allSatisfy { $0 })

            let circle = try read(object, context: context).attributes.shutter
            #expect(circle.enabled && circle.circularCenter == CGPoint(x: column - 1, y: row - 1))
            let expected = (0..<4096).map { pixel in
                let x = pixel % 64 + 1 - column, y = pixel / 64 + 1 - row
                return x * x + y * y < 64
            }
            #expect(kept(circle, width: 64, height: 64) == expected)
            let shape = ShutterMask.shapeMask(width: 64, height: 64, circleCentre: circle.circularCenter,
                                              circleRadius: circle.circularRadius, polygon: nil, polygonCount: 0)
            #expect(shape == expected.map { $0 ? UInt8(1) : UInt8(0) })
        }
    }

    @Test func polygonalShutterUsesOneBasedImageCoordinates() throws {
        var context = ImageAttributeReadingContext()
        context.useShutter = true
        // Opposite triangles in a 7 × 7 square share the diagonal row + column = 8.
        // The half-open mask includes that edge only in the lower triangle.
        for lower in [false, true] {
            let vertices = lower ? [7, 7, 7, 1, 1, 7] : [1, 1, 1, 7, 7, 1]
            let object = FakeDataset(["ShutterShape": ["POLYGONAL"], "Rows": 8, "Columns": 8,
                                      "VerticesofthePolygonalShutter": vertices])
            let off = try read(object).attributes.shutter
            #expect(!off.enabled && off.polygon == nil)
            #expect(kept(off, width: 8, height: 8).allSatisfy { $0 })

            let shutter = try read(object, context: context).attributes.shutter
            #expect(shutter.enabled)
            let polygon = try #require(shutter.polygon)
            let expected = (0..<64).map { pixel in
                let row = pixel / 8 + 1, column = pixel % 8 + 1
                if lower { return row < 7 && column < 7 && row + column >= 8 }
                return row + column < 8
            }
            #expect(kept(shutter, width: 8, height: 8) == expected)
            let shape = ShutterMask.shapeMask(width: 8, height: 8, circleCentre: .zero, circleRadius: 0,
                                              polygon: polygon, polygonCount: polygon.count)
            #expect(shape == expected.map { $0 ? UInt8(1) : UInt8(0) })
        }
    }

    /// The centre of a circular shutter and the vertices of a polygonal one
    /// are stated row first, then column; the screen masks by x, the column,
    /// and y, the row. Read the other way round, a shape off the diagonal of
    /// an image that is not square hid another region, or none at all when
    /// its centre fell outside the picture.
    @Test func theCircleAndThePolygonOfAShutterAreStatedRowThenColumn() throws {
        var context = ImageAttributeReadingContext()
        context.useShutter = true
        let width = 50, height = 30

        // A circle of radius 8 around row 10, column 38.
        let circular = FakeDataset(["ShutterShape": ["CIRCULAR"], "Rows": "30", "Columns": "50",
                                    "CenterofCircularShutter": ["10", "38"], "RadiusofCircularShutter": "8"])
        let circle = try read(circular, context: context).attributes.shutter
        #expect(circle.enabled && circle.circularCenter == CGPoint(x: 37, y: 9) && circle.circularRadius == 8)
        #expect(circle.rect == CGRect(x: 0, y: 0, width: 50, height: 30), "no rectangle stated: the whole image")
        let inCircle = kept(circle, width: width, height: height)
        #expect(inCircle[9 * width + 37], "the centre stays")
        #expect(inCircle[9 * width + 43] && inCircle[14 * width + 37], "and what is within the radius of it")
        #expect(!inCircle[10 * width + 10] && !inCircle[25 * width + 38] && !inCircle[2 * width + 46], "the rest is hidden")
        #expect(inCircle.filter { $0 }.count < 260, "about the disc, not the whole picture: \(inCircle.filter { $0 }.count) pixels stay")

        // A triangle that points right: (row 4, column 6), (row 26, column 6), (row 15, column 30).
        let polygonal = FakeDataset(["ShutterShape": ["POLYGONAL"], "Rows": "30", "Columns": "50",
                                     "VerticesofthePolygonalShutter": ["4", "6", "26", "6", "15", "30"]])
        let polygon = try read(polygonal, context: context).attributes.shutter
        #expect(polygon.polygon == [CGPoint(x: 5, y: 3), CGPoint(x: 5, y: 25), CGPoint(x: 29, y: 14)])
        let inPolygon = kept(polygon, width: width, height: height)
        #expect(inPolygon[14 * width + 11] && inPolygon[23 * width + 6], "inside the triangle, near its base")
        #expect(!inPolygon[7 * width + 19], "row 8, column 20 is above its upper side")
        #expect(!inPolygon[14 * width + 39] && !inPolygon[14 * width + 2], "beyond its point and before its base")

        // The rectangle is stated by its edges: columns 5 to 45, rows 3 to 27.
        let rectangular = FakeDataset(["ShutterShape": ["RECTANGULAR"], "Rows": "30", "Columns": "50",
                                       "ShutterLeftVerticalEdge": "5", "ShutterRightVerticalEdge": "45",
                                       "ShutterUpperHorizontalEdge": "3", "ShutterLowerHorizontalEdge": "27"])
        #expect(try read(rectangular, context: context).attributes.shutter.rect == CGRect(x: 4, y: 2, width: 41, height: 25))
    }

    @Test func ultrasoundRegionsGiveTheSpacing() throws {
        let region = FakeDataset(["RegionSpatialFormat": "1", "PhysicalUnitsXDirection": "3", "PhysicalUnitsYDirection": "3",
                                  "PhysicalDeltaX": "-0.02", "PhysicalDeltaY": "0.03", "ReferencePixelX0": "7"])
        let object = FakeDataset(["PixelSpacing": ["9", "9"]], sequences: ["SequenceofUltrasoundRegions": [region]])
        var context = ImageAttributeReadingContext()
        context.readsUltrasoundRegions = true
        let attributes = try read(object, context: context).attributes
        #expect(attributes.ultrasoundRegions?.count == 1)
        #expect(attributes.ultrasoundRegions?.first?.isReferencePixelX0Present == true)
        #expect(attributes.geometry.pixelSpacingX == 0.2 && attributes.geometry.pixelSpacingY == 0.3)
        #expect(attributes.geometry.pixelSpacingFromUltrasoundRegions)
    }

    @Test func databaseSizeIsComparedAndCut() throws {
        var context = ImageAttributeReadingContext()
        context.databaseSize = (height: 100, width: 100)
        context.hasExternallyOwnedPixels = true
        let reader = try read(FakeDataset(["Rows": "120", "Columns": "100"]), context: context)
        #expect(reader.attributes.pixels.height == 100)
        #expect(reader.databaseSizeUpdates == [["height": 120]])
    }
}

@Test func cineRateComesFromTheTimesBetweenFrames() throws {
    func rate(_ values: [String: Any]) throws -> Float { try read(FakeDataset(values)).attributes.acquisition.cineRate }
    // The frame delay is the time before the first frame.
    #expect(try rate(["FrameDelay": "500"]) == 0)
    #expect(try rate(["FrameDelay": "500", "FrameTime": "33.3"]) == rate(["FrameTime": "33.3"]))
    #expect(abs(try rate(["FrameTime": "33.3"]) - 30.03) < 0.01)
    // The first value of the vector is of the first frame, which follows none.
    #expect(abs(try rate(["FrameTimeVector": ["0", "33", "33"]]) - 30.303) < 0.01)
    #expect(try rate(["FrameTime": "0", "FrameTimeVector": [0, 30, 50] as [Any]]) == 25)
    #expect(try rate(["FrameTimeVector": ["500", "40", "0", "-3"]]) == 25)
    for none in [["0", "0", "0"], ["0", "-33"], ["40"]] {
        #expect(try rate(["FrameTimeVector": none]) == 0, "\(none)")
    }
    // What the file asks for goes first.
    let times: [String: Any] = ["FrameDelay": "500", "FrameTime": "33.3", "FrameTimeVector": ["0", "33"]]
    #expect(try rate(times.merging(["CineRate": "12"]) { $1 }) == 12)
    #expect(try rate(times.merging(["CineRate": "12", "RecommendedDisplayFrameRate": "15"]) { $1 }) == 15)
}

@Test func ultrasoundFrameOffsets() throws {
    var context = ImageAttributeReadingContext()
    context.numberOfFrames = 3
    context.frame = 2
    let input = FakeDataset(["Modality":"US", "FrameTimeVector":[0,"40",65] as [Any]])
    #expect(try read(input,context:context).attributes.acquisition.frameOffsetSeconds == 0.105)
    for invalid in [[1,40,30],[0,40],[0,40,0],[0,-30,50]] {
        input.values["FrameTimeVector"] = invalid
        #expect(ImageAttributeReader.cineOffset(input,context:context) == nil)
    }
    input.values["FrameTime"] = [25]
    #expect(ImageAttributeReader.cineOffset(input,context:context) == nil)
    input.values["FrameTimeVector"] = nil
    #expect(ImageAttributeReader.cineOffset(input,context:context) == 0.05)
    input.values["Modality"] = ["MR"]
    #expect(ImageAttributeReader.cineOffset(input,context:context) == nil)
}

@Test func patientOrientationIsOfAnImageWithoutCosines() throws {
    for modality in ["DX", "MG", "RF", "CR", "OT"] {
        let sides = try read(FakeDataset(["Modality": modality, "PatientOrientation": [" A ", "FR"]])).attributes
        #expect(sides.acquisition.patientOrientation == "A\\FR", "\(modality)")
        #expect(sides.geometry.orientation.prefix(6).allSatisfy { $0 == 0 }, "\(modality): a projection was given a plane")
        // What the plug-ins are given stays that of a radiograph.
        #expect((sides.acquisition.radiographicField != nil) == ["DX", "CR"].contains(modality), "\(modality)")
    }
    #expect(try read(FakeDataset(["Modality": "MG"])).attributes.acquisition.patientOrientation == nil)
    let slice = FakeDataset(["Modality": "CT", "PatientOrientation": ["L", "P"], "ImageOrientationPatient": [1, 0, 0, 0, 1, 0]])
    #expect(try read(slice).attributes.acquisition.patientOrientation == nil)
}

@Test func detectorAperturesKeepNativeCoordinates() throws {
    let input = FakeDataset(["Modality":"DX","PatientOrientation":["P","F"],
                             "0018,1700":["RECTANGULAR","CIRCULAR","POLYGONAL"],
                             "0018,1702":"0","0018,1704":513,"0018,1706":21,"0018,1708":420,
                             "0018,1710":[128,141],"0018,1712":120,"0018,1720":[1,1,2,4,5,2]])
    let field = try read(input).attributes.acquisition.radiographicField
    #expect(field?.orientation == ["P","F"])
    #expect(field?.apertures["RECTANGULAR"] == [0,513,21,420])
    #expect(field?.apertures["CIRCULAR"] == [128,141,120])
    #expect(field?.apertures["POLYGONAL"] == [1,1,2,4,5,2])
    input.values["0018,1708"] = nil
    input.values["0018,1720"] = [1,1,2,4,5]
    let invalid = RadiographicField.read(input)
    #expect(invalid?.apertures["RECTANGULAR"] == [])
    #expect(invalid?.apertures["POLYGONAL"] == [])
    input.values["Modality"] = ["US"]
    #expect(RadiographicField.read(input) == nil)
}
