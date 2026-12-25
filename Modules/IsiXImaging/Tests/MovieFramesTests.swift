//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AVFoundation
import Foundation
import Testing
@testable import IsiXImaging

/// The frames of an imported movie, against the ones a reader made for each of
/// them gives: the same pixels, in any order, and no frame decoded twice when
/// they are asked for in theirs.
struct MovieFramesTests {
    private static let width = 64, height = 48, count = 20

    /// A movie of `count` frames at uneven times, each a grey of its own with a
    /// lighter bar that moves; `shade` tells one movie from another.
    private func writeMovie(to url: URL, shade: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: Self.width, AVVideoHeightKey: Self.height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<Self.count {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, Self.width, Self.height, kCVPixelFormatType_32ARGB, nil, &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            for y in 0..<Self.height {
                for x in 0..<Self.width * 4 {
                    base[y * CVPixelBufferGetBytesPerRow(buffer) + x] = UInt8(x / 4 / 3 == frame ? 250 : shade + 8 * frame)
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame * 10 + frame % 3 * 4), timescale: 300)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    /// Every frame of the movie, by one reading of it from its beginning to its end.
    private func everyFrame(of url: URL) async throws -> [Data] {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB])
        reader.add(output)
        #expect(reader.startReading())
        var frames: [Data] = []
        while let sample = output.copyNextSampleBuffer() {
            let pixels = try #require(CMSampleBufferGetImageBuffer(sample))
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            frames.append(rows(try #require(CVPixelBufferGetBaseAddress(pixels)), CVPixelBufferGetBytesPerRow(pixels)))
            CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        }
        return frames
    }

    private func rows(_ base: UnsafeRawPointer, _ bytesPerRow: Int) -> Data {
        (0..<Self.height).reduce(into: Data()) { $0.append(Data(bytes: base + $1 * bytesPerRow, count: Self.width * 4)) }
    }

    private func pixels(_ picture: MovieFrames.Picture?) -> Data? {
        guard let picture, picture.width == Self.width, picture.height == Self.height else { return nil }
        return picture.bytes.withUnsafeBytes { rows($0.baseAddress!, picture.bytesPerRow) }
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    @Test func framesAskedForInOrderAreDecodedOnceEach() async throws {
        try await withFolder { folder in
            let movie = folder.appendingPathComponent("a.mov")
            try await writeMovie(to: movie, shade: 10)
            let expected = try await everyFrame(of: movie)
            #expect(expected.count == Self.count && Set(expected).count == Self.count)

            let frames = MovieFrames()
            for index in 0..<Self.count {
                #expect(pixels(frames.picture(at: index, ofMovieAt: movie.path, key: "a")) == expected[index])
            }
            #expect(frames.usage.decoded == Self.count)
            // The same frame again is the one kept, and there is none past the end.
            #expect(pixels(frames.picture(at: Self.count - 1, ofMovieAt: movie.path, key: "a")) == expected.last)
            #expect(frames.usage.decoded == Self.count)
            #expect(frames.picture(at: Self.count, ofMovieAt: movie.path, key: "a") == nil)
            #expect(frames.picture(at: -1, ofMovieAt: movie.path, key: "a") == nil)
            #expect(frames.picture(at: 0, ofMovieAt: folder.path + "/none.mov", key: "none") == nil)
        }
    }

    @Test func framesInAnyOrderAreThoseOfTheirPlace() async throws {
        try await withFolder { folder in
            let movie = folder.appendingPathComponent("a.mov")
            try await writeMovie(to: movie, shade: 10)
            let expected = try await everyFrame(of: movie)
            let shuffled = (0..<Self.count).map { $0 * 7 % Self.count } + [3, 3, 19, 0, 12, 11]
            for order in [Array((0..<Self.count).reversed()), shuffled] {
                let frames = MovieFrames()
                for index in order {
                    #expect(pixels(frames.picture(at: index, ofMovieAt: movie.path, key: "a")) == expected[index])
                }
                #expect(frames.usage.readers <= 2)
            }
            // A preview at the beginning leaves the reader of a viewer half way where it is.
            let frames = MovieFrames()
            for index in 0..<10 { _ = frames.picture(at: index, ofMovieAt: movie.path, key: "a") }
            #expect(pixels(frames.picture(at: 0, ofMovieAt: movie.path, key: "a")) == expected[0])
            #expect(frames.usage.decoded == 11)
            #expect(pixels(frames.picture(at: 10, ofMovieAt: movie.path, key: "a")) == expected[10])
            #expect(frames.usage.decoded == 12)
        }
    }

    @Test func aMovieReplacedAtItsPathIsReadAnew() async throws {
        try await withFolder { folder in
            let movie = folder.appendingPathComponent("a.mov"), other = folder.appendingPathComponent("b.mov")
            try await writeMovie(to: movie, shade: 10)
            try await writeMovie(to: other, shade: 70)
            let first = try await everyFrame(of: movie), second = try await everyFrame(of: other)
            let frames = MovieFrames()
            #expect(pixels(frames.picture(at: 4, ofMovieAt: movie.path, key: "before")) == first[4])
            try FileManager.default.removeItem(at: movie)
            try FileManager.default.moveItem(at: other, to: movie)
            #expect(pixels(frames.picture(at: 5, ofMovieAt: movie.path, key: "after")) == second[5])
            #expect(second[5] != first[5])
        }
    }

    @Test func anIdleReaderIsLetGo() async throws {
        try await withFolder { folder in
            let movie = folder.appendingPathComponent("a.mov")
            try await writeMovie(to: movie, shade: 10)
            let frames = MovieFrames(idleTime: .milliseconds(50))
            #expect(frames.picture(at: 0, ofMovieAt: movie.path, key: "a") != nil)
            for _ in 0..<200 where frames.usage.readers > 0 { try await Task.sleep(for: .milliseconds(25)) }
            #expect(frames.usage.readers == 0)
        }
    }

    /// Whether this process has the file at `path` open.
    private func holdsOpen(_ path: String) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? []).compactMap(Int32.init).contains { descriptor in
            var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            return fcntl(descriptor, F_GETPATH, &name) == 0 && name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }.hasSuffix(path)
        }
    }

    @Test func aPurgeClosesTheMovieAndTheNextFrameIsStillItsOwn() async throws {
        try await withFolder { folder in
            let movie = folder.appendingPathComponent("a.mov")
            try await writeMovie(to: movie, shade: 10)
            let expected = try await everyFrame(of: movie)
            let frames = MovieFrames(idleTime: .seconds(600))
            #expect(pixels(frames.picture(at: 3, ofMovieAt: movie.path, key: "a")) == expected[3])
            let name = folder.lastPathComponent + "/a.mov"
            #expect(frames.usage.readers == 1 && holdsOpen(name))
            frames.purge()
            #expect(frames.usage.readers == 0)
            for _ in 0..<80 where holdsOpen(name) { try await Task.sleep(for: .milliseconds(25)) }
            #expect(!holdsOpen(name))
            #expect(pixels(frames.picture(at: 4, ofMovieAt: movie.path, key: "a")) == expected[4])
        }
    }
}
