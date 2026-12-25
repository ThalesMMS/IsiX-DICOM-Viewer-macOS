#!/usr/bin/env python3
"""Code, comments, scripts, tests, tools, resources, README and NOTICE do not
cite issues of this project, by number (#770), by the repository's name with a
number and no owner (horos#770) or by link: the application,
the preference panes, the print module, the internal modules, the plugin kits,
the services, the extensions and the plugins alike.

A comment says what the code does and why; an issue number sends the reader
to a tracker the public checkout does not have. Not references, and allowed:
hexadecimal colours, HTML entities, references to other projects' trackers
written with their owner (horosproject/horos#531), and the upstream Horos
release notes kept in Binaries/Splash/releasenotes.html.

`<git revision>` as an optional argument checks that revision instead, the
negative control.
"""
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None

# Every folder of the project's own code, its project file and its build
# settings. The vendored libraries, DCMTK and OpenSSL, keep their own
# trackers' numbers and are not read.
SCOPE = ['Horos', 'Nitrogen', 'Preference Panes', 'DICOMPrint', 'Modules', 'IsiXLegacyBridge', 'IsiXPluginKit',
         'Decompress', 'FinderPreview', 'Plugins', 'Examples', 'Horos.xcodeproj', 'Makefile', 'Config.xcconfig',
         'Config.local.xcconfig.example', 'updates', 'script', 'tools', 'tests', 'README.md', 'NOTICE', 'Binaries']
# Upstream Horos's own release history, with the numbers of its own tracker.
ALLOWED_FILES = {'Binaries/Splash/releasenotes.html'}
PATTERNS = [
    r'(?<![&\w/])#\d{2,4}(?!\w)',
    r'(?i)\bissues?[-_ /]#?\d{2,4}\b',
    r'(?i)github\.com/ThalesMMS/horos(?:-[\w.]+)?/(?:issues|pull)/\d+',
    # The number glued to the repository's name escapes the first pattern, which
    # wants no word before the #. With an owner before it (owner/horos#531) it is
    # another project's tracker and stays.
    r'(?i)(?<![\w/.-])horos(?:-[\w.]+)?#\d{1,5}(?!\w)',
]

CSS_COLOR = re.compile(
    r'\b(?:border(?:-\w+)*|(?:background|outline)(?:-color)?|(?:text|box)-shadow|color|fill|stroke)\s*:'
    r'[^;{}#\n]*?(#[0-9]{3,4})(?=[\s;}"\']|$)', re.I)
SERIES_LABEL = re.compile(r'" · (#\d+)"')
REFERENCES = [re.compile(pattern) for pattern in PATTERNS]


def cites_issue(text):
    # Exempt just the literal. A comment on the same line still counts.
    allowed = {match.span(1) for rule in (CSS_COLOR, SERIES_LABEL)
               for match in rule.finditer(text)}
    return any(match.span() not in allowed for rule in REFERENCES
               for match in rule.finditer(text))


number = '#' + '123'
for literal in ('h2{border-top:1px solid ' + number + ';}', 'modality + " · ' + number + '"'):
    if cites_issue(literal) or not cites_issue(literal + ' // see ' + number):
        sys.exit('FAIL: literal and trailing issue reference were not distinguished')
if not cites_issue('let note = "Fix ' + number + '"'):
    sys.exit('FAIL: missed issue reference in code')

command = ['git', '-C', str(root), 'grep', '-n', '-I', '-P']
for pattern in PATTERNS:
    command += ['-e', pattern]
if revision:
    command.append(revision)
command += ['--', *SCOPE]
result = subprocess.run(command, stdout=subprocess.PIPE)
if result.returncode not in (0, 1):
    result.check_returncode()
output = result.stdout.decode('utf-8', 'replace')

hits = []
for line in output.splitlines():
    path = line.split(':', 2)[1] if revision else line.split(':', 1)[0]
    if path in ALLOWED_FILES or path == 'tests/test-no-issue-references.py':
        continue
    text = line.split(':', 3 if revision else 2)[-1]
    if cites_issue(text):
        hits.append(line)

for hit in hits[:20]:
    print(f'FAIL: {hit[:200]}')
if hits:
    print(f'FAIL: {len(hits)} issue reference(s)')
    sys.exit(1)
print(f'PASS: no issue references in {", ".join(SCOPE)}')
