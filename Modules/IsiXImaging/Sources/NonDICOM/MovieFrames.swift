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

/// The frames of the movies a database holds as one image a frame.
///
/// Each image asks for its own frame, and a movie is decoded only forwards: with
/// a reader made for each image, a series decoded the movie from its beginning
/// once a frame. A reader is kept here where it stopped, and the next frame is
/// read from there. A frame behind every kept reader of its file starts another.
///
/// Frames are counted as the import counts them, one a sample of the track, and
/// not found by their time: a movie of variable rate has no fixed relation
/// between the two.
///
/// @unchecked Sendable: `readers`, `sweeping` and `decoded` are read and written
/// only under `gate`. A reader is out of `readers` while a thread uses it.
public final class MovieFrames: @unchecked Sendable {
    /// A frame as 32-bit ARGB, `bytesPerRow` apart, as AVFoundation decoded it.
    public struct Picture: Sendable {
        public let width: Int
        public let height: Int
        public let bytesPerRow: Int
        public let bytes: Data
    }

    /// A reader somewhere in a movie, with the frame it was last asked for.
    private final class Reader {
        private let reader: AVAssetReader
        private let output: AVAssetReaderTrackOutput
        /// The frame the next sample is.
        private var next = 0
        private var last: (index: Int, picture: Picture?)?

        init?(path: String) {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            let videoTracks = LoadedTracks()
            let loaded = DispatchSemaphore(value: 0)
            asset.loadTracks(withMediaType: .video) { tracks, error in
                if error == nil { videoTracks.tracks = tracks ?? [] }
                loaded.signal()
            }
            loaded.wait()
            guard let track = videoTracks.tracks.first, let reader = try? AVAssetReader(asset: asset) else { return nil }
            self.reader = reader
            output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB])
            reader.add(output)
            reader.startReading()
        }

        deinit {
            if reader.status == .reading { reader.cancelReading() }
        }

        /// Whether frame `index` is the last one asked for or still ahead.
        func reaches(_ index: Int) -> Bool { index >= next || index == last?.index }

        /// The samples to decode for frame `index`, one it reaches.
        func distance(to index: Int) -> Int { index == last?.index ? 0 : index - next + 1 }

        /// Whether the movie goes on: at its end the reader has nothing more to give.
        var goesOn: Bool { reader.status == .reading }

        /// Frame `index`, or nil past the end or where it does not decode, and the samples decoded for it.
        func picture(at index: Int) -> (picture: Picture?, decoded: Int) {
            if let last, last.index == index { return (last.picture, 0) }
            var picture: Picture?
            var decoded = 0
            while next <= index && reader.status == .reading {
                let sample = output.copyNextSampleBuffer()
                if let sample {
                    decoded += 1
                    if next == index { picture = Self.picture(of: sample) }
                    CMSampleBufferInvalidate(sample)
                }
                next += 1
            }
            last = (index, picture)
            return (picture, decoded)
        }

        private static func picture(of sample: CMSampleBuffer) -> Picture? {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { return nil }
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
            let height = CVPixelBufferGetHeight(pixels), bytesPerRow = CVPixelBufferGetBytesPerRow(pixels)
            return Picture(width: CVPixelBufferGetWidth(pixels), height: height, bytesPerRow: bytesPerRow,
                           bytes: Data(bytes: base, count: height * bytesPerRow))
        }
    }

    /// The tracks the asset's callback gives, read once the semaphore it signals is
    /// passed: the wait orders the write before the read.
    private final class LoadedTracks: @unchecked Sendable {
        var tracks: [AVAssetTrack] = []
    }

    public static let shared = MovieFrames()

    /// Two, so that a preview of a movie does not take its reader from the viewer that loads it.
    private static let limit = 2

    private let gate = NSLock()
    private var readers: [(key: String, reader: Reader, used: ContinuousClock.Instant)] = []
    private var sweeping = false
    private var decoded = 0
    private let idleTime: Duration
    private let sweeper = DispatchQueue(label: "Movie readers", qos: .utility)

    /// A reader not used for `idleTime` is let go: it keeps its file open, which would hold a disk to be ejected.
    init(idleTime: Duration = .seconds(5)) {
        self.idleTime = idleTime
    }

    /// The samples decoded and the readers kept so far.
    var usage: (decoded: Int, readers: Int) { gate.withLock { (decoded, readers.count) } }

    /// Frame `index` of the movie at `path`; nil when it has no such frame or it
    /// does not decode. `key` names the contents of the file as they are now, so
    /// that a file replaced at the same path is read anew.
    public func picture(at index: Int, ofMovieAt path: String, key: String) -> Picture? {
        guard index >= 0, let reader = take(key, reaching: index) ?? Reader(path: path) else { return nil }
        let (picture, samples) = reader.picture(at: index)
        keep(reader, key: key, samples: samples)
        return picture
    }

    /// Lets every idle reader go, with the files they hold open: a disk is about to be ejected.
    public func purge() {
        gate.withLock { readers.removeAll() }
    }

    /// The kept reader of `key` nearest to frame `index`, which is then the caller's alone.
    private func take(_ key: String, reaching index: Int) -> Reader? {
        gate.withLock {
            let near = readers.indices.filter { readers[$0].key == key && readers[$0].reader.reaches(index) }
                .min { readers[$0].reader.distance(to: index) < readers[$1].reader.distance(to: index) }
            return near.map { readers.remove(at: $0).reader }
        }
    }

    private func keep(_ reader: Reader, key: String, samples: Int) {
        gate.withLock {
            decoded += samples
            guard reader.goesOn else { return }
            readers.append((key, reader, .now))
            if readers.count > Self.limit { readers.removeFirst() }
            sweepLater()
        }
    }

    /// Lets the idle readers go once they are; under `gate`.
    private func sweepLater() {
        guard !sweeping, !readers.isEmpty else { return }
        sweeping = true
        let seconds = Double(idleTime.components.seconds) + Double(idleTime.components.attoseconds) / 1e18
        sweeper.asyncAfter(deadline: .now() + seconds) { [self] in
            gate.withLock {
                sweeping = false
                let now = ContinuousClock.now
                readers.removeAll { now - $0.used >= idleTime }
                sweepLater()
            }
        }
    }
}
