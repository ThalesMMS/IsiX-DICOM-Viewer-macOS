#!/usr/bin/env python3
"""Vessel Analysis and the Curved MPR's Path Assistant off the main thread.

The 2D viewer's 8th reconstruction, Vessel Analysis, is the curved MPR's
action (cprViewer:) with tag 11, as MIP is volume rendering's with tag 3: it
opens the series' Curved MPR, or turns the one open to it, with the Curved
Path tool, and the Path Assistant runs between the two points as soon as the
second one is marked. The Curved MPR opened as always does not run it on its
own. The Path Assistant (the window's button and Vessel Analysis alike) runs
the vessel tracer off the main thread, with a sheet that shows its progress
and cancels it; the former fly-through assistant traces an air-filled lumen
only, built when such a segment comes and not when the window opens.

CurvedMPRVesselTrace.swift is compiled with CurvedMPRPath.swift, the module
IsiXVolumeRendering and Nitrogen's N3 geometry, and run from the main actor:
- the trace of a vessel ends with its segment's nodes in patient space, from
  the first point to the second, and the main actor runs while it traces;
- a cancel, at once or half way, gives no path, and a trace started after
  it gives its own;
- a trace of a path edited meanwhile is given up, with no path and no
  notice, and the window may trace the new points; one that ends while an
  edit is open (a node pressed) waits for the edit's end, and is given then,
  or given up if the edit moved a node;
- an airway is traced by the former assistant;
- the branch of a mask is asked by a sheet: with it open at the end of the
  trace the main queue and the main actor go on, Open gives the branch chosen
  and Cancel none, and the window has no sheet by then; a window that closes
  answers it as Cancel, and the volume its answer needs is let go;
- a mask laid on slices whose positions were rounded in the file is taken, in
  both orders, with the volume at the interval the viewer gives the stack, and
  a point of the last slice is in the voxel of the last slice; a slice aside,
  other columns, a tilted stack and the other order are still refused;
- the volume is the data object's floats, refused when it holds fewer than
  the voxels;
- the notice: a stretch out of the lumen over 2 mm, a faint lumen, a segment
  without a path, memory short; nothing for a clean path.
CPRController.swift and ThreeDViewerLauncher.swift are read for the wiring:
the tag opens or turns the window to Vessel Analysis once the openings have
brought back the saved path, which it clears as an edit Cmd-Z undoes, with
the Curved Path tool; the usual command turns it back, each with its title;
an edit of the path gives a path held for it, or asks VesselAnalysisTrigger
and runs the assistant; the assistant starts the trace with what tells an
edited or open path, assembles the path and tells the stenosis tool; closing
the window cancels it and keeps the saved path when Vessel Analysis marked
none; no FlyAssistant is built at the window's opening. The sheet waits for
another the window shows, and a trace started after a cancel waits for it.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  (swiftc leaves folders in TMPDIR)
import isix_modules  # noqa: E402
import n3_geometry_harness  # noqa: E402

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []


def read(path):
    if revision:
        try:
            return subprocess.check_output(['git', '-C', str(root), 'show', revision + ':' + path],
                                           stderr=subprocess.DEVNULL).decode('utf-8')
        except subprocess.CalledProcessError:
            return ''
    full = root / path
    return full.read_text(encoding='utf-8') if full.exists() else ''


def code(text):
    """Without comments, so that what they recall is not taken for a call."""
    text = '\n'.join(line.split('//')[0] for line in text.split('\n'))
    return re.sub(r'/\*.*?\*/', '', text, flags=re.S)


def block(text, signature):
    at = text.find(signature)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening:index + 1]
    return ''


def check(condition, message):
    if not condition:
        failures.append(message)


STUBS = r'''
import Foundation

/// The CPRVolumeData the trace reads its shape from.
open class CPRVolumeData: NSObject {
    let size: (UInt, UInt, UInt), spacing: (CGFloat, CGFloat, CGFloat)
    init(size: (UInt, UInt, UInt), spacing: (CGFloat, CGFloat, CGFloat)) { self.size = size; self.spacing = spacing }
    @objc public var pixelsWide: UInt { size.0 }
    @objc public var pixelsHigh: UInt { size.1 }
    @objc public var pixelsDeep: UInt { size.2 }
    @objc public var pixelSpacingX: CGFloat { spacing.0 }
    @objc public var pixelSpacingY: CGFloat { spacing.1 }
    @objc public var pixelSpacingZ: CGFloat { spacing.2 }
}
'''

DRIVER = r'''
import AppKit
import IsiXImaging
import IsiXVolumeRendering

var failures: [String] = []
@MainActor func check(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }

/// Runs the main run loop, which serves the main actor, until `done` or the deadline.
@MainActor func spin(seconds: Double, until done: () -> Bool = { false }) {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
}

// A vessel of 1.5 mm of radius (400 HU) along z in fat (-80 HU), 0.5 mm
// voxels, with noise of +-20 HU; and an airway (-1000 HU) in soft tissue.
let (w, h, d) = (40, 40, 80)
var noise: UInt64 = 1
@MainActor func next() -> Float { noise = noise &* 6364136223846793005 &+ 1442695040888963407; return Float(noise >> 40) / Float(1 << 24) * 40 - 20 }
var vessel = [Float](repeating: 0, count: w * h * d), airway = vessel
for z in 0..<d { for y in 0..<h { for x in 0..<w {
    let r = ((Float(x) - 20) * (Float(x) - 20) + (Float(y) - 20) * (Float(y) - 20)).squareRoot() * 0.5
    vessel[(z * h + y) * w + x] = (r <= 1.5 ? 400 : -80) + next()
    airway[(z * h + y) * w + x] = r <= 2.5 ? -1000 : 40
} } }
@MainActor func volume(_ voxels: [Float]) -> VesselVolume {
    VesselVolume(copying: voxels, width: w, height: h, depth: d, spacing: SIMD3(repeating: 0.5))
}
// Patient space: a voxel at (i, j, k) lies at (i, j, k) * 0.5 + (10, -5, 3).
let patientToVolume = N3AffineTransformConcat(N3AffineTransformMakeTranslation(-10, 5, -3), N3AffineTransformMakeScale(2, 2, 2))
func patient(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> N3Vector { N3VectorMake(x * 0.5 + 10, y * 0.5 - 5, z * 0.5 + 3) }
let a = patient(20, 20, 10), b = patient(20, 20, 70)

// The trace of the vessel, from the main actor.
let trace = CurvedMPRVesselTrace()
var outcome: CurvedMPRVesselTrace.Outcome?
var ticked = false, tickedFirst = false
trace.start(nodes: [a, b], in: volume(vessel), patientToVolume: patientToVolume, window: nil) { result in
    outcome = result
    tickedFirst = ticked
}
check(trace.isRunning, "a trace is under way once started")
Task { @MainActor in ticked = true }
spin(seconds: 120) { outcome != nil }
check(outcome != nil, "the trace of the vessel gave no path")
check(tickedFirst, "the main actor did not run while the vessel was traced")
check(!trace.isRunning, "the trace is still under way after its path")
if let nodes = outcome?.segments.first ?? nil {
    check(N3VectorDistance(nodes.first!, a) < 0.01 && N3VectorDistance(nodes.last!, b) < 0.01,
          "the segment runs from \(nodes.first!) to \(nodes.last!), not from the first point to the second")
    check(nodes.allSatisfy { abs($0.x - 20) < 0.6 && abs($0.y - 5) < 0.6 }, "the segment leaves the vessel's axis")
    check(outcome?.lastSegment.count == nodes.count, "the last segment's nodes are not the centerline kept")
} else {
    check(false, "the vessel's segment has no nodes")
}

// Cancelled at once, then half way through a path of many segments: no path.
var cancelled = 0
trace.start(nodes: [a, b], in: volume(vessel), patientToVolume: patientToVolume, window: nil) { _ in cancelled += 1 }
trace.cancel()
check(!trace.isRunning, "a cancelled trace is still under way")
let many = (0..<24).map { $0 % 2 == 0 ? a : b }
trace.start(nodes: many, in: volume(vessel), patientToVolume: patientToVolume, window: nil) { _ in cancelled += 1 }
spin(seconds: 0.05)
trace.cancel()
var after: CurvedMPRVesselTrace.Outcome?
trace.start(nodes: [b, a], in: volume(vessel), patientToVolume: patientToVolume, window: nil) { after = $0 }
spin(seconds: 120) { after != nil }
spin(seconds: 0.5)
check(cancelled == 0, "a cancelled trace gave its path \(cancelled) times")
check(after != nil, "the trace started after a cancel gave no path")

// A grid with anisotropic spacing and decreasing patient z. Reject one
// wrong slice and a change in pixel size before reading the label volume.
let maskDimensions = SIMD3(13, 9, 17)
let maskOrigins = (0..<17).map { SIMD3(20.0, -10.0, 40 - 1.25 * Double($0)) }
let maskTransform = N3AffineTransformConcat(N3AffineTransformMakeTranslation(-20, 10, -40), N3AffineTransformMakeScale(2.5, 1.25, -0.8))
let maskColumn = SIMD3(0.4, 0, 0), maskRow = SIMD3(0, 0.8, 0)
let maskGrid = CurvedMPRVesselTrace.MaskGrid(dimensions: maskDimensions, origins: maskOrigins, column: maskColumn, row: maskRow, transform: maskTransform)
check(maskGrid != nil, "a regular decreasing stack was refused")
var shiftedOrigins = maskOrigins
shiftedOrigins[5].x += 0.5
check(CurvedMPRVesselTrace.MaskGrid(dimensions: maskDimensions, origins: shiftedOrigins, column: maskColumn, row: maskRow, transform: maskTransform) == nil,
      "one displaced mask slice was accepted")
check(CurvedMPRVesselTrace.MaskGrid(dimensions: maskDimensions, origins: maskOrigins, column: maskColumn * 2, row: maskRow, transform: maskTransform) == nil,
      "a wrong mask spacing was accepted")
// The window turned the stack after the mask was laid: its volume counts the slices from the other end.
let turnedTransform = N3AffineTransformConcat(N3AffineTransformMakeTranslation(-20, 10, -20), N3AffineTransformMakeScale(2.5, 1.25, 0.8))
let turnedGrid = CurvedMPRVesselTrace.MaskGrid(dimensions: maskDimensions, origins: maskOrigins, column: maskColumn, row: maskRow,
                                               transform: turnedTransform, turned: true)
check(turnedGrid != nil, "a mask laid before the window turned the stack was refused")
check(CurvedMPRVesselTrace.MaskGrid(dimensions: maskDimensions, origins: maskOrigins, column: maskColumn, row: maskRow, transform: turnedTransform) == nil,
      "a mask was laid on a volume in the other order")
if let maskGrid, let turnedGrid {
    let apart = turnedGrid.voxel(N3VectorMake(22.4, -6.8, 38.75)) - maskGrid.voxel(N3VectorMake(22.4, -6.8, 38.75))
    check((apart * apart).sum() < 1e-9 && N3VectorDistance(turnedGrid.patient(SIMD3(6, 4, 15)), maskGrid.patient(SIMD3(6, 4, 15))) < 0.0001,
          "a turned stack moves the voxels of the mask")
}
// Positions rounded in the file, of a CT with three decimals and of an oblique acquisition with two and
// three: the volume steps by the interval the viewer gives them, along the normal from the first slice.
for (tilt, step, count, scale) in [(0.0, 2.0 / 3, 450, 1000.0), (1.0, 1.0, 176, 1000.0), (1.0, 1.0, 176, 100.0)] {
    let (a, b) = (0.2 * tilt, -0.15 * tilt), label = "\(count) slices of \(step) mm rounded to 1/\(Int(scale)) mm"
    let row = SIMD3(cos(a), sin(a), 0), column = SIMD3(-sin(a) * cos(b), cos(a) * cos(b), sin(b)), normal = SIMD3(sin(a) * sin(b), -cos(a) * sin(b), cos(b))
    let origins = (0..<count).map { i -> SIMD3<Double> in
        let origin = SIMD3(-83.417, -101.293, -62.8561) + normal * (step * Double(i))
        return (origin * scale).rounded(.toNearestOrAwayFromZero) / scale
    }
    let orientation = [row.x, row.y, row.z, column.x, column.y, column.z, normal.x, normal.y, normal.z]
    let stack = SliceStackOrder(origins: origins.map { [$0.x, $0.y, $0.z] }, orientations: origins.map { _ in orientation })
    let apart = origins[2] - origins[1], measured = (apart * apart).sum().squareRoot(), interval = stack.volumeInterval(measured: measured)
    func patientToVolume(interval: Double) -> N3AffineTransform {
        var transform = N3AffineTransformIdentity
        (transform.m11, transform.m12, transform.m13) = (row.x * 0.5, row.y * 0.5, row.z * 0.5)
        (transform.m21, transform.m22, transform.m23) = (column.x * 0.5, column.y * 0.5, column.z * 0.5)
        (transform.m31, transform.m32, transform.m33) = (normal.x * interval, normal.y * interval, normal.z * interval)
        (transform.m41, transform.m42, transform.m43) = (origins[0].x, origins[0].y, origins[0].z)
        return N3AffineTransformInvert(transform)
    }
    func grid(_ origins: [SIMD3<Double>], column step: Double = 0.5, turned: Bool = false, interval: Double) -> CurvedMPRVesselTrace.MaskGrid? {
        CurvedMPRVesselTrace.MaskGrid(dimensions: SIMD3(64, 48, count), origins: origins, column: row * step, row: column * 0.5,
                                      transform: patientToVolume(interval: interval), turned: turned)
    }
    check(grid(origins, interval: measured) == nil, "\(label): the step of slices 1 and 2 is as good as the mean one, and shows nothing")
    let laid = grid(origins, interval: interval), turned = grid(origins.reversed(), turned: true, interval: interval)
    check(laid != nil && turned != nil, "\(label): the mask is refused")
    for (grid, slice, last) in [(laid, count - 1, origins[count - 1]), (turned, 0, origins[count - 1])] {
        let point = last + row * 10 + column * 6
        let voxel = grid?.voxel(N3VectorMake(point.x, point.y, point.z)).rounded(.toNearestOrAwayFromZero)
        check(voxel == SIMD3(20, 12, Double(slice)), "\(label): a point of the last slice is in the voxel \(String(describing: voxel))")
    }
    var moved = origins
    moved[count / 2] += row * 0.5
    check(grid(moved, interval: interval) == nil, "\(label): a slice 0.5 mm aside is accepted")
    check(grid(origins, column: 1, interval: interval) == nil, "\(label): columns twice as wide are accepted")
    check(grid(origins.enumerated().map { $0.element + row * (0.05 * Double($0.offset)) }, interval: interval) == nil, "\(label): a tilted stack is accepted")
    check(grid(origins.reversed(), interval: interval) == nil, "\(label): a stack in the other order is accepted")
}
if let maskGrid = turnedGrid {
    let seed = N3VectorMake(22.4, -6.8, 38.75)
    var mask = Data(count: 13 * 9 * 17)
    for z in 1...15 { mask[6 + 13 * (4 + 9 * z)] = 2 }
    var choices = [VesselMaskBranch]()
    trace.startMask(labels: mask, bytesPerLabel: 1, value: 2, dimensions: maskDimensions, spacing: maskGrid.spacing,
                    start: maskGrid.voxel(seed), window: nil) { _ in cancelled += 1 }
    trace.cancel()
    trace.startMask(labels: mask, bytesPerLabel: 1, value: 2, dimensions: maskDimensions, spacing: maskGrid.spacing,
                    start: maskGrid.voxel(seed), window: nil) { result in choices = (try? result.get()) ?? [] }
    spin(seconds: 20) { !trace.isRunning }
    check(cancelled == 0 && choices.count == 1, "cancelled mask changed the path or the next one returned no choice")
    if let path = choices.first {
        let points = path.nodes.map(maskGrid.patient)
        check(N3VectorDistance(points.first!, seed) < 0.001 && N3VectorDistance(points.last!, N3VectorMake(22.4, -6.8, 21.25)) < 0.001,
              "a mask branch changed direction or shifted in patient space")
        check(abs(path.lengthMM - 17.5) < 0.001, "a mask branch changed scale")
    }
}

// The branches asked as a trace ends: the main queue and the main actor go on meanwhile.
let application = NSApplication.shared
application.setActivationPolicy(.prohibited)
let host = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
host.isReleasedWhenClosed = false
host.alphaValue = 0
host.orderBack(nil)
for button in 0...1 {
    var answer: Int??, sheetAtAnswer = true, served = (queue: false, actor: false)
    trace.startMask(labels: Data(repeating: 1, count: 27), bytesPerLabel: 1, value: 1, dimensions: SIMD3(3, 3, 3), spacing: SIMD3(1, 1, 1),
                    start: SIMD3(0, 0, 0), window: nil) { _ in
        let choice = CurvedMPRMaskChoice(title: "Branch", items: ["10 mm", "20 mm", "30 mm"])
        choice.beginSheet(for: host) { answer = .some($0); sheetAtAnswer = host.attachedSheet != nil }
        DispatchQueue.main.async { MainActor.assumeIsolated { served.queue = host.attachedSheet != nil } }
        Task { @MainActor in served.actor = host.attachedSheet != nil }
    }
    spin(seconds: 20) { served.queue && served.actor }
    check(served.queue && served.actor && answer == nil, "with the choice of a branch open the main queue or the main actor waits for it")
    func views(_ view: NSView?) -> [NSView] { view.map { [$0] + $0.subviews.flatMap(views) } ?? [] }
    let shown = views(host.attachedSheet?.contentView)
    let popUp = shown.compactMap { $0 as? NSPopUpButton }.first
    popUp?.selectItem(at: 2)
    check(popUp?.itemTitles == ["1 · 10 mm", "2 · 20 mm", "3 · 30 mm"], "the choice of a branch does not list them: \(popUp?.itemTitles ?? [])")
    shown.compactMap { $0 as? NSButton }.first { $0.title == ["Open", "Cancel"][button] }?.performClick(nil)
    spin(seconds: 10) { answer != nil }
    check(answer == .some(button == 0 ? 2 : nil), "\(["Open", "Cancel"][button]) gives \(String(describing: answer))")
    check(!sheetAtAnswer, "the answer comes with the sheet still on the window, which a notice then does not show over")
}

// The window closes with the question open: answered as Cancel, and what its answer needs is let go.
final class Needed {}
var abandoned: Int??
weak var needed: Needed?
autoreleasepool {
    let volume = Needed()
    needed = volume
    CurvedMPRMaskChoice(title: "Branch", items: ["10 mm"]).beginSheet(for: host) { [volume] in _ = volume; abandoned = .some($0) }
}
spin(seconds: 5) { host.attachedSheet != nil }
check(host.attachedSheet != nil && needed != nil && abandoned == nil, "the question of a branch did not open")
autoreleasepool { CurvedMPRMaskChoice.giveUp(in: host) }
host.close()
spin(seconds: 5) { abandoned != nil && needed == nil }
check(abandoned == .some(nil) && host.attachedSheet == nil, "a window closed with the question of a branch open leaves it unanswered")
check(needed == nil, "the question of a branch keeps the volume after its window closed")
CurvedMPRMaskChoice.giveUp(in: host)

// A path edited meanwhile: given up, with no path, and the window may trace its new points.
var givenUp = 0, applied = 0
trace.start(nodes: [a, b], in: volume(vessel), patientToVolume: patientToVolume, window: nil,
            delivery: .init(isCurrent: { false }, givenUp: { givenUp += 1 })) { _ in applied += 1 }
spin(seconds: 120) { givenUp > 0 }
check(givenUp == 1 && applied == 0, "a trace of a path edited meanwhile gave its path \(applied) times, given up \(givenUp) times")

// A node pressed as the trace ends: the path waits for the edit's end.
var editing = true, current = true
var held: CurvedMPRVesselTrace.Outcome?
let pressed = CurvedMPRVesselTrace.Delivery(isCurrent: { current }, isEditing: { editing }, givenUp: { givenUp += 1 })
trace.start(nodes: [a, b], in: volume(vessel), patientToVolume: patientToVolume, window: nil, delivery: pressed) { held = $0 }
spin(seconds: 120) { !trace.isRunning }
spin(seconds: 0.2)
check(held == nil, "the path was given while an edit was open")
check(trace.editEnded() && held == nil, "a path held for an edit is given while the edit is still open")
editing = false
check(trace.editEnded() && held != nil, "the path held for an edit is not given as the edit ends")
check(!trace.editEnded(), "the end of an edit gives the held path twice")
held = nil
editing = true
trace.start(nodes: [a, b], in: volume(vessel), patientToVolume: patientToVolume, window: nil, delivery: pressed) { held = $0 }
spin(seconds: 120) { !trace.isRunning }
spin(seconds: 0.2)
(current, editing) = (false, false)
let givenUpBefore = givenUp
check(trace.editEnded() && held == nil && givenUp == givenUpBefore + 1, "the path held for an edit that moved a node is not given up")

// An airway: the former assistant.
var air: CurvedMPRVesselTrace.Outcome?
trace.start(nodes: [patient(20, 20, 10), patient(20, 20, 70)], in: volume(airway), patientToVolume: patientToVolume, window: nil) { air = $0 }
spin(seconds: 120) { air != nil }
check(air.map { result in result.assisted.segments.allSatisfy { if case .formerAssistant = $0 { true } else { false } } } == true,
      "the airway was not traced by the former assistant: \(String(describing: air?.assisted.segments.first))")
check((air?.segments.first ?? nil)?.isEmpty == false, "the airway's segment has no nodes")

// The volume: the data object's floats, without a copy.
let shape = CPRVolumeData(size: (UInt(w), UInt(h), UInt(d)), spacing: (0.5, 0.5, 0.5))
let data = vessel.withUnsafeBytes { NSData(bytes: $0.baseAddress!, length: $0.count) }
let borrowed = CurvedMPRVesselTrace.volume(of: data, shapedAs: shape)
check(borrowed?.width == w && borrowed?.depth == d && borrowed?.spacing == SIMD3(repeating: 0.5), "the volume does not take the data's shape")
check(CurvedMPRVesselTrace.volume(of: NSData(bytes: [Float](repeating: 0, count: 10), length: 40), shapedAs: shape) == nil,
      "a data object shorter than the volume is taken")

// The notice.
@MainActor func traced(gap: Float, faint: Bool) -> VesselPathSegment { .traced(nodes: [SIMD3(0, 0, 0), SIMD3(1, 1, 1)], longestGap: gap, isLumenFaint: faint) }
check(CurvedMPRVesselTrace.notice(for: VesselAssistedPath(segments: [traced(gap: 1.5, faint: false)])) == nil, "a clean path is noticed")
let gap = CurvedMPRVesselTrace.notice(for: VesselAssistedPath(segments: [traced(gap: 9.84, faint: false)]))
check(gap?.title == "Check the traced path" && gap?.message.contains(String.localizedStringWithFormat("%.1f mm", 9.84)) == true,
      "an occlusion of 9.8 mm is noticed as \(String(describing: gap))")
let faint = CurvedMPRVesselTrace.notice(for: VesselAssistedPath(segments: [traced(gap: 0, faint: true)]))
check(faint?.message.contains("hardly stands out") == true, "a faint lumen is noticed as \(String(describing: faint))")
let lost = CurvedMPRVesselTrace.notice(for: VesselAssistedPath(segments: [.failed(.refused(.samePoint)), traced(gap: 0, faint: false)]))
check(lost?.title == "Can't find path" && lost?.message == "Path Assistant can not find a path from A to B.",
      "a segment without a path is noticed as \(String(describing: lost))")
let memory = CurvedMPRVesselTrace.notice(for: VesselAssistedPath(segments: [.failed(.outOfMemory)]))
check(memory?.title == "Not enough memory", "memory short is noticed as \(String(describing: memory))")

print(failures.joined(separator: "\n"))
'''

sources = {name: read('Horos/Sources/' + name) for name in ('CurvedMPRVesselTrace.swift', 'CurvedMPRPath.swift')}
if not sources['CurvedMPRVesselTrace.swift']:
    failures.append('no Horos/Sources/CurvedMPRVesselTrace.swift: the Path Assistant runs on the main thread')
elif shutil.which('xcrun') is None:
    print('skipped the trace run: needs xcrun (swiftc)', file=sys.stderr)
else:
    with tempfile.TemporaryDirectory(prefix='horos-vessel-analysis-') as tmp:
        tmp = Path(tmp)
        for name, text in sources.items():
            (tmp / name).write_text(text)
        (tmp / 'Stubs.swift').write_text(STUBS)
        (tmp / 'main.swift').write_text(DRIVER)
        target = ['-target', 'arm64-apple-macos15.0']
        try:
            n3_include, _ = n3_geometry_harness.build(tmp / 'n3', 'debug')
            (tmp / 'bridge.h').write_text('#import <Cocoa/Cocoa.h>\n#import "N3Geometry.h"\n')
            modules = isix_modules.module_flags('IsiXVolumeRendering', tmp / 'modules', target)
            subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Horos', '-Onone', *target,
                            '-import-objc-header', str(tmp / 'bridge.h'), *[f for flag in n3_include for f in ('-Xcc', flag)],
                            *modules, *map(str, [tmp / name for name in sources]), str(tmp / 'Stubs.swift'), str(tmp / 'main.swift'),
                            *n3_geometry_harness.libraries(tmp / 'n3'), '-framework', 'Cocoa', '-framework', 'QuartzCore',
                            '-framework', 'Accelerate', '-o', str(tmp / 'driver')],
                           check=True, capture_output=True, text=True, timeout=900)
        except (subprocess.CalledProcessError, RuntimeError) as error:
            failures.append('the trace driver did not build: ' + (getattr(error, 'stderr', None) or str(error))[-2500:])
        else:
            result = subprocess.run([str(tmp / 'driver')], capture_output=True, text=True, timeout=900)
            if result.returncode != 0:
                failures.append('the trace driver failed: ' + (result.stderr or result.stdout)[-1500:])
            failures += [line for line in result.stdout.split('\n') if line.strip()]

controller = code(read('Horos/Sources/CPRController.swift'))
launcher = code(read('Horos/Sources/ThreeDViewerLauncher.swift'))
assistant = code(read('Modules/IsiXVolumeRendering/Sources/VesselPathAssistant.swift'))
check(bool(controller) and bool(launcher), 'no CPRController.swift or ThreeDViewerLauncher.swift')

opened = block(launcher, 'func openCurvedMPR(')
check('asksForVesselAnalysis(sender)' in opened and opened.count('beginVesselAnalysis()') == 2
      and 'endVesselAnalysis()' in opened and 'isInVesselAnalysis != vesselAnalysis' in opened,
      'the 2D viewer does not open the Curved MPR in Vessel Analysis, turn the one open to it, or turn it back')
check(opened.count('retitle(') == 2 and 'curvedMPRTitle(vesselAnalysis:' in opened,
      'the window turned to or from Vessel Analysis keeps the title of the other mode')
check(opened.rfind('made?.beginVesselAnalysis()') > opened.rfind('made?.showWindow(owner)'),
      'Vessel Analysis begins before the openings bring back the saved path, which two new points then extend')
check('ViewerToolbarCatalog.vesselAnalysisTag' in block(launcher, 'func asksForVesselAnalysis('),
      'Vessel Analysis is not told by its tag')

begin = block(controller, 'func beginVesselAnalysis(')
check('VesselAnalysisTrigger()' in begin and 'curvedPathCreationMode = true' in begin,
      'Vessel Analysis does not select the Curved Path tool and trace on its own')
check('cprViewWillEditCurvedPath(' in begin and 'clearPath()' in begin and 'cprViewDidEditCurvedPath(' in begin,
      'Vessel Analysis does not start from two new points, the path shown one Cmd-Z away')
edited = block(controller, 'func cprViewDidEditCurvedPath(')
asks = block(controller, 'func traceIfVesselAnalysisAsks(')
check('self.traceIfVesselAnalysisAsks()' in edited and 'vesselAnalysis?.shouldTrace(nodes:' in asks
      and 'self.assistedCurvedPath(nil)' in asks, 'the second point marked does not run the Path Assistant')
check('vesselTrace.editEnded()' in asks, 'the end of an edit does not give the path held for it')
assisted = block(controller, 'func assistedCurvedPath(')
check('vesselTrace.start(' in assisted and 'CurvedMPRPathAssistant.assembledPath(' in assisted
      and 'sameNodes(' in assisted, 'the Path Assistant does not trace off the main thread, or replaces a path edited meanwhile')
check('isEditing:' in assisted and 'delegateCurveViewDebugging()' in assisted and 'givenUp:' in assisted
      and 'traceIfVesselAnalysisAsks()' in assisted,
      'the traced path lands in a view whose node is pressed, or a trace given up for new points does not trace them')
check('stenosisTool?.curvedPathDidChange()' in assisted, 'the stenosis tool is not told of the traced path')
mask = block(controller, 'func chooseMaskPath(')
grid = block(controller, 'func maskGrid(')
check('chooseMaskPath()' in block(controller, 'func runFlyAssistant(') and 'vesselTrace.startMask(' in mask
      and 'assistedCurvedPath(' not in mask, 'an explicit mask request can fall through to tracing through gaps')
check('current.key.phase == phase' in grid and 'current.voxelRevision == layer.voxelRevision' in grid
      and 'store.navigationImages(' in grid and 'turned: turned)' in grid and 'volume === cprVolumeData' in grid,
      'the mask worker can deliver a path over different voxels, a different series or a different phase')
branch = block(controller, 'func showMaskBranch(')
check(mask.count('stillCurrent()') >= 3 and mask.rfind('.beginSheet(for: window)') < mask.rfind('stillCurrent()') < mask.rfind('self.showMaskBranch(')
      and 0 < mask.rfind('CurvedMPRMaskChoice(') and 0 < branch.find('Self.followsMask(') < branch.find('self.add(toUndoQueue: "curvedPath")') < branch.find('self.curvedPath = path')
      and 'self.showChangedCurvedPath()' in branch,
      'a mask branch can skip confirmation, overwrite an edit, cross outside its mask or discard the previous path')
closing = block(controller, 'func windowWillClose(')
check(0 < closing.find('vesselTrace.cancel()') < closing.find('CurvedMPRMaskChoice.giveUp(in: self.window)'),
      'closing the window leaves the question of a branch unanswered, with the volume it keeps')
check('createCenterline' not in controller and re.search(r'\bFlyAssistant\(', controller) is None,
      'the window still builds the former assistant or traces with it on the main thread')
closing = block(controller, 'func windowWillClose(')
check('vesselTrace.cancel()' in closing, 'closing the window does not cancel the trace')
# What the file then has is run in test-cpr-slab-path-thickness.py: the paths kept as they were, without the one that got no point.
check(0 <= begin.find('cprViewWillEditCurvedPath(') < begin.find('pathLibrary.beginPath()') < begin.find('clearPath()')
      and 'self.saveBezierPathToFile(path)' in closing and 'vesselAnalysis' not in closing,
      'Vessel Analysis empties the path kept under the name shown, or a window closed in it does not keep the paths traced')
traced = code(sources['CurvedMPRVesselTrace.swift'])
check('await previous?.value' in traced and 'cancelledTask = task' in traced,
      'a trace started after a cancel does not wait for the cancelled one, whose distance map may still be kept')
check('window.attachedSheet == nil' in traced, 'the progress sheet queues behind another sheet of the window')
dark = assistant[assistant.find('case .failure(.darkLumen):'):]
dark = dark[:dark.find('case .failure(let error)')]
check('formerAssistant(over:' in dark and assistant.count('formerAssistant(over:') == 1,
      'the former assistant is built for another segment than an air-filled one')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: Vessel Analysis opens the Curved MPR with the Curved Path tool and traces on the second point, '
      'off the main thread and cancellable, with the former assistant for an airway only')
