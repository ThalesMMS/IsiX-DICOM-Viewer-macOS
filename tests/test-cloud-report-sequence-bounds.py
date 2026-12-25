#!/usr/bin/env python3
"""Native identity reader must stay within each defined-length DICOM container,
never read the Pixel Data as elements and refuse what nests too deep: it reads
on the stack of the import's thread."""
import argparse
import json
from pathlib import Path
import struct
import subprocess
import tempfile

import isix_modules

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--baseline')
args = parser.parse_args()


def element(tag, vr, value, endian='<', implicit=False, undefined=False):
    if len(value) % 2:
        value += b'\0' if vr == 'UI' else b' '
    length = 0xffffffff if undefined else len(value)
    head = struct.pack(endian + 'HH', *tag)
    if implicit:
        head += struct.pack(endian + 'I', length)
    elif vr in ('SQ', 'UT', 'OB'):
        head += vr.encode() + b'\0\0' + struct.pack(endian + 'I', length)
    else:
        head += vr.encode() + struct.pack(endian + 'H', length)
    return head + value


def item(value, endian='<', undefined=False):
    result = struct.pack(endian + 'HHI', 0xfffe, 0xe000,
                         0xffffffff if undefined else len(value)) + value
    return result + (struct.pack(endian + 'HHI', 0xfffe, 0xe00d, 0) if undefined else b'')


def fixture(endian='<', implicit=False, undefined_sequence=False, undefined_item=False, count=1):
    def el(tag, vr, value, **kw):
        return element(tag, vr, value, endian, implicit, **kw)
    refs = [f'2.25.{200 + n}' for n in range(count)]
    value = b''.join(item(el((8, 0x1155), 'UI', uid.encode()), endian, undefined_item) for uid in refs)
    sequence = el((8, 0x1110), 'SQ', value, undefined=undefined_sequence)
    if undefined_sequence:
        sequence += struct.pack(endian + 'HHI', 0xfffe, 0xe0dd, 0)
    syntax = '1.2.840.10008.1.2' if implicit else ('1.2.840.10008.1.2.2' if endian == '>' else '1.2.840.10008.1.2.1')
    data = b'\0' * 128 + b'DICM' + element((2, 0x10), 'UI', syntax.encode())
    data += el((8, 0x16), 'UI', b'1.2.840.10008.5.1.4.1.1.88.11') + sequence
    # These tags are outside both the item and sequence, so they must not
    # become referenced StudyInstanceUIDs when a child reader reaches its end.
    data += el((8, 0x1155), 'UI', b'2.25.9000')
    data += el((0x20, 0x0d), 'UI', b'2.25.100')
    return data, refs


def end_of_sequence():
    return struct.pack('<HHI', 0xfffe, 0xe0dd, 0)


def nested(levels, undefined, value=b''):
    """`levels` sequences, each in the item of the one around it."""
    for _ in range(levels):
        value = element((8, 0x1110), 'SQ', item(value, undefined=undefined), undefined=undefined)
        if undefined:
            value += end_of_sequence()
    return value


def compressed(tag_value):
    """Pixel Data in fragments, after an empty offset table."""
    return element((0x7fe0, 0x10), 'OB', item(b'') + item(tag_value), undefined=True) + end_of_sequence()


def report(*parts):
    return (b'\0' * 128 + b'DICM' + element((2, 0x10), 'UI', b'1.2.840.10008.1.2.1')
            + element((8, 0x16), 'UI', b'1.2.840.10008.5.1.4.1.1.88.11') + element((8, 0x60), 'CS', b'DOC')
            + b''.join(parts))


STUDY = element((0x20, 0x0d), 'UI', b'2.25.100')
REFERENCE = element((8, 0x1155), 'UI', b'2.25.300')
IN_FRAGMENT = element((8, 0x1155), 'UI', b'2.25.666')
OPEN_ITEM = struct.pack('<HHI', 0xfffe, 0xe000, 0xffffffff)
EVIDENCE = element((0x40, 0xa375), 'SQ', item(REFERENCE))
# File, and what is read of it: None is no identity at all.
REFERS = {'studyID': '2.25.100', 'referencedSOPInstanceUIDs': ['2.25.300']}
hostile = {
    'a fragment of 200,000 open items': (report(STUDY, EVIDENCE, compressed(OPEN_ITEM * 200_000)), REFERS),
    '200,000 open sequences': (report(STUDY, (struct.pack('<HH', 8, 0x1110) + b'SQ\0\0' + b'\xff' * 4 + OPEN_ITEM) * 200_000), None),
    '2,000 closed sequences': (report(nested(2_000, True), STUDY), None),
    '2,000 sequences with a length': (report(nested(2_000, False), STUDY), None),
    'an identifier in a fragment': (report(STUDY, EVIDENCE, compressed(IN_FRAGMENT)), REFERS),
    'an identifier in a fragment of an icon': (
        report(STUDY, element((0x88, 0x200), 'SQ', item(compressed(IN_FRAGMENT))), EVIDENCE), REFERS),
    'twenty open sequences': (report(nested(20, True, EVIDENCE), STUDY), REFERS),
    'twenty sequences with a length': (report(nested(20, False, EVIDENCE), STUDY), REFERS),
}

# On a thread with the stack an import has, not on the main one's.
driver = '''
import Foundation
let done = DispatchSemaphore(value: 0)
Thread {
    for path in CommandLine.arguments.dropFirst() {
        let result: Any = CloudReportAssociation.identity(fromFileAtPath: path) ?? NSNull()
        let data = try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .fragmentsAllowed])
        print(String(data: data, encoding: .utf8)!)
    }
    done.signal()
}.start()
done.wait()
'''
with tempfile.TemporaryDirectory(prefix='horos-cloud-sequence-') as directory:
    out = Path(directory)
    (out / 'main.swift').write_text(driver)
    source = root / 'Horos/Sources/CloudReportAssociation.swift'
    if args.baseline:
        source = out / 'CloudReportAssociation.swift'
        source.write_bytes(subprocess.check_output(['git', 'show',
            args.baseline + ':Horos/Sources/CloudReportAssociation.swift'], cwd=root))
    flags = isix_modules.module_flags('IsiXDatabase', out / 'modules') if 'import IsiXDatabase' in source.read_text() else []
    subprocess.run(['xcrun', 'swiftc', *flags, str(source), str(out / 'main.swift'),
                    '-o', str(out / 'probe')], check=True)
    cases = [dict(), dict(endian='>'), dict(implicit=True),
             dict(undefined_sequence=True), dict(undefined_item=True),
             dict(undefined_sequence=True, undefined_item=True), dict(count=512)]
    for index, options in enumerate(cases):
        data, refs = fixture(**options)
        path = out / f'case-{index}.dcm'
        path.write_bytes(data)
        try:
            run = subprocess.run([str(out / 'probe'), str(path)], check=True,
                                 text=True, capture_output=True, timeout=3)
        except subprocess.TimeoutExpired as exc:
            raise AssertionError('reader revisits siblings instead of making bounded progress') from exc
        identity = json.loads(run.stdout)
        assert identity['studyID'] == '2.25.100', identity
        assert set(identity.get('referencedStudyUIDs', [])) == set(refs), (
            'defined container leaked top-level tags into referenced studies', identity)
        assert identity['referencedSOPInstanceUIDs'] == ['2.25.9000'], identity
    for label, (data, expected) in hostile.items():
        path = out / 'hostile.dcm'
        path.write_bytes(data)
        run = subprocess.run([str(out / 'probe'), str(path)], text=True, capture_output=True, timeout=20)
        assert run.returncode == 0, f'{label}: the reader ended with {run.returncode}'
        identity = json.loads(run.stdout)
        if expected is None:
            assert identity is None, (label, identity)
        else:
            assert {key: (identity or {}).get(key) for key in expected} == expected, (label, identity)
print(f'PASS: 7 native cases; LE/BE/implicit, defined/undefined scopes and 512 sibling items; {len(hostile)} hostile files')
