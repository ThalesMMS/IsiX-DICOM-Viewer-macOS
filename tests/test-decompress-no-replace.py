#!/usr/bin/env python3
"""What a conversion through the Decompress service hands back never takes the place of a file.

With ListenerCompressionSettings at 2 the importer moves each image to
compress from INCOMING into DECOMPRESSION.noindex under a name that is free
there, and the helper writes the result back into INCOMING under that
name. When a scan is cut short by its time limit (LISTENERCHECKINTERVAL x 3),
the next scan reuses 1.dcm, 1-1.dcm... in the decompression folder, and the
helper's rename() put the second 1.dcm over the first before the importer had
indexed it: a 4000-file tree of 1.dcm/2.dcm lost 1920 files, with no refusal and
nothing in NOT READABLE.

Run against the built service, through the tests' client
(decompress_service.py), on synthetic files in a temporary folder:

1. two files of the same name converted one after the other into the same
   folder, for compress (JPEG 2000), decompressList and the no-conversion
   relocation: both stay, with their own SOP instance UIDs, the first under its
   name and the second beside it (1-1.dcm);
2. an archive expanded where a folder of its name already is: both stay;
3. a conversion in place still replaces its own source.

And, in the sources (IsiXDatabase's DecompressConversion, which places what
the service converts): no archive folder is swapped over an existing one, and
the destination is not removed before an archive is put back, and
the importer adds to the compression queue under the lock the worker takes it
with.

    python3 tests/test-decompress-no-replace.py [--helper PATH]

Without --helper it uses the service of build/Build/Products/Debug/IsiX DICOM
Viewer.app, or of build/Development; skipped (exit 2) when neither is built.
--helper names another Decompress.xpc, or an executable to run as it is.
"""
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys
import tempfile
import zipfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import decompress_service  # noqa: E402

helper = decompress_service.helper(sys.argv[1:])
if helper is None:
    print('skipped: needs the built Decompress service (build/Build/Products/Debug/IsiX DICOM Viewer.app or --helper PATH)',
          file=sys.stderr)
    raise SystemExit(2)

failures = []


def element(group, number, vr, value):
    if len(value) % 2:
        value += b'\0' if vr in (b'UI', b'OB') else b' '
    if vr in (b'OB', b'OW', b'UN', b'SQ', b'UT'):
        return struct.pack('<HH2sHI', group, number, vr, 0, len(value)) + value
    return struct.pack('<HH2sH', group, number, vr, len(value)) + value


def synthetic_ct(path, sop):
    """A 16 x 16 CT image in Explicit VR Little Endian, written by hand."""
    ct = b'1.2.840.10008.5.1.4.1.1.2'
    body = element(0x0002, 0x0001, b'OB', b'\0\1') + element(0x0002, 0x0002, b'UI', ct) \
        + element(0x0002, 0x0003, b'UI', sop) + element(0x0002, 0x0010, b'UI', b'1.2.840.10008.1.2.1') \
        + element(0x0002, 0x0012, b'UI', b'1.2.826.0.1.3680043.10.1024')
    meta = element(0x0002, 0x0000, b'UL', struct.pack('<I', len(body))) + body
    data = element(0x0008, 0x0016, b'UI', ct) + element(0x0008, 0x0018, b'UI', sop) \
        + element(0x0008, 0x0060, b'CS', b'CT') + element(0x0010, 0x0010, b'PN', b'SYNTHETIC^NOREPLACE') \
        + element(0x0010, 0x0020, b'LO', b'SYN-1024') \
        + element(0x0020, 0x000D, b'UI', b'1.2.826.0.1.3680043.10.1024.1') \
        + element(0x0020, 0x000E, b'UI', b'1.2.826.0.1.3680043.10.1024.2') \
        + element(0x0028, 0x0002, b'US', struct.pack('<H', 1)) + element(0x0028, 0x0004, b'CS', b'MONOCHROME2') \
        + element(0x0028, 0x0010, b'US', struct.pack('<H', 16)) + element(0x0028, 0x0011, b'US', struct.pack('<H', 16)) \
        + element(0x0028, 0x0100, b'US', struct.pack('<H', 16)) + element(0x0028, 0x0101, b'US', struct.pack('<H', 16)) \
        + element(0x0028, 0x0102, b'US', struct.pack('<H', 15)) + element(0x0028, 0x0103, b'US', struct.pack('<H', 0)) \
        + element(0x7FE0, 0x0010, b'OW', struct.pack('<256H', *range(256)))
    path.write_bytes(b'\0' * 128 + b'DICM' + meta + data)


def settings(folder, compression):
    codec = [{'modality': 'default', 'compression': compression, 'quality': 0}]
    path = folder / f'settings-{compression}.plist'
    path.write_bytes(plistlib.dumps({'CompressionSettings': codec, 'CompressionSettingsLowRes': codec,
                                     'DecompressMoveIfFail': False}))
    return path


def run(destination, plist, mode, source):
    return subprocess.run([str(helper), str(destination), 'SettingsPlist', str(plist), mode, str(source)],
                          capture_output=True, timeout=120)


with tempfile.TemporaryDirectory(prefix='horos-decompress-no-replace-') as folder:
    work = Path(folder)
    cases = (('compress', 3, 'compressed to JPEG 2000'), ('decompressList', 3, 'decompressed'),
             ('compress', 1, 'relocated without conversion'))
    for index, (mode, compression, label) in enumerate(cases):
        case = work / f'case-{index}'
        incoming = case / 'INCOMING'
        incoming.mkdir(parents=True)
        plist = settings(case, compression)
        uids = []
        for scan in (1, 2):
            # A study folder of its own for each, as the importer's two scans see them,
            # and the same name in the decompression folder each time.
            decompression = case / f'DECOMPRESSION-{scan}'
            decompression.mkdir()
            sop = f'1.2.826.0.1.3680043.10.1024.{index}.{scan}'.encode()
            uids.append(sop)
            synthetic_ct(decompression / '1.dcm', sop)
            result = run(incoming, plist, mode, decompression / '1.dcm')
            if result.returncode != 0:
                failures.append(f'{label}, scan {scan}: the conversion failed ({result.returncode}): '
                                + result.stderr.decode(errors='replace')[-400:])
            if (decompression / '1.dcm').exists():
                failures.append(f'{label}, scan {scan}: the source was left in the decompression folder')
        names = sorted(p.name for p in incoming.iterdir())
        if names != ['1-1.dcm', '1.dcm']:
            failures.append(f'{label}: expected 1.dcm and 1-1.dcm in INCOMING, found {names}')
        else:
            for name, sop in (('1.dcm', uids[0]), ('1-1.dcm', uids[1])):
                content = (incoming / name).read_bytes()
                if content[128:132] != b'DICM' or sop not in content:
                    failures.append(f'{label}: {name} is not the file of scan {uids.index(sop) + 1}')
        if list(case.rglob('.horos-*')):
            failures.append(f'{label}: a working file was left behind')
        if not failures:
            print(f'ok: two 1.dcm {label} into the same folder both stay')

    # An archive expanded where a folder of its name already is.
    case = work / 'archive'
    incoming, decompression = case / 'INCOMING', case / 'DECOMPRESSION'
    (incoming / 'a.zip').mkdir(parents=True)
    (incoming / 'a.zip' / 'earlier.dcm').write_bytes(b'not yet imported')
    decompression.mkdir()
    with zipfile.ZipFile(decompression / 'a.zip', 'w') as archive:
        archive.writestr('later.dcm', b'expanded now')
    result = run(incoming, settings(case, 3), 'decompressList', decompression / 'a.zip')
    earlier = incoming / 'a.zip' / 'earlier.dcm'
    later = incoming / 'a-1.zip' / 'later.dcm'
    if result.returncode != 0 or not earlier.is_file() or earlier.read_bytes() != b'not yet imported' \
            or not later.is_file() or later.read_bytes() != b'expanded now':
        failures.append('an archive expanded over a folder of its name: expected a.zip/earlier.dcm and '
                        f'a-1.zip/later.dcm, found {sorted(str(p.relative_to(incoming)) for p in incoming.rglob("*"))}')
    else:
        print('ok: an archive expanded where a folder of its name is leaves that folder alone')

    # In place, the converted file still replaces its source.
    case = work / 'in-place'
    case.mkdir()
    synthetic_ct(case / '1.dcm', b'1.2.826.0.1.3680043.10.1024.9')
    before = (case / '1.dcm').read_bytes()
    result = run('sameAsDestination', settings(case, 3), 'compress', case / '1.dcm')
    names = sorted(p.name for p in case.iterdir() if p.suffix == '.dcm')
    if result.returncode != 0 or names != ['1.dcm'] or (case / '1.dcm').read_bytes() == before:
        failures.append(f'a conversion in place no longer replaces its source: {names}, exit {result.returncode}')
    else:
        print('ok: a conversion in place replaces its own source')

placing = (root / 'Modules/IsiXDatabase/Sources/DecompressConversion.swift').read_text(encoding='utf-8')
extraction = re.search(r'static func extractDICOMArchive\(.*?\n    \}\n', placing, re.S)
if not extraction or 'renameWithoutReplacing(output, destination)' not in extraction.group(0) \
        or extraction.group(0).count('.exchange(output, with: destination)') != 1 or 'if !inPlace' not in extraction.group(0):
    failures.append('an expanded archive is still swapped over an existing folder other than the archive itself')
retry = re.search(r'static func returnArchiveForRetry\(.*?\n    \}\n', placing, re.S)
if not retry or 'removeItem(atPath: destination' in retry.group(0):
    failures.append('putting an archive back for another attempt still removes what is at the destination')
# The scan hands what it moved aside to the conversion queue, whose batches wait
# under one mutex: nothing added while the worker takes a batch stays behind in
# the decompression folder, which nothing reads again.
incoming = (root / 'Horos/Sources/IncomingAdmission.swift').read_text()
queue = (root / 'Modules/IsiXDatabase/Sources/ConversionQueue.swift').read_text()
enqueue = re.search(r'public nonisolated func enqueue\(.*?\n    \}\n', queue, re.S)
taken = re.search(r'private func startNext\(.*?\n    \}\n', queue, re.S)
if 'conversion.convertScanned(compressedPathArray, mode: mode)' not in incoming or not enqueue or not taken \
        or 'lanes.withLock' not in enqueue.group(0) or 'lanes.withLock' not in taken.group(0):
    failures.append('what the scan moved aside is not added and taken under the lock of the queue')

if failures:
    print('FAIL')
    for failure in failures:
        print(' -', failure)
    sys.exit(1)
print('ok: nothing a conversion hands back takes the place of an existing file or folder')
