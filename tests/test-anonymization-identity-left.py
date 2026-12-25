#!/usr/bin/env python3
"""An anonymization that replaces the name or the ID asks about the others the application wrote.

Unifying a patient, or merging another's study, with "Database & DICOM" keeps the
former name and ID in Other Patient Names and Other Patient IDs, and a comment is
written in the files too. The anonymizer replaces the fields chosen in the sheet
and no other, and the sheet does not list these: the copies had the real name
and ID, and nothing said so.

AnonymizationIdentityLeft.swift is compiled as it is written, over synthetic
files, the application's reader (tests/horos_reader.py; exit 2 without the DCMTK
of the Debug build) and an alert that answers:

- the fields a file has something in are named, once for all the files; blank,
  they go with those chosen, without a value; kept, those chosen go as they
  were; Cancel stops the anonymization;
- nothing is asked when they are empty, absent or chosen, when neither the name
  nor the ID is, or of a file that cannot be read;
- one file of each series is read, and each file of no known series.

The sheet of the study list, in its three ways to write, and the anonymized
medium ask it, before the anonymizer is called with the answer. The anonymizer
itself, which plug-ins call, asks nothing. Which fields they are is checked by
SelectedFieldAnonymizationTests.
"""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import horos_reader  # noqa: E402
from dcmtk_build import BUILD, INSTALL  # noqa: E402
from sources import source_text  # noqa: E402


def element(group, number, vr, payload):
    payload += b' ' if len(payload) % 2 else b''
    long = vr in (b'SQ', b'UN')
    return struct.pack('<HH2s', group, number, vr) + struct.pack('<HI' if long else '<H', *([0] if long else []), len(payload)) + payload


def dicom(ids=None, names=None, items=None, study=None, image=None):
    """A file with these other IDs and names, sequence of other IDs and comments; None for an absent one."""
    meta = element(0x0002, 0x0010, b'UI', b'1.2.840.10008.1.2.1\0')
    item = b'' if not items else struct.pack('<HHI', 0xFFFE, 0xE000, len(element(0x0010, 0x0020, b'LO', items))) + element(0x0010, 0x0020, b'LO', items)
    fields = [(0x0008, 0x0016, b'UI', b'1.2.840.10008.5.1.4.1.1.2'), (0x0010, 0x0010, b'PN', b'SILVA^JOAO CARLOS'), (0x0010, 0x0020, b'LO', b'98765'),
              (0x0010, 0x1000, b'LO', ids), (0x0010, 0x1001, b'PN', names), (0x0010, 0x1002, b'SQ', None if items is None else item),
              (0x0020, 0x000D, b'UI', b'1.2.3'), (0x0020, 0x4000, b'LT', image), (0x0032, 0x4000, b'LT', study)]
    return b'\0' * 128 + b'DICM' + element(0x0002, 0x0000, b'UL', struct.pack('<I', len(meta))) + meta \
        + b''.join(element(*field) for field in fields if field[3] is not None)


FILES = {'unified': dicom(ids=b'12345', names=b'SILVA^JOAO'), 'commented': dicom(study=b'Joao, call back', image=b'left'),
         'items': dicom(items=b'12345'), 'empty': dicom(ids=b'', names=b' ', items=b'', study=b'', image=b''), 'plain': dicom(), 'broken': b'nothing'}

STUBS = r'''
import Foundation
import IsiXDICOMFile
final class DicomSeries {}
final class DicomImage { let series: DicomSeries?; init(_ series: DicomSeries?) { self.series = series } }
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0, otherResponse = -1
    static var answer = 1, said: [String] = []
    static func run(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        precondition(defaultButton == "Make Blank" && alternateButton == "Cancel" && otherButton == "Keep")
        said.append(message ?? "")
        return answer
    }
}
'''

DRIVER = r'''
import Foundation
import IsiXDICOMDataset
import IsiXDICOMFile

let folder = CommandLine.arguments[1] + "/"
var failed = false
@MainActor func check(_ value: Bool, _ what: String) { if !value { print("FAIL: " + what); failed = true } }
let name = "(0010,0010)", id = "(0010,0020)", sex = "(0010,0040)", otherIDs = "(0010,1000)", otherNames = "(0010,1001)", items = "(0010,1002)"
let ofImage = "(0020,4000)", ofStudy = "(0032,4000)"

/// The fields the anonymizer gets, "=" before a value; nil when cancelled. `asked`: the fields the question must name.
@MainActor func confirm(_ tags: [String], _ files: [String], images: [DicomImage?] = [], answer: Int = 1, asked: [String]) -> [String]? {
    HorosAlertPanel.answer = answer
    HorosAlertPanel.said = []
    let chosen = tags.map { [DICOMAttributeTag(tagString: $0), "NEW"] as [Any] } as NSArray
    let result = AnonymizationIdentityLeft.confirm(chosen, paths: files.map { folder + $0 }, images: images)
    let named = [otherIDs, otherNames, items, ofStudy, ofImage].filter { HorosAlertPanel.said.first?.contains($0) ?? false }
    check(HorosAlertPanel.said.count == (asked.isEmpty ? 0 : 1) && named == asked, "\(tags) of \(files): asked about \(named), not \(asked)")
    return (result as? [[Any]])?.map { "(\(($0[0] as! DICOMAttributeTag).stringValue!))" + ($0.count > 1 ? "=\($0[1])" : "") }
}

let both = [name, id], chosen = both.map { $0 + "=NEW" }
check(confirm(both, ["unified"], asked: [otherIDs, otherNames]) == chosen + [otherIDs, otherNames], "the former name and ID are not blank")
check(confirm(both, ["unified"], answer: -1, asked: [otherIDs, otherNames]) == chosen, "Keep changes the fields chosen")
check(confirm(both, ["unified"], answer: 0, asked: [otherIDs, otherNames]) == nil, "Cancel goes on")
check(confirm([name], ["commented", "unified", "commented"], asked: [otherIDs, otherNames, ofStudy, ofImage])?.count == 5, "the fields of several files")
check(confirm([id], ["items"], asked: [items]) == [id + "=NEW", items], "the form with items")
check(confirm(both + [otherIDs], ["unified"], asked: [otherNames]) == chosen + [otherIDs + "=NEW", otherNames], "a field chosen is asked about, or blank")
check(confirm(both + [otherIDs, otherNames], ["unified"], asked: [])?.count == 4, "the fields chosen are changed")
check(confirm(both, ["empty", "plain", "broken", "missing"], asked: []) == chosen, "files without them")
check(confirm([sex], ["unified", "commented"], asked: []) == [sex + "=NEW"], "the patient stays in the files")
// One file of each series; those of no series, all.
let series = DicomSeries(), other = DicomSeries()
_ = confirm(both, ["plain", "unified", "plain"], images: [DicomImage(series), DicomImage(series), DicomImage(other)], asked: [])
_ = confirm(both, ["plain", "unified"], images: [DicomImage(series), DicomImage(other)], asked: [otherIDs, otherNames])
_ = confirm(both, ["plain", "unified"], images: [nil, DicomImage(nil)], asked: [otherIDs, otherNames])
check(AnonymizationIdentityLeft.confirm(nil, paths: [folder + "unified"], images: []) == [], "without fields")
exit(failed ? 1 : 0)
'''

failures = []
sheet = source_text('AnonymizedImport')
finish = sheet[sheet.index('func finish('):sheet.index('private static func acceptsLosingContent()')]
if not 0 < finish.find('let tags = AnonymizationIdentityLeft.confirm(') < finish.find('Anonymization.anonymizeFiles(') or finish.count('withTags: tags') != 2:
    failures.append('the sheet anonymizes without asking')
burner = source_text('BurnerWindowController')
burn = burner[burner.index('public func burn('):burner.index('private func burnJob(')]
if not 0 < burn.find('Anonymization.showPanel(') < burn.find('AnonymizationIdentityLeft.confirm(') < burn.find('anonymizationTags = tags') < burn.find('buttonsDisabled = true'):
    failures.append('the medium is anonymized without asking')
if any('AnonymizationIdentityLeft' in source_text(name) for name in ('Anonymization', 'HorosGDCMAnonymizer')):
    failures.append('the anonymizer itself asks')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
if horos_reader.missing(BUILD):
    print('skipped: needs a current build from script/build_and_run.sh --verify: ' + horos_reader.missing(BUILD))
    sys.exit(2)

with tempfile.TemporaryDirectory(prefix='isix-anonymization-left-') as directory:
    work = Path(directory)
    (work / 'files').mkdir()
    for name, content in FILES.items():
        (work / 'files' / name).write_bytes(content)
    (work / 'stubs.swift').write_text(STUBS, encoding='utf-8')
    (work / 'main.swift').write_text(DRIVER, encoding='utf-8')
    target = ['-target', 'arm64-apple-macos15.0']
    # The objects and archives, without the clang spelling of the flags swiftc has its own for.
    reader = [*horos_reader.host_objects(BUILD, work), *(flag for flag in horos_reader.link_flags(BUILD) if not flag.startswith('-Wl,'))]
    built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', *target, '-I', str(work / 'modules'), *reader, '-lc++',
                            str(work / 'stubs.swift'),
                            str(root / 'Horos/Sources/AnonymizationIdentityLeft.swift'), str(work / 'main.swift'), '-o', str(work / 'test')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit('FAIL: the question does not compile\n' + built.stderr[-4000:])
    run = subprocess.run([str(work / 'test'), str(work / 'files')], capture_output=True, text=True, timeout=60,
                         env={'PATH': '/usr/bin:/bin', 'DCMDICTPATH': str(next(iter(sorted((INSTALL / 'share').glob('dcmtk*/dicom.dic'))), ''))})
    if run.returncode:
        failures.append(run.stdout[-3000:] + run.stderr[-1500:])
for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: the fields that still say who the patient is are asked about before an anonymization, blank by default, and only when they have something')
