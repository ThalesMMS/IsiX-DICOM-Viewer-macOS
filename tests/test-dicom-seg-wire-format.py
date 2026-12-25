#!/usr/bin/env python3
"""Check SEG bytes independently: Part 10 UL length and unaligned LSB-first frames."""
from pathlib import Path
import argparse
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402  - DicomSEG.swift reads text with IsiXDICOMFile's DICOMCharacterSet

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--source', type=Path, default=root/'Horos/Sources/DicomSEG.swift')
args = parser.parse_args()
driver = r'''
import Foundation
let geometry = DicomSEGGeometry(rows:1,columns:3,frames:3,spacingRow:1,spacingCol:1,sliceThickness:1,
    origin:[0,0,0],orientation:[1,0,0,0,1,0],frameOfReferenceUID:"1.2.3.4",frameOrigins:[[0,0,0],[0,0,1],[0,0,2]])
let frames = [Data([1,0,1]),Data([0,1,0]),Data([1,1,0])]
let refs = ["1.2.3.10","1.2.3.11","1.2.3.12"]
let segment = DicomSEGSegment(number:1,label:"Bits",trackingUID:"1.2.3.8",color:(1,0,0),visible:true,
    kind:.binary,algorithm:"MANUAL",provenance:"synthetic",referencedSOPInstanceUIDs:refs,frames:frames,maximumFractionalValue:1)
let identity = DicomSEGIdentity(sopInstanceUID:"1.2.3.5",seriesInstanceUID:"1.2.3.6",studyInstanceUID:"1.2.3",
    frameOfReferenceUID:geometry.frameOfReferenceUID,sourceSOPInstanceUIDs:refs,
    // With their class the images are referred to, in sequences within sequences, which the lengths below are tried on.
    sourceSeries:[DicomSEGSourceSeries(seriesInstanceUID:"1.2.3.9",instances:refs.map {
        DicomSEGSourceInstance(sopInstanceUID:$0,sopClassUID:"1.2.840.10008.5.1.4.1.1.2") })])
let document = DicomSEGDocument(identity:identity,geometry:geometry,kind:.binary,segments:[segment],diagnoses:[],sourceBytes:nil)
if CommandLine.arguments.count == 2 {
    try DicomSEGCodec.encode(document).write(to:URL(fileURLWithPath:CommandLine.arguments[1]))
} else if CommandLine.arguments[2] == "same" {
    // argv[1] and each file after "same": one document, whatever the lengths of the sequences.
    func read(_ path: String) throws -> DicomSEGDocument {
        var document = DicomSEGCodec.decode(try Data(contentsOf:URL(fileURLWithPath:path)))
        document.sourceBytes = nil
        return document
    }
    let expected = try read(CommandLine.arguments[1])
    precondition(expected.diagnoses.isEmpty && expected.segments.count == 1, "the explicit lengths")
    for path in CommandLine.arguments.dropFirst(3) {
        let found = try read(path)
        precondition(found == expected, "\(path): \(found.diagnoses)")
    }
} else if CommandLine.arguments[2] == "unclosed" {
    for path in CommandLine.arguments.dropFirst(3) {
        let found = DicomSEGCodec.decode(try Data(contentsOf:URL(fileURLWithPath:path)))
        precondition(found.diagnoses == [.unclosedSequence] && found.segments.isEmpty, "\(path): \(found.diagnoses)")
    }
    // A file cut anywhere is refused, and read no further than it goes.
    let whole = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
    for length in 0..<whole.count {
        precondition(!DicomSEGCodec.decode(whole.prefix(length)).diagnoses.isEmpty, "\(length) of \(whole.count) bytes are accepted")
    }
} else {
    let source = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
    let decoded = DicomSEGCodec.decode(source)
    if CommandLine.arguments[2] == "invalid" {
        precondition(decoded.diagnoses.contains(.notDICOM), "refuse malformed historical meta instead of changing old mask bits")
    } else {
        precondition(decoded.diagnoses.isEmpty && decoded.segments[0].frames == frames, "decode standard LSB-first frames")
    }
}
'''
ITEM, ITEM_END, SEQUENCE_END = (struct.pack('<HH', 0xfffe, e) for e in (0xe000, 0xe00d, 0xe0dd))
LONG = (b'OB', b'OW', b'OF', b'SQ', b'UT', b'UN', b'UC', b'UR')

def undefined(data, sequences=True, items=True):
    """The elements of `data`, Explicit VR Little Endian of explicit lengths, with the
    sequences and the items of undefined length, those within them too (PS 3.5 7.5)."""
    out, at = b'', 0
    while at < len(data):
        vr = data[at+4:at+6]
        header = 12 if vr in LONG else 8
        length = struct.unpack_from('<I' if header == 12 else '<H', data, at+header-(4 if header == 12 else 2))[0]
        value = data[at+header:at+header+length]
        assert len(value) == length
        if vr == b'SQ':
            body, inner = b'', 0
            while inner < len(value):
                assert value[inner:inner+4] == ITEM
                size = struct.unpack_from('<I', value, inner+4)[0]
                item = undefined(value[inner+8:inner+8+size], sequences, items)
                body += ITEM + (b'\xff'*4 + item + ITEM_END + bytes(4) if items else struct.pack('<I', len(item)) + item)
                inner += 8 + size
            out += data[at:at+8] + (b'\xff'*4 + body + SEQUENCE_END + bytes(4) if sequences else struct.pack('<I', len(body)) + body)
        else:
            out += data[at:at+header] + value
        at += header + length
    return out

with tempfile.TemporaryDirectory(prefix='horos-seg-wire-') as folder:
    tmp = Path(folder); (tmp/'main.swift').write_text(driver)
    subprocess.run(['xcrun','swiftc',*isix_modules.module_flags('IsiXDICOMFile', tmp/'modules'), str(args.source),str(tmp/'main.swift'),'-o',str(tmp/'test')],check=True)
    file = tmp/'surface.dcm'
    subprocess.run([str(tmp/'test'),str(file)],check=True)
    raw = file.read_bytes()
    assert raw[128:132] == b'DICM'
    offset = 132; elements = {}; failures = []
    while offset + 8 <= len(raw):
        group, element = struct.unpack_from('<HH',raw,offset)
        vr = raw[offset+4:offset+6]
        header = 12 if vr in (b'OB',b'OW',b'OF',b'SQ',b'UT',b'UN',b'UC',b'UR') else 8
        length = struct.unpack_from('<I' if header==12 else '<H',raw,offset+8 if header==12 else offset+6)[0]
        value = raw[offset+header:offset+header+length]
        elements[group,element] = (vr,value,offset,header)
        offset += header + length
    vr, value, _, _ = elements[2,0]
    if vr != b'UL' or len(value) != 4:
        failures.append('File Meta Information Group Length must be one UL with VL=4')
    else:
        meta_end = 144 + struct.unpack('<I',value)[0]
        if struct.unpack_from('<H',raw,meta_end)[0] == 2:
            failures.append('group length does not end at the dataset')
        if elements.get((2,0x10),(None,b''))[1].rstrip(b'\0') != b'1.2.840.10008.1.2.1':
            failures.append('Transfer Syntax UID is not separately readable')
    vr, value, pixel_at, header = elements[0x7fe0,0x10]
    if value != bytes([0xd5,0]):
        failures.append('three 3-bit frames must form D5 00, without per-frame padding or MSB-first order')
    if len(value)%2:
        failures.append('Pixel Data must have even value length')
    if failures:
        raise SystemExit('FAIL: '+'; '.join(failures))
    # The same object with its sequences and items of undefined length, as many programs write
    # them, and with a private sequence of unknown VR first, whose elements state no VR.
    dataset = meta_end
    assert undefined(raw[dataset:], False, False) == raw[dataset:]
    def written(name, body):
        (tmp/name).write_bytes(raw[:dataset] + body)
        return str(tmp/name)
    unknown = (struct.pack('<HH2sHI', 9, 0x1001, b'UN', 0, 0xffffffff) + ITEM + b'\xff'*4 + struct.pack('<HHI', 9, 0x1002, 2) + b'ab'
               + struct.pack('<HHI', 9, 0x1003, 0xffffffff) + ITEM + struct.pack('<IHHI', 8, 9, 0x1004, 0) + SEQUENCE_END + bytes(4)
               + ITEM_END + bytes(4) + SEQUENCE_END + bytes(4))
    both = undefined(raw[dataset:])
    first = both.index(struct.pack('<HH', 0x20, 0x0d))  # the first element after group 8, where the private one goes
    same = [written('both.dcm', both), written('sequences.dcm', undefined(raw[dataset:], True, False)),
            written('items.dcm', undefined(raw[dataset:], False, True)), written('unknown.dcm', both[:first] + unknown + both[first:])]
    subprocess.run([str(tmp/'test'),str(file),'same',*same],check=True)
    # Without one of its delimiters the end of a sequence is not known.
    pixels = both.rindex(struct.pack('<HH2s', 0x7fe0, 0x10, b'OB'))
    last = both.rindex(SEQUENCE_END, 0, pixels)
    assert last + 8 == pixels
    item = both.rindex(ITEM_END, 0, last)
    nested = struct.pack('<HH2sHI', 9, 0x1001, b'SQ', 0, 0xffffffff) + ITEM + b'\xff'*4
    subprocess.run([str(tmp/'test'),same[0],'unclosed', written('no-sequence-end.dcm', both[:last] + both[pixels:]),
        written('no-item-end.dcm', both[:item] + both[item+8:]), written('cut.dcm', both[:last]),
        written('deep.dcm', nested*200000)],check=True)
    # Decode an explicitly supplied standard bit stream, independently of packBinary.
    raw = raw[:pixel_at+header] + bytes([0xd5,0]) + raw[pixel_at+header+len(value):]
    file.write_bytes(raw)
    subprocess.run([str(tmp/'test'),str(file),'decode'],check=True)
    meta_size = struct.unpack_from('<I',raw,140)[0]
    historical = raw[:138] + struct.pack('<H',meta_size) + raw[144:]
    file.write_bytes(historical)
    subprocess.run([str(tmp/'test'),str(file),'invalid'],check=True)
print('PASS: interoperable Part 10 meta, continuous LSB-first binary frames, even Pixel Data, standard bytes decoded, sequences and items of undefined length')
