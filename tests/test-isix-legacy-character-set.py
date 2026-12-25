#!/usr/bin/env python3
"""The Specific Character Sets the porting kit reads, without a plugin.

Compiles IsiXLegacyBridge/Sources/IsiXLegacyCharacterSet.swift alone and reads
the letters of each set, declared as the only set and reached by its escape
sequence, against Python's own tables; the kanji of JIS X 0208 and JIS X 0212
and the Chinese of GB 2312, which only an escape sequence reaches; and values
cut in the middle of a sequence or of a character, which must not stop it.
"""

import json
import pathlib
import subprocess
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
source = root / 'IsiXLegacyBridge/Sources/IsiXLegacyCharacterSet.swift'

SINGLE_BYTE = {100: ('latin1', '-A'), 101: ('iso8859_2', '-B'), 109: ('iso8859_3', '-C'), 110: ('iso8859_4', '-D'),
               144: ('iso8859_5', '-L'), 127: ('iso8859_6', '-G'), 126: ('iso8859_7', '-F'), 138: ('iso8859_8', '-H'),
               148: ('iso8859_9', '-M'), 203: ('iso8859_15', '-b'), 166: ('iso8859_11', '-T')}

cases = []
for number, (codec, escape) in SINGLE_BYTE.items():
    # 0xAA of the Greek set is a later addition the system's table lacks.
    text = ''.join(c for c in bytes(range(0xA1, 0x100)).decode(codec, 'ignore') if c.isalpha() and c != '\u037a')
    if number != 100:  # alone, the caller reads it
        cases.append(([f'ISO_IR {number}'], text.encode(codec), text))
    cases.append((['', f'ISO 2022 IR {number}'], b'A\x1b' + escape.encode() + text.encode(codec), 'A' + text))
cases += [
    (['', 'ISO 2022 IR 58'], b'Wang=\x1b$)A' + '王'.encode('gb2312') + b'^\x1b$)A' + '小东'.encode('gb2312'), 'Wang=王^小东'),
    (['', 'ISO 2022 IR 87'], b'\x1b$B;3ED\x1b(B^A', '山田^A'),
    (['', 'ISO 2022 IR 87', 'ISO 2022 IR 159'],
     b'\x1b$B;3\x1b$(D' + bytes(b & 0x7F for b in '丂'.encode('euc_jp')[1:]) + b'\x1b(B^A', '山丂^A'),
]
BROKEN = [b'\x1b', b'\x1b$', b'\x1b$B', b'\x1b$B;', b'\x1b$(D0', b'\x1b$)C\xc8', b'\xff']

PROBE = '''import Foundation
struct Case: Decodable { let terms: [String]; let bytes: [UInt8] }
let cases = try JSONDecoder().decode([Case].self, from: FileHandle.standardInput.readDataToEndOfFile())
let texts = cases.map { IsiXLegacyCharacterSet(terms: $0.terms).text(of: Data($0.bytes)) ?? "nil" }
FileHandle.standardOutput.write(try JSONEncoder().encode(texts))
'''

broken = [(['', 'ISO 2022 IR 87', 'ISO 2022 IR 149', 'ISO 2022 IR 159'], value) for value in BROKEN]
with tempfile.TemporaryDirectory(prefix='isix-legacy-character-set-') as temporary:
    folder = pathlib.Path(temporary)
    (folder / 'main.swift').write_text(PROBE)
    subprocess.run(['xcrun', 'swiftc', '-warnings-as-errors', '-o', folder / 'probe', source, folder / 'main.swift'], check=True)
    data = json.dumps([{'terms': terms, 'bytes': list(value)} for terms, value in [case[:2] for case in cases] + broken])
    run = subprocess.run([folder / 'probe'], input=data.encode(), capture_output=True)
if run.returncode:
    sys.exit(f'FAIL: the probe ended with {run.returncode}: {run.stderr.decode()[-400:]}')
texts = json.loads(run.stdout)
failures = [f'{terms}: read {read!r}, expected {expected!r}'
            for (terms, _, expected), read in zip(cases, texts) if read != expected]
if len(texts) != len(cases) + len(broken):
    failures.append(f'{len(texts)} texts read')
if failures:
    sys.exit('FAIL: ' + '\n      '.join(failures))
print(f'PASS: the porting kit reads {len(cases)} texts of the DICOM character sets and is not stopped by {len(broken)} broken ones')
