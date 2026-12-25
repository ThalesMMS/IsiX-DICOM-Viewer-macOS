//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation
import Testing
@testable import IsiXSegmentation

@Suite struct CTStructureTraceTests {
    private static let n = 128
    private static let size = SIMD3<Int>(repeating: n)

    private static func click(at point: CGPoint = CGPoint(x: 64, y: 64), seed: Int,
                              dimensions: SIMD3<Int> = size, spacingRAS: SIMD3<Double>) -> CTStructureTrace? {
        guard let stroke = StructureBrushStroke(start: point, columns: dimensions.x, rows: dimensions.y) else { return nil }
        return CTStructureTrace(stroke: stroke, seed: seed, dimensions: dimensions, spacingRAS: spacingRAS)
    }

    private static func scan(_ index: Int, _ window: CGRect) -> [Float] {
        [Float](repeating: Float(index), count: Int(window.width * window.height))
    }

    private static func paint(_ labels: inout [UInt8], _ label: UInt8,
                              x: Range<Int>, y: Range<Int>, z: Range<Int>) {
        for k in z {
            for j in y {
                for i in x { labels[(k * n + j) * n + i] = label }
            }
        }
    }

    @Test(arguments: [1.5, -1.5])
    func clickChoosesOneConnectedOrganBeyondTheMark(step: Double) async throws {
        let trace = try #require(Self.click(seed: 63, spacingRAS: SIMD3(-1.5, -1.5, step)))
        let result = try await trace.trace(read: Self.scan) { values in
            let first = step > 0 ? 0 : 127
            #expect(abs(values[0] - (Float(first) + 370.0004) / 436.59987) < 0.0001)
            var labels = [UInt8](repeating: 0, count: values.count)
            Self.paint(&labels, 3, x: 39..<73, y: 43..<84, z: 19..<102)
            Self.paint(&labels, 1, x: 73..<94, y: 43..<84, z: 31..<80)
            Self.paint(&labels, 3, x: 19..<36, y: 43..<84, z: 19..<80)
            return labels
        }
        #expect(result.planes.map(\.index) == Array(step > 0 ? 19..<102 : 26..<109))
        let plane = try #require(result.planes.first)
        #expect(plane.bounds == CGRect(x: 55, y: 44, width: 34, height: 41))
        #expect(plane.count == 34 * 41)
        #expect(plane.mask.count == Int(result.window.width * result.window.height))
        #expect(plane.mask.filter { $0 == 255 }.count == plane.count)
    }

    @Test func rejectsAmbiguousSelectionAndTruncation() async throws {
        let trace = try #require(Self.click(seed: 63, spacingRAS: SIMD3(repeating: 1.5)))
        await #expect(throws: CTOrganModel.Failure.ambiguous) {
            try await trace.trace(read: Self.scan) { values in
                var labels = [UInt8](repeating: 0, count: values.count)
                Self.paint(&labels, 1, x: 49..<64, y: 48..<80, z: 50..<80)
                Self.paint(&labels, 3, x: 64..<79, y: 48..<80, z: 50..<80)
                return labels
            }
        }
        await #expect(throws: CTOrganModel.Failure.truncated) {
            try await trace.trace(read: Self.scan) { values in
                var labels = [UInt8](repeating: 0, count: values.count)
                Self.paint(&labels, 3, x: 49..<79, y: 48..<80, z: 0..<80)
                return labels
            }
        }
    }

    @Test func matchesCurvedTargetAroundAnotherOrgan() async throws {
        let trace = try #require(Self.click(at: CGPoint(x: 52.5, y: 64), seed: 64,
                                            spacingRAS: SIMD3(repeating: 1.5)))
        let result = try await trace.trace(read: Self.scan) { values in
            var labels = [UInt8](repeating: 0, count: values.count)
            Self.paint(&labels, 19, x: 50..<78, y: 48..<80, z: 46..<80)
            Self.paint(&labels, 7, x: 55..<73, y: 54..<74, z: 46..<80)
            return labels
        }
        #expect(result.label == 19)
        #expect(result.planes.allSatisfy { $0.count == 28 * 32 - 18 * 20 })
    }

    @Test func clickInsideAnOrganSelectsTheWholeComponent() async throws {
        let trace = try #require(Self.click(seed: 64, spacingRAS: SIMD3(repeating: 1.5)))
        let result = try await trace.trace(read: Self.scan) { values in
            var labels = [UInt8](repeating: 0, count: values.count)
            Self.paint(&labels, 3, x: 29..<99, y: 32..<96, z: 30..<92)
            return labels
        }
        #expect(result.label == 3)
        #expect(result.planes.count == 62)
        #expect(result.planes.allSatisfy { $0.count == 70 * 64 })
    }

    @Test(arguments: [1.5, -1.5])
    func brushFollowsPaintedPixelsAroundANeighbour(step: Double) async throws {
        // Most of the texture, including its centre, covers a different
        // organ. Only the thin L is painted, with padding on all sides.
        var mask = [UInt8](repeating: 0, count: 40 * 40)
        for i in 5...34 {
            mask[5 * 40 + i] = 255
            mask[i * 40 + 5] = 1
        }
        let trace = try #require(CTStructureTrace(
            prompt: .init(x: 44, y: 44, width: 40, height: 40, mask: mask),
            seed: 63, dimensions: Self.size, spacingRAS: SIMD3(repeating: step)))
        let result = try await trace.trace(read: Self.scan) { values in
            var labels = [UInt8](repeating: 0, count: values.count)
            Self.paint(&labels, 3, x: 30..<98, y: 30..<98, z: 29..<99)
            let inner = step > 0 ? 51..<82 : 46..<77
            Self.paint(&labels, 1, x: inner, y: inner, z: 29..<99)
            return labels
        }
        #expect(result.label == 3)
        #expect(result.planes.count == 70)
        #expect(result.planes.allSatisfy { $0.count == 68 * 68 - 31 * 31 })
    }

    @Test func brushBetweenGridColumnsSurvivesDownsampling() async throws {
        // With twice the native pixel spacing the model samples only every
        // other column. This stroke is narrower than one model voxel.
        let trace = try #require(CTStructureTrace(
            prompt: .init(x: 64, y: 56, width: 1, height: 16, mask: Array(repeating: 255, count: 16)),
            seed: 64, dimensions: Self.size, spacingRAS: SIMD3(0.75, -0.75, 1.5)))
        let result = try await trace.trace(read: Self.scan) { values in
            var labels = [UInt8](repeating: 0, count: values.count)
            Self.paint(&labels, 3, x: 55..<76, y: 46..<82, z: 40..<90)
            return labels
        }
        #expect(result.label == 3)
        #expect(result.planes.count == 50)
    }

    @Test func brushRejectsMixedComponentsAndBackground() async throws {
        let trace = try #require(CTStructureTrace(
            prompt: .init(x: 49, y: 65, width: 30, height: 1, mask: Array(repeating: 255, count: 30)),
            seed: 64, dimensions: Self.size, spacingRAS: SIMD3(repeating: 1.5)))
        for other: UInt8 in [0, 1, 3] {
            await #expect(throws: CTOrganModel.Failure.ambiguous) {
                try await trace.trace(read: Self.scan) { values in
                    var labels = [UInt8](repeating: 0, count: values.count)
                    Self.paint(&labels, 3, x: 23..<64, y: 41..<78, z: 40..<90)
                    Self.paint(&labels, other, x: 65..<90, y: 41..<78, z: 40..<90)
                    return labels
                }
            }
        }
    }

    @Test func brushRejectsEmptyOrInvalidTextures() {
        func make(x: Int = 43, mask: [UInt8]) -> CTStructureTrace? {
            CTStructureTrace(prompt: .init(x: x, y: 51, width: 2, height: 1, mask: mask),
                             seed: 64, dimensions: Self.size, spacingRAS: SIMD3(repeating: 1.5))
        }
        #expect(make(mask: [0, 0]) == nil)
        #expect(make(mask: [255]) == nil)
        #expect(make(x: Int.max, mask: [255, 0]) == nil)
        #expect(make(x: -1, mask: [255, 0]) == nil)
        #expect(make(x: -1, mask: [0, 255]) != nil)
    }

    @Test func automaticBrushFollowsSparseEventsAroundACorner() throws {
        var stroke = try #require(StructureBrushStroke(start: CGPoint(x: 27.5, y: 19.5), columns: 128, rows: 96))
        let vertical = stroke.append(CGPoint(x: 27.5, y: 60.5))
        let horizontal = stroke.append(CGPoint(x: 85.5, y: 60.5))
        #expect(vertical && horizontal)
        let mark = try #require(stroke.prompt())
        #expect(mark.mask.count == mark.width * mark.height)
        func painted(_ i: Int, _ j: Int) -> Bool {
            let column = i - mark.x, row = j - mark.y
            guard (0..<mark.width).contains(column), (0..<mark.height).contains(row) else { return false }
            return mark.mask[row * mark.width + column] != 0
        }
        #expect((19...60).allSatisfy { painted(27, $0) })
        #expect((27...85).allSatisfy { painted($0, 60) })
        #expect(!painted(55, 39))
        #expect(!painted(85, 19))
        let outside = stroke.append(CGPoint(x: 128, y: 30))
        #expect(!outside)
    }

    @Test func automaticBrushAcceptsOneClickAndClipsAtTheImageEdge() throws {
        #expect(StructureBrushStroke(start: CGPoint(x: -1, y: 10), columns: 64, rows: 48) == nil)
        let point = CGPoint(x: 63.5, y: 0.5)
        var stroke = try #require(StructureBrushStroke(start: point, columns: 64, rows: 48))
        let click = try #require(stroke.prompt())
        let released = stroke.append(point)
        #expect(released)
        #expect(stroke.prompt() == click)
        #expect(click.x + click.width == 64)
        #expect(click.y == 0)
        #expect(click.height <= 5)
        #expect(click.mask[click.width - 1] == 255)
        #expect(click.mask.count(where: { $0 > 0 }) > 1)
    }

    @Test func extendedLabelsAndModelStoreAreDistinct() {
        let names = (UInt8(1)...117).compactMap(CTStructureTrace.Result.localizedName(for:))
        #expect(Set(names).count == 117)
        #expect(CTStructureTrace.Result.localizedName(for: 0) == nil)
        #expect(CTStructureTrace.Result.localizedName(for: 118) == nil)
        for (id, level) in [(26, "S1"), (28, "L4"), (32, "T12"), (44, "C7"), (50, "C1")] {
            #expect(CTStructureTrace.Result.localizedName(for: UInt8(id))?.contains(level) == true)
        }
        let root = FileManager.default.temporaryDirectory
        #expect(CTOrganModel.directory(in: root) != CTOrganModel.directory(in: root, scope: .extended))
        #expect(abs(CTOrganModel.Scope.extended.normalized(-50.38698)) < 0.0001)
        #expect(CTOrganModel.Scope.extended.normalized(1500) > CTOrganModel.Scope.extended.normalized(300))
    }

    @Test func largeFieldDoesNotLoadTheSmallModelOrReadImagesBeforeConsent() async throws {
        var stroke = try #require(StructureBrushStroke(start: CGPoint(x: 30, y: 30), columns: 320, rows: 320))
        let inside = stroke.append(CGPoint(x: 250, y: 170))
        try #require(inside)
        let trace = try #require(CTStructureTrace(stroke: stroke, seed: 100,
            dimensions: SIMD3(320, 320, 250), spacingRAS: SIMD3(repeating: 1)))
        await #expect(throws: CTOrganModel.Failure.missing) {
            try await trace.automatic(load: { scope in
                #expect(scope == .extended)
                throw CTOrganModel.Failure.missing
            }, read: { _, _ in
                Issue.record("Unexpected pixel read")
                return []
            })
        }
    }

    @Test func paddingCannotHideATruncatedAcquisition() async throws {
        let trace = try #require(Self.click(seed: 42,
            dimensions: SIMD3(128, 128, 96), spacingRAS: SIMD3(1.5, 1.5, -1.5)))
        await #expect(throws: CTOrganModel.Failure.truncated) {
            try await trace.trace(read: Self.scan) { values in
                var labels = [UInt8](repeating: 0, count: values.count)
                Self.paint(&labels, 3, x: 46..<82, y: 46..<82, z: 16..<85)
                return labels
            }
        }
    }

    @Test func shiftsTheCubeWhenStartingNearAPole() async throws {
        let trace = try #require(Self.click(seed: 70, dimensions: SIMD3(128, 128, 240),
                                            spacingRAS: SIMD3(repeating: 1.5)))
        let result = try await trace.trace(read: Self.scan) { values in
            let start = Int((values[0] * 436.59987 - 370.0004).rounded())
            var labels = [UInt8](repeating: 0, count: values.count)
            Self.paint(&labels, 3, x: 48..<80, y: 47..<79, z: (62 - start)..<min(128, 152 - start))
            return labels
        }
        #expect(result.planes.count == 90)
        #expect(result.planes.first?.index == 62)
        #expect(result.planes.last?.index == 151)
    }

    @Test func refusesInvalidGeometryAndCancelledReads() async throws {
        #expect(Self.click(seed: 0, spacingRAS: SIMD3(0, 1, 1)) == nil)
        let trace = try #require(Self.click(seed: 64, spacingRAS: SIMD3(repeating: 1.5)))
        await #expect(throws: CTOrganModel.Failure.invalidImage) {
            try await trace.trace(read: { _, _ in [] }, predict: { _ in [] })
        }
        await #expect(throws: CancellationError.self) {
            try await Task {
                try await trace.trace(read: { i, rect in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return Self.scan(i, rect)
                }, predict: { _ in [] })
            }.value
        }
    }

    @Test func rejectsUnverifiedModelBeforeReadingTensorHeaders() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(repeating: 0, count: 11357).write(to: directory.appending(path: "LICENSE-TotalSegmentator.txt"))
        #expect(throws: CTOrganModel.Failure.invalidModel) { try CTOrganModel(directory: directory) }
    }

    private static func temporaryStore() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func aDamagedInstallationIsToldFromAMissingOne() async throws {
        let root = try Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = CTOrganModel.directory(in: root)
        #expect(throws: CTOrganModel.Failure.missing) { try CTOrganModel.installed(at: directory) }
        // A file that is gone, and one that was altered.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(throws: CTOrganModel.Failure.damaged) { try CTOrganModel.installed(at: directory) }
        try Data(repeating: 0, count: 11357).write(to: directory.appending(path: "LICENSE-TotalSegmentator.txt"))
        #expect(throws: CTOrganModel.Failure.damaged) { try CTOrganModel.installed(at: directory) }
        // Giving up says nothing of the files.
        await #expect(throws: CancellationError.self) {
            try await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                _ = try CTOrganModel.installed(at: directory)
            }.value
        }
    }

    /// The contents stand for the model: "damaged" is what does not validate.
    @Test func aDownloadReplacesOnlyADamagedInstallation() throws {
        let root = try Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appending(path: "model", directoryHint: .isDirectory)
        func folder(_ url: URL, _ content: String) throws -> URL {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url.appending(path: "weights"))
            return url
        }
        func validate(_ url: URL) throws -> String {
            let content = String(decoding: try Data(contentsOf: url.appending(path: "weights")), as: UTF8.self)
            guard content != "damaged" else { throw CTOrganModel.Failure.invalidModel }
            return content
        }
        func install(_ content: String) throws -> String {
            let staging = try folder(root.appending(path: ".install-" + UUID().uuidString, directoryHint: .isDirectory), content)
            defer { try? FileManager.default.removeItem(at: staging) }
            return try CTOrganModel.install(staging, at: destination, validate: validate)
        }
        #expect(try install("first") == "first")
        #expect(try validate(destination) == "first")
        // The installation another process made during the download stays.
        #expect(try install("second") == "first")
        #expect(try validate(destination) == "first")
        // Altered, with a file that is not of the model, and then without a file.
        _ = try folder(destination, "damaged")
        try Data().write(to: destination.appending(path: "extra"))
        #expect(try install("third") == "third")
        #expect(try validate(destination) == "third")
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["weights"])
        try FileManager.default.removeItem(at: destination.appending(path: "weights"))
        #expect(try install("fourth") == "fourth")
        #expect(try validate(destination) == "fourth")
        // A download that does not validate leaves the installation alone.
        #expect(throws: CTOrganModel.Failure.invalidModel) { try install("damaged") }
        #expect(try validate(destination) == "fourth")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["model"])
    }

    @Test func onlyOldAbandonedDownloadsAreRemoved() throws {
        let root = try Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        for (name, hours) in [(".install-old", 25.0), (".install-recent", 23), ("model", 1000)] {
            let url = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-hours * 3600)], ofItemAtPath: url.path)
        }
        CTOrganModel.removeAbandonedDownloads(in: root, now: now)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: root.path)) == [".install-recent", "model"])
        CTOrganModel.removeAbandonedDownloads(in: root.appending(path: "none"), now: now)
    }

    // Optional local comparison on real CT stacks. The JSON array describes
    // raw Float32 HU and two full-volume runs on the original voxel grid.
    // These reference maps share weights with the two networks under test.
    // The optional label defaults to the original left kidney fixtures.
    private struct Fixture: Decodable {
        struct Seed: Decodable {
            let slice, x, y, width, height: Int
            let label: UInt8?
            let brushMask: [UInt8]?
            let stroke: [CGPoint]?
        }
        let directory: String
        let dimensions: SIMD3<Int>
        let spacingRAS: SIMD3<Double>
        let seeds: [Seed]
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ISIX_CT_TRACE_CASES"] != nil))
    func automaticDetectionAcrossRealSeries() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["ISIX_CT_TRACE_CASES"])
        let url = URL(fileURLWithPath: path)
        let cases = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
        try #require(!cases.isEmpty)
        for sample in cases {
            let dir = url.deletingLastPathComponent().appending(path: sample.directory)
            let volume = try Data(contentsOf: dir.appending(path: "ct.f32"), options: .mappedIfSafe)
            let organs = try Data(contentsOf: dir.appending(path: "ref291/labels.u8"), options: .mappedIfSafe)
            let extended = try Data(contentsOf: dir.appending(path: "ref297/labels.u8"), options: .mappedIfSafe)
            let size = sample.dimensions, area = size.x * size.y
            try #require(volume.count == area * size.z * MemoryLayout<Float>.stride)
            try #require(organs.count == extended.count && !sample.seeds.isEmpty)
            var counts = [UInt8: Int]()
            for seed in sample.seeds {
                let label = seed.label ?? 3
                let map = label <= 24 ? organs : extended
                if counts[label] == nil {
                    counts[label] = map.withUnsafeBytes { $0.reduce(0) { $0 + ($1 == label ? 1 : 0) } }
                }
                let reference = try #require(counts[label])
                try #require(reference > 0)
                let trace: CTStructureTrace
                if let points = seed.stroke {
                    let first = try #require(points.first)
                    var stroke = try #require(StructureBrushStroke(start: first, columns: size.x, rows: size.y))
                    for point in points.dropFirst() {
                        let inside = stroke.append(point)
                        try #require(inside)
                    }
                    trace = try #require(CTStructureTrace(stroke: stroke, seed: seed.slice,
                        dimensions: size, spacingRAS: sample.spacingRAS))
                } else {
                    let mask = try #require(seed.brushMask)
                    let prompt = CTStructureTrace.Prompt(x: seed.x, y: seed.y, width: seed.width, height: seed.height, mask: mask)
                    trace = try #require(CTStructureTrace(prompt: prompt, seed: seed.slice,
                        dimensions: size, spacingRAS: sample.spacingRAS))
                }
                let result = try await trace.automatic(load: { try await CTOrganModel.installed($0) }) { index, window in
                    volume.withUnsafeBytes { data in
                        let hu = data.bindMemory(to: Float.self)
                        var pixels = [Float]()
                        for y in Int(window.minY)..<Int(window.maxY) {
                            let start = index * area + y * size.x + Int(window.minX)
                            pixels.append(contentsOf: hu[start..<(start + Int(window.width))])
                        }
                        return pixels
                    }
                }
                #expect(result.label == label)
                if label > 24 { #expect(result.scope == .extended) }
                let window = result.window, width = Int(window.width)
                var pixels = 0, hits = 0, spleen = 0, iliopsoas = 0
                for plane in result.planes {
                    try #require((plane.index + 1) * area <= organs.count)
                    let origin = plane.index * area + Int(window.minY) * size.x + Int(window.minX)
                    for i in plane.mask.indices where plane.mask[i] != 0 {
                        let index = origin + i / width * size.x + i % width
                        pixels += 1
                        if map[index] == label { hits += 1 }
                        if organs[index] == 1 { spleen += 1 }
                        if extended[index] == 88 { iliopsoas += 1 }
                    }
                }
                let dice = Double(2 * hits) / Double(pixels + reference)
                if label == 3 {
                    #expect(Double(hits) / Double(reference) >= 0.95)
                    #expect(dice >= 0.95)
                    #expect((spleen + iliopsoas) * 1000 <= pixels)
                } else {
                    #expect(dice >= 0.85)
                }
            }
        }
    }
}
