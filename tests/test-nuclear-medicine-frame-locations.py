#!/usr/bin/env python3
"""The import files each frame of a gated SPECT at the slice it shows.

A gated reconstruction holds the slices of every phase of the cycle in one
file. All its frames were filed at one slice location, and the 4D player, which
cuts a series into its times by the locations, made a time of every frame. The
place of a frame is that of IsiXImaging's NuclearMedicineFrames, the one the
viewer draws it at.

This takes from DicomFile+DICOMReading.swift the object that answers the module
from the file (NuclearMedicineItem) and the lines of readFrames that use it,
compiles them over the DCMTK adapters, as the application does, and reads small
synthetic files, in Explicit and Implicit VR: a gated axial and a gated coronal
reconstruction, and files without a valid Slice Vector, which keep the location
of the object. The locations of the gated ones, cut as the 4D player cuts them,
are one time per phase.

Usage: python test-nuclear-medicine-frame-locations.py [PRODUCTS_DIR]
       PRODUCTS_DIR (build/Build/Products/Debug unless given) is that of a build
       that left its DCMTK; exit 2 without one
"""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import isix_modules
from horos_reader import ADAPTERS, compile_reader, missing

ROOT = Path(__file__).resolve().parents[1]
READER = (ROOT / 'Horos/Sources/DicomFile+DICOMReading.swift').read_text(encoding='utf-8')
FIELDS = (ROOT / 'Horos/Sources/DicomFile+DCMTKFields.swift').read_text(encoding='utf-8')


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at) + len(end)]


products = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / 'build/Build/Products/Debug').resolve()
probe = '''
import Foundation
import IsiXDICOMFile
import IsiXImaging

enum DicomFileTag { static let numberOfFrames: UInt32 = 0x0028_0008 }

''' + between(FIELDS, 'func dicomFileString(', '\n}\n') + between(READER, 'private final class NuclearMedicineItem', '\n}\n') + '''
@objc(FrameProbe) public final class FrameProbe: NSObject {
    /// The locations of the frames, and into how many times the 4D player cuts them.
    @objc public static func read(_ path: String) -> String {
        guard let file = try? IsiXDCMTKFile.file(atPath: path) else { return "unreadable" }
        let dataset = file.dataset, sliceLocations = NSMutableArray()
''' + between(READER, '        if sliceLocations.count == 0 {\n', '\n        }\n') + '''
        let locations = sliceLocations.map { ($0 as! NSNumber).floatValue }
        let times = locations.isEmpty ? [] : SeriesSplitting.movieGroups(sliceLocations: locations)
        return locations.map { String(format: "%g", $0) }.joined(separator: ",") + " " + times.map { String($0.count) }.joined(separator: "+")
    }
}
'''

program = r'''
#import <Foundation/Foundation.h>
extern "C" void HorosTestRegisterDecoders(void);
@interface FrameProbe : NSObject
+ (NSString *)read:(NSString *)path;
@end
int main(int argc, char **argv) { @autoreleasepool {
    HorosTestRegisterDecoders();
    for (int i = 1; i < argc; i++) printf("%s\n", [FrameProbe read: [NSString stringWithUTF8String: argv[i]]].UTF8String);
    return 0;
}}
'''


def element(group, number, vr, value, explicit=True):
    if isinstance(value, str):
        value = value.encode('ascii')
        value += (b'\0' if vr == 'UI' else b' ') * (len(value) % 2)
    elif isinstance(value, list):
        value = struct.pack('<%dH' % len(value), *value)
    tag = struct.pack('<HH', group, number)
    if not explicit:
        return tag + struct.pack('<I', len(value)) + value
    if vr in ('OB', 'OW', 'SQ'):
        return tag + vr.encode() + b'\0\0' + struct.pack('<I', len(value)) + value
    return tag + vr.encode() + struct.pack('<H', len(value)) + value


def reconstruction(path, frames, orientation, slices=None, spacing='4.8', explicit=True):
    """An NM file of `frames` 2 by 2 frames, whose first slice is at (-150, -100, 50)."""
    nm, syntax = '1.2.840.10008.5.1.4.1.1.20', '1.2.840.10008.1.2' + ('.1' if explicit else '')
    detector = element(0x20, 0x32, 'DS', '-150\\-100\\50', explicit) + element(0x20, 0x37, 'DS', orientation, explicit)
    item = struct.pack('<HHI', 0xFFFE, 0xE000, len(detector)) + detector
    meta = b''.join((element(2, 1, 'OB', b'\0\1'), element(2, 2, 'UI', nm), element(2, 3, 'UI', '1.2.3.4.5'),
                     element(2, 0x10, 'UI', syntax), element(2, 0x12, 'UI', '1.2.3')))
    values = [(0x08, 0x16, 'UI', nm), (0x08, 0x18, 'UI', '1.2.3.4.5'), (0x08, 0x60, 'CS', 'NM'), (0x18, 0x88, 'DS', spacing),
              (0x20, 0x0D, 'UI', '1.2.3.4'), (0x20, 0x0E, 'UI', '1.2.3.4.1'),
              (0x28, 0x02, 'US', [1]), (0x28, 0x04, 'CS', 'MONOCHROME2'), (0x28, 0x08, 'IS', str(frames)),
              (0x28, 0x10, 'US', [2]), (0x28, 0x11, 'US', [2]), (0x28, 0x100, 'US', [16]), (0x28, 0x101, 'US', [16]),
              (0x28, 0x102, 'US', [15]), (0x28, 0x103, 'US', [0]), (0x54, 0x22, 'SQ', item)]
    if slices:
        values.append((0x54, 0x80, 'US', slices))
    values.append((0x7FE0, 0x10, 'OW', bytes(8 * frames)))
    path.write_bytes(bytes(128) + b'DICM' + element(2, 0, 'UL', struct.pack('<I', len(meta))) + meta
                     + b''.join(element(*value, explicit=explicit) for value in values))


why = missing(products)
if why:
    print('skipped: %s: PRODUCTS_DIR' % why, file=sys.stderr)
    raise SystemExit(2)

AXIAL, CORONAL = '1\\0\\0\\0\\1\\0', '1\\0\\0\\0\\0\\-1'
CASES = [
    ('two phases of three axial slices', dict(frames=6, orientation=AXIAL, slices=[1, 2, 3] * 2), '50,54.8,59.6,50,54.8,59.6 3+3'),
    ('the same in Implicit VR', dict(frames=6, orientation=AXIAL, slices=[1, 2, 3] * 2, explicit=False), '50,54.8,59.6,50,54.8,59.6 3+3'),
    ('each slice in its two phases', dict(frames=6, orientation=AXIAL, slices=[1, 1, 2, 2, 3, 3]), '50,50,54.8,54.8,59.6,59.6 3+3'),
    ('coronal, away from the normal', dict(frames=6, orientation=CORONAL, slices=[1, 2, 3] * 2, spacing='-4'),
     '-100,-104,-108,-100,-104,-108 3+3'),
    ('not gated', dict(frames=3, orientation=AXIAL, slices=[1, 2, 3]), '50,54.8,59.6 3'),
    ('no Slice Vector', dict(frames=3, orientation=AXIAL), ' '),
    ('a vector too short', dict(frames=3, orientation=AXIAL, slices=[1, 2]), ' '),
    ('a slice out of range', dict(frames=3, orientation=AXIAL, slices=[1, 2, 9]), ' '),
]

with tempfile.TemporaryDirectory(prefix='horos-nm-frames-') as tmp:
    work = Path(tmp)
    (work / 'bin').mkdir()
    modules = work / 'modules'
    target = ['-target', 'arm64-apple-macos15.0']
    isix_modules.build_module('IsiXDICOMDataset', modules, target)
    (work / 'probe.swift').write_text(probe, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-module-name', 'FrameProbe', *target, '-c',
                            '-import-objc-header', str(ADAPTERS / 'IsiXDCMTKFile.h'), '-I', str(modules),
                            str(work / 'probe.swift'), '-o', str(work / 'probe.o')], capture_output=True, text=True)
    if built.returncode:
        print('FAIL: the reading of the frames does not compile: ' + built.stderr[-3000:])
        sys.exit(1)
    (work / 'test.m').write_text(program)
    compile_reader(products, work / 'test.m', work / 'bin/test', work, extra=[str(work / 'probe.o')])
    files = []
    for index, (_, values, _) in enumerate(CASES):
        files.append(work / ('%d.dcm' % index))
        reconstruction(files[-1], **values)
    run = subprocess.run([str(work / 'bin/test'), *map(str, files)], capture_output=True, text=True, timeout=120)

answers = run.stdout.split('\n')[:-1]
failures = ['%s: the frames are at %r, expected %r' % (case[0], answer, case[2]) for case, answer in zip(CASES, answers) if answer != case[2]]
if run.returncode or len(answers) != len(CASES):
    failures.append('the reading ended with %d after %d answers: %s' % (run.returncode, len(answers), run.stderr[-800:]))
for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print('PASS: the frames of a gated reconstruction are filed at the slices they show, one time per phase; a file without a valid '
      'Slice Vector is filed as before')
