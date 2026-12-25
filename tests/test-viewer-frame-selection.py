#!/usr/bin/env python3
"""Check the volume, frame and database row handed to each viewer.

Compile the loader's row reader, volume offsets and load method with the real
opening rules. The synthetic pixel reader records its arguments and the window
records its pixel and file lists. A list the loader reversed is given to the
viewer as reversed, and flipped after; a time of a 4D viewer never is. A viewer
that keeps its series (a 3D window uses the volume) is not flipped, loaded nor
given the times of the other series. A list that opens with images left out, by
the sub-series sheet or for the memory, leaves its viewer marked as showing a
part of the series, which the images that arrive do not make whole again
(ProgressiveRetrieveState); one that opens whole, or a viewer that kept what it
showed, is not marked. No DICOM files, database or GUI are needed.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
rules = root / 'Modules/IsiXImaging/Sources/ViewerOpening/ViewerOpeningRules.swift'
loader = (root / 'Horos/Sources/ViewerSeriesLoader.swift').read_text()


def member(signature, indent='    '):
    start = loader.index(indent + signature)
    return loader[start:loader.index('\n' + indent + '}\n', start) + len(indent) + 2]


code = r'''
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

typealias NSManagedObject = NSObject
@objcMembers final class Row: NSObject {
    let width = 512, height = 512, numberOfSeries = 1
    let series = ["id": 1] as NSDictionary
    let numberOfFrames: Int
    let frameID: NSNumber?
    let completePath: String
    init(_ path: String, _ count: Int = 1, _ frame: Int? = nil) {
        completePath = path
        numberOfFrames = count
        frameID = frame.map { NSNumber(value: $0) }
    }
}
final class DCMPix: NSObject {
    let row: Row, frame: Int, pixels: UnsafeMutablePointer<Float>
    var id: Int, tot: Int
    var horos_savedWidthInDB: Int32 = 0, horos_savedHeightInDB: Int32 = 0
    init?(path: String?, _ index: Int, _ count: Int, _ pointer: UnsafeMutablePointer<Float>, _ frame: Int,
          _ series: Int, isBonjour: Bool, imageObj: NSManagedObject?) {
        guard let image = imageObj as? Row, path == image.completePath else { fatalError("wrong file") }
        row = image; self.frame = frame; pixels = pointer; id = index; tot = count
    }
}
final class ViewerSeriesLoad {
    var reversed = false
    func givingList(reversed: Bool, _ change: () -> Void) {
        self.reversed = reversed
        change()
        self.reversed = false
    }
    /// How often the loader had it go level with the exam locked with it.
    var levels = 0
    func goLevelWithLockedViewer() { levels += 1 }
}
final class ViewerController {
    var pixList: NSMutableArray?
    /// A 3D window uses the volume: -changeImageData:::: changes nothing.
    var keepsSeries = false, loads = 0
    func horos_pixList(at index: Int) -> NSMutableArray? { pixList }
    let horosSeriesLoad = ViewerSeriesLoad()
    var times: [(pix: [DCMPix], files: [Row])] = []
    /// What the loader said of the last list given, and the flips it asked after.
    var givenAsReversed = false, flips = 0
    func showWindowTransition() {}
    func startLoadImageThread() { loads += 1 }
    func flipDataSeries(_ browser: Int) { flips += 1 }
}
/// The viewer told to keep the part of the series it shows, with the slices it had then.
final class ProgressiveRetrieveState {
    nonisolated(unsafe) static var parts: [(viewer: ViewerController, slices: NSMutableArray?)] = []
    static func of(_ viewer: ViewerController) -> ProgressiveRetrieveState { ProgressiveRetrieveState() }
    func keepsPartShown(in viewer: ViewerController) { Self.parts.append((viewer, viewer.horos_pixList(at: 0))) }
}
func addViewerMovieSeries(_ viewer: ViewerController, _ pix: NSMutableArray, _ files: NSMutableArray, _ volume: NSData) {
    viewer.times.append((pix as! [DCMPix], files as! [Row]))
}
func allocateViewer(_ pix: NSMutableArray, _ files: NSMutableArray, _ volume: NSData) -> ViewerController? {
    let viewer = ViewerController()
    viewer.pixList = pix
    addViewerMovieSeries(viewer, pix, files, volume)
    return viewer
}
func changeViewerImageData(_ viewer: ViewerController, _ pix: NSMutableArray, _ files: NSMutableArray, _ volume: NSData, _ b: Bool) {
    if viewer.keepsSeries { return }
    viewer.times.removeAll()
    viewer.pixList = pix
    viewer.givenAsReversed = viewer.horosSeriesLoad.reversed
    addViewerMovieSeries(viewer, pix, files, volume)
}
enum ViewerImageViews { static func givingFiles(to viewer: ViewerController, _ change: () -> Void) { change() } }
enum BrowserObjC {
    static func intValue(_ n: Any?) -> Int32 { (n as? NSNumber)?.int32Value ?? 0 }
    static func singularPlural(_ n: Int, _ one: String, _ many: String) -> String { many }
}
enum RemoteDicomDatabase { static func database(of image: NSObject?) -> NSObject? { nil } }
enum MissingFileReason { static func reason(forPath: String?, inDatabaseFolder: Bool) -> String { fatalError() } }
enum DCMView { static func setDontListenToSyncMessage(_ b: Bool) {} }
enum ViewerPreferences { static let copySettings = 0 }
enum TemporaryPreferenceWork { static func during(_ key: Int, at: Bool, _ body: () -> Void) { body() } }
enum HorosAlertPanel {
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        fatalError(message)
    }
}
class WindowLayoutManager {
    static func shared() -> WindowLayoutManager? { nil }
    func setCurrentHangingProtocolForModality(_ modality: String?, description: String?) {}
}

READ_ROW

final class ViewerSeriesLoader {
    let browser = 0
LEND
IS_PART
LOAD

    func check(_ lists: [[Row]], frames: [[Int]], movie: Bool = false, reuse: Bool = false, reversed: Bool = false) throws {
        let sizes = lists.map { $0.map(memoryImage) }
        let counts = lists.map(\.count)
        let estimate = ViewerMemory.enoughMemory(imageCounts: counts, image: { sizes[$0][$1] }, allocate: { _ in true })
        let plan = try ViewerMemory.plan(imageCounts: counts, image: { sizes[$0][$1] },
                                         visit: { _ in }, allocate: { _ in true }, purge: {}).get()
        let mib = 512 * 512
        precondition(estimate.enough && estimate.requiredMegabytes == frames.flatMap { $0 }.count)
        precondition(plan.blocks == frames.map { UInt($0.count * mib) })
        let existing = reuse ? ViewerController() : nil
        var created = existing, cine: ViewerController?
        for (t, rows) in lists.enumerated() {
            let count = frames[t].count
            precondition(ViewerMemory.lentPixels(of: sizes[t]) == count * mib)
            let volume = UnsafeMutablePointer<Float>.allocate(capacity: count * mib)
            defer { volume.deallocate() }
            let taken = load(rows, sizes: sizes[t], into: volume, volumeData: NSData(), movie: movie, viewer: existing,
                 flipped: reversed, isPart: false, created: &created, movieController: &cine)
            precondition(taken)
            let viewer = (movie ? cine : created)!
            precondition(viewer.times.count == (movie ? t + 1 : 1))
            precondition(viewer.givenAsReversed == (reversed && reuse && !movie) && viewer.flips == (reversed && !movie ? 1 : 0))
            precondition(viewer.horosSeriesLoad.levels == (reuse ? 0 : 1), "a new viewer goes level once; one that changes does it itself")
            let result = viewer.times.last!
            precondition(result.pix.map(\.frame) == frames[t] && result.files.count == count)
            for (i, pix) in result.pix.enumerated() {
                let expectedRow = rows[rows.count == 1 ? 0 : i]
                precondition(pix.id == i && pix.tot == count && pix.pixels == volume + i * mib)
                precondition(pix.row === expectedRow && result.files[i] === expectedRow)
            }
        }
    }
}

extension ViewerSeriesLoader {
    /// `lists` given to a viewer that keeps the series it shows.
    func checkKept(_ lists: [[Row]], movie: Bool, reversed: Bool) {
        let viewer = ViewerController()
        viewer.keepsSeries = true
        viewer.pixList = NSMutableArray()
        viewer.times = [([], [])]
        var created: ViewerController? = viewer, cine: ViewerController?
        for rows in lists {
            let volume = UnsafeMutablePointer<Float>.allocate(capacity: rows.count * 512 * 512)
            defer { volume.deallocate() }
            let taken = load(rows, sizes: rows.map(memoryImage), into: volume, volumeData: NSData(), movie: movie, viewer: viewer,
                             flipped: reversed, isPart: true, created: &created, movieController: &cine)
            precondition(!taken, "the loader does not know that the viewer kept its series")
        }
        precondition(viewer.times.count == 1 && viewer.flips == 0 && viewer.loads == 0 && cine == nil, "a viewer that kept its series was changed")
        precondition(ProgressiveRetrieveState.parts.isEmpty, "a viewer that kept its series is taken for one that shows a part of it")
    }

    /// The `lists` opened of the `offered` ones: the places of those whose
    /// viewer is told that it shows a part of its series.
    func parts(_ lists: [[Row]], of offered: [[Row]], movie: Bool = false, reuse: Bool = false) -> [Int] {
        ProgressiveRetrieveState.parts = []
        defer { ProgressiveRetrieveState.parts = [] }
        let existing = reuse ? ViewerController() : nil
        var created = existing, cine: ViewerController?, viewers: [ViewerController] = []
        for rows in lists {
            let volume = UnsafeMutablePointer<Float>.allocate(capacity: rows.count * 512 * 512)
            defer { volume.deallocate() }
            precondition(load(rows, sizes: rows.map(memoryImage), into: volume, volumeData: NSData(), movie: movie, viewer: existing,
                              flipped: false, isPart: Self.isPart(rows, of: offered), created: &created, movieController: &cine))
            viewers.append((movie ? cine : created)!)
        }
        precondition(ProgressiveRetrieveState.parts.allSatisfy { $0.slices != nil && $0.slices === $0.viewer.pixList }, "the part is not of the slices shown")
        return viewers.indices.filter { place in ProgressiveRetrieveState.parts.contains { $0.viewer === viewers[place] } }
    }
}

let loader = ViewerSeriesLoader()
for n in [4, 100] {
    let frames = (0..<n).map { Row("cine", n, $0) }
    let groups = SeriesSplitting.movieGroups(sliceLocations: Array(repeating: 0, count: n))
    try loader.check(groups.map { $0.map { frames[$0] } }, frames: (0..<n).map { [$0] }, movie: true)
}
let rows = (0..<4).map { Row("cine", 4, $0) }
try loader.check([[rows[0]]], frames: [[0]])
try loader.check([[rows[2]]], frames: [[2]], reuse: true)
try loader.check([[rows[1], rows[3]]], frames: [[1, 3]])
let ordinary = ["A", "B", "C"].map { Row($0) }
let stills = [0, 0, 0], all = [0, 1, 2, 3]
try loader.check([ordinary], frames: [stills])
for reuse in [false, true] {
    for movie in [false, true] {
        try loader.check([ordinary.reversed()], frames: [stills], movie: movie, reuse: reuse, reversed: true)
        try loader.check([ordinary], frames: [stills], movie: movie, reuse: reuse)
    }
}
for (selection, frames) in [([rows[2]], [2]), (rows, all), ([Row("legacy", 4)], all)] {
    try loader.check([selection, ordinary], frames: [frames, stills])
    try loader.check([ordinary, selection], frames: [stills, frames])
}
for reversed in [false, true] {
    loader.checkKept([ordinary], movie: false, reversed: reversed)
    loader.checkKept([ordinary, ordinary, ordinary], movie: true, reversed: false)
}
// One image in two, a range, a list turned to rise, and every image; two series, one of them opened whole; a 4D series thinned.
let series = (0..<9).map { Row("CT \($0)") }, half = stride(from: 0, to: 9, by: 2).map { series[$0] }
for reuse in [false, true] {
    precondition(loader.parts([half], of: [series], reuse: reuse) == [0], "one image in two is not kept when others arrive")
    precondition(loader.parts([Array(series[3...5])], of: [series], reuse: reuse) == [0] && loader.parts([half.reversed()], of: [series], reuse: reuse) == [0],
                 "a range or a list turned to rise is not kept")
    precondition(loader.parts([series], of: [series], reuse: reuse) == [] && loader.parts([series.reversed()], of: [series], reuse: reuse) == [],
                 "a series opened whole no longer takes the images that arrive")
    precondition(loader.parts([half, ordinary], of: [series, ordinary], movie: true, reuse: reuse) == [0, 1], "a thinned 4D series is not kept")
}
precondition(loader.parts([ordinary, half], of: [ordinary, series]) == [1] && loader.parts([half, ordinary], of: [series, ordinary]) == [0],
             "of two series the wrong viewer keeps what it shows")
print("PASS: 4 and 100 single-frame phases (4 and 100 MiB), indexed selections, whole files and mixed lists in both orders")
'''.replace('READ_ROW', member('nonisolated func memoryImage(', '')).replace(
    'LEND', member('private static func lend(')).replace('IS_PART', member('private static func isPart(')).replace('LOAD', member('private func load('))

# The viewer is asked before anything is read, and a refusal ends the lists.
opening = member('func open(_ toOpenArray: [[Any]]')
order = [opening.index(part) for part in ('viewer.horosSeriesLoad.accepts(asked)', 'openSubSeries(', 'ViewerMemory.plan(', 'vm_allocate(')]
assert order == sorted(order), 'the images are read before the viewer is asked whether it takes the series'
assert 'guard self.load(' in opening, 'the lists after a refused one still go to the viewer'
# What was offered is taken before the sheet and the memory leave images out of it.
order = [opening.index(part) for part in ('let offered = toOpenArray', 'openSubSeries(', 'ViewerMemory.plan(', 'isPart: Self.isPart(loadList, of: offered)')]
assert order == sorted(order), 'a series opened with images left out is not told from a whole one'

with tempfile.TemporaryDirectory(prefix='viewer-frame-selection-') as directory:
    main = Path(directory) / 'main.swift'
    main.write_text(code)
    binary = main.with_suffix('')
    subprocess.run(['xcrun', 'swiftc', rules, main, '-o', binary], check=True, timeout=300)
    subprocess.run([binary], check=True, timeout=60)
