#!/usr/bin/env python3
"""Exercise local attachments and binary HTTP reports with temporary output."""
from http.server import BaseHTTPRequestHandler
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

from isix_modules import module_flags

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
from local_http import ThreadingLocalHTTPServer  # noqa: E402  - binds without the DNS

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
study = (sources / 'DicomStudy+Report.swift').read_text()
pages = (sources / 'PagesPDFConversion.swift').read_text()


class Reports(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == '/timeout':
            time.sleep(2)
            return
        self.send_response(404 if self.path == '/missing' else 200)
        self.send_header('Content-Type', 'application/pdf' if self.path == '/report' else 'text/html')
        self.end_headers()
        self.wfile.write(b'%PDF-1.5\x00\xfa\xff' if self.path == '/report' else b'<p>report</p>')


driver = r'''
import AppKit
import PDFKit
import IsiXDatabase
enum HorosObjCException {
    static func throwing<T, Failure: Error>(_ failure: (NSException) -> Failure, _ body: () throws -> T) throws -> T {
        try body()
    }
}
enum WordReportPDFConversion { static func convertReport(at: String, toPDFAt: String) throws { fatalError() } }
enum StudyDocumentError: Error, @unchecked Sendable { case failed(String), raised(NSException) }
enum PagesPDFConversion {
    static func convertReport(at: String, toPDFAt: String) throws { fatalError() }
''' + pages[pages.index('    public static func isUsablePDF'):pages.index('    /// Tags that make')] + r'''
}
final class Study: NSObject {
    class func _transformOdt(atPath: String?, toPdfAtPath: String?) { fatalError() }
''' + study[study.index('    class func convertReport(atPath'):study.index('    @objc(saveReportAsPdfAtPath:')] + r'''
}
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let txt = root.appendingPathComponent("input.txt")
let original = root.appendingPathComponent("original.pdf")
let result = root.appendingPathComponent("result.pdf")
let invalid = root.appendingPathComponent("invalid.pdf")
try "Relatório sintético 314".write(to: txt, atomically: true, encoding: .utf8)
try Study.convertReport(atPath: txt.path, toPdfAtPath: original.path)
precondition(PDFDocument(url: original)?.string?.contains("Relatório sintético 314") == true)
let expected = try Data(contentsOf: original)
try Data("previous".utf8).write(to: result)
try Study.convertReport(atPath: original.path, toPdfAtPath: result.path)
try Study.convertReport(atPath: original.path, toPdfAtPath: original.path)
let copied = try Data(contentsOf: result)
precondition(copied == expected)
try Data(("%PDF-1.7" + String(repeating: "bad", count: 50)).utf8).write(to: invalid)
do {
    try Study.convertReport(atPath: invalid.path, toPdfAtPath: result.path)
    fatalError("invalid PDF was accepted")
} catch {}
let survived = try Data(contentsOf: result)
precondition(survived == expected)
let report = MediaReport(folder: root, modality: "CT", date: "2026")
var failures = 0
for endpoint in ["report", "missing", "html", "timeout", "report"] {
    do {
        try report.download(URL(string: CommandLine.arguments[2] + endpoint)!, timeout: endpoint == "timeout" ? 0.25 : 3) { false }
    } catch { failures += 1 }
}
precondition(failures == 2)
for name in ["Report-CT 2026.pdf", "Report-CT 2026 (2).pdf"] {
    let data = try Data(contentsOf: root.appendingPathComponent(name))
    precondition(data == Data(Array("%PDF-1.5".utf8) + [0, 250, 255]))
}
let html = try Data(contentsOf: root.appendingPathComponent("Report-CT 2026.html"))
precondition(html == Data("<p>report</p>".utf8))
print("PASS: TXT and PDF copies, invalid PDF preserved prior file, HTTP binary and HTML, timeout and 404, unique reports")
'''
with tempfile.TemporaryDirectory(prefix='media-report-') as temp:
    work = Path(temp)
    (work / 'main.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', *module_flags('IsiXDatabase', work / 'modules'),
                    str(sources / 'RichTextReportPDF.swift'), str(work / 'main.swift'), '-o', str(work / 'check')], check=True)
    with ThreadingLocalHTTPServer(('127.0.0.1', 0), Reports) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            subprocess.run([work / 'check', work, f'http://127.0.0.1:{server.server_port}/'], check=True, timeout=30)
        finally:
            server.shutdown()
