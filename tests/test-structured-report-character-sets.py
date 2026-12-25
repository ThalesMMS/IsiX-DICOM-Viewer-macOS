#!/usr/bin/env python3
"""A structured report is shown whole whatever character set it declares.

dsr2html writes the bytes of the report as they are. With the character sets of
ISO 2022, and with ISO_IR 13, the page had no encoding XML could be read in, and
the viewer, the export and the web portal showed it up to the first character
that is not ASCII; without a declared character set there was no page at all;
and the print of the database window, which took the page as HTML, wrote the
escape sequences out.

Synthetic reports, one for each character set, are converted here with the
built dsr2html by the application's own StructuredReportConversion.swift. What
must stay true:

- the page is well-formed XML with the whole name and the whole finding, for
  ISO 2022 IR 87, 149 and 100 (with and without its escape sequences),
  ISO_IR 13, 100, 144 and 192, GB18030, and for none, read in the character set
  of the preference when it is set and in Latin-1 otherwise;
- a report in ASCII with a character set nobody knows is still shown, and one
  whose text cannot be read leaves no page;
- the file of the report is not changed;
- the viewer's renderer and the print of the selection both convert this way.

    python3 tests/test-structured-report-character-sets.py [DSR2HTML]
"""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ElementTree

root = Path(__file__).resolve().parents[1]
places = [root / 'build' / configuration / 'DCMTK/dsr2html' for configuration in ('Build/Products/Debug', 'Build/Products/Release')]
places += sorted((root / 'build').glob('*/*/*.app/Contents/Resources/dsr2html')) + sorted((root / 'build').glob('Build/Products/*/*.app/Contents/Resources/dsr2html'))
converter = Path(sys.argv[1]) if len(sys.argv) > 1 else next((path for path in places if path.is_file()), None)
if converter is None or not converter.is_file():
    print('needs the dsr2html of a build of the app, or its path as the argument', file=sys.stderr)
    sys.exit(2)


def element(group, number, vr, value):
    value = value.encode('ascii') if isinstance(value, str) else value
    value += (b'\0' if vr == 'UI' else b' ') * (len(value) % 2)
    long = vr in ('SQ', 'UT', 'OB')
    return struct.pack('<HH2s', group, number, vr.encode()) + (struct.pack('<HI', 0, len(value)) if long else struct.pack('<H', len(value))) + value


def item(content):
    return struct.pack('<HHI', 0xfffe, 0xe000, len(content)) + content


def code(value, scheme, meaning):
    return item(element(8, 0x100, 'SH', value) + element(8, 0x102, 'SH', scheme) + element(8, 0x104, 'LO', meaning))


def report(character_set, name, finding):
    """A Basic Text SR with one finding."""
    sop = '1.2.840.10008.5.1.4.1.1.88.11'
    meta = element(2, 2, 'UI', sop) + element(2, 3, 'UI', '1.2.3.4') + element(2, 0x10, 'UI', '1.2.840.10008.1.2.1')
    text = item(element(0x40, 0xa010, 'CS', 'CONTAINS') + element(0x40, 0xa040, 'CS', 'TEXT')
                + element(0x40, 0xa043, 'SQ', code('121071', 'DCM', 'Finding')) + element(0x40, 0xa160, 'UT', finding))
    data = element(8, 5, 'CS', character_set) if character_set is not None else b''
    data += element(8, 0x16, 'UI', sop) + element(8, 0x18, 'UI', '1.2.3.4') + element(8, 0x23, 'DA', '20260101') + element(8, 0x33, 'TM', '120000')
    data += element(8, 0x60, 'CS', 'SR') + element(0x10, 0x10, 'PN', name) + element(0x10, 0x20, 'LO', 'ID1')
    data += element(0x20, 0xd, 'UI', '1.2.3.1') + element(0x20, 0xe, 'UI', '1.2.3.2') + element(0x20, 0x11, 'IS', '1') + element(0x20, 0x13, 'IS', '1')
    data += element(0x40, 0xa040, 'CS', 'CONTAINER') + element(0x40, 0xa043, 'SQ', code('18782-3', 'LN', 'Radiology Report'))
    data += element(0x40, 0xa050, 'CS', 'SEPARATE') + element(0x40, 0xa491, 'CS', 'COMPLETE') + element(0x40, 0xa493, 'CS', 'UNVERIFIED')
    return b'\0' * 128 + b'DICM' + element(2, 0, 'UL', struct.pack('<I', len(meta))) + meta + data + element(0x40, 0xa730, 'SQ', text)


latin, korean = 'ação é', lambda text: b'\x1b$)C' + text.encode('euc_kr')
# The character set, the bytes of the name and of the finding, the preference,
# and what the page has to say; None when there is no page to make.
cases = {
    'japanese': ('\\ISO 2022 IR 87', '山田^太郎'.encode('iso2022_jp'), '胸部に結節影あり。'.encode('iso2022_jp'), '', ('山田', '胸部に結節影あり。')),
    'korean': ('\\ISO 2022 IR 149', korean('홍') + b'^' + korean('길동'), korean('결절 있음'), '', ('홍', '결절 있음')),
    'latin with escapes': ('\\ISO 2022 IR 100', b'\x1b-AJos\xe9', b'\x1b-A' + latin.encode('latin1'), '', ('José', latin)),
    'latin without escapes': ('\\ISO 2022 IR 100', b'Jos\xe9', latin.encode('latin1'), '', ('José', latin)),
    'latin beside ASCII without escapes': ('ISO 2022 IR 6\\ISO 2022 IR 100', b'Jos\xe9', latin.encode('latin1'), '', ('José', latin)),
    'katakana': ('ISO_IR 13', 'ﾔﾏﾀﾞ'.encode('shift_jis'), 'ｹｯｾﾂ'.encode('shift_jis'), '', ('ﾔﾏﾀﾞ', 'ｹｯｾﾂ')),
    'none': (None, b'Jos\xe9', latin.encode('latin1'), '', ('José', latin)),
    'none, Cyrillic preferred': (None, 'Иван'.encode('iso8859_5'), 'Норма'.encode('iso8859_5'), 'ISO_IR 144', ('Иван', 'Норма')),
    'none, a code page preferred': (None, b'Jos\xe9', latin.encode('latin1'), 'WINDOWS-1251', ('José', latin)),
    'empty': ('', b'Jos\xe9', latin.encode('latin1'), '', ('José', latin)),
    'latin': ('ISO_IR 100', b'Jos\xe9', latin.encode('latin1'), '', ('José', latin)),
    'cyrillic': ('ISO_IR 144', 'Иван'.encode('iso8859_5'), 'Норма'.encode('iso8859_5'), '', ('Иван', 'Норма')),
    'unicode': ('ISO_IR 192', 'José 山'.encode(), 'é 胸 결'.encode(), 'ISO_IR 144', ('José 山', 'é 胸 결')),
    'chinese': ('GB18030', '王'.encode('gb18030'), '肺结节'.encode('gb18030'), '', ('王', '肺结节')),
    'form feed': ('ISO_IR 100', b'Jos\xe9', b'one\x0ctwo', '', ('José', 'one two')),
    'unknown, in ASCII': ('ISO-8859-1', b'Jose', b'normal', '', ('Jose', 'normal')),
    'unknown': ('ISO-8859-1', b'Jos\xe9', b'normal', '', None),
}

DRIVER = r'''
import Foundation
let arguments = CommandLine.arguments
for name in try! String(contentsOfFile: arguments[2], encoding: .utf8).split(separator: "\n") {
    let parts = name.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    _ = StructuredReportConversion.convert(parts[0], to: parts[0] + ".xml", whenAbsent: parts[1]) { options in
        let task = Process()
        task.environment = ["DCMDICTPATH": (arguments[1] as NSString).deletingLastPathComponent + "/dicom.dic"]
        task.executableURL = URL(fileURLWithPath: arguments[1])
        task.arguments = options
        task.standardError = FileHandle.nullDevice
        try! task.run()
        task.waitUntilExit()
        return task.terminationStatus
    }
}
'''

failures = []
with tempfile.TemporaryDirectory(prefix='isix-sr-charset-') as directory:
    folder = Path(directory)
    originals, listing = {}, []
    for index, (name, (character_set, patient, finding, preferred, _)) in enumerate(cases.items()):
        path = folder / f'{index}.dcm'
        originals[name] = path, report(character_set, patient, finding)
        path.write_bytes(originals[name][1])
        listing.append(f'{path}|{preferred}')
    (folder / 'list').write_text('\n'.join(listing))
    (folder / 'main.swift').write_text(DRIVER)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(root / 'Modules/IsiXDICOMFile/Sources/StructuredReportConversion.swift'),
                    str(folder / 'main.swift'), '-o', str(folder / 'convert')], check=True, timeout=300)
    subprocess.run([str(folder / 'convert'), str(converter), str(folder / 'list')], check=True, timeout=120)
    for name, (path, original) in originals.items():
        expected, page = cases[name][4], Path(f'{path}.xml')
        if path.read_bytes() != original:
            failures.append(f'{name}: the file of the report changed')
        if expected is None:
            if page.exists():
                failures.append(f'{name}: a page was left of a report that could not be read')
            continue
        try:
            document = ElementTree.parse(page)
        except (OSError, ElementTree.ParseError) as error:
            failures.append(f'{name}: {error}')
            continue
        text = ' '.join(''.join(document.getroot().itertext()).split())
        for part in expected:
            if part not in text:
                failures.append(f'{name}: {part!r} is not in {text[:200]!r}')
    if sorted(path.suffix for path in folder.glob('*.dcm.*')) != ['.xml'] * sum(case[4] is not None for case in cases.values()):
        failures.append('a copy of a report was left')

# The one conversion: the renderer's, which the print of the selection asks too.
sources = root / 'Horos/Sources'
renderer = (sources / 'DCMPix+EncapsulatedDocuments.swift').read_text(encoding='utf-8')
printing = (sources / 'PrintSelection+DatabaseSelection.swift').read_text(encoding='utf-8')
if 'StructuredReportConversion.convert(source, to: xml, whenAbsent: DICOMCharacterSet.characterSetWhenAbsent())' not in renderer or 'guard convert(snapshot, to: xml' not in renderer:
    failures.append('the renderer does not convert this way')
if 'StructuredReportRenderer.convert(entry.path' not in printing or 'dsr2html' in printing:
    failures.append('the print of the selection does not convert this way')
if '"--ignore-constraints"' in renderer + printing:
    failures.append('the options of dsr2html are written in more than one place')

for failure in failures:
    print('FAIL: ' + failure)
if not failures:
    print(f'PASS: {len(cases)} reports are converted whole, or not at all; the viewer and the print convert the same way')
sys.exit(1 if failures else 0)
