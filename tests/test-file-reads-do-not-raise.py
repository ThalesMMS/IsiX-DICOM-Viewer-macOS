#!/usr/bin/env python3
"""A file that opens but cannot be read does not stop the app.

`FileHandle.readData(ofLength:)`, `readDataToEndOfFile()`, `seekToEndOfFile()`
and the other calls of the first API raise an Objective-C exception
(`NSFileHandleOperationException`) when the system call fails. Swift cannot
catch it, so a file that opens and then fails to read ended the process: an
import that met such a file on a medium, a share or a device crashed in the
check for the DICOM magic. `read(upToCount:)`, `readToEnd()`, `seekToEnd()`,
`write(contentsOf:)` and `close()` throw a Swift error instead.

The device `/dev/dtracehelper` opens for reading and fails every read, which is
the case. A link named `.dcm` that points to it reaches the code that looks for
the magic. The control shows that the old call still stops a process on it, so
the check is not vacuous; `ImportRefusals.reason(for:)`, compiled from the app's
source, must answer for it instead of stopping. The rest is checked in source:
no file handle opened on a path or URL calls the raising API.
"""
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []
device = '/dev/dtracehelper'
refusals = root / 'Horos/Sources/ImportRefusals.swift'

CONTROL = '''
import Foundation
let handle = FileHandle(forReadingAtPath: CommandLine.arguments[1])!
_ = handle.readData(ofLength: 132)
print("read")
'''

DRIVER = '''
import Foundation
print(ImportRefusals.reason(for: CommandLine.arguments[1]))
'''


def build(directory, name, sources, main):
    # Top-level code is allowed only in a file called main.swift.
    folder = Path(directory) / (name + '-source')
    folder.mkdir()
    (folder / 'main.swift').write_text(main)
    binary = Path(directory) / name
    built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary)]
                           + [str(s) for s in sources] + [str(folder / 'main.swift')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode != 0:
        failures.append('%s does not compile:\n%s' % (name, built.stderr[-1500:]))
        return None
    return binary


if not os.path.exists(device):
    print('SKIP: %s is not on this Mac' % device)
    sys.exit(2)

with tempfile.TemporaryDirectory(prefix='horos-unreadable-') as directory:
    link = Path(directory) / 'unreadable.dcm'
    link.symlink_to(device)

    control = build(directory, 'control', [], CONTROL)
    if control:
        run = subprocess.run([str(control), str(link)], capture_output=True, text=True, timeout=60)
        if run.returncode == 0:
            print('SKIP: reading %s no longer fails here; the case cannot be made' % device)
            sys.exit(2)
        if 'NSFileHandleOperationException' not in run.stderr:
            failures.append('the control stopped without the file handle exception: %s' % run.stderr[-400:])

    driver = build(directory, 'driver', [refusals], DRIVER)
    if driver:
        run = subprocess.run([str(driver), str(link)], capture_output=True, text=True, timeout=60)
        if run.returncode != 0:
            failures.append('the refusal report stopped on a file that cannot be read: %s' % run.stderr[-400:])
        elif run.stdout.strip() != 'cannot be read':
            failures.append('the refusal report says %r of a file that cannot be read' % run.stdout.strip())

# In source: a handle opened on a file never calls the raising API.
RAISING = re.compile(r'\.(readData\(ofLength|readDataToEndOfFile\(\)|seekToEndOfFile\(\)|seek\(toFileOffset'
                     r'|truncateFile\(atOffset|availableData\b|offsetInFile\b|write\((?!contentsOf))')
OPENED = re.compile(r'\b(?:let|var|guard\s+let|if\s+let)\s+(\w+)\s*=\s*[^\n]*FileHandle\(\s*for(?:Reading|Writing|Updating)'
                    r'(?:AtPath|From|To)?\s*:')
# The versioned sources only: build folders hold generated Swift of their own.
listed = subprocess.run(['git', '-C', str(root), 'ls-files', '--', 'Horos/Sources', 'Nitrogen/Sources', 'Modules',
                         'Plugins/BuiltIn', 'Decompress'], capture_output=True, text=True).stdout.split()
sources = [root / p for p in listed if p.endswith('.swift') and '/Tests/' not in p and (root / p).exists()]
checked = 0
for path in sources:
    text = path.read_text(encoding='utf-8', errors='replace')
    names = set(OPENED.findall(text))
    if not names:
        continue
    checked += 1
    for number, line in enumerate(text.splitlines(), 1):
        for name in names:
            match = re.search(r'\b%s\s*\??' % re.escape(name) + RAISING.pattern, line)
            if match:
                failures.append('%s:%d: %s calls the raising FileHandle API: %s'
                                % (path.relative_to(root), number, name, line.strip()))

if checked == 0:
    failures.append('no file handle opened on a path was found: the source check looks in the wrong place')

if failures:
    print('FAIL:')
    for failure in failures:
        print(' -', failure)
    sys.exit(1)
print('PASS: a file that opens and cannot be read is refused, not fatal; %d sources open file handles '
      'and none calls the raising API' % checked)
