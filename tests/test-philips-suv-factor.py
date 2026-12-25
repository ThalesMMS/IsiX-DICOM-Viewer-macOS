#!/usr/bin/env python3
"""The SUV scale factor of a Philips PET in counts is read in every VR it comes in.

Philips writes the factor from counts to SUV in the private element
(7053,1000), a DS. DCMTK's dictionary has no private tags, so the element of an
Implicit VR file, or of an Explicit VR one that went through a system that did
not know it and marked it UN, comes as bytes. They were not read, and the exam
had no SUV.

This writes the same synthetic PET (Units CNTS) in Implicit VR, in Explicit VR
with the element as DS and in Explicit VR with it as UN, reads each with the
reader DCMPix uses and hands it to the attribute reading of IsiXImaging: the
factor has to be the same and the image to have SUV. Bytes that are no number,
zero and a negative factor leave it without SUV, and the reading does not fail.

Usage: python test-philips-suv-factor.py [PRODUCTS_DIR]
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
from horos_reader import compile_reader, missing

products = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parents[1] / 'build/Build/Products/Debug').resolve()
why = missing(products)
if why:
    print('skipped: %s: PRODUCTS_DIR' % why, file=sys.stderr)
    raise SystemExit(2)

IMPLICIT, EXPLICIT = '1.2.840.10008.1.2', '1.2.840.10008.1.2.1'
PET = '1.2.840.10008.5.1.4.1.1.128'


def element(group, number, vr, value, explicit=True):
    if isinstance(value, str):
        value = value.encode('ascii')
        value += (b'\0' if vr == 'UI' else b' ') * (len(value) % 2)
    tag = struct.pack('<HH', group, number)
    if not explicit:
        return tag + struct.pack('<I', len(value)) + value
    if vr in ('OB', 'OW', 'UN'):
        return tag + vr.encode() + b'\0\0' + struct.pack('<I', len(value)) + value
    return tag + vr.encode() + struct.pack('<H', len(value)) + value


def pet(path, syntax, vr, factor):
    explicit = syntax == EXPLICIT
    us = lambda value: struct.pack('<H', value)
    meta = b''.join((element(2, 1, 'OB', b'\0\1'), element(2, 2, 'UI', PET), element(2, 3, 'UI', '1.2.3.4.5'),
                     element(2, 0x10, 'UI', syntax), element(2, 0x12, 'UI', '1.2.3')))
    body = b''.join(element(*item, explicit=explicit) for item in (
        (0x08, 0x16, 'UI', PET), (0x08, 0x18, 'UI', '1.2.3.4.5'), (0x08, 0x60, 'CS', 'PT'),
        (0x20, 0x0D, 'UI', '1.2.3.4'), (0x20, 0x0E, 'UI', '1.2.3.4.1'),
        (0x28, 0x02, 'US', us(1)), (0x28, 0x04, 'CS', 'MONOCHROME2'), (0x28, 0x10, 'US', us(2)), (0x28, 0x11, 'US', us(2)),
        (0x28, 0x100, 'US', us(16)), (0x28, 0x101, 'US', us(16)), (0x28, 0x102, 'US', us(15)), (0x28, 0x103, 'US', us(0)),
        (0x54, 0x1001, 'CS', 'CNTS'), (0x54, 0x1102, 'CS', 'START'),
        (0x7053, 0x10, 'LO', 'Philips PET Private Group'), (0x7053, 0x1000, vr, factor),
        (0x7FE0, 0x10, 'OW', bytes(8))))
    path.write_bytes(bytes(128) + b'DICM' + element(2, 0, 'UL', struct.pack('<I', len(meta))) + meta + body)


program = r'''
#import <Foundation/Foundation.h>
#import <DCM/DCM.h>
#import "HorosDCMTKObject.h"
#import "IsiXImaging-Swift.h"
extern "C" void HorosTestRegisterDecoders(void);

int main(int argc, char **argv) { @autoreleasepool {
    HorosTestRegisterDecoders();
    for (int i = 1; i < argc; i++)
    {
        DCMObject *object = [HorosDCMTKObject objectWithContentsOfFile: [NSString stringWithUTF8String: argv[i]]];
        IsiXImageAttributeLoad *load = [[IsiXImageAttributeLoad new] autorelease];
        const BOOL read = object && [load readImageFrom: (id<IsiXDICOMAttributeSource>) object];
        BOOL correctsDose = NO;
        const BOOL hasSUV = [IsiXSUVComputation hasSUVWithUnits: load.units decayCorrection: load.decayCorrection
            philipsFactor: load.philipsFactor decayFactor: load.decayFactor halflife: load.halflife injection: nil
            acquisition: nil dose: load.radionuclideTotalDose isRGB: load.isRGB correctsDose: &correctsDose];
        printf("%d %.6f %d\n", read, load.philipsFactor, hasSUV);
    }
    return 0;
}}
'''

FACTOR, NONE = '1 0.000561 1', '1 0.000000 0'
CASES = [('Implicit VR', IMPLICIT, 'DS', '0.000561', FACTOR), ('Explicit VR, DS', EXPLICIT, 'DS', '0.000561', FACTOR),
         ('Explicit VR, UN', EXPLICIT, 'UN', '0.000561', FACTOR),
         ('no number', EXPLICIT, 'UN', b'\1\2\3\4', NONE), ('zero', IMPLICIT, 'DS', '0', NONE), ('negative', IMPLICIT, 'DS', '-1', NONE)]

with tempfile.TemporaryDirectory(prefix='horos-philips-factor-') as tmp:
    work = Path(tmp)
    (work / 'bin').mkdir()
    (work / 'test.m').write_text(program)
    compile_reader(products, work / 'test.m', work / 'bin/test', work)
    files = []
    for index, (_, syntax, vr, factor, _) in enumerate(CASES):
        files.append(work / ('%d.dcm' % index))
        pet(files[-1], syntax, vr, factor)
    run = subprocess.run([str(work / 'bin/test'), *map(str, files)], capture_output=True, text=True, timeout=120)

answers = run.stdout.splitlines()
failures = ['%s: read, factor and SUV are %r, expected %r' % (case[0], answer, case[4])
            for case, answer in zip(CASES, answers) if answer != case[4]]
if run.returncode or len(answers) != len(CASES):
    failures.append('the reading of the files ended with %d after %d answers: %s' % (run.returncode, len(answers), run.stderr[-800:]))
for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print('PASS: the Philips factor is read in Implicit VR, as DS and as UN; bytes that are no number, zero and a negative one give no SUV')
