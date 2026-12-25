#!/usr/bin/env python3
"""Fit a synthetic multi-echo T2 phantom with the native arm64 T2 Fit Map."""
from pathlib import Path
import math
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = root / 'Horos/Sources/T2FitMap.swift'
pilot = root / 'Plugins/Pilots/T2FitMap/Sources/T2Fit.swift'
mapping = root / 'Modules/IsiXImaging/Sources/BufferOperations/T2FitMapping.swift'
if not source.is_file():
    raise SystemExit('FAIL: Horos/Sources/T2FitMap.swift is missing')

code = r'''
import Foundation

func close(_ a: Double, _ b: Double, _ e: Double = 0.05) {
    precondition(a.isFinite && b.isFinite && abs(a - b) < e, "\(a) != \(b)")
}

precondition(T2FitMap.version == "1.0")
precondition(T2FitMap.abi == "arm64-native")
precondition(T2FitMap.menuTitle == "T2 Fit Map")
precondition(T2FitMap.legacyVersion == "1.3")
precondition(T2FitMap.legacyPrincipalClass == "MappingT2FitFilter")
precondition(T2FitMap.sourceRevision == "6b4036242ca4f821679bcd83942a4b842d7ffb2c")

let tes = [10.0, 20.0, 40.0, 80.0]
func signal(t2: Double, te: Double, s0: Double = 1000) -> Double {
    s0 * exp(-te / t2)
}

let pixel = T2FitMap.fitPixel(echoes: tes.map {
    T2FitMap.Echo(teMilliseconds: $0, signal: signal(t2: 80, te: $0))
})!
close(pixel.t2Milliseconds, 80)
close(pixel.protonDensity, 1000, 1)

let few = T2FitMap.fitSeries(
    signals: [[100, 50]],
    echoTimesMilliseconds: [10],
    width: 1, height: 1)
precondition(few.code == T2FitMap.ErrorCode.tooFewEchoes.rawValue)
precondition(few.reason.contains("echo"))

let missing = T2FitMap.fitSeries(
    signals: [[100, 50], [80, 40]],
    echoTimesMilliseconds: [10, 0],
    width: 1, height: 1)
precondition(missing.code == T2FitMap.ErrorCode.missingEchoTimes.rawValue)
precondition(missing.reason.contains("TE") || missing.reason.contains("echo time"))

let rising = T2FitMap.fitPixel(echoes: [
    T2FitMap.Echo(teMilliseconds: 10, signal: 10),
    T2FitMap.Echo(teMilliseconds: 40, signal: 40),
    T2FitMap.Echo(teMilliseconds: 80, signal: 80)
])!
precondition(rising.t2Milliseconds == 0)

let width = 8, height = 8
let truths: [Double] = [40, 80, 120, 200]
var frames: [[Float]] = tes.map { _ in [Float](repeating: 0, count: width * height) }
for y in 0..<height {
    for x in 0..<width {
        let t2 = truths[(y < 4 ? 0 : 2) + (x < 4 ? 0 : 1)]
        for (echo, te) in tes.enumerated() {
            frames[echo][y * width + x] = Float(signal(t2: t2, te: te))
        }
    }
}
let map = T2FitMap.fitSeries(
    signals: frames, echoTimesMilliseconds: tes, width: width, height: height)
precondition(map.code == 0, map.reason)
precondition(map.t2Milliseconds.count == width * height)
for y in 0..<height {
    for x in 0..<width {
        let expected = truths[(y < 4 ? 0 : 2) + (x < 4 ? 0 : 1)]
        close(Double(map.t2Milliseconds[y * width + x]), expected, 0.2)
    }
}
precondition(map.validCount == width * height)

let groups = T2FitMap.groupEchoSequences(origins: [
    (0, 0, 0), (0, 0, 5), (0, 0, 10),
    (0, 0, 0), (0, 0, 5), (0, 0, 10)
])
precondition(groups == [[0, 3], [1, 4], [2, 5]])
for positions in [[0.0, 5], [0, 0, 5], [0, 5, 0, 5]] {
    let native = T2FitMap.groupEchoSequences(origins: positions.map { (0, 0, $0) })
    let pilot = T2Fit.locations(sliceCount: positions.count, phaseCount: 1) { slice, _ in (0, 0, positions[slice]) }
    let expected = [0.0, 5.0].map { z in positions.indices.filter { positions[$0] == z } }
    precondition(native == expected && pilot.map { $0.map(\.slice) } == expected)
}
let aligned = T2Fit.locations(sliceCount: 2, phaseCount: 2) { slice, _ in (0, 0, Double(slice)) }
precondition(aligned.map { $0.map(\.phase) } == [[0, 1], [0, 1]])
let shifted = T2Fit.locations(sliceCount: 2, phaseCount: 2) { slice, phase in (0, 0, Double(slice + phase)) }
precondition(shifted.isEmpty)

// Supply the viewer's real grouping and per-slice fit with one pixel per image.
func viewerMap(_ z: [Double], _ times: [Double], _ signals: [Float]) -> T2FitMapping.Outcome {
    let groups = T2FitMapping.groups(origins: z.map { SIMD3(0, 0, $0) })
    return T2FitMapping.map(groups: groups, size: (width: 1, height: 1), echo: { coordinate in
        let i = coordinate.slice
        return .init(width: 1, height: 1, echoTimeMilliseconds: Float(times[i]), samples: [signals[i]])
    }, fit: { frames, times, width, height in
        let result = T2FitMap.fitSeries(signals: frames, echoTimesMilliseconds: times, width: width, height: height)
        return .init(code: result.code, reason: result.reason, t2Milliseconds: result.t2Milliseconds)
    })
}
let incomplete = T2FitMapping.Outcome.refused(code: few.code, reason: few.reason)
precondition(viewerMap([0, 0, 5], [10, 30, 30], [1000, 500, 50]) == incomplete)
precondition(viewerMap([0, 5], [10, 30], [1000, 500]) == incomplete)
precondition(viewerMap([0, 0, 5, 5], [10, 30, 10, 10], [1000, 500, 100, 50]) ==
             .refused(code: missing.code, reason: missing.reason))
guard case let .mapped(volume, _, _, templates) = viewerMap([0, 0, 5, 5], [10, 30, 10, 30], [1000, 500, 100, 50])
    else { fatalError("complete stack refused") }
precondition(templates.map(\.slice) == [0, 2] && volume.count == 2)
for value in volume { close(Double(value), 28.8539, 0.001) }

let filter = T2FitMapFilter()
precondition(filter.prepareFilter(nil) == 0)
precondition(filter.filterImage("T2 Fit Map") == T2FitMap.ErrorCode.emptySeries.rawValue)
precondition(filter.lastReason.contains("viewer") || filter.lastReason.contains("phantom"))
precondition(filter.lastCode == T2FitMap.ErrorCode.emptySeries.rawValue)

// A viewer whose series has no map: the filter keeps the code and the reason. A viewer that can
// tell the user why is asked to, once, with what it answered, and the filter answers 0, so that
// the host does not add the alert of a failed plugin; one that cannot leaves the code to the host.
class SilentViewer: NSObject, T2FitMapViewerProcessing {
    func t2FitMapProcessCurrentSeries() -> NSDictionary {
        ["code": NSNumber(value: T2FitMap.ErrorCode.tooFewEchoes.rawValue), "reason": "T2 Fit Map needs at least two echoes.", "t2Milliseconds": [Float]()]
    }
}
final class Telling: NSObject {
    var told: [(Int, String)] = []
    @objc(explainCode:reason:) func explain(code: NSNumber, reason: String) { told.append((code.intValue, reason)) }
}
final class MappingViewer: SilentViewer {
    override func t2FitMapProcessCurrentSeries() -> NSDictionary { ["code": NSNumber(value: 0), "reason": "", "t2Milliseconds": [Float(1), 2]] }
}
let ordinary = T2FitMapFilter()
precondition(ordinary.refusalNotice == nil, "a notice is found where the application is not")
let telling = Telling()
ordinary.refusalNotice = telling
precondition(ordinary.prepareFilter(SilentViewer()) == 0)
precondition(ordinary.filterImage("T2 Fit Map") == 0, "a refusal that was explained is left to the alert of a failed plugin")
precondition(telling.told.count == 1 && telling.told[0].0 == T2FitMap.ErrorCode.tooFewEchoes.rawValue && telling.told[0].1.contains("two echoes"))
precondition(ordinary.lastCode == T2FitMap.ErrorCode.tooFewEchoes.rawValue && ordinary.lastReason.contains("two echoes") && ordinary.lastMap.isEmpty)
ordinary.refusalNotice = nil
precondition(ordinary.filterImage("T2 Fit Map") == T2FitMap.ErrorCode.tooFewEchoes.rawValue, "without a notice the code is no longer handed to the host")
ordinary.refusalNotice = telling
precondition(ordinary.prepareFilter(MappingViewer()) == 0)
precondition(ordinary.filterImage("T2 Fit Map") == 0 && telling.told.count == 1 && ordinary.lastCode == 0 && ordinary.lastMap == [1, 2], "a series that was mapped is explained")

filter.prepare(signals: frames, echoTimesMilliseconds: tes, width: width, height: height)
precondition(filter.filterImage("T2 Fit Map") == 0)
precondition(filter.lastCode == 0)
precondition(filter.lastMap.count == width * height)
close(Double(filter.lastMap[0]), 40, 0.2)
close(Double(filter.lastMap[7]), 80, 0.2)

for times in [[10.0, 10.0], [10, .infinity], [10, 10, 0, -1, .nan, .infinity]] {
    let signals = times.map { _ in [Float(1000)] }
    filter.prepare(signals: signals, echoTimesMilliseconds: times, width: 1, height: 1)
    precondition(filter.filterImage(nil) == missing.code && filter.lastCode == missing.code)
    precondition(filter.lastMap.isEmpty && filter.lastReason == missing.reason)
    do {
        _ = try T2Fit.map(echoes: signals, echoTimes: times, width: 1, height: 1)
        fatalError("pilot accepted a single usable echo time")
    } catch let error as T2Fit.Failure {
        precondition(error.reason == missing.reason)
    }
}
for times in [[10.0, 10, 30], [10, 10, 30, .infinity, .nan, -1, 0]] {
    let signals = Array([[Float(1000)], [950], [500], [45], [42], [50], [60]].prefix(times.count))
    filter.prepare(signals: signals, echoTimesMilliseconds: times, width: 1, height: 1)
    precondition(filter.filterImage(nil) == 0 && filter.lastMap.count == 1)
    close(Double(filter.lastMap[0]), 29.96252, 0.001)
    let pilot = try T2Fit.map(echoes: signals, echoTimes: times, width: 1, height: 1)
    precondition(pilot == filter.lastMap)
}

print("PASS: native T2 Fit Map 1.0 recovers phantom compartments and diagnoses missing series")
'''

with tempfile.TemporaryDirectory(prefix='horos-t2-fit-map-') as directory:
    path = Path(directory)
    (path / 'main.swift').write_text(code)
    subprocess.run([
        'xcrun', 'swiftc', str(source), str(mapping), str(pilot), str(path / 'main.swift'),
        '-o', str(path / 'test')
    ], check=True)
    subprocess.run([str(path / 'test')], check=True)
