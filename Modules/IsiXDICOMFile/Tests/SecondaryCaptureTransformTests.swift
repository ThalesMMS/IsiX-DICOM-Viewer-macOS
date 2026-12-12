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
import IsiXImaging
@testable import IsiXDICOMFile

/// An image the 2D viewer mirrored or turned and exported as stored in
/// memory, over the attributes of its source.
@Suite struct SecondaryCaptureTransformTests {

    typealias Export = SecondaryCaptureExport
    typealias Transform = SecondaryCaptureExport.PixelTransform

    /// Every view the viewer can show by its flips and its whole turns.
    static let views: [(xFlipped: Bool, yFlipped: Bool, rotation: Float)] =
        [false, true].flatMap { x in [false, true].flatMap { y in [0, 90, 180, 270].map { (x, y, Float($0)) } } }

    @Test func describesTheViewsPixels() {
        #expect(Transform(xFlipped: false, yFlipped: false, rotation: 0).isIdentity)
        #expect(Transform(xFlipped: false, yFlipped: false, rotation: 360).isIdentity)
        #expect(Transform(xFlipped: false, yFlipped: false, rotation: -720).isIdentity)
        // Both mirrors are a half turn, which another half turn undoes.
        #expect(Transform(xFlipped: true, yFlipped: true, rotation: 180).isIdentity)
        #expect(Transform(xFlipped: true, yFlipped: false, rotation: 0) == .init(mirrored: true, quarterTurns: 0, isOblique: false))
        #expect(Transform(xFlipped: false, yFlipped: false, rotation: -90) == .init(mirrored: false, quarterTurns: 3, isOblique: false))
        #expect(Transform(xFlipped: false, yFlipped: false, rotation: 90).turnedClockwise()
                == Transform(xFlipped: false, yFlipped: false, rotation: 180))
        for angle: Float in [30, 90.5, -45, .nan, .infinity] {
            let oblique = Transform(xFlipped: false, yFlipped: false, rotation: angle)
            #expect(oblique.isOblique && !oblique.isIdentity)
        }
    }

    /// What a view shows: the image, other values on its grid (a slab, a
    /// fusion), or a plane of its own (an MPR, a CPR, several viewers).
    @Test func describesWhatTheViewShows() {
        for view in Self.views {
            let moved = Transform(xFlipped: view.xFlipped, yFlipped: view.yFlipped, rotation: view.rotation)
            #expect(Transform(xFlipped: view.xFlipped, yFlipped: view.yFlipped, rotation: view.rotation,
                              showing: .sourceImage) == moved)
            let derived = Transform(xFlipped: view.xFlipped, yFlipped: view.yFlipped, rotation: view.rotation,
                                    showing: .derivedImage)
            #expect(derived.isDerived && !derived.isIdentity && derived.isUnmoved == moved.isUnmoved)
            #expect(derived.mirrored == moved.mirrored && derived.quarterTurns == moved.quarterTurns)
            #expect(derived.patientOrientation("L\\F") == moved.patientOrientation("L\\F"))
            #expect(Transform(xFlipped: view.xFlipped, yFlipped: view.yFlipped, rotation: view.rotation,
                              showing: .ownPlane) == .reformatted)
        }
        #expect(Transform.identity.derived().turnedClockwise().isDerived)
        #expect(Transform.reformatted.isOblique && !Transform.reformatted.isUnmoved)
        #expect(Transform.reformatted.patientOrientation("L\\F") == nil)
    }

    /// The rendering the view exports (ImageRendering.rotatedImage) moves a
    /// corner where the transform says. Two marks, at the top left and the
    /// top right, tell a mirror from a turn.
    @Test func movesThePixelsAsTheViewRendersThem() throws {
        let side = 12, block = 3
        var pixels = [Float](repeating: 0, count: side * side)
        for y in 0..<block {
            for x in 0..<block {
                pixels[y * side + x] = 1
                pixels[y * side + side - 1 - x] = 2
            }
        }
        // Where the transform takes a corner, (0 or 1, 0 or 1) from the top left.
        func corner(_ x: Int, _ y: Int, by transform: Transform) -> [Int] {
            var (x, y) = (transform.mirrored ? 1 - x : x, y)
            for _ in 0..<transform.quarterTurns { (x, y) = (1 - y, x) }
            return [x, y]
        }
        for view in Self.views {
            let rendered = try #require(pixels.withUnsafeMutableBytes {
                ImageRendering.rotatedImage($0.baseAddress, ownsSource: false, width: side, height: side,
                                            xFlipped: view.xFlipped, yFlipped: view.yFlipped,
                                            scaledWidth: UInt(side), scaledHeight: UInt(side), rotation: view.rotation,
                                            outputWidth: Int32(side), outputHeight: Int32(side),
                                            background: 0, backgroundOffset: 0)
            })
            defer { free(rendered) }
            let values = rendered.assumingMemoryBound(to: Float.self)
            // The mean of the block at each corner of the rendering.
            func mark(_ x: Int, _ y: Int) -> Float {
                var sum: Float = 0
                for row in 0..<block {
                    for column in 0..<block {
                        sum += values[(y == 0 ? row : side - 1 - row) * side + (x == 0 ? column : side - 1 - column)]
                    }
                }
                return sum / Float(block * block)
            }
            let transform = Transform(xFlipped: view.xFlipped, yFlipped: view.yFlipped, rotation: view.rotation)
            let one = corner(0, 0, by: transform), two = corner(1, 0, by: transform)
            // Mirrors and whole quarter turns move the values as they are.
            #expect(mark(one[0], one[1]) == 1, "\(view): the top left is not at \(one)")
            #expect(mark(two[0], two[1]) == 2, "\(view): the top right is not at \(two)")
            #expect((0..<(side * side)).allSatisfy { [0, 1, 2].contains(values[$0]) }, "\(view): values were resampled")
        }
    }

    @Test func turnsTheLettersOfPatientOrientation() {
        func letters(_ x: Bool, _ y: Bool, _ rotation: Float, _ value: String = "L\\F") -> String? {
            Transform(xFlipped: x, yFlipped: y, rotation: rotation).patientOrientation(value)
        }
        #expect(letters(true, false, 0) == "R\\F")
        #expect(letters(false, true, 0) == "L\\H")
        #expect(letters(false, false, 90) == "H\\L")
        #expect(letters(false, false, 180) == "R\\H")
        #expect(letters(false, false, 270) == "F\\R")
        #expect(letters(true, false, 0, "LP\\FA") == "RA\\FA")
        #expect(letters(true, false, 0, " A \\ F ") == "P\\F")
        // Not two directions of a biped's axes, or not exactly turned.
        for value in ["L", "L\\F\\A", "LR\\F", "LL\\F", "X\\F", "\\F", ""] {
            #expect(letters(true, false, 0, value) == nil, "\(value)")
        }
        #expect(letters(false, false, 30) == nil)
    }

    /// The letters agree with the orientation the export writes of the same
    /// view (ImagePlaneCoordinates.correctedOrientation), wherever an image
    /// has both.
    @Test func agreesWithTheOrientationOfTheView() {
        func letters(_ x: Float, _ y: Float, _ z: Float) -> String {
            var text = ""
            for (value, positive, negative) in [(x, "L", "R"), (y, "P", "A"), (z, "H", "F")] where abs(value) > 0.5 {
                text += value > 0 ? positive : negative
            }
            return text
        }
        // Rows towards the patient's left, columns towards the feet: a coronal image.
        let coronal: [Float] = [1, 0, 0, 0, 0, -1, 0, 1, 0]
        for view in Self.views {
            let o = ImagePlaneCoordinates.correctedOrientation(coronal, rotation: view.rotation, xFlipped: view.xFlipped,
                                                               yFlipped: view.yFlipped)
            let transform = Transform(xFlipped: view.xFlipped, yFlipped: view.yFlipped, rotation: view.rotation)
            #expect(transform.patientOrientation("L\\F") == letters(o[0], o[1], o[2]) + "\\" + letters(o[3], o[4], o[5]),
                    "\(view)")
        }
    }

    // MARK: - Over a synthetic radiograph

    /// A digital radiograph of 8 x 6, as a dataset of text values: a
    /// rectangular shutter, an overlay plane, Patient Orientation, what it
    /// says of its stored values, and no Image Position or Orientation.
    static let radiograph: [UInt32: String] = [
        0x0008_0016: "1.2.840.10008.5.1.4.1.1.1.1", 0x0008_0060: "DX",
        0x0018_1164: "0.25\\0.25",
        0x0018_1600: "RECTANGULAR", 0x0018_1602: "2", 0x0018_1604: "7", 0x0018_1606: "2", 0x0018_1608: "5",
        0x0018_1700: "RECTANGULAR", 0x0018_1702: "1", 0x0018_1704: "8", 0x0018_1706: "1", 0x0018_1708: "6",
        0x0018_1147: "RECTANGLE", 0x0018_1149: "430\\350",
        0x0018_7030: "0\\0", 0x0018_7032: "0", 0x0018_7034: "NO",
        0x0020_0020: "L\\F",
        0x0028_0004: "MONOCHROME1", 0x0028_0010: "6", 0x0028_0011: "8", 0x0028_0301: "NO",
        0x0028_1040: "LOG", 0x0028_1041: "-1", 0x0028_2110: "00",
        0x2050_0020: "INVERSE",
        0x6000_0010: "6", 0x6000_0011: "8", 0x6000_0040: "G", 0x6000_3000: "3c00",
        0x7fe0_0010: "pixels",
    ]

    /// What the export reads of a dataset before it writes over it, as
    /// DICOMExport+Dataset reads it of a DICOM source.
    static func source(of dataset: [UInt32: String]) -> Export.Source {
        let placement = Export.placement { dataset[$0] != nil }
        let cosines = dataset[0x0020_0037]?.split(separator: "\\").compactMap { Float($0) }
        return Export.Source(modality: dataset[0x0008_0060], photometricInterpretation: dataset[0x0028_0004],
                             rows: dataset[0x0028_0010].flatMap { Int($0) }, columns: dataset[0x0028_0011].flatMap { Int($0) },
                             patientOrientation: dataset[0x0020_0020], anatomicalOrientationType: dataset[0x0010_2210],
                             hasImagePosition: placement.position, hasImageOrientation: placement.orientation,
                             imageOrientation: cosines?.count == 6 ? cosines : nil,
                             keptValues: dataset.filter { (Export.keptAttributes + Export.radiographAttributes).contains($0.key) })
    }

    /// The dataset written: the groups removed, then the edits made.
    static func written(_ image: Export.Image, over dataset: [UInt32: String]) -> [UInt32: String] {
        let source = source(of: dataset)
        var written = dataset
        for group in Export.groupsRemoved(image, source: source) {
            written = written.filter { UInt16($0.key >> 16) != group }
        }
        for edit in Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, source: source) {
            switch edit {
            case .put(let tag, let value): written[tag] = value
            case .remove(let tag): written[tag] = nil
            case .putMeta: break
            }
        }
        return written
    }

    @Test func preservesAndScalesRadiographSpacing() {
        for modality in ["DX", "MG", "IO"] {
            for kind in 0...2 {
                var dataset = Self.radiograph
                dataset[0x0008_0060] = modality
                if kind > 0 { dataset[0x0018_1114] = "2" }
                if kind == 2 {
                    dataset[0x0028_0030] = "0.1\\0.1"
                    dataset[0x0028_0A02] = "FIDUCIAL"
                    dataset[0x0028_0A04] = "Reference marker"
                }
                var image = Self.stored(.identity)
                image.spacingX = [0.25, 0.125, 0.1][kind]
                image.spacingY = image.spacingX
                let unchanged = Self.written(image, over: dataset)
                for tag in Export.radiographAttributes { #expect(unchanged[tag] == dataset[tag]) }
                image.width /= 2
                image.spacingX *= 2
                let scaled = Self.written(image, over: dataset)
                #expect(scaled[0x0008_0060] == modality)
                let detector = scaled[0x0018_1164]?.split(separator: "\\").compactMap { Float($0) }
                #expect(detector == [0.25, 0.5])
                let pixel = scaled[0x0028_0030]?.split(separator: "\\").compactMap { Float($0) }
                #expect(pixel == [image.spacingY, image.spacingX])
                #expect(scaled[0x0028_0A02] == [nil, "GEOMETRY", "FIDUCIAL"][kind])
                if kind == 1 { #expect(scaled[0x0028_0A04]?.isEmpty == false) }
                if kind == 2 { #expect(scaled[0x0028_0A04] == "Reference marker") }
                let sc = Export.imageEdits(image, instanceNumber: 1, modalityAsSource: false, source: Self.source(of: dataset))
                #expect(sc.contains(.remove(0x0018_1164)) && sc.contains(.remove(0x0018_1114)))
                dataset[0x0018_1164] = nil
                #expect(Self.written(image, over: dataset)[0x0008_0060] == "SC")
            }
        }
    }

    /// Its stored values as the viewer gives them: an axial orientation, the
    /// identity mirrored, and an origin at 0, which the radiograph does not have.
    static func stored(_ transform: Transform) -> Export.Image {
        Export.Image(width: 8, height: 6, samplesPerPixel: 1, bitsPerSample: 16, isSigned: false, offset: 0, slope: 1,
                     windowWidth: -1, windowLevel: -1, spacingX: 0.25, spacingY: 0.25, sliceThickness: 0,
                     orientation: transform.mirrored ? [-1, 0, 0, 0, 1, 0] : [1, 0, 0, 0, 1, 0], position: [0, 0, 0],
                     slicePosition: 0, transform: transform)
    }

    @Test func aMirroredRadiographLosesWhatWasPlacedInItsPixels() {
        let flipped = Self.written(Self.stored(Transform(xFlipped: true, yFlipped: false, rotation: 0)), over: Self.radiograph)
        #expect(Export.displayShutter.allSatisfy { flipped[$0] == nil })
        #expect(!flipped.keys.contains { $0 >> 16 >= 0x6000 && $0 >> 16 <= 0x601e })
        // The edges of the collimator, and how the image stood to the detector, went with the pixels.
        #expect(Export.collimator.allSatisfy { flipped[$0] == nil })
        #expect(Export.fieldOfViewPlacement.allSatisfy { flipped[$0] == nil })
        // The field of view itself is the detector's, mirrored or not.
        #expect(flipped[0x0018_1147] == "RECTANGLE" && flipped[0x0018_1149] == "430\\350")
        #expect(flipped[0x0020_0020] == "R\\F")
        // What a radiograph requires of its stored values comes back with the group 0028 written anew.
        #expect(flipped[0x0028_1040] == "LOG" && flipped[0x0028_1041] == "-1")
        #expect(flipped[0x0028_0301] == "NO" && flipped[0x0028_2110] == "00")
        #expect(flipped[0x0028_0004] == "MONOCHROME1" && flipped[0x2050_0020] == "INVERSE")
        #expect(flipped[0x0008_0060] == "DX" && flipped[0x0008_0016] == "1.2.840.10008.5.1.4.1.1.1.1")
        // Nothing places it in the patient, a Slice Location of 0 included.
        #expect(flipped[0x0020_0032] == nil && flipped[0x0020_0037] == nil && flipped[0x0020_1041] == nil)

        // Turned a quarter turn, then by another angle: the letters turn, then are unknown.
        let turned = Self.written(Self.stored(Transform(xFlipped: false, yFlipped: false, rotation: 90)), over: Self.radiograph)
        #expect(turned[0x0020_0020] == "H\\L")
        let oblique = Self.written(Self.stored(Transform(xFlipped: false, yFlipped: false, rotation: 30)), over: Self.radiograph)
        #expect(oblique[0x0020_0020] == "")
        var quadruped = Self.radiograph
        quadruped[0x0010_2210] = "QUADRUPED"
        quadruped[0x0020_0020] = "LE\\CD"
        #expect(Self.written(Self.stored(Transform(xFlipped: true, yFlipped: false, rotation: 0)), over: quadruped)[0x0020_0020] == "")
    }

    @Test func aRadiographInPlaceKeepsThem() {
        let same = Self.written(Self.stored(.identity), over: Self.radiograph)
        #expect(Export.placedInSourceMatrix.allSatisfy { Self.radiograph[$0] == same[$0] })
        #expect(same[0x0018_1702] == "1" && same[0x0018_7034] == "NO")
        #expect(same[0x6000_0010] == "6" && same[0x6000_3000] == "3c00")
        #expect(same[0x0020_0020] == "L\\F")
        #expect(same[0x0028_1040] == "LOG" && same[0x0028_1041] == "-1")
        #expect(same[0x0020_0032] == nil && same[0x0020_0037] == nil && same[0x0020_1041] == nil)
        // A picture of the screen is not the source's values: it does not say what they were,
        // but it was made of values that were, or not, compressed with loss.
        var picture = Self.stored(.identity)
        picture.bitsPerSample = 8
        // A picture of another matrix loses them as it loses the shutter.
        var zoomed = picture
        zoomed.width = 16
        zoomed.height = 12
        #expect(Export.placedInSourceMatrix.allSatisfy { Self.written(zoomed, over: Self.radiograph)[$0] == nil })
        let screen = Self.written(picture, over: Self.radiograph)
        #expect(Export.storedValueAttributes.allSatisfy { screen[$0] == nil })
        #expect(screen[0x0028_2110] == "00")
    }

    // MARK: - Lossy compression

    /// Every export keeps what the source says of a lossy compression its
    /// pixels went through: stored values, pictures in grey and in colour,
    /// in place or moved.
    @Test func everyExportKeepsTheLossyCompressionOfItsSource() {
        var compressed = Self.radiograph
        compressed[0x0028_2110] = "01"
        compressed[0x0028_2112] = "10.5\\2"
        compressed[0x0028_2114] = "ISO_10918_1\\ISO_15444_1"
        for transform in [Transform.identity, Transform(xFlipped: true, yFlipped: false, rotation: 90), .reformatted] {
            for (samples, bits) in [(1, 16), (1, 8), (3, 8), (1, 32)] {
                var image = Self.stored(transform)
                image.samplesPerPixel = samples
                image.bitsPerSample = bits
                let written = Self.written(image, over: compressed)
                #expect(written[0x0028_2110] == "01" && written[0x0028_2112] == "10.5\\2"
                        && written[0x0028_2114] == "ISO_10918_1\\ISO_15444_1", "\(samples) x \(bits) bits, \(transform)")
                // What it says of the values themselves stays with wider grey values only.
                let values = samples == 1 && bits != 8
                #expect((written[0x0028_1040] == "LOG") == values, "\(samples) x \(bits) bits")
            }
        }
        // The group goes whole; a source that says nothing gets nothing.
        let none = Self.radiograph.filter { !Export.lossyCompressionAttributes.contains($0.key) }
        var picture = Self.stored(.identity)
        picture.samplesPerPixel = 3
        picture.bitsPerSample = 8
        #expect(Export.lossyCompressionAttributes.allSatisfy { Self.written(picture, over: none)[$0] == nil })
        #expect(Export.keptAttributes(of: picture) == Export.lossyCompressionAttributes)
        #expect(Export.keptAttributes(of: Self.stored(.identity)) == Export.keptAttributes)
    }

    // MARK: - Another plane than the source slice

    /// A CT slice of 8 x 6, axial, placed in the patient, with a shutter, an
    /// overlay plane and Patient Orientation.
    static let slice: [UInt32: String] = {
        var slice = radiograph
        slice[0x0008_0016] = "1.2.840.10008.5.1.4.1.1.2"
        slice[0x0008_0060] = "CT"
        slice[0x0020_0020] = "L\\P"
        slice[0x0020_0032] = "-100\\-80\\40"
        slice[0x0020_0037] = "1\\0\\0\\0\\1\\0"
        slice[0x0028_0004] = "MONOCHROME2"
        slice[0x2050_0020] = nil
        return slice
    }()

    /// Of the source slice's matrix, with `orientation`, from the export's view of it.
    static func plane(_ orientation: [Float], _ transform: Transform = .identity) -> Export.Image {
        var image = stored(transform)
        image.orientation = orientation
        image.position = [-100, -80, 40]
        image.slicePosition = 40
        return image
    }

    @Test func aPlaneOfItsOwnLosesWhatWasPlacedInTheSourceSlice() {
        // A reslice or an MPR plane that happens to have the slice's matrix,
        // written by a caller that does not say what its pixels are.
        let coronal = Self.written(Self.plane([1, 0, 0, 0, 0, -1]), over: Self.slice)
        #expect(Export.displayShutter.allSatisfy { coronal[$0] == nil })
        #expect(!coronal.keys.contains { $0 >> 16 >= 0x6000 && $0 >> 16 <= 0x601e })
        #expect(coronal[0x0020_0020] == "")
        #expect(coronal[0x0020_0037] == "1.000000\\0.000000\\0.000000\\0.000000\\0.000000\\-1.000000")
        // No plane at all: a rendering of the volume, a curved plane, a pasted picture.
        let unplaced = Self.written(Self.plane([0, 0, 0, 0, 0, 0]), over: Self.slice)
        #expect(Export.displayShutter.allSatisfy { unplaced[$0] == nil } && unplaced[0x6000_0010] == nil)
        #expect(unplaced[0x0020_0020] == "" && unplaced[0x0020_0037] == nil)
        // A curved reformation, which the export turns a quarter turn itself.
        let curved = Self.written(Self.plane([0, 0, 0, 0, 0, 0], Transform.identity.turnedClockwise()), over: Self.slice)
        #expect(curved[0x0020_0020] == "")
        // Said by the caller, as the views of a 3D window and several viewers say it.
        let said = Self.written(Self.plane([1, 0, 0, 0, 1, 0], .reformatted), over: Self.slice)
        #expect(Export.displayShutter.allSatisfy { said[$0] == nil } && said[0x6000_0010] == nil && said[0x0020_0020] == "")

        // A thick slab or a fusion of the slice: its rows and columns, other values.
        let slab = Self.written(Self.plane([1, 0, 0, 0, 1, 0], Transform.identity.derived()), over: Self.slice)
        #expect(Export.displayShutter.allSatisfy { slab[$0] == nil } && slab[0x6000_0010] == nil)
        #expect(slab[0x0020_0020] == "L\\P")
        let mirroredSlab = Self.written(Self.plane([-1, 0, 0, 0, 1, 0],
                                                   Transform(xFlipped: true, yFlipped: false, rotation: 0).derived()),
                                        over: Self.slice)
        #expect(mirroredSlab[0x0020_0020] == "R\\P")
    }

    /// The source slice itself, in place, is written as before: its plane
    /// read back to a fraction of what text keeps, or a source that gives none.
    @Test func theSourceSliceItselfIsWrittenAsBefore() {
        let image = Self.plane([1, 0.000_000_5, 0, 0, 1, 0])
        let same = Self.written(image, over: Self.slice)
        #expect(Export.displayShutter.allSatisfy { Self.slice[$0] == same[$0] })
        #expect(same[0x6000_0010] == "6" && same[0x0020_0020] == "L\\P")
        let source = Self.source(of: Self.slice)
        var unknownPlane = source
        unknownPlane.imageOrientation = nil
        #expect(Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, source: source)
                == Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, source: unknownPlane))
        #expect(Export.groupsRemoved(image, source: source) == Export.groupsRemoved(image, source: unknownPlane))
        // The view mirrors it: its transform says so already, the letters turn.
        let mirrored = Self.written(Self.plane([-1, 0, 0, 0, 1, 0], Transform(xFlipped: true, yFlipped: false, rotation: 0)),
                                    over: Self.slice)
        #expect(mirrored[0x0020_0020] == "R\\P")
        // Over a placed source, Slice Location is written.
        #expect(same[0x0020_1041] == "40.000000")
    }

    /// A source that places its image (a CT, an MR, a multiframe image with
    /// functional groups) is written as a source the export knew nothing of.
    @Test func aPlacedSourceIsWrittenAsBefore() {
        let image = Export.Image(width: 64, height: 32, samplesPerPixel: 1, bitsPerSample: 16, isSigned: true,
                                 offset: -1024, slope: 1, windowWidth: 400, windowLevel: 40, spacingX: 0.5, spacingY: 0.5,
                                 sliceThickness: 2.5, orientation: [1, 0, 0, 0, 1, 0], position: [1, 2, 3], slicePosition: 4)
        let unknown = Export.imageEdits(image, instanceNumber: 3, modalityAsSource: true, sourceModality: "CT")
        for tags: Set<UInt32> in [[0x0020_0032, 0x0020_0037], [0x5200_9230], [0x5200_9229], [0x0054_0022]] {
            let placement = Export.placement { tags.contains($0) }
            #expect(placement.position && placement.orientation)
            let source = Export.Source(modality: "CT", hasImagePosition: placement.position,
                                       hasImageOrientation: placement.orientation)
            #expect(Export.imageEdits(image, instanceNumber: 3, modalityAsSource: true, source: source) == unknown)
        }
        #expect(unknown.contains(.put(0x0020_0032, "1.000000\\2.000000\\3.000000")))
        let nothing = Export.placement { _ in false }
        #expect(!nothing.position && !nothing.orientation)
    }

    // MARK: - What the export says it is

    private static func imageType(_ edits: [Export.Edit]) -> String? {
        edits.compactMap { if case .put(0x0008_0008, let value) = $0 { return value }; return nil }.last
    }

    private static func slice(_ transform: Transform = .identity, width: Int = 64, bits: Int = 16) -> Export.Image {
        Export.Image(width: width, height: 64, samplesPerPixel: 1, bitsPerSample: bits, isSigned: false, offset: -1024, slope: 1,
                     windowWidth: 400, windowLevel: 40, spacingX: 1, spacingY: 1, sliceThickness: 2,
                     orientation: [1, 0, 0, 0, 1, 0], position: [0, 0, 0], slicePosition: 0, transform: transform)
    }

    private static let axial = Export.Source(modality: "CT", photometricInterpretation: "MONOCHROME2", rows: 64, columns: 64,
                                             hasImagePosition: true, hasImageOrientation: true,
                                             imageOrientation: [1, 0, 0, 0, 1, 0], imageType: "ORIGINAL\\PRIMARY\\AXIAL\\HELIX ")

    @Test func theSourceImageInPlaceKeepsItsImageType() {
        let edits = Export.imageEdits(Self.slice(), instanceNumber: 1, modalityAsSource: true, source: Self.axial)
        #expect(Self.imageType(edits) == nil)
    }

    @Test func anImageMadeFromTheSourceIsDerivedAndSecondaryAndKeepsTheOtherValues() {
        let mirrored = Transform(xFlipped: true, yFlipped: false, rotation: 0)
        let made: [(Export.Image, Bool)] = [
            (Self.slice(mirrored), true), (Self.slice(Transform.identity.derived()), true), (Self.slice(.reformatted), true),
            (Self.slice(width: 32), true), (Self.slice(bits: 8), false), (Self.slice(), false),
        ]
        for (image, modalityAsSource) in made {
            let edits = Export.imageEdits(image, instanceNumber: 1, modalityAsSource: modalityAsSource, source: Self.axial)
            #expect(Self.imageType(edits) == "DERIVED\\SECONDARY\\AXIAL\\HELIX")
        }
    }

    @Test func aSourceWithoutOtherValuesGivesTheTwo() {
        for type in [nil, "", "ORIGINAL", "ORIGINAL\\PRIMARY", "ORIGINAL\\PRIMARY\\ "] as [String?] {
            var source = Self.axial
            source.imageType = type
            let edits = Export.imageEdits(Self.slice(.reformatted), instanceNumber: 1, modalityAsSource: true, source: source)
            #expect(Self.imageType(edits) == "DERIVED\\SECONDARY")
        }
    }

    @Test func aPlaneOfItsOwnLeavesOutWhatTheSourceSaysOfItsSlice() {
        let own = Export.imageEdits(Self.slice(.reformatted), instanceNumber: 1, modalityAsSource: true, source: Self.axial)
        let turned = Export.imageEdits(Self.slice(Transform(xFlipped: false, yFlipped: false, rotation: 30)), instanceNumber: 1,
                                       modalityAsSource: true, source: Self.axial)
        let mirrored = Export.imageEdits(Self.slice(Transform(xFlipped: true, yFlipped: false, rotation: 0)), instanceNumber: 1,
                                         modalityAsSource: true, source: Self.axial)
        let inPlace = Export.imageEdits(Self.slice(), instanceNumber: 1, modalityAsSource: true, source: Self.axial)
        for tag in Export.sourceSliceGeometry {
            #expect(own.contains(.remove(tag)))
            #expect(turned.contains(.remove(tag)))
            #expect(!mirrored.contains(.remove(tag)))
            #expect(!inPlace.contains(.remove(tag)))
        }
    }
}
