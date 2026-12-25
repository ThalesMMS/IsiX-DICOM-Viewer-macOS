#!/usr/bin/env python3
"""A plugin is not given, as a volume, slices nobody acquired.

A slice whose file is truncated or cannot be read is a plane of zeros, water in
a CT, and one inserted by Fill Spacing Gaps holds the lowest value of the
series. The viewer says so over the image; the plugin API gave both as any other
slice, and a segmentation ran through them and was saved.

The adapter's borrow, which volume(phase:) and volumeStatistics(ofLabel:) read
through, its volumeStatistics(of:) and the check they share are compiled as they
stand over doubles of the viewer and its images. Checked:

* a series read whole is lent, and its ROIs are measured, as before;
* a truncated slice, one whose file was refused and an inserted one are refused,
  with the numbers the viewer shows, also in a flipped series, and the text says
  which were inserted and not acquired;
* a slice says that it lacks pixels only once read: it is read first;
* a ROI on a slice without pixels is refused, one on another slice of the same
  series is measured;
* the lung nodules plugin passes the reason on.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import isix_modules  # noqa: E402

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


def extract(path, pattern):
    found = re.search(pattern, (ROOT / path).read_text(encoding='utf-8'), re.S | re.M)
    if not found:
        raise SystemExit(f'FAIL: {path} no longer has {pattern!r}; this test needs a new look')
    return found.group(0)


ADAPTER = 'Horos/Sources/IsiXViewerAdapter.swift'
adapter = ''.join(extract(ADAPTER, pattern) for pattern in (
    r'^    private func requirePixels\(.*?^    \}\n',
    r'^    private func borrow\(.*?^    \}\n',
    r'^    func volumeStatistics\(of ids: .*?^    \}\n')).replace('private func', 'func')
structs = ''.join(extract(ADAPTER, pattern) for pattern in (
    r'^private struct BorrowedPhase \{\n.*?^\}\n', r'^private struct PhaseValues: .*?^\}\n')).replace('private struct', 'struct')
lacks = extract('Horos/Sources/WADOImageCache.swift', r'^    final var lacksPixels: Bool \{[^\n]*\}\n')
numbers = extract('Horos/Sources/ShownSliceNumber.swift', r'^@MainActor enum ShownSliceNumber \{\n.*\Z')
numbers = re.sub(r'    /// The Instance Number.*?^    \}\n', '', numbers, flags=re.S | re.M)
notice = extract('Horos/Sources/ViewerSpacingGapFill.swift', r'^    static var emptySliceNotice: String \{\n.*?^    \}\n')
lung = extract('Plugins/IsiXLungNodules/Sources/LungPlugin.swift', r'^ +switch error \{\n.*?^ +default: [^\n]*\n +\}\n')

PROGRAM = r'''
import Foundation
import IsiXImaging
import IsiXROI

enum IsiXPluginError: Error, Equatable {
    case hostFailure(String), invalidValue(String), invalidROI(String), phaseOutOfRange(Int), dimensionMismatch, unsupportedROIKind(IsiXROIKind), staleImage
}
enum IsiXROIKind { case rectangle, oval, polygon, brush, line }
struct IsiXROIID: Hashable { var slice: Int }
struct IsiXImageGeometry { var z: Double }
struct IsiXTaskProgress {}
struct IsiXVolume { static func sliceSpacing(of geometries: [IsiXImageGeometry]) -> Double { 2 } }
struct IsiXVolumeStatistics { var voxelCount: Int, mean: Double }
struct MaskJobProgress { init(_ progress: IsiXTaskProgress?) {}; func isCancelled() -> Bool { false }; func report(_ fraction: Double) {} }
enum SeriesBrowsing { static func shownNumber(ofViewImage index: Int, count: Int, flipped: Bool) -> Int { (flipped ? count - 1 - index : index) + 1 } }

final class DCMPix: NSObject {
    let pwidth = 2, pheight = 2, isRGB = false, pixelSpacingX = 1.0, pixelSpacingY = 1.0
    let value: Float, buffer: UnsafeMutablePointer<Float>
    var notAbleToLoadImage = false, missingPixelsReason: String!
    /// What the reading of the file finds, once it is read.
    var truncated = false, refused = false
    init(_ value: Float) { self.value = value; buffer = .allocate(capacity: 4); buffer.initialize(repeating: value, count: 4) }
    var fImage: UnsafeMutablePointer<Float>! {
        if truncated { missingPixelsReason = "20 of 32 bytes"; buffer.update(repeating: 0, count: 4) }
        if refused { notAbleToLoadImage = true; buffer.update(repeating: 0, count: 4) }
        return buffer
    }
    // The files map no pixel to another value; test-mapped-values-in-every-measure.py has those that do.
    let quantitativePlane: QuantitativeFrame? = nil
    struct Samples { let values: [Float], locations: [Float], quantitative: QuantitativeSamples? }
    func measuredSamples(_ roi: ROI, located: Bool) -> Samples {
        Samples(values: Array(UnsafeBufferPointer(start: fImage, count: 4)), locations: [0, 0, 1, 0, 0, 1, 1, 1], quantitative: nil)
    }
@@LACKS@@
}
final class ROI: NSObject { let type = IsiXROIKind.oval }
final class ImageView { var flippedData = false }
@MainActor final class ViewerController: NSObject {
    let list: NSMutableArray, view = ImageView()
    init(_ images: [DCMPix]) { list = NSMutableArray(array: images) }
    func pixList(_ phase: Int) -> NSMutableArray! { list }
    func volumeData(_ phase: Int) -> NSData! { nil }
    func imageView() -> ImageView! { view }
}
enum ViewerSpacingGapFill {
@@NOTICE@@
}
@@NUMBERS@@
@@STRUCTS@@
@MainActor final class Adapter {
    struct Located { let pix: DCMPix; let slice: Int; let phase: Int }
    let viewer: ViewerController
    init(_ viewer: ViewerController) { self.viewer = viewer }
    func openViewer() throws -> ViewerController { viewer }
    func phaseCount(_ viewer: ViewerController) -> Int { 1 }
    func token(of pix: DCMPix) -> UInt64 { 1 }
    static func geometry(of pix: DCMPix) -> IsiXImageGeometry { IsiXImageGeometry(z: 0) }
    static func kind(of kind: IsiXROIKind) -> IsiXROIKind { kind }
    func locate(slice: Int?, phase: Int?) throws -> Located { Located(pix: viewer.list[slice!] as! DCMPix, slice: slice!, phase: 0) }
    func find(_ id: IsiXROIID) throws -> (ROI, Int, Located) { (ROI(), 0, try locate(slice: id.slice, phase: 0)) }
    static func pluginStatistics(_ s: VoxelStatistics) -> IsiXVolumeStatistics { IsiXVolumeStatistics(voxelCount: s.count, mean: s.mean) }
@@ADAPTER@@
}
enum LungPipeline { enum Failure: Error { case noLungs, missingModels, invalidOutput } }
enum LungNetwork { enum Failure: Error { case memory } }
func lungMessage(_ error: any Error) throws {
@@LUNG@@
}

@main struct Harness {
    @MainActor static func main() async {
        var failures = 0
        func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }
        func series() -> [DCMPix] { (0..<10).map { DCMPix(Float($0) - 1000) } }
        func refusal(_ body: () async throws -> Void) async -> String? {
            do { try await body(); return nil } catch IsiXPluginError.hostFailure(let text) { return text } catch { return "\(error)" }
        }

        let whole = Adapter(ViewerController(series()))
        do {
            let lent = try whole.borrow(phase: 0, of: whole.viewer)
            check(lent.values.images.map { $0[3] } == (0..<10).map { Float($0) - 1000 }, "the values of a whole series changed")
            let measured = try await whole.volumeStatistics(of: [IsiXROIID(slice: 3), IsiXROIID(slice: 4)], progress: nil)
            check(measured.voxelCount == 8 && measured.mean == -996.5, "the ROIs of a whole series measure \(measured)")
        } catch { check(false, "a whole series was refused: \(error)") }

        var images = series()
        for i in [4, 5, 6] { images[i].truncated = true }
        images[8].refused = true
        let broken = Adapter(ViewerController(images))
        var text = await refusal { _ = try broken.borrow(phase: 0, of: broken.viewer) }
        check(text?.contains(": 5–7, 9.") == true && text?.contains("inserted") == false, "slices 5, 6, 7 and 9 cannot be read: \(text ?? "lent all the same")")
        broken.viewer.view.flippedData = true
        text = await refusal { _ = try broken.borrow(phase: 0, of: broken.viewer) }
        check(text?.contains(": 2, 4–6.") == true, "the numbers of a flipped series: \(text ?? "lent all the same")")
        broken.viewer.view.flippedData = false
        images = series(); images[4].truncated = true
        let one = Adapter(ViewerController(images))
        text = await refusal { _ = try await one.volumeStatistics(of: [IsiXROIID(slice: 3), IsiXROIID(slice: 4)], progress: nil) }
        check(text?.contains(": 5.") == true, "a ROI on a slice without pixels: \(text ?? "measured all the same")")
        text = await refusal { _ = try await one.volumeStatistics(of: [IsiXROIID(slice: 3)], progress: nil) }
        check(text == nil, "a ROI on a whole slice of the series was refused: \(text ?? "")")

        images = series(); images[2].missingPixelsReason = ViewerSpacingGapFill.emptySliceNotice
        let filled = Adapter(ViewerController(images))
        text = await refusal { _ = try filled.borrow(phase: 0, of: filled.viewer) }
        check(text?.contains("inserted") == true && text?.contains("not acquired: 3.") == true && text?.contains("could not be read") == false,
              "an inserted slice: \(text ?? "lent all the same")")
        images[7].truncated = true
        text = await refusal { _ = try filled.borrow(phase: 0, of: filled.viewer) }
        check(text?.contains("not acquired: 3.") == true && text?.contains("could not be read: 8.") == true, "an inserted slice and a truncated one: \(text ?? "lent all the same")")

        check(ShownSliceNumber.text((1...40).filter { $0 % 2 == 0 }) == "2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24…", "a long list: \(ShownSliceNumber.text((1...40).filter { $0 % 2 == 0 }))")
        let reason = await refusal { try lungMessage(IsiXPluginError.hostFailure("slices 5–7")) }
        check(reason == "slices 5–7", "the lung nodules plugin says \(reason ?? "nothing")")
        let other = await refusal { try lungMessage(CocoaError(.fileNoSuchFile)) }
        check(other?.hasPrefix("Segmentation failed") == true, "another failure of the lung nodules plugin says \(other ?? "nothing")")
        if failures > 0 { exit(1) }
        print("ok: slices without pixels, or inserted, are named and refused; a whole series is lent and measured as before")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='isix-missing-pixels-') as folder:
    work = Path(folder)
    program = PROGRAM
    for key, text in (('LACKS', lacks), ('NOTICE', notice), ('NUMBERS', numbers), ('STRUCTS', structs), ('ADAPTER', adapter), ('LUNG', lung)):
        program = program.replace(f'@@{key}@@', text)
    # The commits are told of before the volume is lent; not a matter of this test.
    program += '\n@MainActor enum ViewerWrittenImages { static func tell() {} }\n'
    (work / 'Harness.swift').write_text(program)
    flags = []
    for module in ('IsiXImaging', 'IsiXROI'):
        flags += [flag for flag in isix_modules.module_flags(module, work / 'modules') if flag not in flags]
    built = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '5', '-suppress-warnings', str(work / 'Harness.swift'),
                            *flags, '-o', str(work / 'harness')],
                           capture_output=True, text=True, timeout=900)
    if built.returncode:
        raise SystemExit('FAIL: the check does not compile over its doubles\n' + built.stderr[-6000:])
    ran = subprocess.run([str(work / 'harness')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(ran.stdout)
    sys.stderr.write(ran.stderr)
    sys.exit(ran.returncode)
