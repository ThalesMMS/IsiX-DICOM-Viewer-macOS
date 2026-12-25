#!/usr/bin/env python3
"""A Word report becomes a PDF without its original, or a document the user has open, being touched.

Measured against Word 16 for the mail merge: Word answers -1708 to a command
sent to `active document`, takes it from the loop variable of `every document`,
and shows its folder-access panel, holding the Apple event, when it saves to a
file it was not given. The former script did the first and the third, and took
the document to close by its name alone.

1. The script WordReportPDFConversion runs, read from the source: which document
   gets each command, the output opened before it is saved to, the time limits,
   and Word's own error passed on. Compiled by osacompile where Word is
   installed, whose dictionary defines the commands.
2. The conversion, compiled with a Word of the test's own in place of the
   script: what Word is given is a private copy with a name of its own, the
   report is only read, what is not a PDF is refused, the number and message of
   Word are shown, and nothing is left behind.

    python3 tests/test-word-report-pdf-conversion.py
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
conversion = (sources / 'WordReportPDFConversion.swift').read_text()
script = textwrap.dedent(re.search(r'static let script = """\n(.*?)\n    """', conversion, re.S).group(1))
failures = []


def require(condition, message):
    if not condition:
        failures.append(message)


for command in re.findall(r'^\s*((?:save as|close) .*)$', script, re.M):
    require(re.match(r'(save as|close) d\b', command), f'a command goes to something other than a document of the loop: {command}')
require('active document' not in script, 'the script takes the active document, which may be another one')
require(script.count('is copyName then') == 1 and 'is theName then' in script, 'a document is not found by the private name')
require(not re.search(r'close d(?! saving no)', script), 'closing a private document may ask about its changes')
require(not re.search(r'set\s+\w+\s+to\s+open\b', script), 'the script binds the result of `open`, which Word does not return')
body = script[:script.index('on closeDocument')]
require('open outputPath' in body and body.index('get name of every document') < body.index('open outputPath') < body.index('open copyPath')
        < body.index('save as d'), 'Word is not asked for permission, given the output and given the report, in this order')
limits = [int(value) for value in re.findall(r'with timeout of (\d+) seconds', script)]
handler = body[body.rindex('on error errorMessage number errorNumber'):]
handler = handler[:handler.index('end try')]
require(len(limits) == 2 and limits[0] + limits[1] * handler.count('my closeDocument(') <= 60, f'a Word that does not answer holds the report for over a minute: {limits}')
require('closeDocument(copyName)' in handler and 'closeDocument(outputName)' in handler, 'an error leaves the private documents open')
require('error errorMessage number errorNumber' in handler, "Word's own error is not passed on")
report = (sources / 'DicomStudy+Report.swift').read_text()
branch = report[report.index('extensionIs("docx")'):]
require('WordReportPDFConversion.convertReport(' in branch[:branch.index('} else {')], 'Word reports are converted some other way')

program = r'''
import Foundation
enum WordReportAutomation {
    static func error(forStatus status: OSStatus) -> NSError? { NSError(domain: "automation", code: Int(status)) }
}
/// As Nitrogen's, for texts and a true or false result.
extension NSAppleScript {
    func run(withArguments args: NSArray?, error: AutoreleasingUnsafeMutablePointer<NSDictionary?>?) -> Any? {
        let list = NSAppleEventDescriptor.list()
        for case let text as String in args ?? [] { list.insert(NSAppleEventDescriptor(string: text), at: 0) }
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setDescriptor(list, forKeyword: AEKeyword(keyDirectObject))
        return NSNumber(value: executeAppleEvent(event, error: error).booleanValue)
    }
}
enum PagesPDFConversion {
    static func isUsablePDF(at path: String) -> Bool { FileManager.default.contents(atPath: path)?.starts(with: Data("%PDF-".utf8)) ?? false }
}
@main struct Main {
    static func main() throws {
        let files = FileManager.default
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let report = folder.appendingPathComponent("Report.docx"), pdf = folder.appendingPathComponent("out.pdf")
        let text = Data("PK a synthetic report".utf8), made = Data("%PDF-1.7 made".utf8)
        try text.write(to: report)
        var work = ""
        func convert(_ word: @escaping ([String]) throws -> Void) -> NSError? {
            defer { precondition(!files.fileExists(atPath: work), "private files left behind") }
            do {
                try WordReportPDFConversion.convertReport(at: report.path, toPDFAt: pdf.path) { script, arguments in
                    precondition(script == WordReportPDFConversion.script && arguments.count == 4)
                    work = (arguments[0] as NSString).deletingLastPathComponent
                    for (path, name) in [(arguments[0], arguments[2]), (arguments[1], arguments[3])] {
                        precondition(files.contents(atPath: path) == text, "Word is given a file that does not exist yet, or another")
                        precondition((path as NSString).lastPathComponent == name && !name.hasPrefix("Report"), "the name may be of a document of the user")
                    }
                    precondition((arguments[0] as NSString).pathExtension == "docx" && (arguments[1] as NSString).pathExtension == "pdf")
                    try word(arguments)
                }
            } catch { return error as NSError }
            return nil
        }
        precondition(convert { _ in } != nil && !files.fileExists(atPath: pdf.path), "the copy of the report passed for its PDF")
        let refused = convert { _ in throw WordReportPDFConversion.ScriptError(number: -1708, message: "doesn’t understand") }
        precondition(refused?.localizedDescription.contains("-1708") == true && refused!.localizedDescription.contains("doesn’t understand"))
        precondition(convert { _ in throw WordReportPDFConversion.ScriptError(number: -1743, message: "") }?.domain == "automation")
        let failed = convert {
            try Data("changed".utf8).write(to: URL(fileURLWithPath: $0[0]))
            try made.write(to: URL(fileURLWithPath: $0[1]))
        }
        precondition(failed == nil && files.contents(atPath: pdf.path) == made && files.contents(atPath: report.path) == text)
        // The runner itself: the result, and the number and message of an error.
        try WordReportPDFConversion.runScript("on run argv\nreturn (item 2 of argv) is \"b\"\nend run", arguments: ["a", "b"])
        do {
            try WordReportPDFConversion.runScript("on run argv\nerror \"no\" number -1712\nend run", arguments: [])
            preconditionFailure("an error of the script was not passed on")
        } catch let error as WordReportPDFConversion.ScriptError { precondition(error.number == -1712 && error.message == "no") }
    }
}
'''
with tempfile.TemporaryDirectory(prefix='isix-word-pdf-') as name:
    folder = Path(name)
    installed = Path('/Applications/Microsoft Word.app').exists()
    if installed:
        (folder / 'word.applescript').write_text(script)
        compiled = subprocess.run(['osacompile', '-o', str(folder / 'word.scpt'), str(folder / 'word.applescript')], capture_output=True, text=True)
        require(compiled.returncode == 0, 'the script does not compile: ' + compiled.stderr.strip())
    (folder / 'main.swift').write_text(program)
    built = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '6', str(folder / 'main.swift'),
                            str(sources / 'WordReportPDFConversion.swift'), '-o', str(folder / 'probe')], capture_output=True, text=True)
    if built.returncode:
        failures.append('the conversion does not compile:\n' + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(folder / 'probe'), name], capture_output=True, text=True, timeout=60)
        require(ran.returncode == 0, 'the conversion: ' + ran.stderr[-1500:])

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: a Word report is converted from a private copy, by commands Word takes, within a minute; the script '
      + ('compiles' if installed else 'was not compiled, as Word is not installed'))
