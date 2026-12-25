#!/usr/bin/env python3
"""The table an object carries instead of a window is read, and applied.

PS 3.3 C.11.2: when an object has a VOI LUT Sequence, that table is how its
values are meant to be shown and Window Center and Width are the alternative.
Horos read neither. Three things were in the way, and all three are checked
here: the name dictionary spelled the tag's name with its value representations
stuck on the end, so no lookup by name could find it; the preference that turns
the feature on switched itself off on the first image loaded, and wrote the
answer back into the defaults so the menu item could not turn it on again; and
nothing on the path that actually runs ever called the code that applies a table.
"""
from pathlib import Path
import re
import subprocess
import tempfile
import sys
from dcmtk_build import dcmtk_dictionary
from sources import class_text

root = Path(__file__).resolve().parents[1]

# The tag's name, which is how every lookup in the framework reaches it. The
# names come from DCMTK's dictionary, plus the legacy spellings that differ
# from its keywords (the framework's own plists are gone). The dictionary is
# the one of the pinned DCMTK source archive, the file the build ships.
dictionary = dcmtk_dictionary().read_text(errors='replace')
assert re.search(r'^\(0028,3006\)\s+\S+\s+LUTData\s', dictionary, re.M), \
    'LUT Data cannot be looked up by name, so a VOI LUT is never read'
legacy = (root / 'Horos/Sources/Adapters/DCMTK/HorosDICOMLegacyNames.hpp').read_text(errors='replace')
assert 'LUTDataUS/SS/OW' not in legacy and '"LUTData' not in legacy, \
    'a legacy spelling shadows the keyword, or still carries its value representations'

pix = class_text('DCMPix')
assert 'VOILUT is not supported with DCMFramework' not in pix, \
    'the preference still turns itself off on the first image loaded'
settings = (root / 'Horos/Sources/DCMPixSettings.swift').read_text(errors='replace')
# Every input value has an output (PS 3.3 C.11.2.1.1): a frame wholly outside
# the table, or on its first entry, is a uniform one. Reading it as a corrupted
# table turned the preference off for every image after it.
assert 'forKey: "UseVOILUT")' not in pix and 'ViewerPreferences.useVOILUT)' not in settings \
    and 'turnOffVOILUT' not in pix + settings, \
    'loading an image writes the preference away from what the user chose'
# The frame loading, in the IsiXImaging module, hands the samples of a whole
# frame to the step DCMPix gives it; tests/test-dcmpix-frame-loading.py checks
# when it runs and on what.
loader = (root / 'Modules/IsiXImaging/Sources/FrameLoader.swift').read_text()
assert 'self.applyVOILUT(from: dcmObject, to: samples)' in pix and 'applyingVOILUT: voiLUT)' in pix \
    and 'for step in [modalityLUT, voiLUT]' in loader, \
    'nothing applies the table on the path that runs'
# The table's input is the output of the modality LUT: a sample enters it by
# its rescaled value, and what comes out is not rescaled again.
assert 'holdsTableOutput ? 1 : layout.slope' in loader and 'layout.isSigned && !holdsTableOutput' in loader, \
    "the table is entered by the stored value where the object rescales it, or its output is rescaled or read signed"

# Exercise the actual preference gate and the table application. The DICOM
# stand-in distinguishes the first value from all values like DCMObject.
frames = (root / 'Horos/Sources/DCMPix+FrameLoading.swift').read_text()
gate = frames[frames.index('        var voiLUT:'):frames.index('        modalityLUTIsUnreadable = false')]
apply = frames[frames.index('    /// The table a LUT item carries'):frames.index('    // MARK: - Images carried whole')]
assert 'load.modalityLUT = { samples in self.applyModalityLUT(from: dcmObject, to: samples) }' in frames, \
    'nothing applies the table of a Modality LUT Sequence'
choice = frames[frames.index('extension DCMObject {'):]

# What -revert does with the stored window before the image is read again.
loading = (root / 'Horos/Sources/DCMPix+Loading.swift').read_text(errors='replace')
revert = loading[loading.index('    final func revertLoading('):]
revert = revert[:revert.index('\n    }\n')]
assert 'horos_VOILUTApplied = false' not in revert, 'revert forgets that the table was applied before it reads it'
revert = '\n'.join(line for line in revert.splitlines() if 'horos_savedW' in line)
# The reader keeps the window the image holds when the file states none.
reader = (root / 'Modules/IsiXImaging/Sources/ImageAttributeReader.swift').read_text()
assert 'if present("WindowWidth") { attributes.storedWindow.width' in reader

# The preference ships as on; nothing should quietly disagree with that.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import default_preferences  # noqa: E402
assert default_preferences.registered().get('UseVOILUT') == '1'

source = r'''
import Foundation

func table(_ values: [UInt16]) -> Data {
    var out = Data()
    for value in values { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
    return out
}

// Sixteen bits per entry, written as OW, which is the common shape.
let ramp = (0..<4096).map { UInt16($0) }
let lut = VOILookupTable(descriptor: [4096, 0, 16] as [NSNumber],
                         data: table(ramp), signed: false)!
precondition(lut.entries == 4096 && lut.depth == 16 && lut.firstMapped == 0)
precondition(lut.smallest == 0 && lut.largest == 4095)
precondition(lut.table.count == 4096 * 4, "\(lut.table.count)")
lut.table.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
    let entries = raw.bindMemory(to: UInt32.self)
    precondition(entries[0] == 0 && entries[1] == 1 && entries[4095] == 4095)
}
// The window that shows the whole of what the table produces.
precondition(lut.windowCenter == 2047.5, "\(lut.windowCenter)")
precondition(lut.windowWidth == 4096, "\(lut.windowWidth)")

// A table that answers the same value for everything: a flat field, on purpose.
let flat = VOILookupTable(descriptor: [4096, 0, 16] as [NSNumber],
                          data: table([UInt16](repeating: 2048, count: 4096)), signed: false)!
precondition(flat.smallest == 2048 && flat.largest == 2048)
precondition(flat.windowWidth == 1, "\(flat.windowWidth)")

// Eight bits per entry written one to a byte, which is what OB gives.
let bytes = VOILookupTable(descriptor: [256, 0, 8] as [NSNumber],
                           data: Data((0..<256).map { UInt8($0) }), signed: false)!
precondition(bytes.entries == 256 && bytes.depth == 8 && bytes.largest == 255)

// Zero entries means 65536: the count is stored in sixteen bits and the largest
// table there is does not fit in them.
let full = VOILookupTable(descriptor: [0, 0, 16] as [NSNumber],
                          data: table([UInt16](repeating: 7, count: 65536)), signed: false)!
precondition(full.entries == 65536)

// The first mapped value is signed when the object's pixels are.
let below = VOILookupTable(descriptor: [16, 64512, 16] as [NSNumber],   // -1024
                           data: table([UInt16](repeating: 1, count: 16)), signed: true)!
precondition(below.firstMapped == -1024, "\(below.firstMapped)")
let above = VOILookupTable(descriptor: [16, 64512, 16] as [NSNumber],
                           data: table([UInt16](repeating: 1, count: 16)), signed: false)!
precondition(above.firstMapped == 64512)

// Values that came back as numbers rather than bytes.
let numbers = VOILookupTable(descriptor: [4, 0, 16] as [NSNumber],
                             data: [1, 2, 3, 4] as [NSNumber], signed: false)!
precondition(numbers.largest == 4)

// And everything that is not a table this can use.
precondition(VOILookupTable(descriptor: nil, data: table(ramp), signed: false) == nil)
precondition(VOILookupTable(descriptor: [4096, 0] as [NSNumber], data: table(ramp), signed: false) == nil)
precondition(VOILookupTable(descriptor: [4096, 0, 16] as [NSNumber], data: nil, signed: false) == nil)
precondition(VOILookupTable(descriptor: [4096, 0, 16] as [NSNumber],
                            data: table([1, 2, 3]), signed: false) == nil,
             "a table shorter than its descriptor says was accepted")
precondition(VOILookupTable(descriptor: [4096, 0, 4] as [NSNumber],
                            data: table(ramp), signed: false) == nil, "four bits per entry")
precondition(VOILookupTable(descriptor: [4096, 0, 32] as [NSNumber],
                            data: table(ramp), signed: false) == nil, "thirty-two bits per entry")
precondition(VOILookupTable(descriptor: [4, 0, 16] as [NSNumber], data: [] as [NSNumber], signed: false) == nil, "no entry")

// A table of one entry answers that entry for every value.
let single = VOILookupTable(descriptor: [1, 300, 16] as [NSNumber], data: table([777]), signed: false)!
precondition(single.entries == 1 && single.firstMapped == 300 && single.smallest == 777 && single.largest == 777)
precondition(single.windowCenter == 777 && single.windowWidth == 1)

// What a frame becomes through a table, from the descriptor to the samples.
func mapped(_ lut: VOILookupTable, _ samples: [UInt16], signed: Bool = false) -> [UInt16] {
    var samples = samples
    lut.table.withUnsafeBytes { raw in
        samples.withUnsafeMutableBufferPointer {
            VOILUTMapping.apply(first: lut.firstMapped, number: lut.entries, table: raw.bindMemory(to: UInt32.self).baseAddress!,
                                to: $0.baseAddress!, count: $0.count, signed: signed)
        }
    }
    return samples
}
precondition(mapped(single, [0, 300, 301, 65535]) == [777, 777, 777, 777])
// Entries 1000, 1010 ... 1030 for the values 100 to 103.
let steps = VOILookupTable(descriptor: [4, 100, 16] as [NSNumber], data: table([1000, 1010, 1020, 1030]), signed: false)!
precondition(mapped(steps, [100, 100, 100]) == [1000, 1000, 1000], "a frame on the first entry")
precondition(mapped(steps, [0, 50, 99]) == [1000, 1000, 1000], "a frame wholly below the table")
precondition(mapped(steps, [104, 4095, 65535]) == [1030, 1030, 1030], "a frame wholly above the table")
precondition(mapped(steps, [99, 100, 101, 102, 103, 104]) == [1000, 1000, 1010, 1020, 1030, 1030])
precondition(mapped(below, [UInt16(bitPattern: -2000), UInt16(bitPattern: -1024), 500], signed: true) == [1, 1, 1])

// A rescale of 2 x - 1024 in the way: the stored values 562, 563 and 564 are 100, 102 and 104.
func rescaled(_ lut: VOILookupTable, _ samples: [UInt16], slope: Double, offset: Double, signed: Bool = false) -> [UInt16] {
    var samples = samples
    lut.table.withUnsafeBytes { raw in
        samples.withUnsafeMutableBufferPointer {
            VOILUTMapping.apply(first: lut.firstMapped, number: lut.entries, table: raw.bindMemory(to: UInt32.self).baseAddress!,
                                to: $0.baseAddress!, count: $0.count, signed: signed, slope: slope, offset: offset)
        }
    }
    return samples
}
precondition(rescaled(steps, [0, 562, 563, 564, 4000], slope: 2, offset: -1024) == [1000, 1000, 1020, 1030, 1030])
// The nearest integer: 100.4 is 100, 101.5 is 102, 102.6 is 103.
precondition(rescaled(steps, [1004, 1015, 1026], slope: 0.1, offset: 0) == [1000, 1020, 1030])

class DCMAttribute {
    var vr: String!
    init(vr: String) { self.vr = vr }
}
final class DCMSequenceAttribute: DCMAttribute {
    let sequence: [Any]?
    init(sequence: [Any]) {
        self.sequence = sequence
        super.init(vr: "SQ")
    }
}
struct DCMTransferSyntax { var isExplicit: Bool }
final class DCMObject: NSObject, DICOMAttributeSource {
    var attributes: [String: [Any]]
    var transferSyntax: DCMTransferSyntax?
    var descriptorVR: String?
    init(attributes: [String: [Any]], transferSyntax: DCMTransferSyntax? = nil, descriptorVR: String? = nil) {
        self.attributes = attributes
        self.transferSyntax = transferSyntax
        self.descriptorVR = descriptorVR
    }
    var attributeSource: DICOMAttributeSource { self }
    func attributeValue(forKey key: String) -> Any? { nil }
    func attributeArray(forKey key: String) -> [Any]? { nil }
    func sequenceItems(withName name: String) -> Any? { (attribute(withName: name) as? DCMSequenceAttribute)?.sequence }
    func attribute(withName name: String) -> DCMAttribute! {
        if name == "LUTDescriptor", let descriptorVR { return DCMAttribute(vr: descriptorVR) }
        return attributes[name]?.first as? DCMAttribute
    }
    func attributeValue(withName name: String) -> Any? { attributes[name]?.first }
    func attributeArray(withName name: String) -> [Any]? { attributes[name] }
}
CHOICE_OF_TABLE
enum DCMPixSettings {
    static var useVOILUT = true
}
final class DCMPix {
    var srcFile: String? = "synthetic.dcm"
    var rescaleType: String! = "HU"
    var horos_frameNo = 0
    var sopClassUID: String! = "1.2.840.10008.5.1.4.1.1.1"
    var modalityLUTIsUnreadable = false
    var windowIsSigmoid = true
    var horos_width = 32, horos_height = 32
    var horos_bitsStored: Int16 = 16
    var horos_fIsSigned = false, horos_VOILUTApplied = false, horos_useVOILUT = false
    var horos_slope: Float = 1, horos_offset: Float = 0, horos_savedWL: Float = 40, horos_savedWW: Float = 400
    var horos_VOILUT_table: UnsafeMutablePointer<UInt32>?
    var horos_VOILUT_first: Int32 = 0
    var horos_VOILUT_number: UInt32 = 0, horos_VOILUT_depth: UInt32 = 0
    deinit { free(horos_VOILUT_table) }
    func load(_ dcmObject: DCMObject, _ samples: inout [UInt16]) -> Bool {
PREFERENCE_GATE
        return samples.withUnsafeMutableBufferPointer { voiLUT?($0.baseAddress!) ?? false }
    }
    /// Read again, as Revert Series and the menu item do: the pixels dropped,
    /// then the attributes of a file that states `window` or none.
    func loadAgain(_ dcmObject: DCMObject, window: (level: Float, width: Float)?, _ samples: inout [UInt16]) -> Bool {
REVERT_WINDOW
        horos_VOILUTApplied = false
        if let window { (horos_savedWL, horos_savedWW) = (window.level, window.width) }
        rescaleType = "HU"
        return load(dcmObject, &samples)
    }
APPLY_TABLE
}

func frame(_ name: String, vr: String? = nil, count: Int = 4096, first: Int = 0, encodedFirst: Int? = nil,
           signed: Bool = false, bits: Int16 = 16, slope: Float = 1, offset: Float = 0,
           stored: [Int] = [0, 10, 20, 1023], expected: [UInt16] = [0, 20, 40, 2046],
           numeric: Bool = false, short: Bool = false, enabled: Bool = true) {
    let countWord = NSNumber(value: Int16(truncatingIfNeeded: count))
    let descriptor: [NSNumber] = [countWord, NSNumber(value: encodedFirst ?? first), 16]
    var curve = (0..<count).map { UInt16(clamping: $0 * 2) }
    curve[count - 1] = 65535
    if short { curve.removeLast() }
    let values: [Any] = numeric ? curve.map { NSNumber(value: $0) } : [table(curve) as NSData]
    let item = DCMObject(attributes: ["LUTDescriptor": descriptor, "LUTData": values],
                         descriptorVR: vr ?? (signed ? "SS" : "US"))
    let object = DCMObject(attributes: ["VOILUTSequence": [DCMSequenceAttribute(sequence: [item])]],
                           transferSyntax: DCMTransferSyntax(isExplicit: vr != nil))
    let pix = DCMPix()
    pix.horos_fIsSigned = signed
    pix.horos_bitsStored = bits
    pix.horos_slope = slope
    pix.horos_offset = offset
    DCMPixSettings.useVOILUT = enabled
    let original = (0..<1024).map { UInt16(truncatingIfNeeded: stored[$0 % 4]) }
    var samples = original
    let applied = pix.load(object, &samples)
    precondition(applied == (enabled && !short) && pix.horos_VOILUTApplied == applied, name)
    if applied {
        precondition(samples.indices.allSatisfy { samples[$0] == expected[$0 % 4] }, name)
        precondition(pix.horos_VOILUT_first == first && pix.horos_VOILUT_number == count, name)
        precondition(pix.horos_savedWL == 32767.5 && pix.horos_savedWW == 65536, name)
        precondition(!pix.horos_fIsSigned && pix.horos_slope == 1 && pix.horos_offset == 0, name)
        precondition(!pix.windowIsSigmoid, "\(name): the window of the table is drawn as the sigmoid of the file's")
        // The table's output is not a CT number: what reads the unit (the ROI's
        // label, the volume rendering's measurement, the masks') finds none.
        precondition(pix.rescaleType == "", "\(name): the output of the table is still in \(pix.rescaleType!)")
    } else {
        precondition(samples == original && pix.horos_savedWL == 40 && pix.horos_savedWW == 400, name)
        precondition(pix.horos_fIsSigned == signed && pix.horos_slope == slope && pix.horos_offset == offset, name)
        precondition(pix.rescaleType == "HU" && pix.windowIsSigmoid, name)
    }
}
frame("OW", vr: "US")
frame("US", vr: "US", numeric: true)
frame("disabled US", numeric: true, enabled: false)
frame("short US", numeric: true, short: true)
frame("short OW", offset: -1024, short: true)
frame("explicit SS", vr: "SS", first: -1024, offset: -1024)
frame("explicit SS with unsigned pixels", vr: "SS", first: -1024, expected: [2048, 2068, 2088, 4094], numeric: true)
frame("implicit VR", first: -1024, encodedFirst: 64512, offset: -1024)
for count in [4096, 40000, 65536] {
    frame("signed \(count)", vr: "SS", count: count, first: -1024, signed: true, stored: [-1024, -1014, -1004, -1])
}
frame("explicit unsigned high first", vr: "US", first: 40000, stored: [40000, 40010, 40020, 41023], numeric: true)
frame("unsigned high first", first: 40000, stored: [40000, 40010, 40020, 41023])
frame("signed pixels with nonnegative output", first: 40000, encodedFirst: -25536, signed: true,
      offset: 32768, stored: [7232, 7242, 7252, 8255])
frame("negative slope", first: -1024, encodedFirst: 64512, bits: 12,
      slope: -1, offset: 3071, stored: [4095, 4085, 4075, 3072])
frame("negative slope with nonnegative output", first: 40000, bits: 12,
      slope: -1, offset: 44095, stored: [4095, 4085, 4075, 3072])

// Use VOI LUT turned off and on again: a file without a window has none while
// the table is off (0, the full range), never the table's; one with a window
// has its own.
let curve = DCMObject(attributes: ["LUTDescriptor": [4096, 0, 16] as [NSNumber], "LUTData": [table(ramp) as NSData]], descriptorVR: "US")
let tabled = DCMObject(attributes: ["VOILUTSequence": [DCMSequenceAttribute(sequence: [curve])]],
                       transferSyntax: DCMTransferSyntax(isExplicit: true))
for window in [nil, (level: Float(8000), width: Float(16000))] {
    let pix = DCMPix(), stored = [UInt16](repeating: 16383, count: 1024)
    (pix.horos_savedWL, pix.horos_savedWW) = window ?? (0, 0)
    var samples = stored
    DCMPixSettings.useVOILUT = true
    precondition(pix.load(tabled, &samples) && pix.horos_savedWL == 2047.5 && pix.horos_savedWW == 4096)
    DCMPixSettings.useVOILUT = false
    samples = stored
    precondition(!pix.loadAgain(tabled, window: window, &samples) && samples == stored && pix.rescaleType == "HU")
    precondition(pix.horos_savedWL == window?.level ?? 0 && pix.horos_savedWW == window?.width ?? 0,
                 "with the table off the window is \(pix.horos_savedWL)/\(pix.horos_savedWW)")
    // Another reading with it off keeps what it has.
    precondition(!pix.loadAgain(tabled, window: window, &samples) && pix.horos_savedWW == window?.width ?? 0)
    DCMPixSettings.useVOILUT = true
    samples = stored
    precondition(pix.loadAgain(tabled, window: window, &samples) && samples.allSatisfy { $0 == 4095 })
    precondition(pix.horos_savedWL == 2047.5 && pix.horos_savedWW == 4096 && pix.rescaleType == "")
}

// The table of an object with functional groups is that of the frame, else the
// shared one, else the object's: each frame goes through its own, entered by
// that frame's rescale.
func voi(_ output: UInt16, short: Bool = false) -> DCMObject {
    let entries = (0..<4096).map { output &+ UInt16($0) }
    return DCMObject(attributes: ["LUTDescriptor": [4096, 0, 16] as [NSNumber], "LUTData": [table(short ? [1] : entries) as NSData]],
                     descriptorVR: "US")
}
func sequence(_ name: String, _ items: [DCMObject]) -> [String: [Any]] { [name: [DCMSequenceAttribute(sequence: items)]] }
func group(_ item: DCMObject?) -> DCMObject {
    guard let item else { return DCMObject(attributes: [:]) }
    let frameVOI = DCMObject(attributes: sequence("VOILUTSequence", [item]))
    return DCMObject(attributes: sequence("FrameVOILUTSequence", [frameVOI]))
}
func enhanced(own: [DCMObject?], shared: DCMObject? = nil, root: DCMObject? = nil) -> DCMObject {
    var attributes = sequence("Per-frameFunctionalGroupsSequence", own.map(group))
    attributes.merge(sequence("SharedFunctionalGroupsSequence", [group(shared)])) { $1 }
    if let root { attributes.merge(sequence("VOILUTSequence", [root])) { $1 } }
    return DCMObject(attributes: attributes, transferSyntax: DCMTransferSyntax(isExplicit: true))
}
/// What the stored value 100 of a frame becomes; nil when no table was applied.
func shown(_ object: DCMObject, frame: Int, slope: Float = 1) -> UInt16? {
    let pix = DCMPix()
    pix.horos_frameNo = frame
    pix.horos_slope = slope
    var samples = [UInt16](repeating: 100, count: 1024)
    let applied = pix.load(object, &samples)
    precondition(applied || (samples.allSatisfy { $0 == 100 } && pix.horos_savedWL == 40 && pix.horos_savedWW == 400))
    return applied ? samples[0] : nil
}
DCMPixSettings.useVOILUT = true
let everyFrame = enhanced(own: [nil, nil, nil], shared: voi(1000))
precondition((0..<3).map { shown(everyFrame, frame: $0) } == [1100, 1100, 1100], "a shared table is not applied to every frame")
let own = enhanced(own: [voi(2000), voi(3000), nil], shared: voi(1000), root: voi(5000))
precondition(shown(own, frame: 0) == 2100 && shown(own, frame: 1, slope: 2) == 3200, "a frame is not shown through its own table")
precondition(shown(own, frame: 2) == 1100, "the shared table does not come before the object's")
precondition(shown(enhanced(own: [nil], root: voi(5000)), frame: 0) == 5100 && shown(enhanced(own: []), frame: 4) == nil)
// A window alone in the group, a table that cannot be read, or the setting off.
let windowed = DCMObject(attributes: ["WindowCenter": ["40"], "WindowWidth": ["400"]])
let straight = DCMObject(attributes: sequence("SharedFunctionalGroupsSequence",
                                              [DCMObject(attributes: sequence("FrameVOILUTSequence", [windowed]))]))
precondition(shown(straight, frame: 0) == nil)
precondition(shown(enhanced(own: [voi(2000, short: true)]), frame: 0) == nil)
DCMPixSettings.useVOILUT = false
precondition(shown(own, frame: 0) == nil)

// The table an object carries as its modality transformation gives the values
// of the image, in the unit it names; the window stays, which is in them, and a
// VOI LUT is entered by them.
func radiograph(_ entries: [UInt16], type: String? = nil, first: Int = 0, count: Int = 4096, voi: DCMObject? = nil,
                _ values: [String: [Any]] = [:]) -> DCMObject {
    let item = DCMObject(attributes: ["LUTDescriptor": [count, first, 16] as [NSNumber], "LUTData": [table(entries) as NSData]])
    if let type { item.attributes["ModalityLUTType"] = [type] }
    var attributes = values.merging(sequence("ModalityLUTSequence", [item])) { $1 }
    if let voi { attributes.merge(sequence("VOILUTSequence", [voi])) { $1 } }
    return DCMObject(attributes: attributes, transferSyntax: DCMTransferSyntax(isExplicit: true))
}
/// A frame of `stored` through both steps, in the order the loader runs them (FrameLoaderTests).
func calibrated(_ object: DCMObject, stored: Int, signed: Bool = false, sopClassUID: String? = nil) -> (pix: DCMPix, sample: UInt16, applied: Bool) {
    let pix = DCMPix()
    if let sopClassUID { pix.sopClassUID = sopClassUID }
    (pix.horos_fIsSigned, pix.rescaleType) = (signed, "")
    var samples = [UInt16](repeating: UInt16(truncatingIfNeeded: stored), count: 1024)
    let modality = samples.withUnsafeMutableBufferPointer { pix.applyModalityLUT(from: object, to: $0.baseAddress!) }
    let voi = pix.load(object, &samples)
    precondition(samples.allSatisfy { $0 == samples[0] })
    return (pix, samples[0], modality || voi)
}
DCMPixSettings.useVOILUT = true
let calibration = (0..<4096).map { UInt16($0 * 65535 / 4095) }
var read = calibrated(radiograph(calibration, type: "OD"), stored: 2048)
precondition(read.applied && read.sample == 32775 && read.pix.rescaleType == "OD" && !read.pix.modalityLUTIsUnreadable)
precondition(read.pix.horos_savedWL == 40 && read.pix.horos_savedWW == 400 && !read.pix.horos_VOILUTApplied, "the window of the object is lost")
precondition(calibrated(radiograph(calibration, type: "US"), stored: 4095).pix.rescaleType == "")
// Signed stored values enter it as such, and its output is unsigned.
read = calibrated(radiograph(calibration, first: 64512), stored: -1023, signed: true)
precondition(read.sample == 16 && !read.pix.horos_fIsSigned)
// The VOI LUT is entered by 32775, not by 2048.
let curve2 = DCMObject(attributes: ["LUTDescriptor": [4, 32774, 16] as [NSNumber], "LUTData": [table([10, 20, 30, 40]) as NSData]], descriptorVR: "US")
read = calibrated(radiograph(calibration, type: "OD", voi: curve2), stored: 2048)
precondition(read.sample == 20 && read.pix.horos_VOILUTApplied && read.pix.rescaleType == "" && read.pix.horos_savedWL == 25)
// One that cannot be read changes nothing, and says so.
read = calibrated(radiograph([1, 2, 3], type: "OD"), stored: 2048, signed: true)
precondition(!read.applied && read.sample == 2048 && read.pix.modalityLUTIsUnreadable && read.pix.rescaleType == "" && read.pix.horos_fIsSigned)
// An angiogram's gives back the intensity of the beam: it is not shown through it.
for relationship in ["LOG", "DISP"] {
    read = calibrated(radiograph(calibration, ["PixelIntensityRelationship": [relationship]]), stored: 2048,
                      sopClassUID: "1.2.840.10008.5.1.4.1.1.12.1")
    precondition(!read.applied && read.sample == 2048 && !read.pix.modalityLUTIsUnreadable)
}
DCMPixSettings.useVOILUT = false

print("PASS: the table is read from bytes or numbers, at eight or sixteen bits, "
      + "with a signed first value, and its own window comes out of it; "
      + "a frame on its first entry or wholly outside it takes its first or last entry")
'''
with tempfile.TemporaryDirectory(prefix='horos-voi-lut-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(source.replace('PREFERENCE_GATE', gate).replace('APPLY_TABLE', apply).replace('CHOICE_OF_TABLE', choice)
                                  .replace('REVERT_WINDOW', revert))
    subprocess.run(['xcrun', 'swiftc', str(root / 'Horos/Sources/VOILookupTable.swift'),
                    *(str(root / 'Modules/IsiXImaging/Sources' / f'{name}.swift')
                      for name in ('VOILUTMapping', 'ModalityLUT', 'DICOMAttributeSource', 'AttributeValueCoercion', 'ParsedValue',
                                   'PixelValueUnit')), str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True)
