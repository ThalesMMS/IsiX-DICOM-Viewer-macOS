#!/usr/bin/env python3
"""The Soundex code of a name reads nothing past the name and is the same every time.

soundex4 (DicomStudy+CAPI.m) removes the letters repeated in a row. The loop did not
stop at the end of the text: an empty word, which two separators in a row leave
(«SILVA^^MARIA»), read the stack past its buffer, and the code came out with what was
there. It also worked byte by byte on UTF-8: a character with two equal bytes in a
row, as 丸, was cut in the middle, the code was nil, and «(null)» was then a code
that unrelated names shared. An empty word now has no code, and a word outside ASCII
is its own code. The word beside the «=» between the groups of a name keeps the code
of its letters.

The function runs as it is in the source, built with AddressSanitizer, called through
+soundex: as it is in DicomStudy.swift. `<git revision>` as an optional argument reads
the sources of that revision, the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


function = re.search(r'^#define WBUFSIZE 512\n.*?^}\n', read('Horos/Sources/DicomStudy+CAPI.m'), re.S | re.M)
method = re.search(r'^    @objc\(soundex:\)\n(.*?^    }\n)', read('Horos/Sources/DicomStudy.swift'), re.S | re.M)
if not function or not method:
    sys.exit('FAIL: soundex4 or +soundex: is not where this test reads it')

DRIVER = '''
import Foundation

final class DicomStudy: NSObject {
METHOD}

for line in CommandLine.arguments.dropFirst() {
    print("word\\t\\(line)\\t\\((soundex4(line) as String?) ?? "nil")")
    print("name\\t\\(line)\\t\\(DicomStudy.soundex(line) ?? "nil")")
}
'''

# The codes of ASCII words, as they always were.
WORDS = {
    'silva': 'SLV', 'SILVA': 'SLV', 'MARIA': 'MR', 'MACDONALD': 'MT', 'KNIGHT': 'NT', 'KOWALSKI': 'CLSC',
    'PFEIFFER': 'FR', 'SCHMIDT': 'ST', 'SCHNEIDER': 'SNTR', 'SMITH': 'SNTH', 'SMYTH': 'SNTH', 'GONZALEZ': 'GNSL',
    'ANNA': 'ATN', 'PHILLIPS': 'PLP', 'JACQUES': 'JCG', 'WASHINGTON': 'WSNGTN', 'LLOYD': 'LT', 'BENNETT': 'BT',
    "O'BRIEN": "A'BRN", 'MARTIN-LOPEZ': 'MRTN-LP', 'A': 'A', '123': '123', 'DGAV': 'DGF', 'ERNST': 'ARN',
    'HAWKINS': 'HCN',
}
OTHERS = {'': '', '丸': '丸', '丸山': '丸山', 'müller': 'MÜLLER'}
NAMES = {
    'SILVA MARIA': ' SLV MR', 'SILVA  MARIA': ' SLV MR', ' SILVA MARIA ': ' SLV MR', '': '',
    '丸山 太郎': ' 丸山 太郎', 'SILVA MARIA=丸山 太郎': ' SLV MR 丸山 太郎',
}

failures = []
with tempfile.TemporaryDirectory(prefix='horos-soundex-') as directory:
    directory = Path(directory)
    header = '#import <Foundation/Foundation.h>\nNSString* soundex4( NSString *inString);\n'
    (directory / 'soundex.h').write_text(header)
    (directory / 'soundex.m').write_text('#import "soundex.h"\n' + function.group(0))
    (directory / 'main.swift').write_text(DRIVER.replace('METHOD', method.group(1)))
    subprocess.run(['xcrun', 'clang', '-c', '-O1', '-g', '-fsanitize=address', '-o', str(directory / 'soundex.o'), str(directory / 'soundex.m')], check=True)
    subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-suppress-warnings', '-sanitize=address', '-import-objc-header', str(directory / 'soundex.h'),
                    '-o', str(directory / 'soundex'), str(directory / 'main.swift'), str(directory / 'soundex.o')], check=True)
    found = {}
    # One at a time: the sanitizer ends the process at the first bad read.
    for text in dict.fromkeys([*WORDS, *OTHERS, *NAMES]):
        run = subprocess.run([str(directory / 'soundex'), text], capture_output=True, text=True, timeout=60)
        if run.returncode != 0:
            error = re.search(r'ERROR: AddressSanitizer: \S+', run.stderr)
            failures.append('%r: %s' % (text, error.group(0) if error else run.stderr[-300:]))
        for line in run.stdout.splitlines():
            kind, _, code = line.split('\t')
            found[kind, text] = code

for kind, table in (('word', {**WORDS, **OTHERS}), ('name', NAMES)):
    for text, want in table.items():
        got = found.get((kind, text))
        if got != want:
            failures.append('the code of the %s %r is %r, expected %r' % (kind, text, got, want))

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: an empty word has no code and reads nothing past its buffer, a name outside ASCII is its own code, and the codes of ASCII names are as they were')
