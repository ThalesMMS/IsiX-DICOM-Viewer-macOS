//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXDICOMFile

/// A series whose writer names no image of the study: which one gives the
/// patient and the study, and what of it does not reach the files.
@Suite struct DerivedSeriesSourceTests {

    typealias Export = SecondaryCaptureExport

    /// A report numbered 0 and a PDF, a dose capture numbered 1, and a CT.
    static let study: [DerivedSeriesSource.Candidate] = [
        .init(index: 0, isPicture: false, seriesNumber: 0, seriesUID: "1.9", instanceNumber: 1, sopInstanceUID: "1.9.1"),
        .init(index: 1, isPicture: false, seriesNumber: 0, seriesUID: "1.8", instanceNumber: 1, sopInstanceUID: "1.8.1"),
        .init(index: 2, isPicture: true, seriesNumber: 1, seriesUID: "1.7", instanceNumber: 1, sopInstanceUID: "1.7.1"),
        .init(index: 3, isPicture: true, seriesNumber: 2, seriesUID: "1.2", instanceNumber: 2, sopInstanceUID: "1.2.2"),
        .init(index: 4, isPicture: true, seriesNumber: 2, seriesUID: "1.2", instanceNumber: 1, sopInstanceUID: "1.2.1"),
        .init(index: 5, isPicture: true, seriesNumber: 2, seriesUID: "1.3", instanceNumber: 1, sopInstanceUID: "1.3.1"),
    ]

    @Test func theModelIsTheSameImageInWhateverOrder() {
        for turn in Self.study.indices {
            for order in [Self.study[turn...] + Self.study[..<turn], ArraySlice((Self.study[turn...] + Self.study[..<turn]).reversed())] {
                let images = Array(order)
                #expect(DerivedSeriesSource.choose(from: images, hasFile: { _ in true })?.index == 2)
                // With a geometry to write, of the first series that lies in the patient; its first file tells.
                var read: [Int] = []
                let placed = DerivedSeriesSource.choose(from: images, hasFile: { _ in true }) { read.append($0.index); return $0.seriesNumber == 2 }
                #expect(placed?.index == 4 && read == [2, 4])
                // An image whose file is gone is left out; nothing placed, the first picture stands.
                #expect(DerivedSeriesSource.choose(from: images, hasFile: { $0.index != 4 }, isPlaced: { $0.seriesNumber == 2 })?.index == 3)
                #expect(DerivedSeriesSource.choose(from: images, hasFile: { _ in true }, isPlaced: { _ in false })?.index == 2)
                // Documents only when there is no picture.
                let documents = images.filter { !$0.isPicture }
                #expect(DerivedSeriesSource.choose(from: documents, hasFile: { _ in true }, isPlaced: { _ in true })?.index == 1)
            }
        }
        #expect(DerivedSeriesSource.choose(from: Self.study, hasFile: { _ in false }) == nil)
    }

    private static func image(isPlaceGiven: Bool = false, isUnrelatedToSource: Bool = false) -> Export.Image {
        Export.Image(width: 64, height: 32, samplesPerPixel: 1, bitsPerSample: 16, isSigned: true, offset: 0, slope: 1, windowWidth: -1,
                     windowLevel: -1, spacingX: 0.5, spacingY: 0.5, sliceThickness: 2.5, orientation: [1, 0, 0, 0, 1, 0], position: [1, 2, 3],
                     slicePosition: 4, transform: Export.PixelTransform.identity.derived(), isPlaceGiven: isPlaceGiven,
                     isUnrelatedToSource: isUnrelatedToSource)
    }

    @Test func aPlaceGivenIsWrittenOverAnySource() {
        let place: [Export.Edit] = [.put(0x0020_0037, "1.000000\\0.000000\\0.000000\\0.000000\\1.000000\\0.000000"),
                                    .put(0x0020_0032, "1.000000\\2.000000\\3.000000"), .put(0x0020_1041, "4.000000")]
        for source in [Export.Source(modality: "SR", hasImagePosition: false, hasImageOrientation: false),
                       Export.Source(modality: "CT", hasImagePosition: true, hasImageOrientation: true, imageOrientation: [1, 0, 0, 0, 1, 0])] {
            let given = Export.imageEdits(Self.image(isPlaceGiven: true), instanceNumber: 1, modalityAsSource: false, source: source)
            #expect(place.allSatisfy(given.contains))
            // What the viewer gives an image without a place still stays out.
            let shown = Export.imageEdits(Self.image(), instanceNumber: 1, modalityAsSource: false, source: source)
            #expect(place.filter(shown.contains).count == (source.hasImagePosition == true ? 3 : 0))
        }
    }

    /// The letters of a radiograph name the sides of its projection, not those of a plane given over it or of another picture.
    @Test func theLettersOfAnotherPlaneAreNotKept() {
        let source = Export.Source(modality: "CR", patientOrientation: "L\\F", hasImagePosition: false, hasImageOrientation: false)
        func letters(_ image: Export.Image) -> [Export.Edit] {
            Export.imageEdits(image, instanceNumber: 1, modalityAsSource: false, source: source).filter {
                switch $0 { case .put(0x0020_0020, _), .remove(0x0020_0020): true; default: false }
            }
        }
        #expect(letters(Self.image(isPlaceGiven: true)) == [.put(0x0020_0020, "")])
        #expect(letters(Self.image(isUnrelatedToSource: true)) == [.put(0x0020_0020, "")])
        // Values made on the grid of the radiograph, placed nowhere, keep its sides.
        #expect(letters(Self.image()).isEmpty)
    }

    /// An ultrasound image has a geometry in the viewer, which a plugin gives back: axial, at the origin.
    @Test func thePlaceTheViewerGivesAnImageWithoutOneIsNone() {
        #expect(!Export.givesPlace(position: [0, 0, 0], orientation: [1, 0, 0, 0, 1, 0]))
        #expect(!Export.givesPlace(position: [0, 0, 7], orientation: [1, 0, 0, 0, 1, 0]))
        #expect(Export.givesPlace(position: [-120, 0, 7], orientation: [1, 0, 0, 0, 1, 0]))
        #expect(Export.givesPlace(position: [0, 0, 0], orientation: [0, 1, 0, 0, 0, -1]))
    }

    /// Kept for a plugin that asks for it: the class and the unit go with the modality.
    @Test func theModalityOfTheSourceIsKeptOnlyWhenAsked() {
        for (modality, storage, unit) in [("CT", "1.2.840.10008.5.1.4.1.1.2", "HU"), ("MR", "1.2.840.10008.5.1.4.1.1.4", "US"),
                                          ("PT", "1.2.840.10008.5.1.4.1.1.128", "US")] {
            let source = Export.Source(modality: modality, hasImagePosition: true, hasImageOrientation: true, sopClassUID: storage)
            let kept = Export.imageEdits(Self.image(), instanceNumber: 1, modalityAsSource: true, source: source)
            #expect(!kept.contains { if case .put(0x0008_0060, _) = $0 { true } else { false } })
            #expect(!kept.contains(.put(0x0008_0016, Export.secondaryCaptureStorage)) && kept.contains(.put(0x0028_1054, unit)))
            let capture = Export.imageEdits(Self.image(), instanceNumber: 1, modalityAsSource: false, source: source)
            #expect(capture.contains(.put(0x0008_0060, "SC")) && capture.contains(.put(0x0008_0016, Export.secondaryCaptureStorage))
                    && capture.contains(.put(0x0028_1054, "US")))
        }
    }

    @Test func valuesOfNoImageAreNotInverted() {
        let source = Export.Source(modality: "CR", photometricInterpretation: "MONOCHROME1", rows: 32, columns: 64)
        let own = Export.imageEdits(Self.image(isUnrelatedToSource: true), instanceNumber: 1, modalityAsSource: false, source: source)
        #expect(own.contains(.put(0x0028_0004, "MONOCHROME2")) && own.contains(.remove(0x2050_0020)))
        // Values made from an image the caller names are in its polarity.
        let derived = Export.imageEdits(Self.image(), instanceNumber: 1, modalityAsSource: false, source: source)
        #expect(derived.contains(.put(0x0028_0004, "MONOCHROME1")) && !derived.contains(.remove(0x2050_0020)))
    }
}
