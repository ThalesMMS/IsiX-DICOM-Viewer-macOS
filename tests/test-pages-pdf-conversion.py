#!/usr/bin/env python3
"""Pages → PDF keeps the report and associates the DICOM with the study.

Pages 10 on RC4 no longer produced a DICOM
PDF, neither from File > Report > Convert to DICOM PDF nor from marking the
study Validated. The AppleScript still said `tell application "Pages"` and
`open` of a path, which a sandboxed Pages answers without opening anything;
export then failed or wrote nothing, and a missing source DICOM left the
encapsulated PDF without the study's StudyInstanceUID.

File > Report > Convert to DICOM PDF is -convertReportToDICOMSR:, which
BrowserController forwards to StudyReports.convertToDICOMPDF.

The original .pages is never the export destination. A conversion that cannot
run leaves that file and its reportURL alone, and nothing is imported.

The working copy does not stay open in Pages, with the patient's report and no
file on disk. An export that Pages refused left it there, once for each attempt;
so did a Mac where IsiX may not control Pages, because the copy is opened
through LaunchServices, which asks for no permission, and closed by a script.
That half runs against a Pages that is not Pages: nothing is sent to the real one.
"""
from pathlib import Path
import os
import subprocess
import sys
import tempfile
from sources import is_swift, source_text

root = Path(__file__).resolve().parents[1]
failures = []

conversion = root / 'Horos/Sources/PagesPDFConversion.swift'
if not conversion.is_file():
    failures.append('Horos/Sources/PagesPDFConversion.swift is missing')
    print('FAIL: Horos/Sources/PagesPDFConversion.swift is missing')
    sys.exit(1)

source = conversion.read_text()
# The DicomStudy (Report) category is Swift.
report_mm = source_text('DicomStudy+Report')
report_h = (root / 'Horos/Sources/DicomStudy+Report.h').read_bytes().decode('latin1')
# DicomStudy is Swift.
study = source_text('DicomStudy')
# The report actions of BrowserController are StudyReports'.
browser = source_text('StudyReports')
pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text()

if 'NSWorkspace.shared.open' not in source:
    failures.append('Pages is not granted the report through LaunchServices')
if 'tell application "Pages"' in source:
    failures.append('the converter still names Pages by localized name')
if 'application id' not in source:
    failures.append('the converter does not talk to Pages by bundle identifier')
# Which Pages, and that it is Apple's, is the lookup's answer: the report is
# opened and filled in by that one, and may be open there when it is converted.
if 'PagesApplication.target()' not in source or 'com.apple.' in source:
    failures.append('the converter does not address the Pages the report is opened in')
if 'Finder' in source:
    failures.append('Finder is still asked to delete the destination')
if 'copyItem' not in source and 'copyItemAtPath' not in source:
    failures.append('the converter edits the original report instead of a working copy')
if 'saving no' not in source and 'saving: no' not in source:
    failures.append('the working copy is saved back, which can rewrite a Pages document')
if 'DispatchSemaphore' in source or 'semaphore' in source.lower():
    failures.append("the main thread waits on NSWorkspace's completion handler")

pages_branch = report_mm[report_mm.find('extensionIs("pages")'):]
pages_branch = pages_branch[:pages_branch.find('} else if')]
if 'PagesPDFConversion.convertReport(' not in pages_branch:
    failures.append('the Pages branch still runs the old AppleScript instead of HorosPagesPDFConversion')
if 'pages2pdf' in pages_branch or 'pages092pdf' in pages_branch:
    failures.append('the Pages branch still launches pages2pdf.applescript')
# In Swift the converter is in the same module; Objective-C needs the generated header.
if not is_swift('DicomStudy+Report') and 'Horos-Swift.h' not in report_mm:
    failures.append('DicomStudy+Report cannot see the Swift converter')
if 'PagesPDFConversion.isUsablePDF(at:' not in report_mm:
    failures.append('a missing or empty PDF can still be encapsulated')
if 'PagesPDFConversion.associationAttributes(studyInstanceUID:' not in report_mm:
    failures.append('the encapsulated PDF is not given the study StudyInstanceUID')
instance = report_mm.find('func transformPdf(atPath pdfPath: String!, toDicomAtPath outDicomPath: String!) {')
if instance < 0 or 'self.studyInstanceUID' not in report_mm[instance:]:
    failures.append('the instance PDF→DICOM path does not read the study UID')

anchor = study.find('DatabasePreferences.generatesDICOMPDFWhenValidated')
if anchor < 0:
    failures.append('Validated no longer reads the preference that makes the DICOM PDF')
state = study[max(anchor, 0):]
state = state[:state.find('let previousState = self.primitiveValue(forKey: "stateText")')]
if 'self.archiveValidatedReportAsDICOMPDF()' not in state:
    failures.append('Validated no longer makes the DICOM PDF through archiveValidatedReportAsDICOMPDF')
# The DICOM PDF of a validated report is the Report category's.
validated = report_mm[report_mm.find('func archiveValidatedReportAsDICOMPDF()'):]
validated = validated[:validated.find('@objc func saveReportAsDicomInTmp()')]
if 'FileManager.default.fileExists(atPath: filePath)' not in validated and 'isUsablePDF' not in validated:
    failures.append('Validated still imports a path even when conversion wrote nothing')
if 'reportURL' in validated and 'setValue' in validated:
    failures.append('Validated rewrites reportURL when making the PDF')

manual = browser[browser.find('    func convertToDICOMPDF(sender: Any?)'):]
manual = manual[:manual.find('    func exportReportAsPDF(sender: Any?)')]
if 'FileManager.default.fileExists(atPath: filename)' not in manual:
    failures.append('the manual DICOM PDF action still imports a path conversion did not write')
if 'writeReportAsDicom(atPath:' not in manual or 'writeReportAsDicom(atPath:' not in validated:
    failures.append('the manual action no longer shares writeReportAsDicom with Validated')

if 'PagesPDFConversion.swift' not in pbx:
    failures.append('PagesPDFConversion.swift is not in the Xcode project')

program = r'''
import Foundation

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func expect(_ condition: Bool, _ message: String) {
    if !condition { fail(message) }
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let report = directory.appendingPathComponent("report.pages")
let pdf = directory.appendingPathComponent("report.pdf")
let original = Data("synthetic pages report, do not replace".utf8)
try original.write(to: report)

expect(!PagesPDFConversion.isUsablePDF(at: pdf.path), "a missing file is not a PDF")
try Data("%PDF".utf8).write(to: pdf)
expect(!PagesPDFConversion.isUsablePDF(at: pdf.path), "a truncated header is not a usable PDF")
try Data("%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n".utf8).write(to: pdf)
expect(PagesPDFConversion.isUsablePDF(at: pdf.path), "a tiny one-page PDF must be accepted")
try FileManager.default.removeItem(at: pdf)

/// The error of a conversion that was refused, nil when it converted.
func refusal(_ reportPath: String, _ pdfPath: String) -> NSError? {
    do {
        try PagesPDFConversion.convertReport(at: reportPath, toPDFAt: pdfPath)
        return nil
    } catch {
        return error as NSError
    }
}

if CommandLine.arguments.last == "simulated" {
    try simulatedConversions(of: report, to: pdf, in: directory)
    exit(0)
}

var error = refusal(report.path, report.path)
expect(error != nil, "exporting onto the report itself must be refused")
expect((try Data(contentsOf: report)) == original, "refusing same-path overwrote the report")
expect(!FileManager.default.fileExists(atPath: pdf.path), "a refused conversion left a PDF")

let inside = report.appendingPathComponent("Preview.pdf")
error = refusal(report.path, inside.path)
expect(error != nil, "exporting inside the report package must be refused")
expect((try Data(contentsOf: report)) == original, "a package-path refusal changed the report")

error = refusal(directory.appendingPathComponent("missing.pages").path, pdf.path)
expect(error != nil, "a missing report must not convert")
expect(!FileManager.default.fileExists(atPath: pdf.path), "a missing report created a PDF")
expect((try Data(contentsOf: report)) == original, "a missing-report attempt changed another report")

if PagesApplication.url() == nil {
    error = refusal(report.path, pdf.path)
    expect(error != nil, "with no Pages, conversion must fail")
    expect((try Data(contentsOf: report)) == original, "missing Pages deleted the report")
    expect(!FileManager.default.fileExists(atPath: pdf.path), "missing Pages left a PDF")
    expect(error?.localizedDescription.contains("Pages") == true,
           "the failure does not name Pages: \(error?.localizedDescription ?? "nil")")
}

// The export script has to compile against the installed Pages: with the
// target in a variable and no terminology, `export d ... as PDF` failed with
// -2741 and no report was ever converted.
if let application = PagesApplication.url(), let identifier = Bundle(url: application)?.bundleIdentifier {
    let source = PagesPDFConversion.script(PagesPDFConversion.exportScriptSource, for: identifier)
    expect(source.contains("using terms from application id \"\(identifier)\""),
           "the export script does not load the terminology of \(identifier)")
    var compileError: NSDictionary?
    let script = NSAppleScript(source: source)
    expect(script?.compileAndReturnError(&compileError) == true,
           "the export script does not compile for \(identifier): \(compileError ?? [:])")
    // The scripts that find, save and close the report open in Pages.
    for (name, template) in [("inventory", PagesPDFConversion.inventoryScriptSource),
                             ("access", PagesPDFConversion.accessScriptSource),
                             ("copy", PagesDocumentFill.closeScript),
                             ("save", PagesPDFConversion.saveIfModifiedScriptSource),
                             ("close", PagesPDFConversion.closeIfUnchangedScriptSource)] {
        var scriptError: NSDictionary?
        expect(NSAppleScript(source: PagesPDFConversion.script(template, for: identifier))?.compileAndReturnError(&scriptError) == true,
               "the \(name) script does not compile for \(identifier): \(scriptError ?? [:])")
    }
    expect(PagesPDFConversion.saveIfModifiedScriptSource.contains("if modified of d then save d"),
           "an unchanged report is saved before export")
    expect(PagesPDFConversion.closeIfUnchangedScriptSource.contains("if modified of d then error"),
           "a report changed after the export is closed")
} else {
    print("note: Pages is not installed; the Pages scripts were not compiled")
}

// The file of an open document, as Pages gives it, compared with the report.
let linked = directory.appendingPathComponent("linked.pages")
try? FileManager.default.removeItem(at: linked)
try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: report)
let canonical = report.standardizedFileURL.resolvingSymlinksInPath().path
expect(PagesPDFConversion.documentFileURL(report.path)?.path == canonical, "a POSIX path is not recognized")
expect(PagesPDFConversion.documentFileURL(report.absoluteString)?.path == canonical, "a file URL is not recognized")
expect(PagesPDFConversion.documentFileURL(linked.path)?.path == canonical, "a symbolic link is not resolved")
expect(PagesPDFConversion.documentFileURL("Macintosh HD:Users:report.pages") == nil, "an HFS path is taken for a file")
expect(PagesPDFConversion.documentFileURL("https://example.invalid/report.pages") == nil, "a web URL is taken for a file")
expect(PagesPDFConversion.closeValidatedReport(at: directory.appendingPathComponent("report.docx").path),
       "a report that is not a Pages document is not left as open")

let associated = PagesPDFConversion.associationAttributes(
    studyInstanceUID: "1.2.840.129.1",
    patientName: "VOLUME^GEOMETRY",
    patientID: "VOL-102",
    accessionNumber: "VOL102",
    studyDescription: "Pages PDF")
expect(associated["StudyInstanceUID"] == "1.2.840.129.1", "StudyInstanceUID is not carried")
expect(associated["PatientsName"] == "VOLUME^GEOMETRY", "patient name is not carried")
expect(associated["PatientID"] == "VOL-102", "patient ID is not carried")
expect(associated["AccessionNumber"] == "VOL102", "accession is not carried")
expect(associated["StudyDescription"] == "Pages PDF", "study description is not carried")
let empty = PagesPDFConversion.associationAttributes(
    studyInstanceUID: "", patientName: nil, patientID: nil,
    accessionNumber: nil, studyDescription: nil)
expect(empty["StudyInstanceUID"] == nil, "an empty UID must not be written onto the DICOM")

print("PASS: usable PDF, refused conversions preserve the report, association carries the study UID")
'''

SIMULATED = r'''
import Foundation

extension String {
    var descriptor: NSAppleEventDescriptor { NSAppleEventDescriptor(string: self) }
}
func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
    let list = NSAppleEventDescriptor.list()
    for (index, item) in items.enumerated() { list.insert(item, at: index + 1) }
    return list
}

/// Pages, as far as a conversion goes: documents with a file, which answers a
/// script by what the script does.
final class SimulatedPages {
    enum Export { case works, refused, writesNothing, timesOut }
    var isRunning = true, isDenied = false, export = Export.works
    var documents: [(id: String, file: String)] = []
    var opened: [String] = [], exports: [String] = [], saved: [String] = [], closed: [String] = []

    func open(_ copy: URL) {
        isRunning = true
        opened.append(copy.path)
        // The user's document has the name the working copy has too.
        documents.insert(("NAMESAKE", "/nowhere/" + copy.lastPathComponent), at: 0)
        documents.append(("COPY-\(opened.count)", copy.path))
    }

    func send(_ source: String, _ arguments: [String], _ failed: (Int, String) -> Void) -> NSAppleEventDescriptor? {
        func refuse(_ number: Int) -> NSAppleEventDescriptor? { failed(number, "simulated"); return nil }
        // The only question a Pages that is not running answers, itself unasked.
        let asksForDocuments = source.contains("set end of inventory to")
        if asksForDocuments && !isRunning { return list([]) }
        isRunning = true
        if isDenied { return refuse(-1743) }
        if asksForDocuments { return list(documents.map { list([$0.id.descriptor, $0.file.descriptor]) }) }
        if source.contains("count of documents") { return "\(documents.count)".descriptor }
        guard let document = documents.firstIndex(where: { $0.id == arguments[0] }) else { return refuse(-1728) }
        if source.contains("as PDF") {
            exports.append(arguments[1])
            switch export {
            case .works: try! Data("%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n".utf8).write(to: URL(fileURLWithPath: arguments[1]))
            case .refused: return refuse(-10000)
            case .writesNothing: break
            case .timesOut: return refuse(-1712)
            }
        } else if source.contains("then save d") {
            saved.append(arguments[0])
        } else if source.contains("saving no") {
            closed.append(arguments[0])
            documents.remove(at: document)
        } else {
            fail("a script the test does not know was sent: \(source)")
        }
        return "done".descriptor
    }
}

func simulatedConversions(of report: URL, to pdf: URL, in directory: URL) throws {
    // A destination of the export is in the container of Pages: a home of this test's own.
    let home = directory.appendingPathComponent("home").standardizedFileURL.resolvingSymlinksInPath().path
    expect(FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == home, "the home is not the test's")
    let installed = PagesApplication.Target(url: URL(fileURLWithPath: "/nowhere/Pages.app"), identifier: "com.apple.Pages")
    let users = [("USER", "/nowhere/letter.pages"), ("REPORT", report.path)]
    let original = try Data(contentsOf: report)

    /// A conversion against `pages`, with the user's documents and the report open.
    func convert(_ pages: SimulatedPages) -> NSError? {
        try? FileManager.default.removeItem(at: pdf)
        if pages.isRunning { pages.documents = users }
        do {
            try PagesPDFConversion.convertReport(at: report.path, toPDFAt: pdf.path, in: installed, open: pages.open, send: pages.send,
                                                 attempts: 2, pause: 0)
        } catch { return error as NSError }
        return nil
    }

    for export in [SimulatedPages.Export.refused, .writesNothing, .timesOut] {
        let pages = SimulatedPages()
        pages.export = export
        let refused = convert(pages)
        expect(refused?.code == 5 && !FileManager.default.fileExists(atPath: pdf.path), "\(export): the conversion ended with \(String(describing: refused))")
        expect(pages.exports.count == 2, "\(export): exported \(pages.exports.count) times")
        expect(pages.closed == ["COPY-1"], "\(export): closed \(pages.closed)")
        expect(pages.documents.map(\.id) == ["NAMESAKE", "USER", "REPORT"] && pages.saved == ["REPORT"], "\(export): \(pages.documents) are open")
    }
    for isRunning in [true, false] {
        let pages = SimulatedPages()
        (pages.isDenied, pages.isRunning) = (true, isRunning)
        let refused = convert(pages)
        expect(refused?.code == 5 && refused!.localizedDescription.contains("Automation"), "denied: \(String(describing: refused))")
        expect(pages.opened.isEmpty, "a copy was opened in a Pages that may not be asked to close it, running \(isRunning)")
    }
    for isRunning in [true, false] {
        let pages = SimulatedPages()
        pages.isRunning = isRunning
        let refused = convert(pages)
        expect(refused == nil && PagesPDFConversion.isUsablePDF(at: pdf.path), "the conversion ended with \(String(describing: refused))")
        expect(pages.exports.count == 1 && pages.closed == ["COPY-1"] && pages.saved == (isRunning ? ["REPORT"] : []), "\(pages.exports), \(pages.closed), \(pages.saved)")
        expect(!FileManager.default.fileExists(atPath: pages.opened[0]), "the working copy is left on disk")
    }
    expect((try Data(contentsOf: report)) == original, "a conversion changed the report")
    print("PASS: the working copy is closed whatever the export did, alone, and not opened when Pages may not be controlled")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-pages-pdf-') as tmp:
    folder = Path(tmp)
    (folder / 'main.swift').write_text(program)
    (folder / 'simulated.swift').write_text(SIMULATED)
    built = subprocess.run(
        ['xcrun', 'swiftc',
         str(root / 'Horos/Sources/PagesApplication.swift'),
         str(root / 'Horos/Sources/MainActorCallbacks.swift'),
         str(root / 'Horos/Sources/PagesDocumentFill.swift'),
         str(conversion),
         str(folder / 'simulated.swift'),
         str(folder / 'main.swift'),
         '-o', str(folder / 'test')],
        capture_output=True, text=True)
    if built.returncode != 0:
        failures.append('PagesPDFConversion.swift did not compile:\n%s' % (built.stderr or built.stdout))
    else:
        ran = subprocess.run([str(folder / 'test'), str(folder)], capture_output=True, text=True)
        sys.stdout.write(ran.stdout)
        if ran.returncode != 0:
            failures.append(ran.stderr.strip() or ran.stdout.strip() or 'converter checks failed')
        ran = subprocess.run([str(folder / 'test'), str(folder), 'simulated'], capture_output=True, text=True, timeout=120,
                             env={**os.environ, 'CFFIXED_USER_HOME': str(folder / 'home')})
        sys.stdout.write(ran.stdout)
        if ran.returncode != 0:
            failures.append(ran.stderr.strip()[-2000:] or 'the simulated conversions failed')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: Pages→PDF conversion refuses unsafe paths without touching the report, '
      'and the DICOM association carries the study UID')
