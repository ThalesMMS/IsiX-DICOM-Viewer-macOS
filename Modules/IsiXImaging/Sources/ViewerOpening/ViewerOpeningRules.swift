/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

// The rules of opening 2D and 4D viewers from the browser that need no
// AppKit, database or DICOM toolkit: how much memory a selection needs and
// how it is thinned when there is not enough, how one series is cut into
// the sub-series of a 3D/4D acquisition, what the 4D player accepts, which
// images the sub-series sheet keeps, and the tiling a viewer keeps.

/// What tells whether a series asked for is one a viewer shows, when their
/// rows are not the same object: a shared database makes its rows anew each
/// time its index is read again.
///
/// The key of a series alone is not enough: the localizers of every study are
/// kept under one key, and a copy of a study made under another patient keeps
/// the identifiers of its series and of its study.
public struct PatientSeriesKey: Equatable, Sendable {
    public let seriesUID: String?
    public let studyUID: String?
    public let patientUID: String?

    public init(seriesUID: String?, studyUID: String?, patientUID: String?) {
        self.seriesUID = seriesUID
        self.studyUID = studyUID
        self.patientUID = patientUID
    }

    /// Whether both are the same series of the same study of the same
    /// patient; never for a series without a key.
    public func isSameSeries(as other: PatientSeriesKey) -> Bool {
        seriesUID?.isEmpty == false && self == other
    }
}

/// The modalities of a study, as the database and the nodes give them: those
/// of its series joined by a backslash, in the order of the series.
public enum StudyModalities {

    /// Those of objects made from acquired images or beside them: a mask, a
    /// set of radiotherapy structures (listed as RT in a study), a report.
    private static let notAcquired: Set<String> = ["SR", "SEG", "PR", "KO", "RTSTRUCT", "RTPLAN", "RT", "AU", "DOC"]

    /// Whether two studies are of the same modality: the same acquired ones,
    /// in any order, whatever was added to either. Studies without an acquired
    /// one are when their texts are equal; a study without a modality never is.
    public static func same(_ one: String?, _ other: String?) -> Bool {
        guard let one, let other else { return false }
        func acquired(_ text: String) -> Set<String> {
            Set(text.components(separatedBy: "\\").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty })
                .subtracting(notAcquired)
        }
        let first = acquired(one), second = acquired(other)
        return first.isEmpty || second.isEmpty ? (one as NSString).isEqual(to: other) : first == second
    }
}

/// What a series is fitted to when it opens with the zoom to its content.
public enum OpeningFraming {

    /// Those whose image says something outside the anatomy: the side marker
    /// of a projection image, the text and tables drawn around the sector of an
    /// ultrasound. Both are as small and as far from it as the marks and the
    /// supports that the search for the content leaves out.
    private static let wholeImage: Set<String> = ["MG", "CR", "DX", "DR", "RG", "XA", "RF", "IO", "PX", "US"]

    /// Whether a series of `modality` opens with its whole image in the window
    /// (or its shutter), and not closer on its content.
    public static func showsWholeImage(modality: String?) -> Bool {
        guard let modality else { return false }
        return wholeImage.contains(modality.trimmingCharacters(in: .whitespaces).uppercased())
    }
}

/// Memory needed by the images of a viewer: the pixels shown, four bytes each.
///
/// What an image keeps to be measured by the Real World Value Mapping of its
/// file, or from floating point pixels (`QuantitativeFrame`), is not counted:
/// the database does not know of it before the files are read. It is the
/// stored samples in the bytes they came in, so half as much again for 16-bit
/// images, the same again for 32-bit ones and twice it for 64-bit ones.
public enum ViewerMemory {

    /// Adds `frames` images of width × height to `pixels`, and of
    /// (width + 1) × (height + 1) to `padded`. With `minimumImageSize`, images
    /// under 256 × 256 count as 256 × 256. False for a non-positive size or no
    /// frames, and on overflow (a sum that overflowed is left wrapped).
    public static func accumulate(width: Int64, height: Int64, frames: UInt64, minimumImageSize: Bool,
                                  pixels: inout UInt64, padded: inout UInt64) -> Bool {
        var width = width, height = height
        if width <= 0 || height <= 0 || frames == 0 { return false }
        if minimumImageSize && width < 65536 && height < 65536 && width * height < 256 * 256 {
            width = 256
            height = 256
        }
        let (area, areaOverflow) = UInt64(width).multipliedReportingOverflow(by: UInt64(height))
        if areaOverflow { return false }
        let (plain, plainOverflow) = area.multipliedReportingOverflow(by: frames)
        if plainOverflow { return false }
        let (marginArea, marginAreaOverflow) = (UInt64(width) &+ 1).multipliedReportingOverflow(by: UInt64(height) &+ 1)
        if marginAreaOverflow { return false }
        let (margin, marginOverflow) = marginArea.multipliedReportingOverflow(by: frames)
        if marginOverflow { return false }
        let (newPixels, pixelsOverflow) = pixels.addingReportingOverflow(plain)
        pixels = newPixels
        if pixelsOverflow { return false }
        let (newPadded, paddedOverflow) = padded.addingReportingOverflow(margin)
        padded = newPadded
        if paddedOverflow { return false }
        return true
    }

    /// The allocation that tests whether a list of `pixels` float pixels
    /// fits: the pixels and 4 MB, half again; nil when it cannot be sized.
    public static func probeBytes(pixels: UInt64) -> UInt64? {
        let (bytes, bytesOverflow) = pixels.multipliedReportingOverflow(by: UInt64(MemoryLayout<Float>.size))
        if bytesOverflow { return nil }
        let (withMargin, marginOverflow) = bytes.addingReportingOverflow(4 * 1024 * 1024)
        if marginOverflow { return nil }
        let (probe, probeOverflow) = withMargin.addingReportingOverflow(withMargin / 2)
        if probeOverflow || probe > UInt64(UInt.max) { return nil }
        return probe
    }

    /// The memory the padded pixels need, in megabytes.
    public static func requiredMegabytes(paddedPixels: UInt64) -> UInt {
        let (bytes, overflow) = paddedPixels.multipliedReportingOverflow(by: UInt64(MemoryLayout<Float>.size))
        let required = overflow ? UInt64.max : bytes
        return UInt(min(required / (1024 * 1024), UInt64(UInt.max)))
    }

    /// The block of a viewer's volume, in float pixels (at least 256 × 256),
    /// and the running total of padded pixels; nil when the volume cannot be
    /// loaded safely.
    public static func loadBlock(pixels: UInt64, padded: UInt64, total: UInt) -> (block: UInt, total: UInt)? {
        let pixels = max(pixels, 256 * 256)
        let (bytes, bytesOverflow) = pixels.multipliedReportingOverflow(by: UInt64(MemoryLayout<Float>.size))
        if bytesOverflow { return nil }
        let (withMargin, marginOverflow) = bytes.addingReportingOverflow(4096)
        if marginOverflow || withMargin > UInt64(UInt.max) || pixels > UInt64(UInt.max) { return nil }
        let (sum, sumOverflow) = UInt64(total).addingReportingOverflow(padded)
        if sumOverflow || sum > UInt64(UInt.max) / UInt64(MemoryLayout<Float>.size) { return nil }
        return (UInt(pixels), UInt(sum))
    }

    /// Whether dropping every other image can make the lists smaller: some
    /// list has more than one image (a multi-frame file cannot be thinned),
    /// and the sampling can still double.
    public static func canHalve(imageCounts: [Int], subSampling: Int) -> Bool {
        imageCounts.contains { $0 > 1 } && subSampling <= Int.max / 2
    }
}

/// One series cut into the sub-series of a 3D/4D acquisition, by the slice
/// location (or the comment) of its images, in order, or by the files that
/// hold a volume each.
public enum SeriesSplitting {

    /// The 4D player's cut of one selected series: where the slice location
    /// repeats, image n of each pass; otherwise where the direction changes or
    /// the step more than doubles or halves. Index groups of the images; one
    /// empty group for a series of fewer than two images.
    public static func movieGroups(sliceLocations: [Float]) -> [[Int]] {
        var groups: [[Int]] = [[]]
        let count = sliceLocations.count
        guard count > 1 else { return groups }
        groups[0].append(0)
        var interval = sliceLocations[0] - sliceLocations[1]
        var previousInterval: Float = 0
        if interval == 0 {
            // 4D - 3D
            var position = 1
            for x in 1..<count {
                interval = sliceLocations[x - 1] - sliceLocations[x]
                if interval != 0 { position = 0 }
                if groups.count <= position { groups.append([]) }
                groups[position].append(x)
                position += 1
            }
        } else {
            // 3D - 4D
            for x in 1..<count {
                interval = sliceLocations[x - 1] - sliceLocations[x]
                if (interval < 0 && previousInterval > 0) || (interval > 0 && previousInterval < 0) {
                    groups.append([])
                    previousInterval = 0
                } else if previousInterval != 0 {
                    let ratio = abs(Double(interval / previousInterval))
                    if ratio > 2.0 || ratio < 0.5 {
                        groups.append([])
                        previousInterval = 0
                    } else {
                        previousInterval = interval
                    }
                } else {
                    previousInterval = interval
                }
                groups[groups.count - 1].append(x)
            }
        }
        return groups
    }

    /// The times of a series held in several multi-frame files, one volume a
    /// file: a time is a file, not a pass of the slice location, which every
    /// file repeats and which ties between files. `files` names the file of
    /// each image, `frames` gives the number of frames of that file. A group
    /// per file, in the order the images first reach it (such a series sorts
    /// its images file by file, the files by their time), with the images of
    /// the file in their order.
    ///
    /// Nil, for the images to open as any others do, unless every image is of
    /// a multi-frame file, the files are two to `maximum` (the 4D player's
    /// limit), they hold as many images each, and the images of each file are
    /// at distinct slice locations, as the slices of a volume are: the frames
    /// of a loop, merged by hand, share one and stay a stack.
    public static func fileGroups<File: Hashable>(files: [File], frames: [Int], sliceLocations: [Float], maximum: Int) -> [[Int]]? {
        guard files.count == frames.count, files.count == sliceLocations.count, frames.allSatisfy({ $0 > 1 }) else { return nil }
        var groupOfFile: [File: Int] = [:]
        var groups: [[Int]] = []
        for (index, file) in files.enumerated() {
            if let group = groupOfFile[file] {
                groups[group].append(index)
            } else {
                guard groups.count < maximum else { return nil }
                groupOfFile[file] = groups.count
                groups.append([index])
            }
        }
        guard groups.count >= 2, isFourD(groupSizes: groups.map(\.count)) else { return nil }
        for group in groups where Set(group.map { sliceLocations[$0] }).count != group.count { return nil }
        return groups
    }

    /// The cut of "Reparsed Series" (or Option when opening one series), on
    /// images sorted by instance number and frame: where the slice location
    /// repeats, image n of each pass; failing that the comment field (cardiac
    /// magnitude, phase, flow); then a fixed repetition of the first value,
    /// or a change of direction or a step changing by more than 20 %.
    public static func reparseGroups(sliceLocations: [Float], comments: [Float]) -> [[Int]] {
        var groups: [[Int]] = [[]]
        let count = sliceLocations.count
        guard count > 1 else { return groups }
        groups[0].append(0)
        var values = sliceLocations
        var interval = values[0] - values[1]
        var previousInterval: Float = 0

        if interval == 0 {
            // 4D - 3D
            var position = 1
            for x in 1..<count {
                let interval4D = values[x - 1] - values[x]
                if interval4D != 0 { position = 0 }
                if groups.count <= position { groups.append([]) }
                groups[position].append(x)
                position += 1
            }
            if position == count {
                // No 3D-4D: try the comment field (cardiac magnitude, phase, flow).
                values = comments
                for comment in comments where comment != 0 { interval = 1 }
                if interval != 0 { groups = [[0]] }
            }
        }

        if interval != 0 {
            // 3D - 4D
            var fixedRepetition = true
            var repetition = 0, previousPosition = 0
            let previousLocation = values[0]
            for x in 1..<count where values[x] - previousLocation == 0 {
                if repetition != 0 && repetition != x - previousPosition { fixedRepetition = false }
                repetition = x - previousPosition
                previousPosition = x
            }

            if fixedRepetition && repetition != 0 {
                for x in 1..<count {
                    if x % repetition == 0 { groups.append([]) }
                    groups[groups.count - 1].append(x)
                }
            } else {
                for x in 1..<count {
                    interval = values[x - 1] - values[x]
                    if groups[groups.count - 1].count > 2 {
                        if (interval < 0 && previousInterval > 0) || (interval > 0 && previousInterval < 0) {
                            groups.append([])
                            previousInterval = 0
                        } else if previousInterval != 0 {
                            // As C compares fabs() with 1.2f and 0.8f: the float constants, widened.
                            let ratio = abs(Double(interval / previousInterval))
                            if ratio > Double(Float(1.2)) || ratio < Double(Float(0.8)) {
                                groups.append([])
                                previousInterval = 0
                            } else {
                                previousInterval = interval
                            }
                        } else {
                            previousInterval = interval
                        }
                    } else {
                        previousInterval = interval
                    }
                    groups[groups.count - 1].append(x)
                }
            }
        }
        return groups
    }

    /// Whether every sub-series has as many images as the first: then the
    /// cut is 4D, and image n of each pass makes a series over time.
    public static func isFourD(groupSizes: [Int]) -> Bool {
        guard let first = groupSizes.first else { return true }
        return groupSizes.allSatisfy { $0 == first }
    }
}

/// What the 4D player accepts: several series, at most `maximum`, all of the
/// same number of images.
public enum MoviePlayerSelection: Equatable, Sendable {
    case singleSeries
    case tooManySeries
    case differentImageCounts
    case accepted

    public static func check(imageCounts: [Int], maximum: Int) -> MoviePlayerSelection {
        if imageCounts.count == 1 { return .singleSeries }
        if imageCounts.count > maximum { return .tooManySeries }
        if let first = imageCounts.first, imageCounts.contains(where: { $0 != first }) { return .differentImageCounts }
        return .accepted
    }
}

/// What whole series must share to be opened together in the 4D player
/// without the user choosing them, each a phase of one viewer: at least two
/// series, at most `maximum`, every one with images, as many as the first,
/// and every image of the size of the first. A phase is read slice by slice
/// against the others, so a series of another matrix is refused, where a
/// selection of the user's is taken as it is (MoviePlayerSelection).
public enum FourDSeriesSelection: Equatable, Sendable {
    public struct ImageSize: Hashable, Sendable {
        public var columns: Int
        public var rows: Int

        public init(columns: Int, rows: Int) {
            self.columns = columns
            self.rows = rows
        }
    }

    case tooFewSeries
    case tooManySeries
    /// The series at this index has no image.
    case noImages(series: Int)
    /// The series at this index has another number of images than the first.
    case differentImageCount(series: Int)
    /// The series at this index has an image of another size than the first image of the first series.
    case differentImageSize(series: Int)
    case accepted

    /// `series` gives, for each series in the order asked, the size of each of its images.
    public static func check(_ series: [[ImageSize]], maximum: Int) -> FourDSeriesSelection {
        if series.count < 2 { return .tooFewSeries }
        if series.count > maximum { return .tooManySeries }
        if let empty = series.firstIndex(where: \.isEmpty) { return .noImages(series: empty) }
        if let other = series.firstIndex(where: { $0.count != series[0].count }) { return .differentImageCount(series: other) }
        let size = series[0][0]
        if let other = series.firstIndex(where: { $0.contains { $0 != size } }) { return .differentImageSize(series: other) }
        return .accepted
    }
}

/// The images the sub-series sheet keeps: from `from` to `to` (one-based,
/// inclusive), every `interval`th counted from the first image of the series.
public enum SubSeriesSelection {

    public static func indices(imageCount: Int, from: Int32, to: Int32, interval: Int32) -> [Int] {
        let first = from > 0 ? Int(from) - 1 : 0
        let last = to > 0 ? Int(to) : 0
        let step = interval > 0 ? Int(interval) : 1
        guard first < last else { return [] }
        let end = min(last, imageCount)
        return (min(first, end)..<end).filter { $0 % step == 0 }
    }
}

/// Window layouts for opening and changing studies.
public enum ViewerTiling {

    /// The all-series tag has no fixed capacity. Its SDK row and column
    /// values are sentinels, even when the protocol requests repetition.
    public static func series<Item>(_ current: [Item], comparatives: [Item], windowsTiling: Int32,
                                    rows: Int32, columns: Int32, screens: Int, repeatSeries: Bool) -> [Item] {
        if windowsTiling == 1000 { return current + comparatives }
        guard rows > 0, columns > 0, screens > 0 else { return [] }
        let perScreen = Int(rows) * Int(columns)
        guard perScreen <= Int(Int32.max) / screens else { return [] }
        let capacity = perScreen * screens

        // Keep one current series when available, then reserve space for
        // comparisons. Only the current series can fill unused windows.
        let comparisonCount = min(comparatives.count, capacity - (current.isEmpty ? 0 : 1))
        let currentSlots = capacity - comparisonCount
        var result = Array(current.prefix(currentSlots))
        if repeatSeries && !current.isEmpty {
            while result.count < currentSlots {
                result.append(current[result.count % current.count])
            }
        }
        result += comparatives.prefix(comparisonCount)
        return result
    }

    /// Rows and columns of "LastWindowsTilingRowsColumns": two characters,
    /// each read as a number (non-digits read as 0); nil otherwise.
    public static func rowsAndColumns(_ value: String?) -> (rows: Int32, columns: Int32)? {
        guard let value else { return nil }
        let text = value as NSString
        guard text.length == 2 else { return nil }
        return ((text.substring(with: NSRange(location: 0, length: 1)) as NSString).intValue,
                (text.substring(with: NSRange(location: 1, length: 1)) as NSString).intValue)
    }
}

/// A database row and the dimensions of its source file.
public struct MemoryImage: Sendable, Equatable {
    public var width: Int64
    public var height: Int64
    public var frames: Int64
    public var series: Int64
    /// A persisted index selects one frame, including index zero. Older
    /// databases can represent an entire file with one unindexed row.
    public var frameID: Int?

    public init(width: Int64, height: Int64, frames: Int64, series: Int64, frameID: Int? = nil) {
        self.width = width
        self.height = height
        self.frames = frames
        self.series = series
        self.frameID = frameID
    }

    /// A phase, a key image or the last row after thinning still selects
    /// just its own frame. Only a whole file uses the file's frame count.
    public func wholeFileFrames(inListOf count: Int) -> Int64? {
        count == 1 && frameID == nil && (frames > 1 || series > 1) ? frames : nil
    }
}

/// The memory of the viewers a selection opens: a block per list, after
/// thinning the lists while a block cannot be allocated.
public struct ViewerMemoryPlan: Sendable, Equatable {
    /// The index in the selection of each list kept.
    public var listIndices: [Int]
    /// The indices of the images kept in each list kept, in order.
    public var imageIndices: [[Int]]
    /// The block of each list kept, in float pixels; 0 for an empty list.
    public var blocks: [UInt]
    /// The padded pixels of all the lists.
    public var total: UInt
    /// 1, or how many images each image kept stands for.
    public var subSampling: Int
    /// Some list was one multi-frame file.
    public var multiFrame: Bool
}

public enum ViewerMemoryFailure: Error, Equatable, Sendable {
    /// The size of some image cannot be loaded safely.
    case unsafeDimensions
    /// The blocks do not fit even with every list thinned as far as it goes.
    case notEnoughMemory
}

/// The memory the volumes of the viewers may take together. An allocation says
/// nothing of it: the system grants addresses far past the memory of the Mac,
/// and swaps once the images are read into them.
///
/// The limit is three quarters of the physical memory, less the volumes already
/// open. The memory free at the moment is not asked: it is low on a Mac at work
/// with no lack of it, and would refuse what fits.
public struct ViewerMemoryBudget: Sendable, Equatable {
    public private(set) var remainingBytes: UInt64

    public init(physicalMemory: UInt64, occupied: UInt64) {
        let limit = physicalMemory / 4 * 3
        remainingBytes = limit > occupied ? limit - occupied : 0
    }

    /// Takes `bytes` for one more volume, unless they do not fit.
    public mutating func reserve(_ bytes: UInt64) -> Bool {
        if bytes > remainingBytes { return false }
        remainingBytes -= bytes
        return true
    }
}

extension ViewerMemory {

    /// -computeEnoughMemory:: — whether a probe of each list's pixels, all
    /// held together, can be allocated, and the megabytes the lists need. With
    /// a `budget`, the volumes of the lists must fit in it too.
    /// `image(list, index)` reads an image; `allocate` probes (the caller
    /// frees what it allocated once this returns); a list of several files is
    /// counted between `willCount(imageCount)` and `didCount()`, with
    /// `counted(index)` before each image.
    public static func enoughMemory(imageCounts: [Int], within budget: ViewerMemoryBudget? = nil,
                                    image: (Int, Int) -> MemoryImage, allocate: (UInt64) -> Bool,
                                    willCount: (Int) -> Void = { _ in }, counted: (Int) -> Void = { _ in },
                                    didCount: () -> Void = {}) -> (enough: Bool, requiredMegabytes: UInt) {
        var enough = true
        var budget = budget
        var paddedPixels: UInt64 = 0
        for (list, count) in imageCounts.enumerated() where count > 0 {
            let first = image(list, 0)
            var pixels: UInt64 = 0
            var valid = true
            if let frames = first.wholeFileFrames(inListOf: count) {
                valid = frames > 0 && accumulate(width: first.width, height: first.height, frames: UInt64(frames),
                                                       minimumImageSize: false, pixels: &pixels, padded: &paddedPixels)
            } else {
                willCount(count)
                for index in 0..<count {
                    counted(index)
                    let current = image(list, index)
                    if !accumulate(width: current.width, height: current.height, frames: 1, minimumImageSize: false,
                                   pixels: &pixels, padded: &paddedPixels) {
                        valid = false
                        break
                    }
                }
                didCount()
            }
            guard valid, let probe = probeBytes(pixels: pixels) else {
                enough = false
                paddedPixels = .max
                break
            }
            // The probe is larger, so the bytes of the pixels do not overflow.
            if budget?.reserve(pixels * UInt64(MemoryLayout<Float>.size)) == false || !allocate(probe) { enough = false }
        }
        return (enough, requiredMegabytes(paddedPixels: paddedPixels))
    }

    /// The pixels the images of a list take in the volume lent to them, one
    /// after the other: width × height each, and once per frame for a list of
    /// one multi-frame file. The opening reserves at least this much when it
    /// allocates the volume, from the sizes it then tells each image: a size
    /// corrected in the database after the plan was made (a document first
    /// measured at another scale) was drawn past the block planned for the
    /// old one. Nil when the sum overflows; a size not above 0 takes nothing.
    public static func lentPixels(of images: [MemoryImage]) -> Int? {
        var total = 0
        for image in images {
            let width = Swift.max(image.width, 0), height = Swift.max(image.height, 0)
            let frames = Swift.max(image.wholeFileFrames(inListOf: images.count) ?? 1, 1)
            let (area, areaOverflow) = width.multipliedReportingOverflow(by: height)
            let (pixels, framesOverflow) = area.multipliedReportingOverflow(by: frames)
            guard !areaOverflow, !framesOverflow, let count = Int(exactly: pixels) else { return nil }
            let (sum, sumOverflow) = total.addingReportingOverflow(count)
            if sumOverflow { return nil }
            total = sum
        }
        return total
    }

    /// The memory step of -openViewerFromImages:…: each pass sizes a block
    /// per list (`visit(list)` first) and tries to allocate it, `purge`-ing
    /// caches and trying once more; when one still fails, or the blocks of the
    /// pass do not fit together in the `budget`, every other image of each
    /// list is dropped and the pass runs again. The caller frees what
    /// `allocate` allocated in a pass when the pass ends (`passEnded`).
    public static func plan(imageCounts: [Int], within budget: ViewerMemoryBudget? = nil,
                            image: (Int, Int) -> MemoryImage, visit: (Int) -> Void,
                            allocate: (UInt) -> Bool, purge: () -> Void,
                            passEnded: () -> Void = {}) -> Result<ViewerMemoryPlan, ViewerMemoryFailure> {
        var listIndices = Array(imageCounts.indices)
        var imageIndices = imageCounts.map { Array(0..<$0) }
        var blocks = [UInt](repeating: 0, count: imageCounts.count)
        var subSampling = 1
        var multiFrame = false
        while true {
            var total: UInt = 0
            var failed = false
            var budget = budget
            defer { passEnded() }
            for (position, indices) in imageIndices.enumerated() where !indices.isEmpty {
                let list = listIndices[position]
                visit(list)
                let first = image(list, indices[0])
                var pixels: UInt64 = 0, padded: UInt64 = 0
                var valid = true
                if let frames = first.wholeFileFrames(inListOf: indices.count) {
                    multiFrame = true
                    valid = frames > 0 && accumulate(width: first.width, height: first.height, frames: UInt64(frames),
                                                           minimumImageSize: false, pixels: &pixels, padded: &padded)
                } else {
                    for index in indices {
                        let current = image(list, index)
                        if !accumulate(width: current.width, height: current.height, frames: 1, minimumImageSize: true,
                                       pixels: &pixels, padded: &padded) {
                            valid = false
                            break
                        }
                    }
                }
                guard valid, let load = loadBlock(pixels: pixels, padded: padded, total: total) else {
                    return .failure(.unsafeDimensions)
                }
                total = load.total
                if budget?.reserve(UInt64(load.block) * UInt64(MemoryLayout<Float>.size)) == false {
                    failed = true
                } else if !allocate(load.block) {
                    purge()
                    if !allocate(load.block) { failed = true }
                }
                blocks[position] = load.block
            }
            if !failed {
                return .success(ViewerMemoryPlan(listIndices: listIndices, imageIndices: imageIndices,
                                                  blocks: Array(blocks.prefix(imageIndices.count)), total: total,
                                                  subSampling: subSampling, multiFrame: multiFrame))
            }
            guard canHalve(imageCounts: imageIndices.map(\.count), subSampling: subSampling) else {
                return .failure(.notEnoughMemory)
            }
            subSampling *= 2
            var keptLists: [Int] = [], keptImages: [[Int]] = []
            for (position, indices) in imageIndices.enumerated() {
                let kept = indices.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
                if !kept.isEmpty {
                    keptLists.append(listIndices[position])
                    keptImages.append(kept)
                }
            }
            listIndices = keptLists
            imageIndices = keptImages
        }
    }
}
