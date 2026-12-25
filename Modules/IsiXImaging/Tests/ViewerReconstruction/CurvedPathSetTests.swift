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
import simd
import Testing
@testable import IsiXImaging

struct CurvedPathSetTests {
    private func archive(_ text: String) -> Data { Data(("bplist-not: " + text).utf8) }

    @Test func severalPathsAreWrittenAndReadBackWithTheirNamesAndTheOneShown() throws {
        var set = CurvedPathSet()
        #expect(set.current == nil && set.fileData(defaultName: "Path") == nil)
        #expect(set.nextName(generic: "Path") == "LM")
        set.store(archive("first"), defaultName: "Path")
        #expect(set.names == ["Path"] && set.selected == 0)
        #expect(set.add(name: set.nextName(generic: "Path"), path: archive("lm"), fallback: "Path") == "LM")
        #expect(set.add(name: "LAD", path: archive("lad"), fallback: "Path") == "LAD")
        #expect(set.add(name: "LAD", path: archive("lad again"), fallback: "Path") == "LAD 2")
        #expect(set.add(name: "   ", path: archive("unnamed"), fallback: "Path") == "Path 2")
        #expect(set.selected == 4 && set.nextName(generic: "Path") == "LCx")
        set.select(2)
        set.store(archive("lad, moved"), defaultName: "Path")
        set.rename(1, to: "LAD", fallback: "Path")
        #expect(set.names == ["Path", "LAD 3", "LAD", "LAD 2", "Path 2"])
        set.rename(1, to: "Left main", fallback: "Path")
        set.rename(2, to: "LAD", fallback: "Path")
        #expect(set.names[1] == "Left main" && set.names[2] == "LAD")

        let file = try #require(set.fileData(defaultName: "Path"))
        let read = CurvedPathSet(fileData: file, defaultName: "Path")
        #expect(read == set && read.current == CurvedPathSet.Entry(name: "LAD", path: archive("lad, moved")))

        // Removing the path shown shows the one before it; removing one before it keeps the one shown.
        var fewer = read
        fewer.remove(2)
        #expect(fewer.names == ["Path", "Left main", "LAD 2", "Path 2"] && fewer.current?.name == "Left main")
        fewer.remove(0)
        #expect(fewer.current?.name == "Left main" && fewer.selected == 0)
        fewer.remove(7)
        #expect(fewer.entries.count == 3)
        for _ in 0..<3 { fewer.remove(0) }
        #expect(fewer.entries.isEmpty && fewer.selected == 0 && fewer.current == nil)
    }

    @Test func aFileOfOnePathIsTheFormerFileAndIsReadAsOnePath() throws {
        // What a window wrote before: the archive of its path, and nothing else.
        let former = archive("the only path")
        let read = CurvedPathSet(fileData: former, defaultName: "Path")
        #expect(read.names == ["Path"] && read.current?.path == former && read.selected == 0)
        // Written again, it is that file: a reader of the former format opens it.
        #expect(read.fileData(defaultName: "Path") == former)
        // A real archive is a property list too, and is still one path.
        let keyed = try PropertyListSerialization.data(fromPropertyList: ["$archiver": "NSKeyedArchiver", "$objects": ["$null"]], format: .binary, options: 0)
        #expect(CurvedPathSet(fileData: keyed, defaultName: "Path").entries == [CurvedPathSet.Entry(name: "Path", path: keyed)])
        // One path with a name of its own is kept with its name.
        var named = read
        named.rename(0, to: "RCA", fallback: "Path")
        let file = try #require(named.fileData(defaultName: "Path"))
        #expect(file != former && CurvedPathSet(fileData: file, defaultName: "Path") == named)
    }

    @Test func aFileThatReplacesThePathsNamesThoseItDoesNotHave() throws {
        var set = CurvedPathSet()
        var saved = CurvedPathSet()
        saved.store(archive("saved"), defaultName: "Path")
        // Nothing, or one path that was given no name: an undo brings it back, and there is no name to ask about.
        #expect(set.names(missingFrom: saved, defaultName: "Path").isEmpty)
        set.store(archive("drawn"), defaultName: "Path")
        #expect(set.names(missingFrom: CurvedPathSet(entries: [.init(name: "RCA", path: archive("rca"))], selected: 0), defaultName: "Path").isEmpty)
        // Three vessels over a file of one: the two it does not have are named, in their order.
        for name in ["LAD", "LCx"] { set.add(name: name, path: archive(name), fallback: "Path") }
        #expect(set.names(missingFrom: saved, defaultName: "Path") == ["LAD", "LCx"])
        #expect(set.names(missingFrom: set, defaultName: "Path").isEmpty)
        var alone = set
        alone.remove(0)
        alone.remove(1)
        #expect(alone.names(missingFrom: saved, defaultName: "Path") == ["LAD"])
        // What an undo keeps is the set itself: names, the one shown and every archive.
        let kept = set
        set = saved
        #expect(set != kept)
        set = kept
        #expect(set.names == ["Path", "LAD", "LCx"] && set.selected == 2 && set.entries[1].path == archive("LAD"))
    }

    @Test func theSameSetIsToldWithoutTheArchiveOfThePathShown() {
        var set = CurvedPathSet()
        for name in ["LAD", "RCA"] { if set.entries.isEmpty { set.store(archive(name), defaultName: name) } else { set.add(name: name, path: archive(name), fallback: "Path") } }
        var other = set
        other.store(archive("RCA, archived again"), defaultName: "Path")
        #expect(set.hasSameOthers(as: other))
        other.select(0)
        #expect(!set.hasSameOthers(as: other))
        other.store(archive("LAD, moved"), defaultName: "Path")
        other.select(1)
        #expect(!set.hasSameOthers(as: other))
        var renamed = set
        renamed.rename(0, to: "LM", fallback: "Path")
        #expect(!set.hasSameOthers(as: renamed) && !set.hasSameOthers(as: CurvedPathSet()))
    }

    /// LAD, LCx and RCA as a file kept them, `shown` on the screen.
    private func threeVessels(shown: Int) -> CurvedPathSet {
        CurvedPathSet(entries: ["LAD", "LCx", "RCA"].map { .init(name: $0, path: archive($0)) }, selected: shown)
    }

    private func written(_ set: CurvedPathSet) throws -> CurvedPathSet {
        CurvedPathSet(fileData: try #require(set.fileData(defaultName: "Path")), defaultName: "Path")
    }

    @Test func aPathBegunFromNewPointsLeavesTheNamedOnesAlone() throws {
        let kept = threeVessels(shown: 0)
        var set = kept
        set.beginPath(archive("empty"), defaultName: "Path")
        #expect(set.names == ["LAD", "LCx", "RCA", "LM"] && set.current?.name == "LM")
        // Closed with no point marked, its empty path stored or not: the file is the one read, with the path shown before.
        #expect(try written(set) == kept)
        set.store(archive("empty, thicker"), isEmpty: true, defaultName: "Path")
        #expect(try written(set) == kept)
        #expect(set.names(missingFrom: kept, defaultName: "Path").isEmpty)

        // Another path chosen before a point is marked: none of the others changed, and the file has no empty path.
        var chosen = set
        chosen.select(1)
        chosen.store(archive("LCx, moved"), defaultName: "Path")
        #expect(try written(chosen).entries.map(\.path) == [archive("LAD"), archive("LCx, moved"), archive("RCA")])
        #expect(try written(chosen).current?.name == "LCx")
        // Begun again, it is the same one, and LCx is the path shown before it now.
        chosen.beginPath(archive("empty"), defaultName: "Path")
        #expect(chosen.names == ["LAD", "LCx", "RCA", "LM"] && chosen.current?.name == "LM")
        chosen.rename(1, to: "OM1", fallback: "Path")
        #expect(try written(chosen).current?.name == "OM1")

        // New Path before a point is marked takes its place, and the name asked.
        var named = set
        #expect(named.add(name: "LM", path: archive("lm"), fallback: "Path") == "LM")
        #expect(named.names == ["LAD", "LCx", "RCA", "LM"])
        #expect(try written(named) == named)

        // Marked, it is a path as the others, also once emptied; the next one begun has a name of its own.
        set.store(archive("traced"), defaultName: "Path")
        #expect(try written(set).entries == kept.entries + [.init(name: "LM", path: archive("traced"))])
        set.beginPath(archive("empty"), defaultName: "Path")
        #expect(set.names == ["LAD", "LCx", "RCA", "LM", "Path 5"])
        #expect(try written(set).current?.name == "LM")
        set.select(3)
        set.store(archive("empty"), isEmpty: true, defaultName: "Path")
        #expect(try written(set).entries.last?.path == archive("empty"))
    }

    @Test func theOnePathWithoutANameStaysUntilANewOneIsMarked() throws {
        var set = CurvedPathSet()
        set.beginPath(archive("empty"), defaultName: "Path")
        #expect(set.entries.isEmpty)
        set.store(archive("saved"), defaultName: "Path")
        set.beginPath(archive("empty"), defaultName: "Path")
        #expect(set.names == ["Path"])
        set.store(archive("empty"), isEmpty: true, defaultName: "Path")
        #expect(set.fileData(defaultName: "Path") == archive("saved"))
        // Also when another path is added before a point is marked.
        var added = set
        added.add(name: "LM", path: archive("lm"), fallback: "Path")
        #expect(added.entries.map(\.path) == [archive("saved"), archive("lm")])
        // Shown again, its points deleted by the user go.
        added.select(0)
        added.store(archive("empty"), isEmpty: true, defaultName: "Path")
        #expect(added.entries[0].path == archive("empty"))
        // A new one marked takes its place, as one window with one path always did.
        set.store(archive("traced"), defaultName: "Path")
        #expect(set.fileData(defaultName: "Path") == archive("traced"))
        // One path with a name of its own is not replaced.
        var alone = CurvedPathSet(entries: [.init(name: "RCA", path: archive("rca"))], selected: 0)
        alone.beginPath(archive("empty"), defaultName: "Path")
        #expect(alone.names == ["RCA", "LM"])
        alone.store(archive("traced"), defaultName: "Path")
        #expect(try written(alone).entries.map(\.path) == [archive("rca"), archive("traced")])
    }

    @Test func theTubeKeepsTheVoxelsNearThePathsAndNoOthers() throws {
        // 40 x 40 x 30 voxels of 0.5 mm, its axes turned: columns along y, rows along -x.
        let grid = VesselTube.Grid(width: 40, height: 40, depth: 30, origin: SIMD3(10, -5, 2),
                                   column: SIMD3(0, 0.5, 0), row: SIMD3(-0.5, 0, 0), slice: SIMD3(0, 0, 0.5))
        func place(_ x: Int, _ y: Int, _ z: Int) -> SIMD3<Double> { grid.origin + Double(x) * grid.column + Double(y) * grid.row + Double(z) * grid.slice }
        // A path along the slices through the middle, bent once, and a second one of a single point.
        let bent = [place(10, 20, 2), place(10, 20, 15), place(25, 20, 27)]
        let point = [place(34, 5, 5)]
        let radius = 2.0
        let mask = try #require(VesselTube.mask(of: grid, around: [bent, point], radius: radius))
        #expect(mask.count == 40 * 40 * 30)
        func distance(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            let along = b - a, t = min(max(simd_dot(p - a, along) / simd_length_squared(along), 0), 1)
            return simd_length(p - (a + t * along))
        }
        var inside = 0, wrong = 0
        for z in 0..<30 {
            for y in 0..<40 {
                for x in 0..<40 {
                    let p = place(x, y, z)
                    let near = min(distance(p, bent[0], bent[1]), distance(p, bent[1], bent[2]), simd_length(p - point[0])) <= radius
                    if near { inside += 1 }
                    if (mask[(z * 40 + y) * 40 + x] == 1) != near { wrong += 1 }
                }
            }
        }
        #expect(wrong == 0 && inside > 1500 && inside < 40 * 40 * 30 / 4, "\(wrong) voxels wrong, \(inside) inside")

        // What is outside the tube leaves the volume: a bright chamber beside the path is gone, the vessel stays.
        var volume = [Float](repeating: 40, count: mask.count)
        for z in 0..<30 { for y in 0..<12 { for x in 0..<40 where x < 30 { volume[(z * 40 + y) * 40 + x] = 500 } } }
        volume[(10 * 40 + 20) * 40 + 10] = 400
        volume.withUnsafeMutableBufferPointer { VesselTube.keep(mask, of: $0, elsewhere: -1024) }
        #expect(volume[(10 * 40 + 20) * 40 + 10] == 400 && volume[(10 * 40 + 3) * 40 + 3] == -1024 && volume.filter { $0 == 500 }.isEmpty)
        #expect(volume.filter { $0 > -1024 }.count == inside)

        // No tube without a radius, and none around a grid that spans no space.
        #expect(VesselTube.mask(of: grid, around: [bent], radius: 0) == nil)
        var flat = grid
        flat.slice = flat.column
        #expect(VesselTube.mask(of: flat, around: [bent], radius: 2) == nil)
        #expect(VesselTube.mask(of: grid, around: [], radius: 2)?.contains(1) == false)
    }
}
