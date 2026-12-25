#!/usr/bin/env python3
"""Exercise the window's undo, saved states and oval invalidation with synthetic volumes.

An undo takes back the last cut of the 3D window; once the 2D viewer edited the
volume it takes nothing back, for its copy is of the volume before that edit."""
from pathlib import Path
import argparse
import re
import subprocess
import tempfile

import isix_modules
import private_tmpdir  # noqa: F401

root = Path(__file__).resolve().parents[1]
src = root / 'Horos/Sources'
parser = argparse.ArgumentParser()
parser.add_argument('--measure', action='store_true', help='compare full and clipped snapshot cost')
parser.add_argument('--products', type=Path, help='link the module objects in this app build')
args = parser.parse_args()


def method(file, signature):
    text = (src / file).read_text()
    start = text.index(signature)
    return text[start:text.index('\n    }', start) + 6] + '\n'


methods = ''.join(method('VRController+Editing.swift', sig) for sig in (
    'func prepareUndo()', 'func prepareAxialScissorUndo(', 'func noteScissorEdit(', 'func copyUndoVolumes(',
    'func prepareScissorLoadUndo(', 'func undo(_ sender:', 'func horosAnnounceVolume(',
    'func horosChangingOwnVolume(', 'func horosVolumeMayHaveChangedElsewhere(',
    'func horosForgetUndo()'))
editing = (src / 'VRController+Editing.swift').read_text()
methods += re.search(r'    final var horosHasUndo: Bool \{.*\}\n', editing).group(0)
scale = editing[editing.index('struct VRUndoScale {'):editing.index('\n}\n', editing.index('struct VRUndoScale {')) + 3]
conversion = method('BrowserController+Layout.swift', 'class func multiThreadedImageConvert(')
invalidate = method('VRView+Measure.swift', 'func invalidateOvalStatistics()')
scissors = (src / 'VRView+Scissors.swift').read_text()
assert 'object: controller.pixLists[phase]' in scissors and 'object: list)' in scissors
assert 'try state.load(from:' in scissors and 'controller.prepareScissorLoadUndo(' in scissors
assert 'invalidateOvalStatistics()' in scissors
assert 'invalidateOvalStatistics()' in method('VRView+Volume.swift', 'func movieChangeSource(')
assert 'invalidateOvalStatistics()' in (src / 'VRView+Mouse.swift').read_text().split('tool == .tOval {')[1].split('computeLength()')[0]

driver = r'''
import Foundation
import Accelerate

extension Notification.Name { static let OsirixUpdateVolumeData = Notification.Name("updated") }
class BrowserController {
''' + conversion + r'''
}
class DCMPix: NSObject {
    let pwidth: Int, pheight: Int, isRGB: Bool
    var suvConverted = false, calculatedUnit: String?
    init(_ rgb: Bool, _ size: Int) { pwidth = size; pheight = size; isRGB = rgb }
}
final class Overlay {
    var text: Float?
    func removeOvalText() { text = nil }
}
final class View {
    var pair: (offset: Float, factor: Float) = (0, 1)
    func offset() -> Float { pair.offset }
    func valueFactor() -> Float { pair.factor }
    var horos_Oval2DPix: Float?
    var horos_Oval2DRadius = 4.0
    let horos_vtkIfAny: Overlay? = Overlay()
''' + invalidate + r'''
}
final class Filter {
    var cutAfterFilter = false
    func noteCut() { cutAfterFilter = true }
    func restoreCutNote(_ value: Bool) { cutAfterFilter = value }
    func follow(_ units: [Int]) -> Bool { false }
}
''' + scale + r'''
final class Controller {
    var horosChangedWithoutFilterCopyBeforeUndoCopy = false, horosChangedWithoutFilterCopy = false
    var horosCutAfterFilterBeforeUndoCopy = false, horosApplyingFilter = false, horosChangesVolume = false
    var appliedConvolutionFilters: NSMutableArray? = NSMutableArray(), horosFiltersBeforeUndoCopy: [Any] = []
    var horosFilterRestore: Filter? = Filter()
    var scissorLoadUndo: (phase: Int, pixels: NSData)?
    var scissorUndoSlices: Range<Int>?
    var undoScale: VRUndoScale?
    let vrView: View? = View()
    var pixLists: [NSMutableArray?] = []
    var volumeData: [NSData?] = []
    var undodata: [UnsafeMutablePointer<Float>?] = []
    var maxMovieIndex: Int { pixLists.count }
    var announces = 0
    func horosAnnounceVolumes() { announces += 1 }
    func horosVolumeUnits() -> [Int] { [] }
    init(_ rgb: Bool, times: Int, size: Int = 8, slices: Int = 3) {
        for i in 0..<times {
            let slice = DCMPix(rgb, size)
            pixLists.append(NSMutableArray(array: Array(repeating: slice, count: slices)))
            let bytes = NSMutableData(length: size * size * slices * 4)!
            let pixels = bytes.mutableBytes.assumingMemoryBound(to: Float.self)
            for j in 0..<(bytes.length / 4) {
                pixels[j] = rgb ? Float(bitPattern: UInt32(truncatingIfNeeded: i * 43003 + j * 49367) | 0xff000000)
                                : Float((i * 200 + j) % 1000)
            }
            volumeData.append(bytes)
            undodata.append(nil)
        }
    }
    deinit { horosForgetUndo() }
''' + methods + r'''
}

for rgb in [true, false] {
    for times in [1, 4] {
        let controller = Controller(rgb, times: times)
        let original = controller.volumeData.map { Data(bytes: $0!.bytes, count: $0!.length) }
        controller.prepareUndo()
        for item in controller.volumeData { memset(UnsafeMutableRawPointer(mutating: item!.bytes), 0, item!.length) }
        controller.undo(nil)
        precondition(controller.announces == 1 && controller.horosFilterRestore?.cutAfterFilter == false)
        for (index, item) in controller.volumeData.enumerated() {
            precondition(item!.isEqual(to: original[index]))
        }
        controller.prepareAxialScissorUndo(slices: 1..<2)
        for item in controller.volumeData {
            memset(UnsafeMutableRawPointer(mutating: item!.bytes), 0, item!.length)
        }
        controller.undo(nil)
        for (index, item) in controller.volumeData.enumerated() {
            let stride = item!.length / 3
            let bytes = Data(bytes: item!.bytes, count: item!.length)
            precondition(bytes[stride..<2 * stride] == original[index][stride..<2 * stride])
            precondition(bytes.prefix(stride).allSatisfy { $0 == 0 } && bytes.suffix(stride).allSatisfy { $0 == 0 })
        }
        controller.prepareUndo()
        precondition(controller.scissorUndoSlices == nil)
    }
}
// The view's scale follows the range of the volume: a copy goes back on the scale it was made on.
do {
    let controller = Controller(false, times: 2)
    let original = controller.volumeData.map { Data(bytes: $0!.bytes, count: $0!.length) }
    let slice = controller.pixLists[0]!.firstObject as! DCMPix
    controller.vrView!.pair = (offset: 0, factor: 32)
    controller.prepareUndo()
    controller.vrView!.pair = (offset: 1024, factor: 0.5)
    for item in controller.volumeData { memset(UnsafeMutableRawPointer(mutating: item!.bytes), 0, item!.length) }
    controller.undo(nil)
    for (index, item) in controller.volumeData.enumerated() { precondition(item!.isEqual(to: original[index]), "the copy went back on another scale") }
    // Converted to SUV or normalized since, the slices are not what the copy is of.
    precondition(controller.undoScale!.describesValues(of: slice))
    slice.suvConverted = true
    precondition(!controller.undoScale!.describesValues(of: slice))
    slice.suvConverted = false
    slice.calculatedUnit = ""
    precondition(!controller.undoScale!.describesValues(of: slice))
}
// Values 16 bits cannot hold on the view's scale come back bit for bit: decimals, a range wider than the
// 32000 steps of the scale, and values under the least one the view knows of. Whole values take 16 bits each.
func fill(_ volume: NSData, _ value: (Int) -> Float) {
    let pixels = UnsafeMutableRawPointer(mutating: volume.bytes).assumingMemoryBound(to: Float.self)
    for j in 0..<(volume.length / 4) { pixels[j] = value(j) }
}
let cases: [(name: String, pair: (offset: Float, factor: Float), exactIn16: Bool, value: (Int) -> Float)] = [
    ("decimals of 0 to 60", (0, 1), false, { Float($0 % 601) / 10 }),
    ("one decimal in the last slice", (0, 1), false, { $0 == 191 ? 3.7 : Float($0) }),
    ("0 to 250000", (0, 32000 / 250000), false, { Float($0 * 1301) }),
    ("under the view's minimum", (1024, 1), false, { Float($0 * 10 - 1600) }),
    ("no value", (0, 1), false, { $0 == 5 ? .nan : Float($0) }),
    ("a CT", (1024, 1), true, { Float($0 * 21 - 1024) }),
    ("whole values of 0 to 10", (0, 3200), true, { Float($0 % 11) }),
]
var failed = false
for (name, pair, exactIn16, value) in cases {
    for times in [1, 4] {
        for slices in [nil, 1..<3] as [Range<Int>?] {
            let controller = Controller(false, times: times)
            controller.vrView!.pair = pair
            // In 4D the last time alone has the values of the case: each time has a copy of its own.
            for i in 0..<times { fill(controller.volumeData[i]!, i == times - 1 ? value : { Float($0) }) }
            let original = controller.volumeData.map { Data(bytes: $0!.bytes, count: $0!.length) }
            if let slices { controller.prepareAxialScissorUndo(slices: slices) } else { controller.prepareUndo() }
            for (i, item) in controller.volumeData.enumerated() {
                let size = malloc_size(controller.undodata[i]!), values = 64 * (slices?.count ?? 3)
                if (exactIn16 || i < times - 1) && size >= values * 4 { print("FAIL: \(name): \(size) bytes for \(values) whole values"); failed = true }
                let cut = slices ?? 0..<3
                memset(UnsafeMutableRawPointer(mutating: item!.bytes) + cut.lowerBound * 256, 0, cut.count * 256)
            }
            controller.undo(nil)
            for (i, item) in controller.volumeData.enumerated() where !item!.isEqual(to: original[i]) {
                print("FAIL: \(name): time \(i + 1) of \(times), slices \(slices ?? 0..<3): other values after the undo"); failed = true
            }
        }
    }
}
if failed { exit(1) }
// The filters of the window go back with the volume: a preset saved after a Cmd-Z has those left, and the next
// preset applies its own when there are none.
do {
    let controller = Controller(false, times: 2), filters = controller.appliedConvolutionFilters!
    func apply(_ name: String) {
        controller.horosApplyingFilter = true
        controller.prepareUndo()
        controller.horosApplyingFilter = false
        filters.add(name)
    }
    func left() -> [String] { filters as! [String] }
    apply("Smooth")
    controller.undo(nil)
    precondition(left() == [], "the filter undone stays among those applied: \(left())")
    controller.undo(nil)
    precondition(left() == [])
    apply("Smooth")
    apply("Sharpen")
    controller.undo(nil)
    precondition(left() == ["Smooth"])
    for cut in [{ controller.prepareUndo() }, { controller.prepareAxialScissorUndo(slices: 1..<2) },
                { precondition(controller.prepareScissorLoadUndo(phase: 1, volume: controller.volumeData[1]!, count: 768)) }] {
        cut()
        controller.undo(nil)
        precondition(left() == ["Smooth"], "undoing a cut took a filter made before it off: \(left())")
    }
    // Without a copy nothing is undone, the filter neither.
    controller.horosForgetUndo()
    filters.add("Sharpen")
    controller.undo(nil)
    precondition(left() == ["Smooth", "Sharpen"])
}
// An edit in the 2D viewer after a cut, or after a saved state was loaded, stays, and the cut with it; the
// updates the window tells of itself leave the cut to undo. A cut made after the edit is undone, the edit not.
for loaded in [false, true] {
    for edited in [false, true] {
        let controller = Controller(false, times: 2), volume = controller.volumeData[1]!
        let pixels = UnsafeMutableRawPointer(mutating: volume.bytes).assumingMemoryBound(to: Float.self)
        func cut(_ value: Int) {
            if loaded { precondition(controller.prepareScissorLoadUndo(phase: 1, volume: volume, count: volume.length)) } else { controller.prepareUndo() }
            pixels[value] = -1000
        }
        let before = pixels[5]
        cut(5)
        controller.horosChangingOwnVolume { controller.horosVolumeMayHaveChangedElsewhere() }
        if edited {
            pixels[9] = -500
            controller.horosVolumeMayHaveChangedElsewhere()
        }
        precondition(controller.horosHasUndo == !edited, "the menu offers an undo: \(controller.horosHasUndo), edited elsewhere: \(edited)")
        controller.undo(nil)
        precondition(pixels[5] == (edited ? -1000 : before), "the cut is at \(pixels[5]) after an undo, edited elsewhere: \(edited)")
        if edited {
            precondition(pixels[9] == -500, "an undo in the 3D window took an edit of the 2D viewer away")
            precondition(controller.announces == 0, "an undo of nothing told of a change")
            let last = pixels[7]
            cut(7)
            controller.undo(nil)
            precondition(pixels[7] == last && pixels[9] == -500 && pixels[5] == -1000)
        }
    }
}
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let cine = Controller(false, times: 4)
func state(_ phase: Int, times: Int = 4, sop: String = "1.2.3") -> VolumeScissorState {
    VolumeScissorState(phase: phase, phaseCount: times, instance: sop, frame: phase,
                       rgb: false, width: 8, height: 8, depth: 3)!
}
let volume = cine.volumeData[3]!
let target = UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(mutating: volume.bytes), count: volume.length)
let original = Data(bytes: volume.bytes, count: volume.length)
try state(3).save(volume, to: url)
memset(target.baseAddress!, 127, target.count)
let changed = Data(bytes: volume.bytes, count: volume.length)
for wrong in [state(0), state(3, sop:"1.2.4"), state(0, times:1)] {
    do {
        try wrong.load(from: url, into: target) { fatalError("prepared undo for unrelated data") }
        fatalError("loaded another phase")
    } catch { precondition(volume.isEqual(to: changed)) }
}
do {
    try state(3).load(from: url, into: target) { false }
    fatalError("loaded without undo")
} catch { precondition(volume.isEqual(to: changed)) }
try state(3).load(from: url, into: target) {
    cine.prepareScissorLoadUndo(phase: 3, volume: volume, count: volume.length)
}
precondition(volume.isEqual(to: original))
cine.undo(nil)
precondition(volume.isEqual(to: changed))
try original.write(to: url)
try state(0, times:1).load(from: url, into: target) { true }
precondition(volume.isEqual(to: original))
do {
    try state(0).load(from: url, into: target) { true }
    fatalError("loaded unidentified raw volume into a cine")
} catch {}
let view = View()
for value: Float in [10, 22, 0] {
    view.horos_Oval2DPix = value
    view.horos_vtkIfAny?.text = value
    view.invalidateOvalStatistics()
    precondition(view.horos_Oval2DPix == nil && view.horos_vtkIfAny?.text == nil)
}
print("PASS: ARGB and scalar undo, exact with decimals too, cine phase isolation, exact load undo, legacy state and stale oval labels, the filters undone")

if CommandLine.arguments.count > 2 {
    // The same four phase volumes and conversion, with either all planes
    // or a smaller contiguous substack, the best case for a bounded cut.
    let full = Controller(false, times: 4, size: 256, slices: 96)
    let part = Controller(false, times: 4, size: 256, slices: 24)
    for (name, object) in [("A", full), ("A", full), ("B", part)] {
        let mib = object.volumeData.reduce(0) { $0 + $1!.length / 2 } / (1024 * 1024)
        object.prepareUndo()
        var times = [Double]()
        for _ in 0..<15 {
            let start = DispatchTime.now().uptimeNanoseconds
            object.prepareUndo()
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        print("\(name) \(mib) MiB snapshot, median \(times.sorted()[7]) ms")
    }
}
'''
with tempfile.TemporaryDirectory(prefix='vr-edits-') as work:
    folder = Path(work)
    if args.products:
        names = ['IsiXVolumeRendering', 'IsiXGeometry', *isix_modules.dependencies('IsiXVolumeRendering')]
        links = ['-I', args.products, *(args.products / (name + '.o') for name in names)]
        driver = 'import IsiXImaging\nimport IsiXVolumeRendering\n' + driver
    else:
        links = [root / 'Modules/IsiXVolumeRendering/Sources/VolumeScissorState.swift',
                 root / 'Modules/IsiXImaging/Sources/BufferOperations/ParallelImageConversion.swift']
    (folder / 'main.swift').write_text(driver)
    for flags in (['-Onone', '-O'] if args.measure else ['-Onone']):
        subprocess.run(['xcrun', 'swiftc', flags, src / 'VRScissorBounds.swift',
                        *links,
                        folder / 'main.swift', '-o', folder / 'probe'], check=True)
        print(flags, flush=True)
        subprocess.run([folder / 'probe', folder / 'state', *(['measure'] if args.measure else [])], check=True)
