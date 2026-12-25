#!/usr/bin/env python3
"""A plugin that measures a ROI leaves its label as it was.

-computeROI: gives back the statistics and also writes on the ROI its median and,
on an image with a Real World Value Mapping, all the mapped values; the label
reads both at every draw. The plugin API measured with it, so that a curve over
the time points of a 4D series left in the label the median of the last one,
beside the mean and the range of the image shown.

The adapter's measure, DCMPix.measured and computeROI are compiled as they stand
over doubles of the image and the ROI, with IsiXROI. Checked, with and without a
mapping, and for a ROI that covers no pixel:

* the values a plugin gets, on the ROI's image and on another, are those of
  computeROI;
* the median, the mapped values and the label of the ROI do not change;
* computeROI goes on writing them, as the plugins of the former SDK expect.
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


def extract(name, pattern):
    found = re.search(pattern, (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8'), re.S | re.M)
    if not found:
        raise SystemExit(f'FAIL: {name} no longer has {pattern!r}; this test needs a new look')
    return found.group(0)


PROGRAM = r'''
import Foundation
import IsiXROI

struct QuantitativeStatistics: Equatable { var mean, total, deviation, minimum, maximum, median: Double; var skewness = 0.0, kurtosis = 0.0 }
enum IsiXROIKind { case rectangle, oval, polygon, brush, line, polyline, other, pencil }
struct IsiXROIStatistics: Equatable {
    var mean, standardDeviation, minimum, maximum, sum: Double, area: Double?, length: Double?
}
final class MyPoint: NSObject { let point = NSPoint.zero }
final class ROI: NSObject {
    let type = IsiXROIKind.oval, points: NSMutableArray? = nil, hasPhysicalScale = true
    var median = 0.0, quantitativeResult: QuantitativeStatistics?
    func roiArea() -> Float { 2 }
    func mesureLength(_ pixels: UnsafeMutablePointer<Float>?) -> Float { 0 }
    func mesureLength(_ pixels: UnsafeMutablePointer<Float>?, pointA: NSPoint, pointB: NSPoint) -> Float { 0 }
    var label: String { quantitativeResult.map { "\($0.mean) \($0.median)" } ?? "\(median)" }
}
func roiMessages(_ roi: ROI?) -> ROI? { roi }
enum ViewerPreferences { case roiComputesSkewnessAndKurtosis }
struct PreferencesSource {
    struct Preferences { subscript(_ key: ViewerPreferences) -> Bool { false } }
    static let process = PreferencesSource()
    let preferences = Preferences()
}
final class DCMPix {
    let samples: [Float], mapped: QuantitativeStatistics?
    init(_ samples: [Float], mapped: QuantitativeStatistics? = nil) { self.samples = samples; self.mapped = mapped }
    func quantitativeStatistics(for roi: ROI?, higherMoments: Bool = false) -> QuantitativeStatistics? { mapped }
    func getROIValue(_ count: UnsafeMutablePointer<Int>?, _ roi: ROI?, _ locations: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?) -> UnsafeMutablePointer<Float>! {
        count?.pointee = samples.count
        guard !samples.isEmpty, let values = malloc(samples.count * 4)?.assumingMemoryBound(to: Float.self) else { return nil }
        values.update(from: samples, count: samples.count)
        return values
    }
@@COMPUTE@@
}
@@MEASURED@@
enum Adapter {
    static func kind(of kind: IsiXROIKind) -> IsiXROIKind { kind }
@@MEASURE@@
}

var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }
let mapping = { (value: Double) in QuantitativeStatistics(mean: value + 0.1, total: value * 3, deviation: 0.3, minimum: value - 1, maximum: value + 1, median: value) }
for (what, shown, other) in [("pixels", DCMPix([38, 40, 42]), DCMPix([170, 180, 200, 210])),
                             ("mapped", DCMPix([1], mapped: mapping(40)), DCMPix([1], mapped: mapping(180))),
                             ("mapped on one phase", DCMPix([38, 40, 42]), DCMPix([1], mapped: mapping(180))),
                             ("no pixel", DCMPix([38, 40, 42]), DCMPix([]))] {
    let roi = ROI()
    func computed(_ pix: DCMPix, on roi: ROI) -> [Double] {
        var mean: Float = 0, total: Float = 0, deviation: Float = 0, low: Float = 0, high: Float = 0
        pix.computeROI(roi, &mean, &total, &deviation, &low, &high, nil, nil)
        return [mean, deviation, low, high, total].map(Double.init)
    }
    _ = computed(shown, on: roi)
    let label = roi.label, median = roi.median, result = roi.quantitativeResult
    check(median == 40 && (result != nil) == (shown.mapped != nil), "\(what): computeROI no longer writes on the ROI")
    for pix in [shown, other] {
        let s = Adapter.measure(roi, on: pix)
        check([s.mean, s.standardDeviation, s.minimum, s.maximum, s.sum] == computed(pix, on: ROI()), "\(what): the plugin gets \(s)")
        check(s.area == 200 && s.length == nil, "\(what): the area is \(String(describing: s.area))")
        check(roi.median == median && roi.quantitativeResult == result && roi.label == label, "\(what): the label went from \(label) to \(roi.label)")
    }
}
if failures > 0 { exit(1) }
print("ok: a plugin gets the statistics of computeROI on any image, and the ROI keeps the median and the values of its label")
'''

compute = extract('DCMPix+ROIMeasure.swift', r'^    public dynamic func computeROI\([^{]*_ kurtosis: UnsafeMutablePointer<Float>\?\) \{\n.*?^    \}\n')
measured = extract('DCMPix+ROIMeasure.swift', r'^extension DCMPix \{\n    /// The values the file maps the pixels to.*?^\}\n')
measure = extract('IsiXViewerAdapter.swift', r'^    private static func measure\(_ roi: ROI, on pix: DCMPix\).*?^    \}\n').replace('private static', 'static', 1)
with tempfile.TemporaryDirectory(prefix='isix-roi-statistics-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(PROGRAM.replace('@@COMPUTE@@', compute.replace('public dynamic ', ''))
                                     .replace('@@MEASURED@@', measured).replace('@@MEASURE@@', measure))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(work / 'main.swift'),
                            *isix_modules.module_flags('IsiXROI', work / 'modules'), '-o', str(work / 'probe')],
                           capture_output=True, text=True, timeout=900)
    if built.returncode:
        raise SystemExit('FAIL: the measurement does not compile over its doubles\n' + built.stderr[-6000:])
    ran = subprocess.run([str(work / 'probe')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(ran.stdout)
    sys.stderr.write(ran.stderr)
    sys.exit(ran.returncode)
