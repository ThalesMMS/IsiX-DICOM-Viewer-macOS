#!/usr/bin/env python3
"""Study metadata comes out as a CSV a spreadsheet can read back.

The database list already exported, but as tab-separated text with no escaping
at all: a study description holding a tab moved every field after it one column
to the right, and one holding a carriage return split the row in two. It also
only ever exported the columns the table happened to be showing, never a DICOM
tag somebody asked for.

What a metadata export has to get right, and what is checked here: quoting,
UTF-8 so a name in another script survives, absent fields told apart from empty
ones, and one row per study - selecting a study and one of its series must not
write that study twice. The row is of an image, whatever the order of the series
and of the reports the application adds to the study, and its modality is that
of all the image series; a study with only a report or a PDF is still exported.

-metadataCSVForColumns:onlySelected: is the browser's selector; the work is
StudyListExport.metadataCSV(columns:onlySelected:) (StudyListExport.swift), over
the rules of StudyMetadataCSV (IsiXDatabase), which are compiled and run here.
"""
from pathlib import Path
import csv
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []
sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402
browser = source_text('StudyListExport')
facade = source_text('BrowserController+DatabaseDragExport+Selection')
if 'StudyListExport(browser: self).metadataCSV(columns:' not in facade:
    failures.append('-metadataCSVForColumns:onlySelected: no longer hands its work to StudyListExport')

at = browser.find('func metadataCSV(columns: ')
body = browser[at:browser.index('\n    }\n', at)] if at >= 0 else ''
if not body:
    failures.append('metadataCSVForColumns:onlySelected: is gone')
else:
    # A study and one of its series can both be selected; the study is one row.
    if 'StudyMetadataCSV.firstOccurrences(studies)' not in body:
        failures.append('a study selected together with its series would be written twice')
    if 'StudyMetadataCSV.table(columns: columns' not in body:
        failures.append('the file has no header row')
    if 'values(forDicomFields: columns, forFile:' not in body:
        failures.append('the values no longer come from the study\'s own file')
    if 'study?.sourceFile { $0.completePathResolved() }' not in browser or 'StudyListExport.aFile(of: study)' not in body:
        failures.append('the values can come from a report the application wrote')
    if 'strings[column] = modalities' not in body or 'study.imageModalities' not in body \
            or 'DicomFile.tag(of: $0) == DicomFileTag.modality' not in body:
        failures.append('the modality is that of one file')

# The tags are read once per file, with the file's own character set.
# The reading is Swift (DicomFile+DCMTKFields.swift) over the DCMTK adapter.
reader = (root / 'Horos/Sources/DicomFile+DCMTKFields.swift').read_text()
at = reader.find('@objc(valuesForDicomFields:forFile:)')
section = reader[at:] if at >= 0 else ''
if not section:
    failures.append('valuesForDicomFields:forFile: is gone')
else:
    # tests/test-plugin-dicom-field-by-path.py reads values of files in several sets.
    if 'DicomFileTag.specificCharacterSet' not in section or 'DICOMCharacterSet.encodings(' not in section:
        failures.append('the values are decoded without asking the file what character set it is in')
    if 'stringArray(forTag: tag)' not in section:
        failures.append('a multi-valued element would be read as its first value only')
    # The compiled-in dictionary is the 2005 one; DICOMKeyword.standardTag loads
    # the vendored table and tries both 2011 spellings so PatientName is found.
    if 'DICOMKeyword.standardTag(for: field)' not in section:
        failures.append('a keyword is looked up in one spelling only, so PatientName finds nothing '
                        'against a dictionary that calls it PatientsName')

for failure in failures:
    print('FAIL: %s' % failure)
reported = len(failures)

main = r'''import Foundation

// A study selected with one of its series is one row.
precondition(StudyMetadataCSV.firstOccurrences(["a", "b", "a"]) == ["a", "b"])

// RFC 4180: a field with a comma, a quote, a CR or an LF is quoted, and a quote
// inside it is doubled. Everything else is left alone.
precondition(StudyMetadataCSV.escaped("Thorax") == "Thorax")
precondition(StudyMetadataCSV.escaped("Thorax, with contrast") == "\"Thorax, with contrast\"")
precondition(StudyMetadataCSV.escaped("he said \"twice\"") == "\"he said \"\"twice\"\"\"")
precondition(StudyMetadataCSV.escaped("one\rtwo") == "\"one\rtwo\"")
precondition(StudyMetadataCSV.escaped("one\ntwo") == "\"one\ntwo\"")
precondition(StudyMetadataCSV.escaped("one\r\ntwo") == "\"one\r\ntwo\"")
precondition(StudyMetadataCSV.escaped(nil) == "")
// A tab does not have to be quoted in a CSV, and must not be turned into one.
precondition(StudyMetadataCSV.escaped("Hospital\tof Tabs") == "Hospital\tof Tabs")

// Rows are CRLF separated and the file ends with one; an empty export is empty.
let csv = StudyMetadataCSV.csv(fromRows: [["a", "b"], ["c,d", "e"]])
precondition(csv == "a,b\r\nc\u{2c}d".replacingOccurrences(of: "c\u{2c}d", with: "\"c,d\"") + ",e\r\n", csv)
precondition(StudyMetadataCSV.csv(fromRows: []) == "")

let rows = StudyMetadataCSV.table(columns: ["PatientID", "PatientComments", "StudyID"], studies: [
    ["PatientID": "A", "PatientComments": "part1\r\npart2", "StudyID": "1"],
    ["PatientID": "B,C", "PatientComments": "a\rb\nc\"d", "StudyID": "2"],
])
try StudyMetadataCSV.data(forCSV: StudyMetadataCSV.csv(fromRows: rows))
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

// UTF-8 with the byte order mark, or a spreadsheet reads the accents as its own
// locale and the CJK as nothing at all.
let data = StudyMetadataCSV.data(forCSV: "Grüße,グリュース\r\n")
precondition(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF])
precondition(String(data: data.dropFirst(3), encoding: .utf8) == "Grüße,グリュース\r\n")

// An absent field is an empty cell AND a mention in the last column: DICOM lets
// a field be present and empty, and the two are not the same thing.
let columns = ["PatientName", "AccessionNumber", "InstitutionName"]
let row = StudyMetadataCSV.row(columns: columns,
                                  values: ["PatientName": "Grüße^Jörg", "AccessionNumber": ""])
precondition(row == ["Grüße^Jörg", "", "", "InstitutionName"], "\(row)")
precondition(StudyMetadataCSV.headerRow(columns: columns)
             == columns + [StudyMetadataCSV.missingHeader])
// Nothing missing leaves the last cell empty rather than saying so.
precondition(StudyMetadataCSV.row(columns: ["PatientID"], values: ["PatientID": "A"]).last == "")

// DICOM pads with spaces and separates values with a backslash. Neither belongs
// in a cell as it stands.
precondition(StudyMetadataCSV.cleaned("SMITH^JOHN ") == "SMITH^JOHN")
precondition(StudyMetadataCSV.cleaned("CT\\PT") == "CT; PT")

// The column list: one per line, comments and blanks dropped, a repeat kept once.
let specified = StudyMetadataCSV.columns(fromText: """
PatientName
  (0010,0020)   # the identifier

PatientName
# a whole line of comment
StudyDescription
""")
precondition(specified == ["PatientName", "(0010,0020)", "StudyDescription"], "\(specified)")
precondition(StudyMetadataCSV.columns(fromText: "").isEmpty)
precondition(StudyMetadataCSV.suggestedColumns.contains("PatientID"))

print("PASS: quoted, UTF-8, absent told from empty, and one column per line")
'''

main += r'''

// The rename DICOM made in 2011, which is why a keyword is looked up twice. The
// application's own dictionary is on the old side of it: (0010,0010) is called
// PatientsName there, so PatientName alone finds nothing.
for (given, other) in [("PatientName", "PatientsName"), ("PatientsName", "PatientName"),
                       ("PatientBirthDate", "PatientsBirthDate"), ("PatientsSex", "PatientSex"),
                       ("ReferringPhysicianName", "ReferringPhysiciansName"),
                       ("PerformingPhysiciansName", "PerformingPhysicianName")] {
    precondition(DICOMKeyword.otherSpelling(for: given) == other,
                 "\(given) -> \(DICOMKeyword.otherSpelling(for: given) ?? "nil")")
}
// A keyword the rename never touched has one spelling, and neither does a word
// that is not followed by anything.
precondition(DICOMKeyword.otherSpelling(for: "StudyDescription") == nil)
precondition(DICOMKeyword.otherSpelling(for: "Patient") == nil)
precondition(DICOMKeyword.otherSpelling(for: "") == nil)

print("PASS: both spellings of a renamed keyword")
'''

main += r'''

// The file a row is read from, and the modality, over the series of a study in
// any order. The image series and their order are the application's
// (-[DicomStudy imageSeries]), of which these are the double.
enum DICOMSOPClass {
    static func isPDF(_ uid: String?) -> Bool { uid == "PDF" }
    static func isStructuredReport(_ uid: String?) -> Bool { uid == "SR" }
}
struct DicomImage { let file: String }
final class DicomSeries: Equatable {
    let id: Int, name: String, seriesSOPClassUID: String, modality: String?, files: [String]
    init(_ id: Int, _ name: String, _ sopClass: String, _ modality: String?, _ files: String...) {
        (self.id, self.name, seriesSOPClassUID, self.modality, self.files) = (id, name, sopClass, modality, files)
    }
    static func == (one: DicomSeries, other: DicomSeries) -> Bool { one === other }
    func sortedImages() -> [Any]? { files.map(DicomImage.init) }
}
final class DicomStudy {
    let series: [DicomSeries]
    init(_ series: [DicomSeries]) { self.series = series }
    func allSeries() -> NSArray! { series.sorted { $0.id < $1.id } as NSArray }
    func imageSeries() -> NSArray! {
        let shown = (allSeries() as! [DicomSeries]).filter { !$0.name.hasPrefix("OsiriX ") }
        return shown.filter { $0.seriesSOPClassUID == "image" } + shown.filter { $0.seriesSOPClassUID != "image" } as NSArray
    }
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().path
func file(_ name: String) -> String {
    let path = folder + "/" + name
    FileManager.default.createFile(atPath: path, contents: Data())
    return path
}
let ct = file("ct"), pt = file("pt"), sr = file("sr"), pdf = file("pdf"), gone = folder + "/gone"
func source(_ study: DicomStudy) -> String? { study.sourceFile { $0.file } }
for numbers in [[1, 5002, 5003, 5004, 9], [9, 1, 2, 3, 0], [5, 8, 1, 7, 2]] {
    let reports = zip(numbers.dropFirst(), ["OsiriX ROI SR", "OsiriX Annotations SR", "OsiriX Report SR"]).map { DicomSeries($0, $1, "SR", "SR", sr) }
    let documents = reports + [DicomSeries(numbers[4], "Report PDF", "PDF", "OT", pdf), DicomSeries(numbers[4], "Dose", "SR", "SR", sr)]
    let image = DicomSeries(numbers[0], "Chest", "image", "CT", gone, ct)
    let study = DicomStudy(documents + [image])
    precondition(source(study) == ct && study.imageModalities == "CT", "\(source(study) ?? "-") \(study.imageModalities ?? "-")")
    // PET-CT, the PET numbered before or after.
    for number in [numbers[0] - 1, numbers[0] + 1] {
        let both = DicomStudy(documents + [DicomSeries(number, "PET", "image", "PT", pt), image, DicomSeries(12, "CT again", "image", "CT ", ct)])
        precondition(StudyMetadataCSV.cleaned(both.imageModalities ?? "-") == "CT; PT", both.imageModalities ?? "-")
    }
    // Only reports, or only a PDF: the values of the file itself.
    precondition(source(DicomStudy(reports)) == sr && DicomStudy(reports).imageModalities == nil)
}
let onlyPDF = DicomStudy([DicomSeries(1, "Report PDF", "PDF", "OT", pdf)])
precondition(source(onlyPDF) == pdf && onlyPDF.imageModalities == nil)
precondition(source(DicomStudy([DicomSeries(1, "Chest", "image", "CT", gone)])) == nil && source(DicomStudy([])) == nil)

print("PASS: an image before a report, and the modalities of the image series")
'''

with tempfile.TemporaryDirectory(prefix='horos-metadata-csv-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(main)
    source_file = (root / 'Horos/Sources/DicomStudy+SourceFile.swift').read_text()
    (p / 'source.swift').write_text(re.sub(r'^import IsiX\w+\n', '', source_file, flags=re.M).replace('@nonobjc ', ''))
    build = subprocess.run(['swiftc', str(root / 'Modules/IsiXDatabase/Sources/StudyMetadataCSV.swift'),
                            str(root / 'Horos/Sources/DICOMKeyword.swift'),
                            str(p / 'source.swift'), str(p / 'main.swift'), '-o', str(p / 'test')],
                           capture_output=True, text=True)
    if build.returncode:
        print(build.stderr.strip()[-2000:])
        sys.exit('the export did not compile')
    result = p / 'metadata.csv'
    checks = subprocess.run([str(p / 'test'), str(result)], capture_output=True, text=True)
    print((checks.stdout + checks.stderr).strip())
    if checks.returncode:
        failures.append('the CSV is not one a spreadsheet can read back')
    else:
        with result.open(encoding='utf-8-sig', newline='') as stream:
            rows = list(csv.reader(stream, strict=True))
        if rows != [['PatientID', 'PatientComments', 'StudyID', 'Missing'],
                    ['A', 'part1\r\npart2', '1', ''], ['B,C', 'a\rb\nc"d', '2', '']]:
            failures.append(f'expected two complete studies in column order, got {rows!r}')

for failure in failures[reported:]:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: metadata exports as CSV, escaped, in UTF-8, one row per study')
