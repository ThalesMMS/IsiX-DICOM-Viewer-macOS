#!/usr/bin/env python3
"""Every print operation over printView stays on the main thread.

printView is a main-actor NSView. AppKit asks a view for its pages
(knowsPageRange:) and draws it on the print operation's thread, so an
operation allowed a thread of its own stops the application at the actor's
check as soon as the print panel is confirmed. Each source that makes a
printView must, before running the operation, keep it on the main thread
(canSpawnSeparateThread = false) and give it a job title that is not the
window's, which carries the patient's name into the printer queue and into
the proposed name of a saved PDF.

The 2D viewer (ViewerPrintJob) and the 3D windows (Window3DController) are
the known sites; a new site is checked the same way. --source takes the
sources to check instead of the application's, to prove the regression
against an earlier one.
"""
import argparse
from pathlib import Path
import re
import sys

from sources import FOLDERS, ROOT

TITLE = 'jobTitle = "IsiX DICOM Viewer"'
KNOWN = {'ViewerPrintJob.swift', 'Window3DController.swift'}

parser = argparse.ArgumentParser()
parser.add_argument('--source', type=Path, action='append',
                    help='a source to check instead of the application sources (repeatable)')
args = parser.parse_args()

if args.source:
    paths = args.source
else:
    paths = sorted({path for folder in FOLDERS for path in (ROOT / folder).glob('*')
                    if path.suffix in ('.swift', '.m', '.mm') and path.is_file()})

maker = re.compile(r'\bprintView\(viewer:|\[\s*printView\s+alloc\s*\]')
sites, failures = [], []
for path in paths:
    text = path.read_bytes().decode('utf-8' if path.suffix == '.swift' else 'latin1')
    for match in maker.finditer(text):
        line = text.count('\n', 0, match.start()) + 1
        run = re.compile(r'runModal(?:For)?\s*[(:]|\brunOperation\b|\.run\(\)').search(text, match.end())
        if not run:
            failures.append(f'{path.name}:{line}: printView made, no run of its print operation found after it')
            continue
        span = text[match.end():run.start()]
        sites.append(path.name)
        if not re.search(r'canSpawnSeparateThread\s*=\s*(false|NO)\b', span):
            failures.append(f'{path.name}:{line}: the operation is not kept on the main thread '
                            '(canSpawnSeparateThread = false before it runs)')
        if re.search(r'canSpawnSeparateThread\s*=\s*(true|YES)\b', span):
            failures.append(f'{path.name}:{line}: the operation is given a thread of its own')
        if TITLE not in span:
            failures.append(f'{path.name}:{line}: no fixed job title ({TITLE}) before the operation runs')

if not args.source and not KNOWN <= set(sites):
    failures.append(f'the known print sites were not all found: {sorted(KNOWN - set(sites))}')
if not sites and not failures:
    failures.append('no source makes a printView: nothing was checked')

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print(f'PASS: {len(sites)} print operations over printView ({", ".join(sorted(set(sites)))}) '
      'stay on the main thread under a job title that is not the window\'s')
