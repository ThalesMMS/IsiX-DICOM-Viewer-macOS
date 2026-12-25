#!/usr/bin/env python3
"""The result of a response assessment, in every language of the app.

One of the buttons of a saved result deletes it. AppKit gives Escape to the
button titled as its own Cancel in the language in use, and in French, Italian
and Russian that was the one that deleted: closing the result lost the
assessment, and in two of them nothing told the buttons apart. The alerts are
built here by the code of the panel, in an application with the catalogs of the
app, and their titles and keys are read once AppKit has laid them out.

A result that was only calculated has nothing to delete: Confirm stores it,
reviewed, and Cancel leaves the stored assessments as they were."""

import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/ViewerLesionFollowUp.swift').read_text()
start = source.index('// MARK: - Result of an assessment')
alerts = source[start:source.index('// MARK: -', start + 10)].replace('private enum AssessmentResultAlert', 'enum AssessmentResultAlert')
probe = '''import AppKit
''' + alerts + '''
@main struct Probe {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let alerts = ["result":AssessmentResultAlert.result(title:"T",text:"t",historical:false),
                      "saved":AssessmentResultAlert.result(title:"T",text:"t",historical:true),
                      "deletion":AssessmentResultAlert.deletion()]
        let read = alerts.mapValues { alert in
            alert.layout()
            return alert.buttons.map { [$0.title,$0.keyEquivalent,$0.hasDestructiveAction ? "deletes" : ""] }
        }
        print(String(decoding:try JSONEncoder().encode(read),as:UTF8.self))
    }
}
'''
failures = []
with tempfile.TemporaryDirectory(prefix='assessment-alert-') as folder:
    contents = Path(folder) / 'Probe.app/Contents'
    (contents / 'MacOS').mkdir(parents=True)
    catalogs = sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings'))
    for catalog in catalogs:
        (contents / 'Resources' / catalog.parent.name).mkdir(parents=True)
        shutil.copyfile(catalog, contents / 'Resources' / catalog.parent.name / catalog.name)
    (contents / 'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleExecutable='Probe', CFBundleIdentifier='org.isix.test.assessment-alert', CFBundlePackageType='APPL',
        CFBundleDevelopmentRegion='en')))
    (Path(folder) / 'probe.swift').write_text(probe)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', Path(folder) / 'probe.swift',
                    '-o', contents / 'MacOS/Probe'], check=True)
    for catalog in catalogs:
        language = catalog.parent.stem
        run = subprocess.run([contents / 'MacOS/Probe', '-AppleLanguages', f'({language})'],
                             check=True, capture_output=True, text=True, timeout=60)
        for name, buttons in json.loads(run.stdout).items():
            titles = [title for title, _, _ in buttons]
            if len(set(titles)) != len(titles) or not all(titles):
                failures.append(f'{language}, {name}: titles that do not tell the buttons apart: {titles}')
            if [key == '\x1b' for _, key, _ in buttons] != [False] * (len(buttons) - 1) + [True]:
                failures.append(f'{language}, {name}: Escape is not of Cancel alone: {buttons}')
            deleting = [key for _, key, role in buttons if role]
            if deleting != ([] if name == 'result' else ['']):
                failures.append(f'{language}, {name}: the button that deletes has a key, is not marked, or has nothing to delete: {buttons}')
assessing = source[source.index('func assessTargets()'):start]
if 'if episode.reviewedAt != nil {\n                    guard AssessmentResultAlert.deletion().runModal() == .alertFirstButtonReturn, check() else { return }' not in assessing:
    failures.append('a reviewed assessment is deleted without asking')
shown = assessing.index('result.runModal()')
stored = 'store.write(draft,journalKey)'
if 'store.write(' in assessing[assessing.index('var draft = journal'):shown] or assessing.count(stored) != 1:
    failures.append('a calculation is stored before its preview is confirmed')
cancelled = assessing.find('guard response == .alertFirstButtonReturn else { return }', shown)
if not 0 < cancelled < assessing.index('draft.review(episode.revision)') < assessing.index(stored):
    failures.append('a calculation is stored without the Confirm of its preview, or not as reviewed')
if failures:
    print('\n'.join('FAIL: ' + failure for failure in failures))
    sys.exit(1)
print(f'PASS: in {len(catalogs)} languages Escape is of Cancel, and the button that deletes an assessment has a name of its own and no key')
