#!/usr/bin/env python3
"""The link of a series of PDFs or of structured reports in the web portal.

The page took any one image of the series: of three PDFs imported at once into
a study, which are one series, it answered one, chosen by the order of a set,
and nothing said there were others. It answers all of them now, by instance
number, as one PDF.

seriesPdfPage() is compiled as it is, from WebPortalConnection+Data.swift, with
the IsiXHTTPServer module, over stand-ins for the database and for what reads
a file: a synthetic file here is the name of its class and, after a line break,
the PDF it carries. Joining the PDFs, and a document that cannot be opened, are
also PortalSeriesDocumentsTests of that module.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import isix_modules

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

root = Path(__file__).resolve().parents[1]
data = (root / 'Horos/Sources/WebPortalConnection+Data.swift').read_text()


def between(start, end):
    at = data.index(start)
    return data[at:data.index(end, at + len(start))]


PAGE = between('    func seriesPdfPage()', '    @objc(processZip)')
HELPERS = ''.join(between(f'private func {name}', '\n}\n') + '\n}\n'
                  for name in ('objcString(_ object', 'objcIsEqualToString(_ a: NSString'))

MAIN = r'''
import AppKit
import IsiXHTTPServer
import PDFKit

enum DICOMSOPClass {
    static func isPDF(_ uid: String?) -> Bool { uid == "PDF" }
    static func isStructuredReport(_ uid: String?) -> Bool { uid == "SR" }
    static func pdfStorageClassUID() -> String! { "PDF" }
}
final class DCMObject: NSObject {
    let sopClass: String, document: Data
    init(_ sopClass: String, _ document: Data) { (self.sopClass, self.document) = (sopClass, document) }
    static func object(contentsOfFile path: String) -> DCMObject? {
        guard let data = FileManager.default.contents(atPath: path), let end = data.firstIndex(of: 10) else { return nil }
        return DCMObject(String(decoding: data[..<end], as: UTF8.self), Data(data[(end + 1)...]))
    }
    func attributeValue(withName name: String) -> Any? { name == "SOPClassUID" ? sopClass : name == "EncapsulatedDocument" ? document : nil }
}
/// The report made into a PDF, in a file of its own.
enum StructuredReportRenderer {
    static func pdf(for source: String?, in folder: String) -> String? {
        guard let report = DCMObject.object(contentsOfFile: source ?? ""), report.sopClass == "SR" else { return nil }
        try! report.document.write(to: URL(fileURLWithPath: source! + ".pdf"))
        return source! + ".pdf"
    }
}
final class DicomImage: NSObject {
    let instanceNumber: NSNumber!, path: String
    init(_ number: Int, _ path: String) { (instanceNumber, self.path) = (NSNumber(value: number), path) }
    @objc func completePath() -> String! { path }
}
final class DicomSeries: NSObject {
    let seriesSOPClassUID: String!
    @objc let images: Set<AnyHashable>!
    init(_ uid: String, _ images: [DicomImage]) { (seriesSOPClassUID, self.images) = (uid, Set(images)) }
}
final class WebPortalResponse { var data: Data? }
HELPERS
final class WebPortalConnection {
    let response: WebPortalResponse! = WebPortalResponse()
    let series: DicomSeries
    init(_ series: DicomSeries) { self.series = series }
    static func tmpDirPath() -> String { CommandLine.arguments[1] }
    func stringParameter(_ key: String) -> NSString? { nil }
    func objectWithXID(_ xid: NSString?) -> Any? { series }
PAGE
}

func pdf(_ texts: [String]) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 300, height: 200)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for text in texts {
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 20, y: 100)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: 14)!])), context)
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}
func file(_ name: String, _ sopClass: String, _ document: Data) -> String {
    let path = CommandLine.arguments[1] + "/" + name
    try! (Data((sopClass + "\n").utf8) + document).write(to: URL(fileURLWithPath: path))
    return path
}
func answer(_ sopClass: String, _ images: [DicomImage]) -> Data? {
    let connection = WebPortalConnection(DicomSeries(sopClass, images))
    try! connection.seriesPdfPage()
    return connection.response.data
}
func pages(_ data: Data?) -> [String] {
    guard let document = data.flatMap(PDFDocument.init(data:)) else { return [] }
    return (0 ..< document.pageCount).map { (document.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
}
var failed = false
func check(_ got: [String], _ expected: [String], _ what: String) {
    if got != expected { print("FAIL: \(what): \(got), not \(expected)"); failed = true }
}

let long = file("long", "PDF", pdf(["B1", "B2"]))
let three = [DicomImage(12, file("c", "PDF", pdf(["C"]))), DicomImage(2, long), DicomImage(3, long), DicomImage(1, file("a", "PDF", pdf(["A"])))]
check(pages(answer("PDF", three)), ["A", "B1", "B2", "C"], "a series of three PDFs, one with an image for each page")
check(pages(answer("SR", [DicomImage(2, file("s2", "SR", pdf(["S2"]))), DicomImage(1, file("s1", "SR", pdf(["S1"])))])), ["S1", "S2"], "a series of two reports")
let missing = CommandLine.arguments[1] + "/missing"
check(pages(answer("PDF", three + [DicomImage(5, missing)])), ["A", "B1", "B2", "Document 3 of this series could not be opened.", "C"], "a PDF that is gone")
check(pages(answer("SR", [DicomImage(1, missing), DicomImage(2, file("s3", "SR", pdf(["S3"])))])), ["Document 1 of this series could not be opened.", "S3"], "a report that is gone")
let alone = pdf(["alone"]) + Data([0])
for sopClass in ["PDF", "SR"] {
    if answer(sopClass, [DicomImage(1, file("one" + sopClass, sopClass, alone))]) != alone { print("FAIL: the bytes of a \(sopClass) that is alone changed"); failed = true }
    if answer(sopClass, [DicomImage(1, missing)]) != nil { print("FAIL: a \(sopClass) that is alone and gone is answered"); failed = true }
}
exit(failed ? 1 : 0)
'''
MAIN = MAIN.replace('\nHELPERS\n', '\n' + HELPERS + '\n', 1).replace('\nPAGE\n', '\n' + PAGE + '\n', 1)

with tempfile.TemporaryDirectory(prefix='portal-series-documents-') as tmp:
    work = Path(tmp)
    (work / 'files').mkdir()
    (work / 'main.swift').write_text(MAIN)
    build = subprocess.run(['xcrun', 'swiftc', str(work / 'main.swift'), *isix_modules.module_flags('IsiXHTTPServer', work / 'modules'),
                            '-o', str(work / 'page')], capture_output=True, text=True)
    if build.returncode:
        print('\n'.join(line for line in build.stderr.splitlines() if 'error:' in line) or build.stderr[-4000:])
        print('FAIL: the page does not compile')
        sys.exit(1)
    run = subprocess.run([str(work / 'page'), str(work / 'files')], capture_output=True, text=True, timeout=120)
print(run.stdout.strip())
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print('PASS: the link of a series answers all its PDFs, or all its reports, in order, and says which cannot be opened')
