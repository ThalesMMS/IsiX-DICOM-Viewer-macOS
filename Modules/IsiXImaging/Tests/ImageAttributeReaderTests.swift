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

        // Burnt into a 16 x 16 frame, the overlay starts at that row and column.
        let load = FrameLoad()
        load.setSamples(width: 16, height: 16, bitsAllocated: 16, bitsStored: 12, signed: false)
        load.setModalityLUT(slope: 1, offset: 0)
        let frame = Data(count: 16 * 16 * 2) as NSData
        let image = try bitmap.withUnsafeBufferPointer { pixels -> UnsafeMutablePointer<Float> in
            load.addOverlay(pixels.baseAddress, rows: plane.rows, columns: plane.columns, originX: plane.origin[0], originY: plane.origin[1])
            #expect(load.load(frame, of: FakeDataset(["PhotometricInterpretation": "MONOCHROME2"]), applyingVOILUT: nil))
            return try #require(load.image)
        }
        defer { free(image) }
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

    @Test func shuttersAreReadWhenAsked() throws {
        let object = FakeDataset(["ShutterShape": ["RECTANGULAR", "POLYGONAL"], "Rows": "100", "Columns": "200",
                                  "ShutterLeftVerticalEdge": "10", "ShutterRightVerticalEdge": "110",
                                  "ShutterUpperHorizontalEdge": "5", "ShutterLowerHorizontalEdge": "55",
                                  "VerticesofthePolygonalShutter": ["1", "2", "3", "4"]])
        #expect(try read(object).attributes.shutter.enabled == false)
        var context = ImageAttributeReadingContext()
        context.useShutter = true
        let shutter = try read(object, context: context).attributes.shutter
        #expect(shutter.enabled && shutter.rect == CGRect(x: 10, y: 5, width: 100, height: 50))
        #expect(shutter.polygon == [CGPoint(x: 2, y: 1), CGPoint(x: 4, y: 3)], "row 1, column 2; row 3, column 4")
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
        #expect(circle.enabled && circle.circularCenter == CGPoint(x: 38, y: 10) && circle.circularRadius == 8)
        #expect(circle.rect == CGRect(x: 0, y: 0, width: 50, height: 30), "no rectangle stated: the whole image")
        let inCircle = kept(circle, width: width, height: height)
        #expect(inCircle[10 * width + 38], "the centre stays")
        #expect(inCircle[10 * width + 44] && inCircle[15 * width + 38], "and what is within the radius of it")
        #expect(!inCircle[10 * width + 10] && !inCircle[25 * width + 38] && !inCircle[2 * width + 46], "the rest is hidden")
        #expect(inCircle.filter { $0 }.count < 260, "about the disc, not the whole picture: \(inCircle.filter { $0 }.count) pixels stay")

        // A triangle that points right: (row 4, column 6), (row 26, column 6), (row 15, column 30).
        let polygonal = FakeDataset(["ShutterShape": ["POLYGONAL"], "Rows": "30", "Columns": "50",
                                     "VerticesofthePolygonalShutter": ["4", "6", "26", "6", "15", "30"]])
        let polygon = try read(polygonal, context: context).attributes.shutter
        #expect(polygon.polygon == [CGPoint(x: 6, y: 4), CGPoint(x: 6, y: 26), CGPoint(x: 30, y: 15)])
        let inPolygon = kept(polygon, width: width, height: height)
        #expect(inPolygon[15 * width + 12] && inPolygon[24 * width + 7], "inside the triangle, near its base")
        #expect(!inPolygon[8 * width + 20], "row 8, column 20 is above its upper side")
        #expect(!inPolygon[15 * width + 40] && !inPolygon[15 * width + 3], "beyond its point and before its base")

        // The rectangle is stated by its edges, and stays as it was read.
        let rectangular = FakeDataset(["ShutterShape": ["RECTANGULAR"], "Rows": "30", "Columns": "50",
                                       "ShutterLeftVerticalEdge": "5", "ShutterRightVerticalEdge": "45",
                                       "ShutterUpperHorizontalEdge": "3", "ShutterLowerHorizontalEdge": "27"])
        #expect(try read(rectangular, context: context).attributes.shutter.rect == CGRect(x: 5, y: 3, width: 40, height: 24))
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
