#!/usr/bin/env python3
"""No wait for the helper that converts a structured report is without a deadline.

dsr2html writes the XML a structured report is rendered from. Two of the places
that run it polled the task until it ended, however long that took: the load of
the report as the image to show, which the image view asks for on the main
thread, and the export of the selection. A helper that never ended, on a
malformed or huge report, held the thread for good.

What must stay true:

- every place that runs dsr2html runs it through the bounded wait of
  HorosBoundedTask.h, and none launches it or polls it on its own;
- the two places above take their deadline from the constants beside the one of
  the PDF stage, and the load for display waits no longer than that stage;
- with a substitute helper that never ends in the place of dsr2html, each of the
  two returns within its deadline, leaves no child alive and no partial XML.
  Failed and incomplete conversions must never reach the PDF service. A new
  attempt after a service failure must produce and cache a readable PDF.

The bounded wait itself - the deadline, a child that ignores SIGTERM, a launch
that raises - is driven by test-task-launch-guard.py.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import sources  # noqa: E402

failures = []


def code_only(text):
    """`text` without its line comments, the lines kept."""
    return '\n'.join(re.sub(r'(^|\s)//.*$', '', line) for line in text.split('\n'))


# --- Every place that runs the helper -------------------------------------------

FOLDERS = [root / folder for folder in sources.FOLDERS] + [root / 'Decompress']
LAUNCH_PATH = re.compile(r'(launchPath|executableURL)[^\n]*dsr2html')
OWN_WAIT = re.compile(r'\.launch\(\)|\blaunch\s*\]|\.run\(\)|waitUntilExit|isRunning')
sites = {}
for folder in FOLDERS:
    for path in sorted(folder.rglob('*')):
        if not path.is_file() or path.suffix not in ('.swift', '.m', '.mm'):
            continue
        text = code_only(path.read_bytes().decode('utf-8' if path.suffix == '.swift' else 'latin1'))
        for match in LAUNCH_PATH.finditer(text):
            # From the helper's path to the PDF stage, which every caller has next.
            stage = text.find('updateReportPDF(', match.end())
            run = text[match.start():stage if stage > 0 else match.start() + 2500]
            line = text.count('\n', 0, match.start()) + 1
            name = '%s:%d' % (path.relative_to(root), line)
            sites[name] = run
            if stage < 0:
                failures.append('%s runs dsr2html with no PDF stage after it; the test no longer knows this caller' % name)
            if 'HorosRunTaskUntilExit' not in run:
                failures.append('%s runs dsr2html without the bounded wait' % name)
            own = OWN_WAIT.search(run)
            if own:
                failures.append('%s launches or polls dsr2html on its own (%s)' % (name, own.group(0)))

documents = sources.source_text('DCMPix+EncapsulatedDocuments')
movie = sources.source_text('SelectionMovieExport')
if 'convert(snapshot, to: xml, timeout: timeout)' not in documents or 'UntilExitCheckingCancellation(task, remaining, cancelled, nil)' not in documents:
    failures.append('the shared renderer does not use the supplied deadline')
if 'timeout: TimeInterval = EncapsulatedDocument.conversionTimeout)' not in documents:
    failures.append('the renderer does not default to the command deadline')
if 'StructuredReportRenderer.pdf(for: srcFile, timeout: EncapsulatedDocument.conversionTimeoutOnDisplay)' not in documents:
    failures.append('the image load does not apply the display deadline')
if 'StructuredReportRenderer.pdf(for: image.completePath())' not in movie:
    failures.append('the movie export does not use the command deadline')

# --- The deadlines ----------------------------------------------------------------

constants = code_only((root / 'Modules/IsiXImaging/Sources/Annotations/EncapsulatedDocument.swift').read_text(encoding='utf-8'))


def seconds(name, seen=()):
    match = re.search(r'static let %s: TimeInterval = (\w+(?:\.\d+)?)' % name, constants)
    if not match or name in seen:
        return None
    value = match.group(1)
    return float(value) if re.fullmatch(r'\d+(?:\.\d+)?', value) else seconds(value, (*seen, name))


rendering, display, command = (seconds(name) for name in ('renderingTimeout', 'conversionTimeoutOnDisplay', 'conversionTimeout'))
if None in (rendering, display, command):
    failures.append('a deadline of the rendering of a structured report is gone from EncapsulatedDocument.swift')
else:
    if not 0 < display <= rendering:
        failures.append('the load for display waits %g s for dsr2html, more than the PDF stage (%g s)' % (display, rendering))
    if not display <= command <= 60:
        failures.append('a command waits %g s for dsr2html: less than the display, or more than a minute' % command)

if not failures:
    print('PASS: %d places run dsr2html, all through the bounded wait; display %g s, commands %g s' % (len(sites), display, command))

# --- The two places, run with a substitute helper -----------------------------------


def member(text, start, end='\n    }\n'):
    a = text.index(start)
    return text[a:text.index(end, a) + len(end)]


HARNESS = r'''
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit

//DOCUMENT//
//CONVERSION//
//RENDERER//

setvbuf(stdout, nil, _IONBF, 0)
let scratch = CommandLine.arguments[1]
var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1; print("FAIL: \(what)") } }

// What the two members read of the application, under its names.
extension FileManager {
    func tmpDirPath() -> String { (scratch as NSString).appendingPathComponent("tmp") }
}
enum Bundle {
    struct Main { var resourcePath: String? }
    nonisolated(unsafe) static var main = Main(resourcePath: nil)
}
enum HorosObjCException {
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
final class DecompressService {
    nonisolated(unsafe) static var shared: DecompressService? = DecompressService()
    var asked = 0
    var succeed = true
    func updateReportPDF(atPath path: String, timeout: TimeInterval) -> Result<Bool, Error> {
        asked += 1
        check(timeout == 0.6, "PDF deadline changed")
        let pdf = URL(fileURLWithPath: path + ".pdf")
        guard let context = CGContext(pdf as CFURL, mediaBox: nil, nil) else { return .success(false) }
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 5, y: 5, width: 10, height: 10))
        context.endPDFPage()
        context.closePDF()
        // A failed service call must not publish even a readable file.
        return .success(succeed)
    }
}
enum DICOMCharacterSet { static func characterSetWhenAbsent() -> String? { nil } }
final class DCMObject {}
final class DicomImage {
    let path: String
    init(_ path: String) { self.path = path }
    func completePath() -> String? { path }
}
final class DCMPix {
    var srcFile: String?
    var pages = 0, annotated = 0, rendered = false
    func loadPDFPage(_ rep: NSPDFImageRep?) { pages += 1; rendered = rep != nil }
    func loadCustomImageAnnotationsPapyLink(_ index: Int, dcmLink: DCMObject?) { annotated += 1 }
}
extension DCMPix {
//LOAD//
}
enum SelectionMovieExport {
//EXPORT//
}

let files = FileManager.default
let service = DecompressService.shared!
let cache = URL(fileURLWithPath: files.tmpDirPath()).appendingPathComponent("dicomsr_osirix")
for place in ["load", "export"] {
    let report = scratch + "/" + place + "-confidential.dcm"
    try Data("synthetic report".utf8).write(to: URL(fileURLWithPath: report))
    let initial = try? files.contentsOfDirectory(atPath: cache.path)
    func run(_ helper: String, expected: Bool = false, asked: Bool = false) -> TimeInterval {
        Bundle.main.resourcePath = scratch + "/" + helper
        service.asked = 0
        let before = ProcessInfo.processInfo.systemUptime
        if place == "load" {
            let pix = DCMPix()
            pix.srcFile = report
            check(pix.loadStructuredReport(DCMObject()), "load did not return normally")
            check(pix.pages == 1 && pix.annotated == 1, "the page and annotations were not requested once")
            check(pix.rendered == expected, "load: unexpected PDF result with \(helper)")
        } else {
            let image = SelectionMovieExport.structuredReportImage(DicomImage(report))
            check((image != nil) == expected, "export: unexpected image with \(helper)")
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - before
        check(service.asked == (asked ? 1 : 0), "\(place): unexpected PDF stage with \(helper)")
        let entries = (try? files.contentsOfDirectory(atPath: cache.path)) ?? []
        check(entries.count == (initial?.count ?? 0) + (expected ? 1 : 0), "\(place): wrong number of cache entries with \(helper)")
        check(entries.allSatisfy { $0.hasSuffix(".pdf") && !$0.contains("confidential") }, "exposed report name or intermediates")
        return elapsed
    }
    let pidPath = scratch + "/endless/dsr2html.pid"
    try? files.removeItem(atPath: pidPath)
    let elapsed = run("endless")
    check(elapsed >= 0.6 && elapsed < 8, "\(place): unexpected wait of \(elapsed) seconds")
    if let text = try? String(contentsOfFile: pidPath, encoding: .utf8),
       let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 {
        check(kill(pid, 0) != 0, "\(place): helper is still alive")
    } else { check(false, "\(place): substitute helper did not run") }
    check(run("absent") < 5, "\(place): waited for a missing helper")
    _ = run("nonzero")
    _ = run("partial")
    service.succeed = false
    _ = run("working", asked: true)
    service.succeed = true
    _ = run("working", expected: true, asked: true)
    _ = run("absent", expected: true)
}

if failures == 0 { print("PASS: display and export bound the wait, discard timeout, missing helper, nonzero exit, incomplete XHTML and failed PDF, retry and reuse only the completed PDF") }
exit(failures == 0 ? 0 : 1)
'''

# The substitutes take dsr2html's arguments: the output is the last one. `exec`
# keeps the recorded process the one that sleeps, with SIGTERM still ignored.
ENDLESS = '''#!/bin/sh
for output; do :; done
echo $$ > "$0.pid"
printf '<partial' > "$output"
trap '' TERM
exec sleep 120
'''
WORKING = '''#!/bin/sh
for output; do :; done
echo $$ > "$0.pid"
printf '<html><body>report</body></html>' > "$output"
'''

if shutil.which('xcrun') is None:
    for failure in failures:
        print('FAIL: ' + failure)
    if failures:
        sys.exit(1)
    print('SKIPPED: the run with a substitute helper needs xcrun swiftc')
    sys.exit(2)

load = member(documents, '    private func loadStructuredReport(')
export = member(movie, '    private static func structuredReportImage(')
renderer = member(documents, 'enum StructuredReportRenderer {', '\n}\n')
scaled = re.sub(r'(static let (?:conversionTimeout|renderingTimeout): TimeInterval = )\d+', r'\g<1>0.6', constants)
conversion = (root / 'Modules/IsiXDICOMFile/Sources/StructuredReportConversion.swift').read_text(encoding='utf-8')
program = (HARNESS.replace('//DOCUMENT//', scaled).replace('//CONVERSION//', conversion).replace('//RENDERER//', renderer)
           .replace('//LOAD//', load.replace('private func', 'func', 1))
           .replace('//EXPORT//', export.replace('private static func', 'static func', 1)))

with tempfile.TemporaryDirectory(prefix='isix-sr-conversion-') as folder:
    scratch = Path(folder)
    for name, script in (('endless', ENDLESS), ('working', WORKING),
                         ('nonzero', WORKING + 'exit 2\n'), ('partial', WORKING.replace('</html>', ''))):
        (scratch / name).mkdir()
        (scratch / name / 'dsr2html').write_text(script)
        (scratch / name / 'dsr2html').chmod(0o755)
    (scratch / 'absent').mkdir()
    (scratch / 'main.swift').write_text(program, encoding='utf-8')
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-import-objc-header', str(root / 'Horos/Sources/HorosBoundedTask.h'),
                            str(scratch / 'main.swift'), '-o', str(scratch / 'harness')],
                           capture_output=True, text=True, timeout=240)
    if build.returncode != 0:
        print(build.stderr)
        failures.append('the two places do not compile against the bounded wait')
    else:
        try:
            ran = subprocess.run([str(scratch / 'harness'), str(scratch)], capture_output=True, text=True, timeout=120)
            sys.stdout.write(ran.stdout)
            if ran.returncode != 0:
                failures.append('the run with a substitute helper failed' + (': ' + ran.stderr.strip()[-400:] if ran.stderr.strip() else ''))
        except subprocess.TimeoutExpired:
            failures.append('the run with a substitute helper did not end: a wait has no deadline')

for failure in failures:
    print('FAIL: ' + failure)
sys.exit(1 if failures else 0)
