#!/usr/bin/env python3
"""An ROI report whose ROIs cannot be read is not counted as one without ROIs.

The import keeps the number of ROIs of an "OsiriX ROI SR" in the index, and the
automatic cleanup may delete a study whose reports hold 0. An archive that the
restricted reader refuses, one it cannot read and a report without an archive
counted as 0, like a report left empty on purpose. Now they give no number.
A database indexed before that still has the 0, and the cleanup asks the file:
only one that can be read and holds no ROIs is an emptied report.

This compiles DicomFile.readStructuredReport and DicomFile.isEmptiedROIReport as
they are, with stand-ins for the report and for the reader of the archive. What the index stores for a report
with no number is in tests/test-indexer-equivalence.py, and what the cleanup
does with it in tests/test-autoclean.py.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/DicomFile+DICOMReading.swift').read_text()
start = source.index('    private final func readStructuredReport(')
method = source[start:source.index('\n    }\n', start) + 7].replace('private final func', 'func', 1)
start = source.index('private func countROIs(')
counting = source[start:source.index('\n}\n', source.index('static func isEmptiedROIReport(', start)) + 3]

PROBE = r'''
import Foundation
let structuredReportReading = NSLock()
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ name: String) {}
enum DicomStudy { static func displaySeries(withSOPClassUID: String, andSeriesDescription: String?) -> Bool { false } }
enum ROI { static func decodingQuietly<T>(_ body: () -> T) -> T { body() } }
enum SRAnnotation {
    static func getImageRefSOPInstanceUID(_ path: String?) -> String? { "1.2.3-0" }
    static func roi(fromDICOM path: String?) -> Data? { path == "no archive" ? nil : path.map { Data($0.utf8) } }
}
enum RestrictedUnarchiver {
    static func unarchiveROIs(with data: Data?) -> NSArray? {
        switch data.flatMap({ String(data: $0, encoding: .utf8) }) {
        case "three": return ["a", "b", "c"]
        case "emptied": return []
        default: return nil
        }
    }
}
final class DicomFile {
    let horos_dicomElements = NSMutableDictionary(dictionary: ["seriesDescription": "OsiriX ROI SR"])
    func pdfImageRep() -> Any? { nil }
    func adoptRenderedDocument(_ rep: Any?, elements: NSMutableDictionary) {}
METHOD
}
COUNTING
for (path, expected) in [("three", 3), ("emptied", 0), ("refused", nil), ("no archive", nil)] as [(String, Int?)] {
    let file = DicomFile()
    file.readStructuredReport(sopClassUID: "", path: path)
    let count = (file.horos_dicomElements["numberOfROIs"] as? NSNumber)?.intValue
    if count != expected { print("FAIL: \(path): \(count.map(String.init) ?? "no number")") }
    if file.horos_dicomElements["referencedSOPInstanceUID"] as? String != "1.2.3-0" { print("FAIL: \(path): the image it refers to is lost") }
    if DicomFile.isEmptiedROIReport(path) != (expected == 0) { print("FAIL: \(path): \(expected == 0 ? "not " : "")taken for an emptied report") }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-roi-report-count-') as temporary:
    main = Path(temporary) / 'main.swift'
    main.write_text(PROBE.replace('METHOD', method).replace('COUNTING', counting))
    probe = Path(temporary) / 'probe'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(main), '-o', str(probe)], check=True)
    output = subprocess.run([str(probe)], capture_output=True, text=True, check=True, timeout=60).stdout
if output:
    print(output, end='')
    sys.exit(1)
print('ok: a ROI report that cannot be read has no number of ROIs, and one left empty has 0')
