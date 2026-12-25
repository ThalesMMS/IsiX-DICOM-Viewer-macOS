#!/usr/bin/env python3
"""A diffusion series that stacks its b-values splits into one viewer per b-value.

Compiles BValueSplit.swift and the ParsedValue.swift it reads numbers with
(IsiXImaging) with a driver for the b-value readers (standard, Siemens, GE,
Philips, sequence name) and the grouping, and checks the wiring of
2D Viewer > Split Series by b-value.

An enhanced file holds every image, with the b-values in the functional groups
of its frames. DiffusionHeaders.swift (IsiXDICOMDataset), which finds them, is
compiled over a double of DCMObject that counts the files it opens and leaves
out what lies after the last group asked for, as the reader does.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
imaging = root / 'Modules/IsiXImaging/Sources'
split_sources = [imaging / 'BufferOperations/BValueSplit.swift', imaging / 'ParsedValue.swift']
headers_source = root / 'Modules/IsiXDICOMDataset/Sources/DiffusionHeaders.swift'


def fail(message):
    print('FAIL:', message)
    raise SystemExit(1)


driver = r'''
import Foundation

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); exit(1) }
}
typealias S = BValueSplit
func b(_ standard: Any? = nil, siemens: Any? = nil, ge: Any? = nil, philips: Any? = nil, sequence: Any? = nil) -> Double? {
    S.bValue([standard, siemens, ge, philips, sequence])
}

check(S.tags == ["0018,9087", "0019,100C", "0043,1039", "2001,1003", "0018,0024"], "tag order")
check(b(NSNumber(value: 800.0)) == 800, "standard FD")
check(b(NSNumber(value: 0.0)) == 0, "b = 0 is a b-value")
check(b(siemens: "500") == 500, "Siemens IS")
check(b(siemens: "500".data(using: .ascii)!) == 500, "Siemens bytes read without a dictionary")
check(b(ge: "1000000800\\8\\0\\0") == 800, "GE with its 10^9 offset, first value")
check(b(ge: NSArray(array: [NSNumber(value: 1000)])) == 1000, "GE array without the offset")
var philips = Float(1500).bitPattern.littleEndian
check(b(philips: Data(bytes: &philips, count: 4)) == 1500, "Philips FL bytes")
check(b(philips: NSNumber(value: Float(1500))) == 1500, "Philips FL number")
check(b(sequence: "*ep_b1000t") == 1000, "Siemens sequence name")
check(b(sequence: "ep2d_diff") == nil, "a sequence name without a b-value")
check(b(NSNumber(value: 50.0), siemens: "800") == 50, "the standard tag wins")
check(b(nil, siemens: "", sequence: "*ep_b300t") == 300, "an empty value falls through")
check(b() == nil, "no b-value")

let stacked: [Double?] = [0, 0, 0, 500, 500, 500, 1000, 1000, 1000]
check(S.groups(stacked) == [S.Group(bValue: 0, indices: [0, 1, 2]),
                            S.Group(bValue: 500, indices: [3, 4, 5]),
                            S.Group(bValue: 1000, indices: [6, 7, 8])], "stacked b-values")
// Interleaved and out of order: lowest b first, each in the series' order.
check(S.groups([1000, 0, 1000.2, 0]) == [S.Group(bValue: 0, indices: [1, 3]),
                                       S.Group(bValue: 1000, indices: [0, 2])], "interleaved, rounded")
check(S.groups([0, nil, 800]) == [S.Group(bValue: 0, indices: [0]), S.Group(bValue: 800, indices: [2]),
                                  S.Group(bValue: nil, indices: [1])], "images without a b-value last")
check(S.groups([800, 800]).isEmpty, "one b-value is nothing to split")
check(S.groups([nil, nil]).isEmpty, "no b-value is nothing to split")

// An enhanced file: `perFrame` and `shared` are the b-values in the functional
// groups, `root` the one of the file itself.
func item(_ bValue: Double?) -> DCMObject {
    DCMObject(sequences: ["MRDiffusionSequence": [DCMObject(values: bValue.map { ["0018,9087": NSNumber(value: $0)] } ?? [:])]])
}
func enhanced(perFrame: [Double?]? = nil, shared: Double? = nil, root: String? = nil, frames: Int) -> [Double?] {
    var sequences: [String: [DCMObject]] = [:]
    // The frames say other things too when the diffusion is not among them.
    sequences["PerFrameFunctionalGroupsSequence"] = perFrame?.map(item) ?? (0..<frames).map { _ in DCMObject() }
    if let shared { sequences["SharedFunctionalGroupsSequence"] = [item(shared)] }
    DCMObject.files["/enhanced"] = DCMObject(values: root.map { ["0018,0024": $0] } ?? [:], sequences: sequences)
    DCMObject.opened = []
    let headers = DiffusionHeaders()
    let read = (0..<frames).map { frame in headers.header(of: "/enhanced", hasFrames: true).flatMap { DiffusionHeaders.bValue(of: $0, frame: frame) } }
    check(DCMObject.opened == ["/enhanced"], "the enhanced file is opened \(DCMObject.opened.count) times")
    return read
}
check(S.groups(enhanced(perFrame: stacked, frames: 9)) == S.groups(stacked) && S.groups(stacked).count == 3,
      "an enhanced series is not split by the b-values of its frames, in the series' order")
check(S.groups(enhanced(perFrame: [500, 0, 500, 0], shared: 800, root: "*ep_b1000t", frames: 4))
      == [S.Group(bValue: 0, indices: [1, 3]), S.Group(bValue: 500, indices: [0, 2])], "the b-value of a frame comes first")
check(enhanced(shared: 800, root: "*ep_b1000t", frames: 2) == [800, 800], "the b-value the frames share")
check(enhanced(root: "*ep_b1000t", frames: 2) == [1000, 1000], "the b-value of the file itself")

// One file per image: each is read up to the Philips group, and opened once.
DCMObject.opened = []
let single = DiffusionHeaders()
for (index, value) in [0.0, 500].enumerated() { DCMObject.files["/\(index)"] = DCMObject(values: ["0018,9087": NSNumber(value: value)]) }
check((0..<2).map { single.header(of: "/\($0)", hasFrames: false).flatMap { DiffusionHeaders.bValue(of: $0, frame: 0) } } == [0, 500], "files of one image")
check(DCMObject.opened == ["/0", "/1"] && DCMObject.lastGroups == [0x2001, 0x2001], "how files of one image are opened")
// One that cannot be read is not tried again for each of its frames.
DCMObject.opened = []
check((0..<3).allSatisfy { _ in single.header(of: "/missing", hasFrames: true) == nil } && DCMObject.opened.count == 1, "an unreadable file is opened again")
print("PASS: b-value readers and groups")
'''

# The reader stops after `lastGroup`: the functional groups are in 5200.
dataset = r'''
import Foundation

public final class DCMObject {
    static var files: [String: DCMObject] = [:]
    static var opened: [String] = [] { didSet { if opened.isEmpty { lastGroups = [] } } }
    static var lastGroups: [UInt16] = []
    let values: [String: Any], sequences: [String: [DCMObject]]
    init(values: [String: Any] = [:], sequences: [String: [DCMObject]] = [:]) { (self.values, self.sequences) = (values, sequences) }

    static func object(contentsOfFile path: String?, decodingPixelData: Bool, lastGroup: UInt16) -> DCMObject? {
        opened.append(path!)
        lastGroups.append(lastGroup)
        guard let file = files[path!] else { return nil }
        return lastGroup < 0x5200 ? DCMObject(values: file.values) : file
    }
    func sequenceItems(withName name: String) -> Any? { sequences[name] }
    func attributeValue(forKey key: String) -> Any? { values[key] }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-dwi-split-') as tmp:
    work = Path(tmp)
    (work / 'main.swift').write_text(driver)
    (work / 'dataset.swift').write_text(dataset)
    (work / 'headers.swift').write_text(headers_source.read_text(encoding='utf-8').replace('import IsiXImaging\n', ''))
    if subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', *map(str, split_sources), str(work / 'dataset.swift'), str(work / 'headers.swift'),
                       str(work / 'main.swift'), '-o', str(work / 'check')]).returncode:
        fail('BValueSplit.swift and DiffusionHeaders.swift do not build with the driver')
    if subprocess.run([str(work / 'check')]).returncode:
        raise SystemExit(1)

split = (sources / 'ViewerController+BValueSplit.swift').read_text(encoding='utf-8')
for needle, why in (
    ('@objc(splitSeriesByBValue:)', 'is the menu action'),
    ('BValueSplit.groups(', 'groups with the rule of IsiXImaging'),
    ('processGraph.currentBrowser', 'opens the viewers through the graph'),
    ('viewer: index == 0 ? viewer : nil', 'shows the first b-value in this viewer'),
    ('let headers = DiffusionHeaders()\n        let groups', 'keeps the header of a file for all its images'),
    ('hasFrames: (image.numberOfFrames?.intValue ?? 1) > 1', 'reads the functional groups of a file with frames'),
    ('DiffusionHeaders.bValue(of: header, frame: image.frameID?.intValue ?? 0)', 'reads the b-value of the frame shown'),
    ('tileWindows(nil)', 'tiles the viewers'),
    ('window?.subtitle', 'names the b-value of each viewer'),
):
    if needle not in split:
        fail(f'the split no longer {why}: {needle!r} is missing')

menu = (root / 'Horos/Resources/en.lproj/MainMenu.xib').read_text(encoding='utf-8')
at = menu.index('id="Bvs-sp-Itm"')
if 'selector="splitSeriesByBValue:"' not in menu[at:menu.index('</menuItem>', at)]:
    fail('2D Viewer > Split Series by b-value does not send splitSeriesByBValue:')

pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
if 'ViewerController+BValueSplit.swift in Sources' not in pbx:
    fail('ViewerController+BValueSplit.swift is not compiled into the app')
if 'DiffusionBValueSplit' in pbx or (sources / 'DiffusionBValueSplit.swift').exists():
    fail('the former DiffusionBValueSplit.swift is back in the app beside BValueSplit')
print('PASS: Split Series by b-value is wired to the viewer')
