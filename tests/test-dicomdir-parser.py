#!/usr/bin/env python3
"""DicomDirParser reads dcmdump's whole output and never waits for a dcmdump that did not start.

DicomDirParser.swift is compiled as it is, with the real HorosObjCException. A
fake dcmdump beside the test binary (the parser runs <resourcePath>/dcmdump)
prints Referenced File IDs the way `dcmdump +L +P 0004,1500` does, in small
writes with pauses between them:
- missing: no dcmdump. The parser used to wait forever, holding the lock of
  every DICOMDIR read; two parsers in a row must return at once, empty.
- latin1: three names in Latin-1. Reads that did not decode as UTF-8 were
  dropped; all three files must be found.
- utf8: twenty names of multi-byte characters, a character cut between two
  writes. The parser stopped at the UTF-16 length of a UTF-8 buffer and lost
  the last names; all twenty must be found.
- fileset: normal names, mixed case and extensions, and an internal symlink
  resolve. References through links outside the file-set are refused.
- denied: the folder of the DICOMDIR cannot be listed, as in the App Sandbox
  when the DICOMDIR alone was chosen. No file, and the import can tell it from
- absent: a folder that is read and has none of the files named.
- many: 20,000 names and as many files, every other one not named. The search
  through the list took a time that grew with the square of their number, and
  does not end within the limit of this test. A name ending in a dot, as
  those of some scanners do, is still found.
- partial: of three files named, one is not there, one has another extension,
  which is not read, and one another case. Only the first is missing.
- stopped: the reading ends when the caller says so.
The depth counter is checked in the source: one per parser, not a static.

`<git revision>` as an optional argument reads the parser from that revision,
the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from isix_modules import module_flags

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
path = 'Horos/Sources/DicomDirParser.swift'
source = (subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
          if revision else (root / path).read_text())

failures = []
if re.search(r'static var validFilePathDepth', source):
    failures.append('the depth counter is still shared by every parser and thread')

LATIN1 = ['IMGÉ%d' % n for n in range(1, 4)]
UTF8 = ['ÉÉÉÉÉÉÉÉÉÉ%02d' % n for n in range(1, 21)]
FILE_SET_IDS = [r'DIR\PLAIN', r'DIR\LOCAL', r'DIR\ESCAPE', r'LINK\OUT',
                r'..\fileset-outside\OUT', '/OUT', r'DIR/PLAIN', r'DIR\\PLAIN']

# Half the names, some of their files with an extension; 20 names that end in a
# dot, as their files do; and as many files again that are not named.
MANY = ['IM%05d%s' % (n, '.dcm' if n % 100 == 2 else '') for n in range(0, 20000, 2)]
MANY += ['IM%05d.' % n for n in range(1, 2000, 100)]
MANY += ['XX%05d' % n for n in range(10000)]
ABSENT = [r'DIR\GONE1', r'DIR\GONE2']
PARTIAL = [r'DIR\HERE', r'DIR\GONE1', r'DIR\OTHER']

fake = r'''#!/usr/bin/python3
import os, sys, time
here = os.path.dirname(os.path.abspath(__file__))
mode = open(os.path.join(here, 'mode')).read().strip()
names = {'many': [], 'stopped': [], 'latin1': %r, 'utf8': %r, 'fileset': %r, 'denied': %r, 'absent': %r, 'partial': %r}[mode]
encoding = 'latin-1' if mode == 'latin1' else 'utf-8'
out = sys.stdout.buffer
out.write(b'\n# Dicom-File-Format\n')
if mode in ('many', 'stopped'):
    ids = ['DIR\\IM%%05d%%s' %% (n, '.' if n %% 100 == 1 else '') for n in range(20000)]
    out.write(b''.join(b'(0004,1500) CS [' + i.encode() + b'] # 12, 2 ReferencedFileID\n' for i in ids))
    sys.exit(0)
for name in names:
    file_id = name if mode in ('fileset', 'denied', 'absent', 'partial') else 'DIR\\' + name
    line = ('(0004,1500) CS [' + file_id + '] # 12, 2 ReferencedFileID\n').encode(encoding)
    cut = line.index(b'[') + 7
    out.write(line[:cut]); out.flush(); time.sleep(0.02)
    out.write(line[cut:]); out.flush(); time.sleep(0.02)
''' % (LATIN1, UTF8, FILE_SET_IDS, FILE_SET_IDS, ABSENT, PARTIAL)

main = r'''
import Foundation
import IsiXDatabase
let folder = CommandLine.arguments[1]
let start = Date()
for _ in 0..<2 {
    let parser = DicomDirParser(folder + "/DICOMDIR")
    let files = NSMutableArray()
    if folder.hasSuffix("/stopped") { parser.continuing = { files.count < 10 } }
    parser.parseArray(files)
    print("found \(files.count)")
    switch DicomdirRefusal(folder + "/DICOMDIR", files: files.count, listingError: parser.listingError)?.reason {
    case .noAccess: print("reason noAccess")
    case .filesNotFound: print("reason filesNotFound")
    case nil: print("reason none")
    }
    if folder.hasSuffix("/partial") { print("missing \(parser.missingFiles().map { $0.dropFirst(folder.count + 1) })") }
    for case let file as String in files {
        print("file \(file.dropFirst(folder.count + 1))")
    }
}
print(String(format: "seconds %.1f", Date().timeIntervalSince(start)))
'''

with tempfile.TemporaryDirectory(prefix='horos-dicomdir-parser-') as tmp:
    p = Path(tmp)
    (p / 'DicomDirParser.swift').write_text(source)
    (p / 'main.swift').write_text(main)
    (p / 'bridging.h').write_text('#import <Cocoa/Cocoa.h>\n#import "HorosObjCException.h"\n'
                                  'extern void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);\n')
    (p / 'n2.m').write_text('#import <Foundation/Foundation.h>\n'
                            'void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf) { NSLog(@"%@", e); }\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(root / 'Horos/Sources'),
                    str(root / 'Horos/Sources/HorosObjCException.m'), '-o', str(p / 'HorosObjCException.o')], check=True)
    subprocess.run(['xcrun', 'clang', '-c', str(p / 'n2.m'), '-o', str(p / 'n2.o')], check=True)
    modules = module_flags('IsiXDatabase', p / 'modules') if 'import IsiXDatabase' in source else []
    subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(p / 'bridging.h'), *modules,
                    '-Xcc', '-I' + str(root / 'Horos/Sources'), str(p / 'DicomDirParser.swift'), str(p / 'main.swift'),
                    str(root / 'Horos/Sources/HorosObjCException+Guards.swift'),
                    str(p / 'HorosObjCException.o'), str(p / 'n2.o'), '-o', str(p / 'parser')], check=True, capture_output=True)

    for mode, names in (('missing', []), ('latin1', LATIN1), ('utf8', UTF8), ('fileset', ['plain.dcm']),
                        ('denied', ['plain.dcm']), ('absent', ['other']),
                        ('partial', ['here.dcm', 'other.ima']),
                        ('many', MANY), ('stopped', MANY[:20])):
        dicomdir = p / mode
        (dicomdir / 'DIR').mkdir(parents=True)
        (dicomdir / 'DICOMDIR').write_bytes(b'')
        for name in names:
            (dicomdir / 'DIR' / name).write_bytes(b'x')
        if mode == 'fileset':
            outside = p / 'fileset-outside'
            outside.mkdir()
            (outside / 'OUT').write_bytes(b'x')
            (dicomdir / 'DIR' / 'local.DCM').symlink_to('plain.dcm')
            (dicomdir / 'DIR' / 'escape.dcm').symlink_to(outside / 'OUT')
            (dicomdir / 'LINK').symlink_to(outside, target_is_directory=True)
        if mode == 'denied':
            dicomdir.chmod(0o311)
        tool = p / 'dcmdump'
        if mode == 'missing':
            tool.unlink(missing_ok=True)
        else:
            tool.write_text(fake)
            tool.chmod(0o755)
            (p / 'mode').write_text(mode)
        try:
            done = subprocess.run([str(p / 'parser'), str(dicomdir)], capture_output=True, text=True, timeout=30)
            found = [int(n) for n in re.findall(r'found (\d+)', done.stdout)]
            seconds = float(re.search(r'seconds ([\d.]+)', done.stdout).group(1)) if 'seconds' in done.stdout else None
        except subprocess.TimeoutExpired:
            found, seconds = [], None
        if mode == 'denied':
            dicomdir.chmod(0o755)
        expected = 2 if mode == 'fileset' else 10020 if mode == 'many' else 10 if mode == 'stopped' else 0 if mode in ('denied', 'absent') else 1 if mode == 'partial' else len(names)
        reason = {'denied': 'noAccess', 'absent': 'filesNotFound', 'missing': 'filesNotFound'}.get(mode, 'none')
        if found != [expected, expected]:
            failures.append(f'{mode}: found {found or "nothing (the parser did not return in 30 s)"}, expected {expected} twice')
        elif re.findall(r'^reason (\w+)$', done.stdout, re.MULTILINE) != [reason, reason]:
            failures.append(f'{mode}: the reason is not {reason} twice: {done.stdout}')
        elif mode == 'fileset' and sorted(re.findall(r'^file (.+)$', done.stdout, re.MULTILINE)) != [
            'DIR/local.DCM', 'DIR/local.DCM', 'DIR/plain.dcm', 'DIR/plain.dcm'
        ]:
            failures.append(f'{mode}: imported files other than the two in-file-set references: {done.stdout}')
        elif mode == 'partial' and done.stdout.count('missing ["DIR/GONE1"]') != 2:
            failures.append(f'partial: the file that is not there is not told: {done.stdout}')
        elif mode == 'missing' and seconds is not None and seconds > 5:
            failures.append(f'missing: two parsers took {seconds} s without a dcmdump')
        else:
            print(f'pass {mode}: {expected} of {expected}, twice' + (f', {seconds} s' if mode in ('missing', 'many') else ''))

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: missing dcmdump, Latin-1 and UTF-8 names, file-set containment, a folder that may not be listed told from files that are not there, and parser-local depth')
