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

@Suite struct StudyModalitiesTests {

    @Test func whatWasAddedToAStudyDoesNotChangeItsModality() {
        for other in ["CT\\SEG", "CT\\RT", "CT\\DOC", "SEG\\CT", "CT\\RTSTRUCT\\SR", "ct \\seg", "CT\\"] {
            #expect(StudyModalities.same("CT", other), "CT and \(other)")
            #expect(StudyModalities.same(other, "CT"), "\(other) and CT")
        }
        #expect(StudyModalities.same("CT\\SEG", "CT\\DOC"))
    }

    @Test func theAcquiredModalitiesAreTheSameInAnyOrder() {
        #expect(StudyModalities.same("CT\\PT", "PT\\CT"))
        #expect(StudyModalities.same("CT\\PT", "PT\\SEG\\CT"))
        for (one, other) in [("CT", "MR"), ("CT", "CT\\PT"), ("MR\\SEG", "CT\\SEG"), ("CT", "SEG"), ("CT", "")] {
            #expect(!StudyModalities.same(one, other), "\(one) and \(other)")
            #expect(!StudyModalities.same(other, one), "\(other) and \(one)")
        }
    }

    @Test func studiesWithoutAcquiredImagesCompareTheirText() {
        #expect(StudyModalities.same("SR", "SR"))
        #expect(!StudyModalities.same("SR", "DOC"))
        #expect(!StudyModalities.same(nil, nil))
        #expect(!StudyModalities.same("CT", nil))
    }
}

@Suite struct OpeningFramingTests {

    @Test func projectionImagesAndUltrasoundOpenWhole() {
        for modality in ["MG", "CR", "DX", "DR", "RG", "XA", "RF", "IO", "PX", "US", "cr", "DX "] {
            #expect(OpeningFraming.showsWholeImage(modality: modality), "\(modality)")
        }
    }

    @Test func theOthersOpenOnTheirContent() {
        for modality in ["CT", "MR", "PT", "NM", "OT", "SC", "", nil] {
            #expect(!OpeningFraming.showsWholeImage(modality: modality), "\(modality ?? "none")")
        }
    }
}

@Suite struct PatientSeriesKeyTests {

    @Test func theLocalizersOfTwoStudiesAreNotOneSeries() {
        let first = PatientSeriesKey(seriesUID: "LOCALIZER", studyUID: "1.2.3", patientUID: "A-1-1960")
        let other = PatientSeriesKey(seriesUID: "LOCALIZER", studyUID: "1.2.4", patientUID: "B-2-1970")
        let prior = PatientSeriesKey(seriesUID: "LOCALIZER", studyUID: "1.2.5", patientUID: "A-1-1960")
        #expect(!first.isSameSeries(as: other))
        #expect(!first.isSameSeries(as: prior))
        // The rows of an index read again are other objects with the same identifiers.
        #expect(first.isSameSeries(as: PatientSeriesKey(seriesUID: "LOCALIZER", studyUID: "1.2.3", patientUID: "A-1-1960")))
    }

    @Test func aCopyUnderAnotherPatientIsAnotherSeries() {
        let original = PatientSeriesKey(seriesUID: "2 1.2.3.4", studyUID: "1.2.3", patientUID: "A-1-1960")
        let copy = PatientSeriesKey(seriesUID: "2 1.2.3.4", studyUID: "1.2.3", patientUID: "ANONYMOUS-0-")
        #expect(!original.isSameSeries(as: copy))
        #expect(original.isSameSeries(as: original))
    }

    @Test func aSeriesWithoutAKeyIsNoOther() {
        for key in [nil, ""] as [String?] {
            let series = PatientSeriesKey(seriesUID: key, studyUID: "1.2.3", patientUID: "A")
            #expect(!series.isSameSeries(as: series))
        }
    }
}

@Suite struct ViewerMemoryTests {

    @Test func smallImagesCountAsTheMinimumSize() {
        var pixels: UInt64 = 0, padded: UInt64 = 0
        #expect(ViewerMemory.accumulate(width: 128, height: 128, frames: 1, minimumImageSize: true, pixels: &pixels, padded: &padded))
        #expect(pixels == 256 * 256 && padded == 257 * 257)
        #expect(!ViewerMemory.accumulate(width: 0, height: 128, frames: 1, minimumImageSize: false, pixels: &pixels, padded: &padded))
        #expect(!ViewerMemory.accumulate(width: 1 << 31, height: 1 << 31, frames: 1 << 40, minimumImageSize: false, pixels: &pixels, padded: &padded))
    }

    @Test func probesAndBlocks() {
        let sixMegabytes: UInt64 = 6 * 1024 * 1024
        let megabyte: UInt64 = 1024 * 1024
        let allMegabytes = UInt(UInt64.max / megabyte)
        #expect(ViewerMemory.probeBytes(pixels: 0) == sixMegabytes)
        #expect(ViewerMemory.probeBytes(pixels: UInt64.max / 2) == nil)
        #expect(ViewerMemory.requiredMegabytes(paddedPixels: megabyte) == 4)
        #expect(ViewerMemory.requiredMegabytes(paddedPixels: .max) == allMegabytes)
        #expect(ViewerMemory.loadBlock(pixels: 10, padded: 20, total: 5)! == (65536, 25))
        #expect(ViewerMemory.loadBlock(pixels: 10, padded: UInt64(UInt.max), total: 5) == nil)
    }

    @Test func planThinsUntilTheBlocksFit() {
        let image = MemoryImage(width: 512, height: 512, frames: 1, series: 1)
        let twoImages: UInt = 512 * 512 * 2
        var visits: [Int] = [], purges = 0
        let plan = ViewerMemory.plan(imageCounts: [8, 0, 3], image: { _, _ in image }, visit: { visits.append($0) },
                                     allocate: { $0 <= twoImages }, purge: { purges += 1 })
        guard case .success(let result) = plan else { Issue.record("no plan"); return }
        #expect(result.subSampling == 4)
        #expect(result.listIndices == [0, 2])
        #expect(result.imageIndices == [[0, 4], [0]])
        #expect(result.blocks == [twoImages, twoImages / 2])
        #expect(visits == [0, 2, 0, 2, 0, 2])
        #expect(purges == 3)
        let single = ViewerMemory.plan(imageCounts: [1], image: { _, _ in image }, visit: { _ in }, allocate: { _ in false }, purge: {})
        // What the images take in the volume, by the sizes told to them.
        #expect(ViewerMemory.lentPixels(of: [image, MemoryImage(width: 96, height: 72, frames: 1, series: 1)]) == 512 * 512 + 96 * 72)
        #expect(ViewerMemory.lentPixels(of: [MemoryImage(width: 64, height: 32, frames: 10, series: 1)]) == 64 * 32 * 10)
        #expect(ViewerMemory.lentPixels(of: [MemoryImage(width: 0, height: 72, frames: 1, series: 1), MemoryImage(width: -4, height: 2, frames: 0, series: 1)]) == 0)
        #expect(ViewerMemory.lentPixels(of: [MemoryImage(width: .max, height: .max, frames: 1, series: 1)]) == nil)
        #expect(single == .failure(.notEnoughMemory))
        let unsafe = ViewerMemory.plan(imageCounts: [2], image: { _, _ in MemoryImage(width: -1, height: 2, frames: 1, series: 1) },
                                       visit: { _ in }, allocate: { _ in true }, purge: {})
        #expect(unsafe == .failure(.unsafeDimensions))
    }

    @Test func enoughMemoryHoldsEveryProbe() {
        let image = MemoryImage(width: 100, height: 100, frames: 1, series: 1)
        var probes: [UInt64] = []
        let result = ViewerMemory.enoughMemory(imageCounts: [2, 1], image: { _, _ in image }, allocate: { probes.append($0); return true })
        #expect(result.enough && probes.count == 2)
        let multiFrame = ViewerMemory.enoughMemory(imageCounts: [1], image: { _, _ in MemoryImage(width: 10, height: 10, frames: 0, series: 2) },
                                                   allocate: { _ in true })
        #expect(!multiFrame.enough)
    }

    /// The volumes about to open and the ones already open share three quarters
    /// of the memory of the Mac, although every allocation succeeds.
    @Test func aSelectionPastTheMemoryOfTheMacDoesNotFit() throws {
        let image = MemoryImage(width: 512, height: 512, frames: 1, series: 1) // 1 MB
        let megabyte: UInt64 = 1024 * 1024
        func budget(_ megabytes: UInt64, open: UInt64 = 0) -> ViewerMemoryBudget {
            ViewerMemoryBudget(physicalMemory: megabytes * megabyte, occupied: open * megabyte)
        }
        func fits(_ counts: [Int], _ budget: ViewerMemoryBudget?) -> Bool {
            ViewerMemory.enoughMemory(imageCounts: counts, within: budget, image: { _, _ in image }, allocate: { _ in true }).enough
        }
        func plan(_ counts: [Int], _ budget: ViewerMemoryBudget?, image: MemoryImage = image) -> Result<ViewerMemoryPlan, ViewerMemoryFailure> {
            ViewerMemory.plan(imageCounts: counts, within: budget, image: { _, _ in image }, visit: { _ in }, allocate: { _ in true }, purge: {})
        }
        let whole = try plan([8, 4], nil).get()

        // 12 MB in the 12 MB of a Mac of 16 MB: nothing changes.
        #expect(fits([8, 4], budget(16)))
        #expect(try plan([8, 4], budget(16)).get() == whole && whole.subSampling == 1)

        // One more megabyte, or one open already, and they are thinned together.
        #expect(!fits([8, 5], budget(16)))
        for (counts, budget) in [([8, 4], budget(16, open: 1)), ([8, 5], budget(16))] {
            #expect(!fits(counts, budget))
            #expect(try plan(counts, budget).get().subSampling == 2)
        }
        #expect(try plan([8, 4], budget(16, open: 8)).get().imageIndices == [[0, 4], [0]])

        // Viewers that hold more than the limit leave nothing; without a budget it opens whole.
        #expect(budget(16, open: 40).remainingBytes == 0)
        #expect(plan([8, 4], budget(16, open: 40)) == .failure(.notEnoughMemory))
        #expect(fits([8, 4], nil))
        let cine = MemoryImage(width: 512, height: 512, frames: 13, series: 1)
        #expect(plan([1], budget(16), image: cine) == .failure(.notEnoughMemory))
        #expect(try plan([1], nil, image: cine).get().subSampling == 1)
    }
}

@Suite struct SeriesSplittingTests {

    @Test func repeatedPassesAreTimes() {
        let locations: [Float] = [0, 1, 2, 0, 1, 2, 0, 1, 2]
        #expect(SeriesSplitting.movieGroups(sliceLocations: locations) == [[0, 1, 2], [3, 4, 5], [6, 7, 8]])
        #expect(SeriesSplitting.reparseGroups(sliceLocations: locations, comments: Array(repeating: 0, count: 9))
                == [[0, 1, 2], [3, 4, 5], [6, 7, 8]])
        let interleaved: [Float] = [0, 0, 1, 1, 2, 2]
        #expect(SeriesSplitting.movieGroups(sliceLocations: interleaved) == [[0, 2, 4], [1, 3, 5]])
    }

    /// `count` files of `frames` frames, file by file, as a series held in
    /// several multi-frame files sorts its images: every file a volume at the
    /// same slice locations.
    private func volumes(_ count: Int, frames: Int) -> (files: [Int], frames: [Int], locations: [Float]) {
        (files: (0..<count).flatMap { Array(repeating: $0, count: frames) }, frames: Array(repeating: frames, count: count * frames),
         locations: (0..<count).flatMap { _ in (0..<frames).map { Float($0) * 2.5 } })
    }

    @Test func theFilesOfVolumesAreTimes() {
        let four = volumes(4, frames: 12)
        let groups = SeriesSplitting.fileGroups(files: four.files, frames: four.frames, sliceLocations: four.locations, maximum: 500)
        #expect(groups == (0..<4).map { file in (0..<12).map { file * 12 + $0 } })
        // The pass of the slice location gives the same times only because the files do not tie in this order.
        #expect(SeriesSplitting.movieGroups(sliceLocations: four.locations) == groups)

        let two = volumes(2, frames: 3)
        #expect(SeriesSplitting.fileGroups(files: two.files, frames: two.frames, sliceLocations: two.locations, maximum: 500) == [[0, 1, 2], [3, 4, 5]])
        // Files named by their path, in the order the images first reach them.
        #expect(SeriesSplitting.fileGroups(files: ["9.dcm", "9.dcm", "2.dcm", "2.dcm"], frames: [2, 2, 2, 2], sliceLocations: [0, 1, 0, 1], maximum: 500)
                == [[0, 1], [2, 3]])
        // Images that came mixed are still the images of their file, in their order.
        #expect(SeriesSplitting.fileGroups(files: ["a", "b", "a", "b"], frames: [2, 2, 2, 2], sliceLocations: [0, 0, 1, 1], maximum: 500) == [[0, 2], [1, 3]])
    }

    @Test func theFourDPlayerLimitsTheTimesOfFiles() {
        let most = volumes(500, frames: 2)
        #expect(SeriesSplitting.fileGroups(files: most.files, frames: most.frames, sliceLocations: most.locations, maximum: 500)?.count == 500)
        let over = volumes(501, frames: 2)
        #expect(SeriesSplitting.fileGroups(files: over.files, frames: over.frames, sliceLocations: over.locations, maximum: 500) == nil)
        let two = volumes(2, frames: 3)
        #expect(SeriesSplitting.fileGroups(files: two.files, frames: two.frames, sliceLocations: two.locations, maximum: 2) != nil)
        #expect(SeriesSplitting.fileGroups(files: two.files, frames: two.frames, sliceLocations: two.locations, maximum: 1) == nil)
    }

    @Test func otherImagesAreNotCutByTheirFiles() {
        // One multi-frame file.
        let one = volumes(1, frames: 12)
        #expect(SeriesSplitting.fileGroups(files: one.files, frames: one.frames, sliceLocations: one.locations, maximum: 500) == nil)
        // Single-frame files, an image each.
        #expect(SeriesSplitting.fileGroups(files: [0, 1, 2, 3], frames: [1, 1, 1, 1], sliceLocations: [0, 1, 2, 3], maximum: 500) == nil)
        #expect(SeriesSplitting.fileGroups(files: [Int](), frames: [], sliceLocations: [], maximum: 500) == nil)
        // Files of different numbers of frames.
        #expect(SeriesSplitting.fileGroups(files: [0, 0, 0, 1, 1], frames: [3, 3, 3, 2, 2], sliceLocations: [0, 1, 2, 0, 1], maximum: 500) == nil)
        // As many images of each file, but not all of the frames of one: unequal all the same.
        #expect(SeriesSplitting.fileGroups(files: [0, 0, 0, 1, 1], frames: [3, 3, 3, 3, 3], sliceLocations: [0, 1, 2, 0, 1], maximum: 500) == nil)
        // A single-frame file among them.
        #expect(SeriesSplitting.fileGroups(files: [0, 0, 1, 1, 2], frames: [2, 2, 2, 2, 1], sliceLocations: [0, 1, 0, 1, 0], maximum: 500) == nil)
        // Loops merged by hand: the frames of a file share a slice location.
        #expect(SeriesSplitting.fileGroups(files: [0, 0, 0, 1, 1, 1], frames: [3, 3, 3, 3, 3, 3], sliceLocations: [0, 0, 0, 0, 0, 0], maximum: 500) == nil)
        #expect(SeriesSplitting.fileGroups(files: [0, 0, 0, 1, 1, 1], frames: [3, 3, 3, 3, 3, 3], sliceLocations: [0, 1, 2, 0, 1, 1], maximum: 500) == nil)
        // Lists that do not describe the same images.
        #expect(SeriesSplitting.fileGroups(files: [0, 0, 1, 1], frames: [2, 2, 2], sliceLocations: [0, 1, 0, 1], maximum: 500) == nil)
    }

    @Test func commentsCutWhatLocationsCannot() {
        #expect(SeriesSplitting.reparseGroups(sliceLocations: [5, 5, 5, 5], comments: [10, 20, 10, 20]) == [[0, 1], [2, 3]])
        #expect(SeriesSplitting.reparseGroups(sliceLocations: [5, 5, 5], comments: [0, 0, 0]) == [[0], [1], [2]])
        #expect(SeriesSplitting.reparseGroups(sliceLocations: [1], comments: [0]) == [[]])
    }

    @Test func fourDPlayerSelection() {
        #expect(MoviePlayerSelection.check(imageCounts: [4], maximum: 8) == .singleSeries)
        #expect(MoviePlayerSelection.check(imageCounts: Array(repeating: 2, count: 9), maximum: 8) == .tooManySeries)
        #expect(MoviePlayerSelection.check(imageCounts: [2, 3], maximum: 8) == .differentImageCounts)
        #expect(MoviePlayerSelection.check(imageCounts: [3, 3], maximum: 8) == .accepted)
        #expect(SeriesSplitting.isFourD(groupSizes: [3, 3]) && !SeriesSplitting.isFourD(groupSizes: [3, 2]))
    }

    @Test func seriesOpenedTogetherShareCountAndSize() {
        let small = FourDSeriesSelection.ImageSize(columns: 4, rows: 3), large = FourDSeriesSelection.ImageSize(columns: 8, rows: 6)
        #expect(FourDSeriesSelection.check([], maximum: 8) == .tooFewSeries)
        #expect(FourDSeriesSelection.check([[small, small]], maximum: 8) == .tooFewSeries)
        #expect(FourDSeriesSelection.check(Array(repeating: [small], count: 9), maximum: 8) == .tooManySeries)
        #expect(FourDSeriesSelection.check([[small], [], [small]], maximum: 8) == .noImages(series: 1))
        #expect(FourDSeriesSelection.check([[small, small], [small, small], [small]], maximum: 8) == .differentImageCount(series: 2))
        #expect(FourDSeriesSelection.check([[small, small], [small, large]], maximum: 8) == .differentImageSize(series: 1))
        // A first series of mixed sizes is the one that differs.
        #expect(FourDSeriesSelection.check([[small, large], [small, small]], maximum: 8) == .differentImageSize(series: 0))
        // The same columns and rows the other way round are another size.
        #expect(FourDSeriesSelection.check([[small], [FourDSeriesSelection.ImageSize(columns: 3, rows: 4)]], maximum: 8)
                == .differentImageSize(series: 1))
        #expect(FourDSeriesSelection.check([[small, small], [small, small], [small, small]], maximum: 3) == .accepted)
    }

    @Test func allSeriesPreservesOrderWithoutPaddingOrTruncation() {
        #expect(ViewerTiling.series(["A", "B"], comparatives: [], windowsTiling: 1000,
                                    rows: 1000, columns: 1000, screens: 1, repeatSeries: true) == ["A", "B"])
        #expect(ViewerTiling.series(["B", "A"], comparatives: ["C"], windowsTiling: 1000,
                                    rows: 1000, columns: 1000, screens: 2, repeatSeries: true) == ["B", "A", "C"])
        #expect(ViewerTiling.series(["B", "A"], comparatives: ["C"], windowsTiling: 1000,
                                    rows: 1, columns: 1, screens: 1, repeatSeries: false) == ["B", "A", "C"])
    }

    @Test func fixedGridRepeatsOnlyCurrentSeriesAndReservesComparisons() {
        func plan(_ current: [String], _ comparisons: [String], repeatSeries: Bool = true, screens: Int = 1) -> [String] {
            ViewerTiling.series(current, comparatives: comparisons, windowsTiling: 5,
                                rows: 2, columns: 2, screens: screens, repeatSeries: repeatSeries)
        }
        #expect(plan(["A", "B"], []) == ["A", "B", "A", "B"])
        #expect(plan(["A", "B"], ["C"]) == ["A", "B", "A", "C"])
        #expect(plan(["A", "B"], ["C"], repeatSeries: false) == ["A", "B", "C"])
        #expect(plan(["A", "B"], ["C", "D", "E", "F"]) == ["A", "C", "D", "E"])
        #expect(plan(["A", "B", "C", "D", "E"], []) == ["A", "B", "C", "D"])
        #expect(plan([], ["C"]) == ["C"])
        #expect(plan(["A", "B"], ["C"], screens: 2) == ["A", "B", "A", "B", "A", "B", "A", "C"])
    }

    @Test func subSeriesAndTiling() {
        #expect(SubSeriesSelection.indices(imageCount: 10, from: 2, to: 8, interval: 3) == [3, 6])
        #expect(SubSeriesSelection.indices(imageCount: 4, from: 5, to: 2, interval: 1) == [])
        #expect(SubSeriesSelection.indices(imageCount: 3, from: 0, to: 10, interval: 0) == [0, 1, 2])
        #expect(ViewerTiling.rowsAndColumns("23")! == (2, 3))
        #expect(ViewerTiling.rowsAndColumns("234") == nil && ViewerTiling.rowsAndColumns(nil) == nil)
    }
}
