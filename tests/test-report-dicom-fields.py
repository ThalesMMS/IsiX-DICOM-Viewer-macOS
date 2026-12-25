#!/usr/bin/env python3
"""A report template's DICOM_FIELD gives dates, times and numbers of the file, not only texts.

The reader gives a DA, TM or DT as a date and a US or FD as a number. The field
took only a text, and of several values only the first: the marker went out of
the report with nothing in its place.

A synthetic file, read with the reader the application uses, answers
DCMAttribute.reportText for each kind of value, which is what
Reports.getDICOMStringValue puts in the report; the styles and the partial
dates are the module test's.

Usage: python test-report-dicom-fields.py [PRODUCTS_DIR]
       PRODUCTS_DIR (build/Build/Products/Debug unless given) is that of a build
       that left its DCMTK; exit 2 without one
"""
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from horos_reader import compile_reader, missing

root = Path(__file__).resolve().parents[1]
reports = (root / 'Horos/Sources/Reports.swift').read_text()
field = re.search(r'func getDICOMStringValue\(.*?\n    \}\n', reports, re.S).group(0)
if 'attribute.reportText()' not in field or 'attribute.value()' in field:
    print('FAIL: a DICOM_FIELD does not take the text of all the values of its attribute')
    sys.exit(1)

products = Path(sys.argv[1] if len(sys.argv) > 1 else root / 'build/Build/Products/Debug').resolve()
why = missing(products)
if why:
    print('skipped: %s: PRODUCTS_DIR' % why, file=sys.stderr)
    raise SystemExit(2)

CT, EXPLICIT = '1.2.840.10008.5.1.4.1.1.2', '1.2.840.10008.1.2.1'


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


def ct(path):
    meta = b''.join((element(2, 1, 'OB', b'\0\1'), element(2, 2, 'UI', CT), element(2, 3, 'UI', '1.2.3.4.5'),
                     element(2, 0x10, 'UI', EXPLICIT), element(2, 0x12, 'UI', '1.2.3')))
    body = b''.join(element(*item) for item in (
        (0x08, 0x08, 'CS', 'ORIGINAL\\PRIMARY\\AXIAL'), (0x08, 0x16, 'UI', CT), (0x08, 0x18, 'UI', '1.2.3.4.5'),
        (0x08, 0x22, 'DA', '20240305'), (0x08, 0x2A, 'DT', '20240305143015.250000'), (0x08, 0x33, 'TM', '143015.250000'),
        (0x08, 0x60, 'CS', 'CT'), (0x08, 0x70, 'LO', 'Synthetic Maker'),
        (0x18, 0x9087, 'FD', struct.pack('<d', 1000.5)), (0x20, 0x0D, 'UI', '1.2.3.4'), (0x20, 0x0E, 'UI', '1.2.3.4.1'),
        (0x28, 0x10, 'US', struct.pack('<H', 512)), (0x28, 0x30, 'DS', '0.50\\0.75')))
    path.write_bytes(bytes(128) + b'DICM' + element(2, 0, 'UL', struct.pack('<I', len(meta))) + meta + body)


program = r'''
#import <Foundation/Foundation.h>
#import <DCM/DCM.h>
#import "HorosDCMTKObject.h"
extern "C" void HorosTestRegisterDecoders(void);

int main(int argc, char **argv) { @autoreleasepool {
    HorosTestRegisterDecoders();
    DCMObject *object = [HorosDCMTKObject objectWithContentsOfFile: [NSString stringWithUTF8String: argv[1]]];
    NSDateFormatter *day = [[NSDateFormatter new] autorelease];
    day.dateStyle = NSDateFormatterShortStyle;
    NSDateComponents *parts = [[NSDateComponents new] autorelease];
    parts.year = 2024; parts.month = 3; parts.day = 5;
    printf("%s\n", [day stringFromDate: [[NSCalendar calendarWithIdentifier: NSCalendarIdentifierGregorian] dateFromComponents: parts]].UTF8String);
    for (int i = 2; i < argc; i++)
    {
        DCMAttribute *attribute = [object attributeWithName: [NSString stringWithUTF8String: argv[i]]];
        printf("%s\n", ([attribute reportText] ?: @"(none)").UTF8String);
    }
    return 0;
}}
'''

EXPECTED = {'AcquisitionDate': '{day}', 'ContentTime': '14:30:15', 'AcquisitionDateTime': '{day} 14:30:15', 'Rows': '512',
            'DiffusionBValue': '1000.5', 'PixelSpacing': '0.50, 0.75', 'ImageType': 'ORIGINAL, PRIMARY, AXIAL',
            'Manufacturer': 'Synthetic Maker', 'StationName': '(none)'}

with tempfile.TemporaryDirectory(prefix='isix-report-fields-') as tmp:
    work = Path(tmp)
    (work / 'bin').mkdir()
    (work / 'test.m').write_text(program)
    compile_reader(products, work / 'test.m', work / 'bin/test', work)
    ct(work / 'ct.dcm')
    run = subprocess.run([str(work / 'bin/test'), str(work / 'ct.dcm'), *EXPECTED], capture_output=True, text=True, timeout=120)

day, *answers = run.stdout.splitlines() or ['']
failures = ['%s is %r, expected %r' % (name, answer, expected.format(day=day))
            for (name, expected), answer in zip(EXPECTED.items(), answers) if answer != expected.format(day=day)]
if run.returncode or len(answers) != len(EXPECTED):
    failures.append('the reading ended with %d after %d answers: %s' % (run.returncode, len(answers), run.stderr[-800:]))
for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print('PASS: dates, times, numbers and every value of a list of the file reach the report; an absent field stays empty')
