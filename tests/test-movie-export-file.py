#!/usr/bin/env python3
"""The movie file QuicktimeExport writes, decoded again.

A movie has one size, that of its first frame. A series with images of several
sizes gives frames of several sizes, which the writer stretched to the first
one's: a circle came out as an ellipse. They keep their proportions, with black
bars.

Its container is the one of its extension: an .mp4 was a QuickTime file.

QuicktimeExport.swift is compiled as it stands (quicktime_export_probe.py) and
writes a frame of 800 x 960 and one of 960 x 800, each with a disc of 300
pixels, in both codecs; the discs are measured in the decoded frames, and the
brand of the file is read.

    python3 tests/test-movie-export-file.py [<git revision>]
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the compiler
import shutil
import subprocess
import sys
import tempfile

import quicktime_export_probe

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

MAIN = r'''
import AppKit
import AVFoundation

/// The frames of the movie: a grey one with a white disc of 300 pixels in its centre.
final class Frames: NSObject {
    let sizes: [NSSize]
    init(_ sizes: [NSSize]) { self.sizes = sizes }
    @objc(imageForFrame:maxFrame:) func image(_ frame: NSNumber, _ count: NSNumber) -> NSImage {
        let size = sizes[frame.intValue]
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(calibratedWhite: 0.3, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: size.width / 2 - 150, y: size.height / 2 - 150, width: 300, height: 300)).fill()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}

/// Each decoded frame: its size and that of its disc.
func decoded(_ url: URL) async throws -> [(frame: [Int], disc: [Int])] {
    let asset = AVURLAsset(url: url)
    let reader = try AVAssetReader(asset: asset)
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    reader.startReading()
    var frames: [(frame: [Int], disc: [Int])] = []
    while let sample = output.copyNextSampleBuffer() {
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        var columns = Set<Int>(), rows = Set<Int>()
        for y in 0..<height { for x in 0..<width where base[y * row + x * 4 + 1] > 165 { columns.insert(x); rows.insert(y) } }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        frames.append(([width, height], [(columns.max() ?? 0) - (columns.min() ?? 0) + 1, (rows.max() ?? 0) - (rows.min() ?? 0) + 1]))
    }
    return frames
}

@main @MainActor struct Probe {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message); failed = true } }

    static func write(_ codec: AVVideoCodecType, _ sizes: [NSSize], as name: String) -> URL {
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name)
        let export = QuicktimeExport(), frames = Frames(sizes)
        PreferencesSource.process.preferences.set(codec.rawValue, for: ApplicationPreferences.selectedMenuAVFoundationExport)
        export.show(frames, #selector(Frames.image(_:_:)), sizes.count)
        export.exportFrameRate = 5
        check(export.writeMovie(result: NSApplication.ModalResponse.OK.rawValue, produceFiles: true, draft: url), "\(name) is not written")
        return url
    }

    static func main() async throws {
        let sizes = [NSSize(width: 800, height: 960), NSSize(width: 960, height: 800)]
        for (codec, name, brand) in [(AVVideoCodecType.h264, "sizes.mp4", "ftypmp4"), (.jpeg, "sizes.mov", "ftypqt")] {
            let movie = write(codec, sizes, as: name)
            let type = String(decoding: try Data(contentsOf: movie).dropFirst(4).prefix(8), as: UTF8.self)
            check(type.hasPrefix(brand), "\(name): the file is \(type), not \(brand)")
            let frames = try await decoded(movie)
            check(frames.count == 2 && frames.allSatisfy { $0.frame == [800, 960] }, "\(name): the frames are \(frames.map(\.frame))")
            // The second one fits the width: 960 pixels in 800.
            for (frame, diameter) in zip(frames, [300, 250]) {
                check(frame.disc.allSatisfy { abs($0 - diameter) <= 2 }, "\(name): a disc of \(diameter) pixels is \(frame.disc)")
            }
        }
        if failed { exit(1) }
    }
}

extension QuicktimeExport {
    /// What -initWithSelector::: sets, without the nib.
    func show(_ frames: NSObject, _ image: Selector, _ count: Int) { object = frames; selector = image; numberOfFrames = count }
}
'''

with tempfile.TemporaryDirectory(prefix='isix-movie-file-') as folder:
    probe = quicktime_export_probe.build(folder, MAIN, sys.argv[1] if len(sys.argv) > 1 else None)
    run = subprocess.run([str(probe), folder], capture_output=True, text=True, timeout=120)
    print(run.stdout, end='')
    if run.returncode:
        sys.exit(run.stderr[-1500:] or 1)
print('PASS: the frames of a movie keep their proportions in both codecs, in the container of the file\'s extension')
