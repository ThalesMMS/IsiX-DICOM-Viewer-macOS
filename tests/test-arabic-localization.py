#!/usr/bin/env python3
"""Arabic catalog coverage, formats and English-derived interface wiring."""
from collections import Counter
import base64
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
folder = root / 'Horos/Resources/ar.lproj'
spec = importlib.util.spec_from_file_location('residual', root / 'tools/host-localization-residual.py')
residual = importlib.util.module_from_spec(spec)
spec.loader.exec_module(residual)

# Renderer samples, format names, URLs and stored identifiers remain literal.
TECHNICAL_UI = {'wado', 'HTTPS', 
    'CLUT:',
    '10 im/s', '10 im/s\n', '60 im/s', '%{value1}@ im/s',  # the cine rate, as it is written in every language
    'WL/WW:',
    'DICOM 1',
    'DICOMDIR:',
    'LibreOffice (.odt)',
    'Microsoft Word (.doc)',
    'OsiriX CT - 129',
    'RLE',
    'SQL',
    'TRUEPREDICATE',
    'UTF8 (Unicode): ISO_IR 192',
    'dd/bb/cc',
    'https://www.dicom.dcm/OsiriXDB.plist',
    'https://www.dicom.dcm/dicomNodes.plist',
    'https://www.preferences-server.com/preferences.plist',
    'mm:\t\tx:0 y:0 z:0',
    'px:\t\tx:0 y:0 z:0',
    'value:\t0',
    'github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS',
}

def catalog(path):
    return json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(path)]))

english = catalog(root / 'Horos/Resources/en.lproj/Localizable.strings')
arabic = catalog(folder / 'Localizable.strings')
assert english.keys() <= arabic.keys(), 'Missing English catalog keys'
LITERAL_PERCENT_LABELS = {'At 100% of resolution', 'At 150% of resolution',
                          'At 200% of resolution'}
for key, value in arabic.items():
    source = english.get(key, key)
    if key in LITERAL_PERCENT_LABELS:
        assert source.count('%') == value.count('%'), key
        assert re.findall(r'\d+', source) == re.findall(r'\d+', value), key
    else:
        assert residual.format_arguments(source) == residual.format_arguments(value), key
    assert Counter(re.findall(r'%\{[^}]+\}@', source)) == Counter(re.findall(r'%\{[^}]+\}@', value)), f'Changed binding pattern: {key}'
    assert value or not source, key
    assert '\ufffd' not in value and not re.search(r'[\ufb50-\ufdff\ufe70-\ufeff]', value), f'Broken/non-contextual Arabic: {key}'
    assert value.count('\u2068') == value.count('\u2069'), f'Unbalanced bidi isolates: {key}'
    assert all(source.count(c) == value.count(c) for c in '\n\r\t'), f'Changed whitespace escape: {key}'
    assert not re.search(r'ZXQ\d+QXZ', value), key
    assert value != source or key in TECHNICAL_UI or residual.is_residual(key, source), f'Untranslated: {key}'
# The two ends of a range are labelled in one language: a word of two letters passes for a token above, and a
# label or a header read "to" beside a translated "from".
range_ends = [key for key in ('From:', 'To:', 'From', 'To', 'from:', 'to:', 'to') if key in arabic]
assert len({arabic[key] == key for key in range_ends}) <= 1, \
    f'A range has its ends in two languages: {[arabic[key] for key in range_ends]}'

visible = {'title', 'label', 'toolTip', 'placeholderString', 'alternateTitle', 'stringValue',
           'paletteLabel', 'headerToolTip'}
textkeys = {'title', 'toolTip', 'NSDisplayName', 'NSNullPlaceholder', 'NSNoSelectionPlaceholder', 'NSDisplayPattern', 'content'}
def structure(node):
    text = '' if node.tag in {'string', 'mutableString'} and node.get('key') in textkeys else (node.text or '').strip()
    return node.tag, sorted((k, v) for k, v in node.attrib.items() if k not in visible), text, [structure(n) for n in node]

sources = list((root / 'Horos/Resources/en.lproj').glob('*.xib')) + list((root / 'Preference Panes').glob('*/Base.lproj/*.xib'))
for path in sources:
    original = ET.parse(path).getroot()
    translated = ET.parse(folder / path.name).getroot()
    assert structure(original) == structure(translated), f'Changed wiring/geometry: {path.name}'
    for en, ar in zip(original.iter(), translated.iter()):
        for attribute in visible:
            if en.get(attribute) is not None:
                text = en.get(attribute)
                assert not text or text in arabic, (path.name, attribute, text)
                assert ar.get(attribute) == (arabic[text] if text else ''), (path.name, attribute, text)
        if en.tag in {'string', 'mutableString'} and en.get('key') in textkeys and en.text:
            def decoded(node):
                if node.get('base64-UTF8') == 'YES':
                    text=''.join(node.text.split())
                    return base64.b64decode(text+'='*((-len(text))%4)).decode('utf8')
                return node.text
            assert decoded(ar) == arabic[decoded(en)], (path.name, en.text)
# One word for a term, the Viewers pane's: a series is سلسلة (مسلسل is a television serial), a viewer is عارض
# (مشاهد is a spectator; مشاهدة, viewing, stays where something is viewed).
for key, value in arabic.items():
    assert 'مسلسل' not in value and 'المشاهدين' not in value, f'Wrong Arabic term in {key!r}: {value!r}'
    assert not (re.search('viewer', key, re.I) and re.search(r'المشاهد(?!ة)', value)), f'Viewer in {key!r}: {value!r}'
assert arabic['Viewer'] == 'العارض' and arabic['Series Name:'] == 'اسم السلسلة:'
# A length keeps its unit, مم, or the Latin mm of the readouts written in Latin script: a measurement is stored in
# the exam as the name of a ROI, and read there in any language.
for key, value in arabic.items():
    units = len(re.findall(r'(?:%[-\d.$]*l?[dfu@]|\d) ?mm(?![A-Za-z])', key))
    assert len(re.findall(r'مم|(?<![A-Za-z])mm(?![A-Za-z])', value)) >= units, f'A length without its unit in {key!r}: {value!r}'
plain = {key: re.sub('[\u2068\u2069]', '', value) for key, value in arabic.items()}
measured = plain['%.2f mm projection / %.2f mm 3D (%@)'].replace('%@', '%s') % (12.3, 14.1, 'CT')
assert '12.30 مم' in measured and '14.10 مم' in measured, measured
assert 'منفذ TCP/IP' in plain['Cannot start %@. TCP/IP port %d is probably already used by another process (%@).']
assert plain['PDF report %lu of %lu'].replace('%lu', '%d') % (1, 3) == 'تقرير PDF 1 من 3'
assert arabic['Cancel'] == 'إلغاء'
assert arabic['File'] == 'ملف'
assert arabic['Database'] == 'قاعدة البيانات'
# U+2047 is what a character lost in a conversion became: a quote, an apostrophe or the symbol of a key.
for folder_name in ('Horos/Resources', 'Preference Panes', 'Plugins'):
    for path in sorted((root / folder_name).rglob('*')):
        if path.suffix in {'.strings', '.xib'}:
            data = path.read_bytes()
            text = data.decode('utf-16' if data[:2] in (b'\xff\xfe', b'\xfe\xff') else 'utf-8', errors='replace')
            assert '\u2047' not in text, f'A lost character in {path.relative_to(root)}'
# A link scheme, a path or an address reads from left to right in a sentence that does not: left alone, its slashes,
# colons and brackets go to the other end of it, or of the line. It stands in an isolate, whole.
def left_alone(value):
    outside = re.sub('\u2068[^\u2068\u2069]*\u2069|<[^<>]*>', '', value)
    return re.search('[\u0600-\u06ff]', value) and re.search(r'[a-z]+://|~/|(?<!\S)/[A-Za-z]|\d+\.\d+\.\d+\.\d+', outside)
for key, value in arabic.items():
    assert not left_alone(value), f'A scheme, a path or an address outside an isolate: {key!r}: {value!r}'
for key, address in (('This Computer [%@:%@]', '%1$@:%2$@'), ('This Computer - %@/%@:%d', '%1$@/%2$@:%3$d')):
    assert f'\u2068{address}\u2069' in arabic[key], f'An address in pieces: {key!r}: {arabic[key]!r}'
for path in sorted(folder.glob('*.xib')):
    for element in ET.parse(path).iter():
        for name, value in [*element.attrib.items(), ('text', element.text or '')]:
            assert not left_alone(value), f'A scheme, a path or an address outside an isolate in {path.name}: {name}={value!r}'
for collector in ('collect-localized-strings.py', 'collect-menu-strings.py'):
    subprocess.run([sys.executable, str(root / 'tools' / collector), '--check', '--language', 'ar'], check=True)

print(f'PASS: {len(arabic)} Arabic entries; formats, residuals; {len(sources)} XIBs preserve wiring and geometry. RTL rendering and fluent review require app validation.')
