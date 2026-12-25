#!/usr/bin/env python3
"""The reason of a refusal is in the user's language, as the title over it is.

The alerts of the database print, of the conversion of a Pages report, of SEG
Surfaces, of a presentation state, of the GIF of a registered comparison and of
the registration by points had their titles in the catalogs and the reason, or
the preview of what would be done, in English.

What must stay true:

- every sentence of the files that write them is in the catalog of each
  language, in that language and with the arguments it takes;
- with the application in Brazilian Portuguese the refusals of the comparison's
  GIF, the notices of a presentation state and the preview of a copy of ROIs
  come out of the catalog, whole, those of the ROIs refused alike in one line;
- what is logged or kept stays in English: `unsupportedFeatures` of a
  presentation state, the algorithm written in a copied ROI, the refusals
  PrintSelection compares.

    python3 tests/test-refusal-reasons-localized.py
"""
import importlib.util
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402

specification = importlib.util.spec_from_file_location('collector', root / 'tools/collect-localized-strings.py')
collector = importlib.util.module_from_spec(specification)
specification.loader.exec_module(collector)

failures = []
files = ('PrintSelection', 'PagesPDFConversion', 'SEGViewerSession', 'DicomSEG', 'GSPSDocument', 'RegisteredGIFExport', 'LongitudinalRegistration')
texts = {name: (root / f'Horos/Sources/{name}.swift').read_text(encoding='utf-8') for name in files}
keys = {collector.literal(match.group(1)) for text in texts.values() for match in collector.SWIFT.finditer(text)}
if len(keys) < 90:
    failures.append(f'the files ask the catalogs for {len(keys)} sentences only')
arguments = re.compile(r'%(?:\.\d+)?l?[a-z@%]')
portuguese = {}
for catalog in sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    language = catalog.parent.stem
    if language == 'en':
        continue
    strings = plistlib.loads(subprocess.check_output(['plutil', '-convert', 'xml1', '-o', '-', str(catalog)]))
    if language == 'pt-BR':
        portuguese = strings
    for key in sorted(keys):
        value = strings.get(key)
        if not value or value == key:
            failures.append(f'{language} has no sentence of its own for "{key[:70]}"')
        elif arguments.findall(value) != arguments.findall(key):
            failures.append(f'{language}: the arguments of "{key[:70]}" are not those of the sentence')

# A reason written beside the catalogs: a sentence given as it is to what refuses.
literal = re.compile(r'(?:\brefuse\(|\bfailure\(\d, |\breasons\.append\(|refusal\(\.\w+, |refusal: |\breturn |\breason = )(?:String\(format: )?"[A-Z][^":]* \w[^"]*"')
for name, text in texts.items():
    if name == 'PrintSelection':
        continue  # Its constants are English on purpose, and looked up when shown.
    for match in literal.finditer(text):
        if 'Placed by patient position' not in match.group(0):  # Never shown.
            failures.append(f'{name}: {match.group(0)[:90]} is not asked from the catalogs')
printing = (root / 'Horos/Sources/PrintSelection+DatabaseSelection.swift').read_text(encoding='utf-8')
if re.search(r'message: (?!localized\(|notice\b)', printing):
    failures.append('the database print shows a refusal as it is compared')

DRIVER = r'''
import AppKit

func check(_ ok: Bool, _ what: String, _ line: Int = #line) { if !ok { print("FAIL line \(line): \(what)"); exit(1) } }
func text(_ key: String, _ arguments: CVarArg...) -> String {
    let localized = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    check(localized != key, "the probe has no Portuguese for \(key)")
    return arguments.isEmpty ? localized : String(format: localized, arguments: arguments)
}

// A presentation state: the line to log, and the line to show.
let state = GSPSDocument(dictionary: ["SOPClassUID": GSPSDocument.colorSoftcopySOPClassUID, "OverlayRows": 1,
                                      "GraphicObjectSequence": [["GraphicType": "INTERPOLATED"]]])!
let result = state.apply(to: [])
let features = ["Color Softcopy Presentation State 1.2.840.10008.5.1.4.1.1.11.2", "Graphic Type INTERPOLATED", "Overlay"]
check(result.unsupportedFeatures == features.map { $0 + " is not in the documented GSPS subset" }, "\(result.unsupportedFeatures)")
check(result.localizedUnsupportedFeatures == features.map { text("%@ is not in the documented GSPS subset", $0) }, "\(result.localizedUnsupportedFeatures)")

// The GIF of a comparison without a registered series, or with one that is not aligned.
let session = RegistrationSession(baseSeriesInstanceUID: "1.2.base", baseFrameOfReferenceUID: "1.2.frame.A")
func refusal(_ stops: [Double] = [0, 1]) -> String { RegisteredGIF.plan(session: session, companion: "1.2.other", blendStops: stops, delaySeconds: 0.5).refusal }
check(refusal() == text("This viewer has no registered companion series to compare with."), refusal())
session.addCompanion(seriesInstanceUID: "1.2.other", frameOfReferenceUID: "1.2.frame.B", blend: 0.5)
check(refusal() == text("The companion series is not registered to this one; a blink of unregistered series would show movement that is not the patient's."), refusal())

// A registration by points: its refusal, and the verdict with its reasons.
let points: [[Double]] = [[0, 0, 0], [50, 0, 0]]
let few = LandmarkRegistration.solve(fixedNames: ["A", "B"], fixedPoints: points, movingNames: ["A", "B"], movingPoints: points, movingBounds: nil, fixedBounds: nil)
check(few.refusal == text("Needs at least %ld named landmarks on each series; found %ld.", 3, 2), few.refusal ?? "")
let quality = RegistrationQuality(landmarkCount: 4, rmsMM: 6, maxMM: 9, overlapFraction: 0.3)
check(quality.summary == text("rejected") + ": " + text("%ld landmark(s), RMS %.2f mm, max %.2f mm, overlap %.0f %%", 4, 6.0, 9.0, 30.0) + ". "
      + text("Landmark RMS error %.2f mm exceeds %.1f mm.", 6.0, 5.0) + " " + text("The two volumes share only %.0f %% of the smaller one, a partial overlap.", 30.0), quality.summary)
let transform = RegistrationTransform.identity
check(transform.algorithm.hasPrefix("Identity (") && transform.algorithmDescription == text("Identity (shared Frame of Reference)"), transform.algorithmDescription)

// The preview of a copy: ROIs refused for one reason are one line, without their names.
func placement(_ name: String) -> GuidedCopyPlacement {
    let placement = GuidedCopyPlacement()
    placement.name = name; placement.sourceImageNumber = 3; placement.status = .unsupportedGeometry
    placement.setNamedReason(NSLocalizedString("%@ is a brush mask; the target image has another orientation, so it is not resampled.", comment: ""))
    return placement
}
let reason = text("%@ is a brush mask; the target image has another orientation, so it is not resampled.", "")
let shared = String(reason.drop { !$0.isLetter })
let two = GuidedCopyPlan(placements: [placement("Liver"), placement("Spleen: left")], transform: transform, offsetMM: [0, 0, 0]).summary
check(two == text("%ld ROI(s) not copied: %@", 2, shared), two)
let one = GuidedCopyPlan(placements: [placement("Liver")], transform: transform, offsetMM: [0, 0, 0]).summary
check(one == text("%@ (source slice %@): %@", "Liver", "3", placement("Liver").reason) && one.contains("Liver: " + shared), one)
print("PASS: the refusals, the notices and the preview are in Portuguese; what is logged or kept is in English")
'''

if not failures:
    with tempfile.TemporaryDirectory(prefix='isix-reasons-') as directory:
        contents = Path(directory) / 'Reasons.app/Contents'
        language = contents / 'Resources/pt-BR.lproj'
        language.mkdir(parents=True)
        (contents / 'MacOS').mkdir()
        (contents / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable': 'Reasons', 'CFBundleIdentifier': 'isix.tests.reasons', 'CFBundlePackageType': 'APPL',
                                                              'CFBundleDevelopmentRegion': 'en', 'CFBundleLocalizations': ['en', 'pt-BR']}))
        (contents / 'Resources/en.lproj').mkdir()
        (language / 'Localizable.strings').write_bytes(plistlib.dumps({key: portuguese[key] for key in keys}))
        driver, modules = Path(directory) / 'main.swift', Path(directory) / 'modules'
        driver.write_text(DRIVER)
        flags = isix_modules.module_flags('IsiXROI', modules) + isix_modules.module_flags('IsiXImaging', modules)
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *flags,
                                *(str(root / f'Horos/Sources/{name}.swift') for name in ('GSPSDocument', 'VOILookupTable', 'RegisteredGIFExport', 'LongitudinalRegistration',
                                                                                        'ROIInterchange', 'ROIIntersliceGeometry')),
                                str(driver), '-o', str(contents / 'MacOS/Reasons')], capture_output=True, text=True, timeout=600)
        if built.returncode:
            failures.append('the probe does not compile:\n' + built.stderr[-3000:])
        else:
            ran = subprocess.run([str(contents / 'MacOS/Reasons'), '-AppleLanguages', '(pt-BR)'], capture_output=True, text=True, timeout=60)
            print(ran.stdout.strip())
            if ran.returncode:
                failures.append('the reasons are not those of the catalog ' + ran.stderr.strip()[-600:])

for failure in failures[:40]:
    print('FAIL: ' + failure)
if not failures:
    print(f'PASS: {len(keys)} sentences are in every catalog')
sys.exit(1 if failures else 0)
