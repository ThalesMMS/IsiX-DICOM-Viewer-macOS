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

    /// What a view writes at its edges over a projection: left, right, top, bottom.
    private static func edges(_ value: String, _ x: Bool = false, _ y: Bool = false, _ rotation: Float = 0,
                              _ anatomy: AnatomicalOrientation = .biped) -> [String]? {
        Transform(xFlipped: x, yFlipped: y, rotation: rotation)
            .edgeLetters(patientOrientation: value, anatomy: anatomy, letters: anatomy.letters())
            .map { [$0.left, $0.right, $0.top, $0.bottom] }
    }

    @Test func namesTheEdgesOfAProjection() {
        // A chest from behind: superior and inferior, as over a CT, for head and foot.
        #expect(Self.edges("L\\F") == ["R", "L", "S", "I"])
        #expect(Self.edges("L\\F", true, false) == ["L", "R", "S", "I"])
        #expect(Self.edges("L\\F", false, true) == ["R", "L", "I", "S"])
        #expect(Self.edges("L\\F", false, false, 90) == ["I", "S", "R", "L"])
        #expect(Self.edges("L\\F", false, false, 180) == ["L", "R", "I", "S"])
        #expect(Self.edges("L\\F", false, false, 270) == ["S", "I", "L", "R"])
        // A mammogram: the mediolateral oblique view of a right breast.
        #expect(Self.edges("A\\FR") == ["P", "A", "SL", "IR"])
        #expect(Self.edges("A\\FR", true, false) == ["A", "P", "SL", "IR"])
        #expect(Self.edges("A\\FR", false, true) == ["P", "A", "IR", "SL"])
        #expect(Self.edges("A\\FR", false, false, 90) == ["IR", "SL", "P", "A"])
        #expect(Self.edges("A\\FR", false, false, 180) == ["A", "P", "IR", "SL"])
        #expect(Self.edges("A\\FR", false, false, 270) == ["SL", "IR", "A", "P"])
        // Another angle, no value or one that is not two directions across each other: no letter.
        #expect(Self.edges("L\\F", false, false, 30) == nil)
        for value in ["", "L", "\\F", "L\\F\\A", "X\\F", "LR\\F", "L\\L", "L\\R", "FR\\RF"] {
            #expect(Self.edges(value) == nil, "\(value)")
        }
        // A quadruped has the terms of its region, and none without one.
        #expect(Self.edges("LE\\CD", false, false, 0, .trunk) == ["RT", "LE", "CR", "CD"])
        #expect(Self.edges("LEPA\\DI", true, false, 0, .distalForelimb) == ["LEPA", "RTD", "PR", "DI"])
        #expect(Self.edges("L\\F", false, false, 0, .trunk) == nil)
        #expect(Self.edges("LE\\DI", false, false, 0, .distalLimb) == nil)
    }

    /// Over a coronal CT the same view has the same letters, which come from its cosines.
    @Test func theEdgesOfAProjectionAreThoseOfACT() {
        let coronal: [Float] = [1, 0, 0, 0, 0, -1, 0, 1, 0], letters = OrientationLetters.english
        for view in Self.views {
            let o = ImagePlaneCoordinates.correctedOrientation(coronal, rotation: view.rotation, xFlipped: view.xFlipped,
                                                               yFlipped: view.yFlipped)
            let row = (o[0], o[1], o[2]), column = (o[3], o[4], o[5])
            #expect(Self.edges("L\\F", view.xFlipped, view.yFlipped, view.rotation)
                    == [letters.text(row, inverted: true), letters.text(row, inverted: false),
                        letters.text(column, inverted: true), letters.text(column, inverted: false)], "\(view)")
        }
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
                             keptValues: dataset.filter { (Export.keptAttributes + Export.radiographAttributes).contains($0.key) },
                             sopClassUID: dataset[0x0008_0016])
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

    /// A radiograph mirrored or turned in the pixels of its series, whose
    /// image keeps the letters of its new sides, then mirrored or turned again
    /// by the view: the file written over the original says those it has.
    @Test func aRadiographMovedInItsSeriesIsWrittenWithTheSidesItHas() {
        func orientation(_ shown: String?, _ view: Transform = .identity, over file: String? = "L\\F") -> String? {
            var dataset = Self.radiograph, transform = view
            dataset[0x0020_0020] = file
            transform.shownPatientOrientation = shown
            return Self.written(Self.stored(transform), over: dataset)[0x0020_0020]
        }
        let mirror = Transform(xFlipped: true, yFlipped: false, rotation: 0)
        #expect(orientation(mirror.patientOrientation("L\\F")) == "R\\F")
        #expect(orientation(Transform(xFlipped: false, yFlipped: false, rotation: 180).patientOrientation("L\\F")) == "R\\H")
        // Mirrored in the series and again by the view: as the file.
        #expect(orientation("R\\F", mirror) == "L\\F")
        // Each way to move the series, then each view: one move after the other.
        let moves = Self.views.map { Transform(xFlipped: $0.xFlipped, yFlipped: $0.yFlipped, rotation: $0.rotation) }
        for series in moves {
            let shown = series.patientOrientation("L\\F")
            #expect(orientation(shown) == shown)
            for view in moves {
                #expect(orientation(shown, view) == shown.flatMap { view.patientOrientation($0) }, "\(series) \(view)")
                #expect(orientation(shown, view.derived()) == orientation(shown, view))
                #expect(orientation(shown, view.turnedClockwise()) == shown.flatMap { view.turnedClockwise().patientOrientation($0) })
            }
        }
        // Nothing moved: the value of the file, as it was written.
        for file in ["L\\F", "l \\F ", "L", nil] {
            #expect(orientation(nil, over: file) == file)
            #expect(orientation(file.map { $0.uppercased().replacingOccurrences(of: " ", with: "") }, over: file) == file)
        }
        // Sides that cannot be said any more are not those of the file.
        #expect(orientation("", over: "L") == "" && orientation("", mirror, over: "L") == "")
        #expect(orientation("R\\F", .reformatted) == "")
        // The letters alone do not take the image out of the place of its source.
        var inPlace = Transform.identity
        inPlace.shownPatientOrientation = "L\\F"
        #expect(inPlace.isIdentity && inPlace.isUnmoved && !inPlace.derived().isIdentity)
    }

    /// A radiograph moved in the pixels of its series keeps nothing its file
    /// placed in the former ones, whether or not it says its sides, unless the
    /// series or the view put the pixels back.
    @Test func aRadiographMovedInItsSeriesLosesWhatWasPlacedInItsPixels() {
        func placed(_ moves: [SeriesTransforms.Operation], _ view: Transform = .identity, sides: String? = "L\\F") -> [UInt32: String] {
            var dataset = Self.radiograph, transform = view
            dataset[0x0020_0020] = sides
            transform.showsImage(movedBy: moves)
            return Self.written(Self.stored(transform), over: dataset).filter {
                (Export.displayShutter + Export.collimator + Export.fieldOfViewPlacement).contains($0.key) || $0.key >> 24 == 0x60
            }
        }
        let kept = placed([])
        #expect(kept[0x0018_1600] != nil && kept[0x0018_1700] != nil && kept.keys.contains { $0 >> 24 == 0x60 })
        let mirror = Transform(xFlipped: true, yFlipped: false, rotation: 0)
        for sides in ["L\\F", nil] {
            #expect(placed([], sides: sides) == kept)
            for move in [.flipHorizontally, .flipVertically, .rotate(.clockwise90), .rotate(.clockwise180), .rotate(.clockwise270)]
                as [SeriesTransforms.Operation] {
                #expect(placed([move], sides: sides).isEmpty, "\(move)")
            }
            // Put back by the series, or by the view.
            #expect(placed([.flipHorizontally, .flipHorizontally], sides: sides) == kept)
            #expect(placed([.rotate(.clockwise90), .flipHorizontally, .rotate(.clockwise90), .flipHorizontally], sides: sides) == kept)
            #expect(placed([.flipHorizontally], mirror, sides: sides) == kept)
            #expect(placed([.flipVertically], mirror, sides: sides).isEmpty)
        }
        // The view undoes the series only when its pixels are those of the file: the two moves run on two marked corners.
        let moves = Self.views.map { Transform(xFlipped: $0.xFlipped, yFlipped: $0.yFlipped, rotation: $0.rotation) }
        for series in [.flipHorizontally, .flipVertically, .rotate(.clockwise90), .rotate(.clockwise180), .rotate(.clockwise270)]
            as [SeriesTransforms.Operation] {
            for view in moves {
                let corners = [[0, 0], [1, 0]].map { corner in
                    [Transform(of: series), view].reduce(corner) { at, move in
                        var (x, y) = (move.mirrored ? 1 - at[0] : at[0], at[1])
                        for _ in 0..<move.quarterTurns { (x, y) = (1 - y, x) }
                        return [x, y]
                    }
                }
                var shown = view
                shown.showsImage(movedBy: [series])
                #expect(shown.isIdentity == (corners == [[0, 0], [1, 0]]), "\(series) \(view)")
                #expect(!shown.derived().isIdentity && shown.isUnmoved == view.isUnmoved)
            }
        }
    }

    @Test func quadrupedCaptureUsesFinalCosinesAndKeepsThePhysicalPlane() {
        var source = Self.source(of: Self.radiograph)
        source.anatomicalOrientation = .distalForelimb
        source.anatomicalOrientationType = "QUADRUPED"
        source.patientOrientation = "LEPA\\DI"
        var image = Self.stored(Transform(xFlipped: true, yFlipped: false, rotation: 0))
        image.orientation = Array(repeating: 0, count: 6)
        #expect(Export.movedPatientOrientation(of: image, source: source) == "RTD\\DI")
        image.transform = Transform(xFlipped: false, yFlipped: false, rotation: 90)
        #expect(Export.movedPatientOrientation(of: image, source: source) == "PR\\LEPA")
        source.patientOrientation = "DIDI\\LE"
        #expect(Export.movedPatientOrientation(of: image, source: source) == "")
        image.transform = .reformatted
        let plane: [Float] = [0.8, -0.6, 0, 0, 0, 1]
        image.orientation = plane
        #expect(Export.movedPatientOrientation(of: image, source: source) == "LEPA\\PR")
        source.anatomicalOrientation = .distalHindlimb
        #expect(Export.movedPatientOrientation(of: image, source: source) == "LEPL\\PR")
        source.anatomicalOrientation = .head
        #expect(Export.movedPatientOrientation(of: image, source: source) == "LEV\\R")
        source.anatomicalOrientation = .trunk
        #expect(Export.movedPatientOrientation(of: image, source: source) == "LEV\\CR")
        #expect(image.orientation == plane)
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

    // MARK: - One image of an enhanced source

    /// The class in the dataset and in the file meta after an export.
    private static func storage(_ image: Export.Image, modalityAsSource: Bool = true, over source: Export.Source) -> [String?] {
        var dataset = source.sopClassUID, meta = source.sopClassUID
        for edit in Export.imageEdits(image, instanceNumber: 1, modalityAsSource: modalityAsSource, source: source) {
            if case .put(0x0008_0016, let value) = edit { dataset = value }
            if case .putMeta(0x0002_0002, let value) = edit { meta = value }
        }
        return [dataset, meta]
    }

    @Test func anImageOfAnEnhancedSourceIsOfTheSingleFrameClass() {
        let root = "1.2.840.10008.5.1.4.1.1."
        let classes: [(modality: String, source: String, written: String)] = [
            ("CT", "2.1", "2"), ("CT", "2.2", "2"), ("MR", "4.1", "4"), ("MR", "4.4", "4"), ("PT", "130", "128"), ("PT", "128.1", "128"),
            // The class of a single-frame source is its own, and so is one of another kind.
            ("CT", "2", "2"), ("MR", "4", "4"), ("PT", "128", "128"), ("XA", "12.1.1", "12.1.1"), ("NM", "20", "20"),
        ]
        var curved = Self.slice(.reformatted)
        curved.orientation = [0, 0, 0, 0, 0, 0]
        curved.position = nil
        var colour = Self.slice(bits: 8)
        colour.samplesPerPixel = 3
        for (modality, from, to) in classes {
            var source = Self.axial
            source.modality = modality
            source.sopClassUID = root + from
            for image in [Self.slice(), Self.slice(.reformatted), curved, Self.slice(bits: 32)] {
                #expect(Self.storage(image, over: source) == [root + to, root + to], "\(modality) \(from)")
            }
            #expect(Self.storage(colour, over: source) == [Export.secondaryCaptureStorage, Export.secondaryCaptureStorage])
            #expect(Self.storage(Self.slice(), modalityAsSource: false, over: source)
                    == [Export.secondaryCaptureStorage, Export.secondaryCaptureStorage])
        }
        var unknown = Self.axial
        unknown.sopClassUID = nil
        #expect(Self.storage(Self.slice(), over: unknown) == [nil, nil])
    }

    /// Nothing but the class changes in what the viewer reads back: the place,
    /// the spacing and the values are those written over a single-frame source.
    @Test func anImageOfAnEnhancedSourceReadsBackAsBefore() throws {
        var enhanced = Self.slice
        enhanced[0x0008_0016] = "1.2.840.10008.5.1.4.1.1.2.1"
        enhanced[0x5200_9229] = "groups"
        enhanced[0x5200_9230] = "groups"
        var image = Self.plane([1, 0, 0, 0, 0, -1], .reformatted)
        image.offset = -1024
        let written = Self.written(image, over: enhanced)
        #expect(written == Self.written(image, over: Self.slice))
        #expect(written[0x0008_0016] == "1.2.840.10008.5.1.4.1.1.2" && written[0x0008_0060] == "CT")
        let read = try ExportedDataset(written).read()
        #expect([read.geometry.originX, read.geometry.originY, read.geometry.originZ] == [-100, -80, 40])
        #expect(read.geometry.pixelSpacingX == 0.25 && read.geometry.pixelSpacingY == 0.25)
        #expect(read.rescale.slope == 1 && read.rescale.intercept == -1024 && read.rescale.rescaleType == "HU")
    }

    /// The times of an MR acquisition are in the functional groups of an
    /// enhanced image and in the dataset of a single-frame one.
    @Test func anImageOfAnEnhancedMRKeepsTheTimesOfItsFrame() {
        var source = Self.axial
        source.modality = "MR"
        source.sopClassUID = "1.2.840.10008.5.1.4.1.1.4.1"
        #expect(Export.frameAttributes(of: source).map(\.tag) == [0x0018_0080, 0x0018_1314, 0x0018_0081])
        source.frameValues = [0x0018_0080: "2500", 0x0018_0081: "92.5"]
        let edits = Export.imageEdits(Self.slice(), instanceNumber: 1, modalityAsSource: true, source: source)
        #expect(edits.contains(.put(0x0018_0080, "2500")) && edits.contains(.put(0x0018_0081, "92.5")))
        #expect(!edits.contains { if case .put(0x0018_1314, _) = $0 { return true }; return false })
        for other in ["1.2.840.10008.5.1.4.1.1.4", "1.2.840.10008.5.1.4.1.1.2.1", "1.2.840.10008.5.1.4.1.1.130"] {
            source.sopClassUID = other
            #expect(Export.frameAttributes(of: source).isEmpty)
        }
    }

    // MARK: - Over an ultrasound image

    /// An ultrasound image of 1024 x 768 whose calibration, 0.2 mm a pixel,
    /// is in its one region: 0.02 cm.
    private static let ultrasound: [UInt32: String] = [
        0x0008_0016: "1.2.840.10008.5.1.4.1.1.6.1", 0x0008_0060: "US", 0x0018_6011: "regions",
        0x0028_0004: "MONOCHROME2", 0x0028_0010: "768", 0x0028_0011: "1024",
    ]
    private static let region: [String: [any Sendable]] = [
        "RegionSpatialFormat": [1], "RegionDataType": [1], "RegionFlags": [0], "RegionLocationMinX0": [0], "RegionLocationMinY0": [0],
        "RegionLocationMaxX1": [1023], "RegionLocationMaxY1": [767], "PhysicalUnitsXDirection": [3], "PhysicalUnitsYDirection": [3],
        "ReferencePixelPhysicalValueX": [0.0], "ReferencePixelPhysicalValueY": [0.0], "PhysicalDeltaX": [0.02], "PhysicalDeltaY": [0.02],
        "DopplerCorrectionAngle": [0.0],
    ]

    /// The image as the view shows it at `zoom`: a picture in colour, or its
    /// values in memory.
    private static func ultrasoundImage(zoom: Float = 1, picture: Bool, _ transform: Transform = .identity) -> Export.Image {
        let spacing = ViewCaptureRequest.screenSpacing(pixelSpacingX: 0.2, scale: zoom)
        return Export.Image(width: Int(1024 * zoom), height: Int(768 * zoom), samplesPerPixel: picture ? 3 : 1, bitsPerSample: picture ? 8 : 16,
                            isSigned: false, offset: 0, slope: 1, windowWidth: -1, windowLevel: -1, spacingX: spacing, spacingY: spacing,
                            sliceThickness: 0, orientation: [1, 0, 0, 0, 1, 0], position: [0, 0, 0], slicePosition: 0,
                            transform: transform)
    }

    @Test func aPictureOfAnUltrasoundImageMeasuresAsTheImage() throws {
        for zoom: Float in [1.8, 0.5] {
            let written = Self.written(Self.ultrasoundImage(zoom: zoom, picture: true), over: Self.ultrasound)
            #expect(written[Export.ultrasoundRegions] == nil)
            let geometry = try ExportedDataset(written, items: [Export.ultrasoundRegions: Self.region]).read().geometry
            // A structure of 50 mm takes 250 pixels of the image, and `zoom` times as many of the picture.
            #expect(abs(geometry.pixelSpacingX * 250 * Double(zoom) - 50) < 0.001 && !geometry.pixelSpacingFromUltrasoundRegions)
            #expect(geometry.pixelSpacingY == geometry.pixelSpacingX)
        }
    }

    @Test func anUltrasoundImageKeepsItsRegionsOnlyInPlace() throws {
        for picture in [false, true] {
            let same = Self.written(Self.ultrasoundImage(picture: picture), over: Self.ultrasound)
            #expect(same[Export.ultrasoundRegions] == "regions")
            let read = try ExportedDataset(same, items: [Export.ultrasoundRegions: Self.region]).read()
            #expect(read.geometry.pixelSpacingX == 0.2 && read.ultrasoundRegions?.count == 1)
            for view in Self.views {
                let moved = Transform(xFlipped: view.xFlipped, yFlipped: view.yFlipped, rotation: view.rotation)
                let written = Self.written(Self.ultrasoundImage(picture: picture, moved), over: Self.ultrasound)
                #expect((written[Export.ultrasoundRegions] != nil) == moved.isIdentity, "\(view)")
            }
        }
    }

    /// The corners of a region, its format and units, its scale and the
    /// reference pixel of its columns.
    private static func region(x: ClosedRange<Int32>, y: ClosedRange<Int32>, format: Int32 = 1, units: (Int32, Int32) = (3, 3),
                               delta: (Double, Double), reference: Int32? = nil) -> UltrasoundRegion {
        var region = UltrasoundRegion()
        (region.regionSpatialFormat, region.regionDataType) = (format, 1)
        (region.regionLocationMinX0, region.regionLocationMaxX1) = (x.lowerBound, x.upperBound)
        (region.regionLocationMinY0, region.regionLocationMaxY1) = (y.lowerBound, y.upperBound)
        (region.physicalUnitsXDirection, region.physicalUnitsYDirection) = units
        (region.physicalDeltaX, region.physicalDeltaY) = delta
        if let reference { (region.isReferencePixelY0Present, region.referencePixelY0) = (true, reference) }
        return region
    }
    /// Tissue over a Doppler strip, in seconds and cm/s, whose zero is 201 rows down the strip.
    private static let duplex = [region(x: 0...1023, y: 0...399, delta: (0.02, 0.02)),
                                 region(x: 0...1023, y: 400...767, format: 3, units: (4, 7), delta: (0.005, -0.5), reference: 201)]
    /// Two panels, the right one twice as deep.
    private static let panels = [region(x: 0...511, y: 0...767, delta: (0.02, 0.02)), region(x: 512...1023, y: 0...767, delta: (0.04, 0.04))]
    private static let panel = [region(x: 0...1023, y: 0...767, delta: (0.02, 0.02))]

    /// A picture of the image, whose last region in centimetres has pixels of
    /// `spacing` mm, at `zoom`: its first pixel is at `corner` of the image,
    /// and it is mirrored left to right, or turned a quarter turn clockwise.
    private static func picture(of regions: [UltrasoundRegion], spacing: Double, zoom: Double = 1, corner: (Double, Double) = (0, 0),
                                size: (Int, Int) = (1024, 768), mirrored: Bool = false, turned: Bool = false, placed: Bool = true) -> Export.Image {
        let plane = Export.UltrasoundPlane(origin: [10, -20, 5], row: [1, 0, 0], column: [0, 1, 0], spacingX: spacing, spacingY: spacing,
                                           regions: regions)
        let step = spacing / zoom
        let rows: SIMD3<Double> = turned ? [0, -1, 0] : mirrored ? [-1, 0, 0] : [1, 0, 0], columns: SIMD3<Double> = turned ? [1, 0, 0] : [0, 1, 0]
        let start = SIMD3(corner.0 - 0.5, corner.1 - 0.5, 0) * spacing
        let position = plane.origin + start + (rows + columns) * step / 2
        return Export.Image(width: size.0, height: size.1, samplesPerPixel: 3, bitsPerSample: 8, isSigned: false, offset: 0, slope: 1,
                            windowWidth: -1, windowLevel: -1, spacingX: Float(step), spacingY: Float(step), sliceThickness: 0,
                            orientation: [rows, columns].flatMap { [Float($0.x), Float($0.y), Float($0.z)] },
                            position: [Float(position.x), Float(position.y), Float(position.z)], slicePosition: 0,
                            transform: Transform.identity.derived(), shownUltrasound: placed ? plane : nil)
    }

    /// What the viewer reads of the picture written over an ultrasound image of `regions`.
    private static func read(_ image: Export.Image, over regions: [UltrasoundRegion]) throws -> (attributes: ImageAttributes, regions: [USRegion]) {
        var source = source(of: ultrasound)
        source.ultrasoundRegions = regions
        var dataset = ultrasound.filter { $0.key >> 16 != 0x0028 }
        for edit in Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, source: source) {
            switch edit {
            case .put(let tag, let value): dataset[tag] = value
            case .remove(let tag): dataset[tag] = nil
            case .putMeta: break
            }
        }
        #expect(dataset[Export.ultrasoundRegions] == nil)
        let items = Export.ultrasoundItems(image, source: source)
        #expect(items.isEmpty || dataset[0x0028_0030] == nil, "a Pixel Spacing beside regions of other scales")
        let read = try ExportedDataset(dataset, regions: items).read()
        return (read, (read.ultrasoundRegions ?? []).map { values in
            let region = USRegion()
            region.setValuesForKeys(values.keyedValues)
            return region
        })
    }

    @Test func aPictureOfADuplexKeepsTheUnitsOfItsStrip() throws {
        // At 1.5 times, from the point (100, 50) of the image.
        let (_, regions) = try Self.read(Self.picture(of: Self.duplex, spacing: 0.2, zoom: 1.5, corner: (100, 50)), over: Self.duplex)
        #expect(regions.count == 2)
        // Row 400 of the image is row (400 - 50) * 1.5 = 525 of the picture.
        let tissue = try #require(USRegion.region(holding: (10, 10), (385, 10), in: regions))
        #expect(abs((tissue.pixelSpacing?.x ?? 0) * 375 - 50) < 0.001, "50 mm take 250 pixels, 375 of the picture")
        #expect(regions[0].regionLocationMaxY1 == 524 && regions[1].regionLocationMinY0 == 525)
        #expect(USRegion.region(holding: (10, 500), (10, 600), in: regions) == nil)
        let strip = try #require(USRegion.region(holding: (10, 530), (310, 760), in: regions))
        #expect(strip.pixelSpacing == nil && strip.physicalUnitsXDirection == 4 && strip.physicalUnitsYDirection == 7)
        #expect(abs(strip.physicalDeltaX * 300 - 1) < 1e-6, "a second takes 200 pixels")
        // Row 500.5 of the image, 100.5 rows above the zero of the strip, and row 675.75 of the picture.
        #expect(abs((strip.physicalPosition(x: 10, y: 675.75).y ?? 0) - 50.25) < 1e-3)
    }

    @Test func eachPanelOfAPictureMeasuresInItsOwnScale() throws {
        for mirrored in [false, true] {
            let corner = mirrored ? (1024.0, 0.0) : (0.0, 0.0)
            let image = Self.picture(of: Self.panels, spacing: 0.4, zoom: 0.5, corner: corner, size: (512, 384), mirrored: mirrored)
            let (_, regions) = try Self.read(image, over: Self.panels)
            #expect(regions.map(\.regionLocationMinX0) == (mirrored ? [256, 0] : [0, 256]))
            #expect(regions.map(\.regionLocationMaxX1) == (mirrored ? [511, 255] : [255, 511]))
            #expect(regions.map { ($0.pixelSpacing?.x ?? 0) * 125 }.elementsEqual([50, 100]) { abs($0 - $1) < 0.001 })
        }
        // Turned, the panels lie one over the other: the first column of the image is the first row.
        let turned = Self.picture(of: Self.panels, spacing: 0.4, corner: (0, 768), size: (768, 1024), turned: true)
        let regions = try Self.read(turned, over: Self.panels).regions
        #expect(regions.map(\.regionLocationMinY0) == [0, 512] && regions.map(\.regionLocationMaxX1) == [767, 767])
        // The left panel alone has the scale of the left panel, and not that of the image.
        let left = try Self.read(Self.picture(of: Self.panels, spacing: 0.4, zoom: 2, size: (1000, 700)), over: Self.panels).regions
        #expect(left.count == 1 && abs((left[0].pixelSpacing?.x ?? 0) - 0.1) < 1e-6)
        // The right one alone has that of the image, which is enough.
        let right = try Self.read(Self.picture(of: Self.panels, spacing: 0.4, zoom: 2, corner: (512, 0), size: (1000, 700)), over: Self.panels)
        #expect(right.regions.isEmpty && abs(right.attributes.geometry.pixelSpacingX - 0.2) < 1e-6)
    }

    @Test func aPictureOfUnknownPlaceHasNoScaleWhenTheRegionsHaveSeveral() throws {
        for regions in [Self.duplex, Self.panels] {
            let (read, written) = try Self.read(Self.picture(of: regions, spacing: 0.2, zoom: 1.5, placed: false), over: regions)
            #expect(written.isEmpty && read.geometry.pixelSpacingX == 0)
        }
        // Turned by another angle, no region is a rectangle.
        var oblique = Self.picture(of: Self.duplex, spacing: 0.2)
        oblique.orientation = [0.8, 0.6, 0, -0.6, 0.8, 0]
        #expect(try Self.read(oblique, over: Self.duplex).attributes.geometry.pixelSpacingX == 0)
    }

    @Test func anUltrasoundOfOneScaleIsWrittenWithItsPixelSpacing() throws {
        // A colour Doppler box has the scale of the tissue it lies on, and a colour bar has none.
        let box = [Self.panel[0], Self.region(x: 300...600, y: 200...500, delta: (0.02, -0.02)),
                   Self.region(x: 1000...1020, y: 0...300, format: 0, units: (0, 0), delta: (0, 0))]
        for regions in [Self.panel, box] {
            for placed in [true, false] {
                let (read, written) = try Self.read(Self.picture(of: regions, spacing: 0.2, zoom: 1.8, placed: placed), over: regions)
                #expect(written.isEmpty && abs(read.geometry.pixelSpacingX * 450 - 50) < 0.001)
            }
        }
    }

    /// An image in place over a source whose regions are `stored`, as the
    /// viewer reads it back: the regions of the source with the edits of the export.
    private static func readInPlace(_ image: Export.Image, over stored: [UltrasoundRegion]) throws -> (attributes: ImageAttributes, regions: [USRegion]) {
        var source = source(of: ultrasound)
        source.ultrasoundRegions = stored
        var dataset = ultrasound.filter { $0.key >> 16 != 0x0028 }
        for edit in Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, source: source) {
            switch edit {
            case .put(let tag, let value): dataset[tag] = value
            case .remove(let tag): dataset[tag] = nil
            case .putMeta: break
            }
        }
        #expect(dataset[Export.ultrasoundRegions] != nil && Export.ultrasoundItems(image, source: source).isEmpty, "the regions of the source went")
        var written = stored
        for (index, scale) in Export.ultrasoundScaleEdits(image, source: source).enumerated() {
            for (tag, value) in scale {
                let number = try #require(Double(value))
                switch tag {
                case 0x0018_602c: written[index].physicalDeltaX = number
                case 0x0018_602e: written[index].physicalDeltaY = number
                default: Issue.record("another attribute of the region changed")
                }
            }
        }
        let items = written.map { region -> [(tag: UInt32, value: String)] in
            [(0x0018_6012, "\(region.regionSpatialFormat)"), (0x0018_6018, "\(region.regionLocationMinX0)"), (0x0018_601A, "\(region.regionLocationMinY0)"),
             (0x0018_601C, "\(region.regionLocationMaxX1)"), (0x0018_601E, "\(region.regionLocationMaxY1)"),
             (0x0018_6024, "\(region.physicalUnitsXDirection)"), (0x0018_6026, "\(region.physicalUnitsYDirection)"),
             (0x0018_602C, "\(region.physicalDeltaX)"), (0x0018_602E, "\(region.physicalDeltaY)")]
        }
        let read = try ExportedDataset(dataset, regions: items).read()
        return (read, (read.ultrasoundRegions ?? []).map { values in
            let region = USRegion()
            region.setValuesForKeys(values.keyedValues)
            return region
        })
    }

    /// `stored` as the ruler leaves them: the regions in centimetres, `factor` times as large.
    private static func calibrated(_ stored: [UltrasoundRegion], by factor: Double) -> [UltrasoundRegion] {
        stored.map { region in
            var region = region
            if region.pixelSpacing != nil { (region.physicalDeltaX, region.physicalDeltaY) = (region.physicalDeltaX * factor, region.physicalDeltaY * factor) }
            return region
        }
    }

    @Test func anImageInPlaceKeepsTheScaleTheUserGaveIt() throws {
        // The image in memory in 16 bits, and the picture of the screen at the size of the image. Its place does not count.
        for (samples, bits, placed) in [(1, 16, true), (3, 8, true), (1, 16, false)] {
            for (stored, spacing) in [(Self.panel, 0.4), (Self.duplex, 0.4), (Self.panels, 0.8)] {
                var image = Self.picture(of: Self.calibrated(stored, by: 2), spacing: spacing)
                (image.samplesPerPixel, image.bitsPerSample, image.transform) = (samples, bits, .identity)
                if !placed { image.position = nil }
                // 250 pixels of the first region, 50 mm in the file, are the 100 mm the user said.
                let (attributes, regions) = try Self.readInPlace(image, over: stored)
                #expect(regions.count == stored.count)
                let tissue = try #require(USRegion.region(holding: (10, 10), (260, 10), in: regions))
                #expect(abs((tissue.pixelSpacing?.x ?? 0) * 250 - 100) < 1e-6 && abs((tissue.pixelSpacing?.y ?? 0) * 250 - 100) < 1e-6)
                if stored.count == 1 { #expect(abs(attributes.geometry.pixelSpacingX - 0.4) < 1e-6) }
                if stored == Self.duplex { #expect(regions[1].physicalDeltaX == 0.005 && regions[1].physicalDeltaY == -0.5) }
                if stored == Self.panels { #expect(abs((regions[1].pixelSpacing?.x ?? 0) * 125 - 100) < 1e-6) }
            }
        }
        // Mirrored in its series, the image gives its regions without a place. Mirrored back by the view, it keeps those of the
        // source with the scale the user gave them; otherwise it has none, and no scale when they have several.
        for stored in [Self.panel, Self.duplex] {
            var image = Self.picture(of: Self.calibrated(stored, by: 2), spacing: 0.4)
            image.shownUltrasound?.spacingX = 0
            image.shownUltrasound?.spacingY = 0
            image.transform = Transform(xFlipped: true, yFlipped: false, rotation: 0)
            image.transform.showsImage(movedBy: [.flipHorizontally])
            let (_, regions) = try Self.readInPlace(image, over: stored)
            #expect(regions.count == stored.count && abs((regions.first?.pixelSpacing?.x ?? 0) * 250 - 100) < 1e-6)
            image.transform = .identity
            image.transform.showsImage(movedBy: [.flipHorizontally])
            let (moved, written) = try Self.read(image, over: stored)
            #expect(written.isEmpty && abs(moved.geometry.pixelSpacingX - (stored.count == 1 ? 0.4 : 0)) < 1e-6)
        }
        // Not calibrated again, or with the regions of another image, nothing of the source's changes.
        for stored in [Self.panel, Self.duplex, Self.panels] {
            var source = Self.source(of: Self.ultrasound)
            source.ultrasoundRegions = stored
            for shown in [stored, Array(Self.calibrated(stored, by: 2).dropLast())] {
                var image = Self.picture(of: shown, spacing: 0.2)
                image.transform = .identity
                #expect(Export.ultrasoundScaleEdits(image, source: source).isEmpty)
            }
        }
        // A capture at another zoom has none of the source's regions to edit, and the scale the user gave.
        var source = Self.source(of: Self.ultrasound)
        source.ultrasoundRegions = Self.panel
        let zoomed = Self.picture(of: Self.calibrated(Self.panel, by: 2), spacing: 0.4, zoom: 2)
        #expect(Export.ultrasoundScaleEdits(zoomed, source: source).isEmpty)
        let (capture, written) = try Self.read(zoomed, over: Self.panel)
        #expect(written.isEmpty && abs(capture.geometry.pixelSpacingX * 500 - 100) < 1e-4)
        let (_, strip) = try Self.read(Self.picture(of: Self.calibrated(Self.duplex, by: 2), spacing: 0.4, zoom: 1.5), over: Self.duplex)
        #expect(strip.count == 2 && abs((strip.first?.pixelSpacing?.x ?? 0) * 375 - 100) < 1e-4)
    }

    @Test func theScaleOfARegionIsReadOfItsText() {
        let duplex = Self.duplex.map { region in
            let text = [0x0018_6012: "\(region.regionSpatialFormat)", 0x0018_6024: "\(region.physicalUnitsXDirection)",
                        0x0018_6026: "\(region.physicalUnitsYDirection) ", 0x0018_602C: "\(region.physicalDeltaX)",
                        0x0018_602E: "\(region.physicalDeltaY)"] as [UInt32: String]
            return Export.ultrasoundScale { text[$0] }
        }
        #expect(duplex.map { $0.pixelSpacing?.x } == [0.2, nil] && duplex.allSatisfy(\.measures))
        #expect(!Export.ultrasoundScale { _ in nil }.measures)
    }

    // MARK: - Over a nuclear medicine reconstruction

    /// A SPECT reconstruction, whose detector places its first frame.
    private static let tomography: [UInt32: String] = [
        0x0008_0016: "1.2.840.10008.5.1.4.1.1.20", 0x0008_0060: "NM",
        0x0028_0004: "MONOCHROME2", 0x0028_0008: "3", 0x0028_0010: "64", 0x0028_0011: "64",
        0x0054_0010: "1\\1\\1", 0x0054_0020: "1\\1\\1", 0x0054_0022: "detector", 0x0054_0030: "1", 0x0054_0050: "1",
        0x0054_0060: "1", 0x0054_0070: "1", 0x0054_0080: "1\\2\\3", 0x0054_0090: "1", 0x0054_0100: "1",
        0x0054_0081: "3", 0x0054_0400: "ID",
    ]
    private static let detector: [String: [any Sendable]] = ["ImagePositionPatient": ["-200", "-200", "100"],
                                                    "ImageOrientationPatient": ["1", "0", "0", "0", "1", "0"]]

    @Test func planesOfANuclearReconstructionReadBackWhereTheyLie() throws {
        let coronal: [Float] = [1, 0, 0, 0, 0, -1], axial: [Float] = [1, 0, 0, 0, 1, 0]
        // Three coronal planes cut through the volume, and its own three axial slices.
        let planes: [([Float], [[Float]], Transform)] = [
            (coronal, [-50, 0, 50].map { [-200, $0, 100] }, .reformatted),
            (axial, [100, 104.5, 109].map { [-200, -200, $0] }, .identity),
        ]
        for (orientation, positions, transform) in planes {
            for colour in [false, true] {
                for position in positions {
                    var image = Self.slice(transform, bits: colour ? 8 : 16)
                    image.samplesPerPixel = colour ? 3 : 1
                    image.offset = 0
                    image.orientation = orientation
                    image.position = position
                    let written = Self.written(image, over: Self.tomography)
                    #expect(Export.nuclearFrames.allSatisfy { written[$0] == nil })
                    // The rest of its group stays.
                    #expect(written[0x0054_0400] == "ID" && written[0x0008_0060] == (colour ? "SC" : "NM"))
                    let geometry = try ExportedDataset(written, items: [0x0054_0022: Self.detector]).read().geometry
                    #expect([geometry.originX, geometry.originY, geometry.originZ] == position.map(Double.init), "\(orientation)")
                    #expect(geometry.orientation[0..<6].map { Float($0) } == orientation)
                }
            }
        }
    }

    /// No CT or PET image has them: its dataset is written as it was.
    @Test func whatPlacesNuclearFramesIsNotOfAPETOrACT() {
        let edits = Export.imageEdits(Self.slice(), instanceNumber: 1, modalityAsSource: true, source: Self.axial)
        #expect(Export.nuclearFrames.count == 10 && Export.nuclearFrames.allSatisfy { edits.contains(.remove($0)) })
        var pet = Self.slice
        pet[0x0008_0016] = "1.2.840.10008.5.1.4.1.1.128"
        pet[0x0008_0060] = "PT"
        for tag: UInt32 in [0x0054_0016, 0x0054_0081, 0x0054_1000, 0x0054_1001, 0x0054_1102, 0x0054_1300, 0x0054_1321] { pet[tag] = "PET" }
        for dataset in [pet, Self.slice] {
            let written = Self.written(Self.plane([1, 0, 0, 0, 1, 0]), over: dataset)
            #expect(dataset.filter { $0.key >> 16 == 0x0054 } == written.filter { $0.key >> 16 == 0x0054 })
        }
    }
}
