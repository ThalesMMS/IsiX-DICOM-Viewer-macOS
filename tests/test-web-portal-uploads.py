#!/usr/bin/env python3
"""Check the portal's form path and exercise its single-file multipart writer.

The portal may hand the closing delimiter to the app in two pieces. Check
every split, optional final CRLF, simultaneous creation, interruption and
malformed endings in a private temporary directory.

An upload was answered 200 with the main page whatever became of it, and the
page said "Upload completed !" of a file of which nothing was imported. The
import, taken as it is from WebPortalConnection.swift, is run over the module
that expands archives, with stand-ins for the DICOM reader and the database: a
ZIP with a password, one that says it expands past the limit, a damaged one, one
that holds another, a file that is no DICOM, a ZIP with DICOM and other files, a
DICOM file, a ZIP of them, and a database folder that takes nothing. The answer
is then given to the page's own script, which has to show it.

The comment of a study got who sent it again with every file, with nothing in
between. The marking, taken as it is, writes it once for each account, in a line
of its own after what was there, and nothing with the preference off.
"""
from pathlib import Path
import io
import json
import re
import struct
import subprocess
import sys
import tempfile
import zipfile

import isix_modules

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
path = 'Horos/Sources/WebPortalConnection.swift'
if revision:
    source = subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
else:
    source = (root / path).read_text()
code = '\n'.join(line.split('//')[0] for line in source.split('\n'))


def block(start):
    at = code.find(start)
    if at < 0:
        return ''
    opening = code.index('{', at)
    depth = 0
    for index in range(opening, len(code)):
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        if depth == 0:
            return code[opening:index + 1]
    return ''


failures = []
eof = block('public func checkEOF(')
if not re.search(r'max\(r\.pointee\.location,\s*Int\(length\)\s*-\s*CHECKLASTPART\)', eof):
    failures.append('checkEOF does not start at the file data or 4096 bytes from the end, in signed arithmetic')
if 'UInt(bitPattern: Int(x)) < length' in eof:
    failures.append('checkEOF still compares an unsigned start that wraps around for a short chunk')

piece = block('private func processDataChunkUnguarded(')
if 'chunk.count <= HTTPServerLimits.portalFormBody' not in piece or 'NSMutableArray(object: chunk as NSData)' not in piece:
    failures.append('an allowed form is not delivered intact')
if 'try uploadFile.append(chunk)' not in piece or 'uploadFile = nil' not in block('public func resetPOST()'):
    failures.append('a subsequent piece must reach its own upload until reset')

if re.search(r'"/tmp/?(osirixUnzippedFolder)?"', block('private func importUpload()') + block('private func createUploadFile(')):
    failures.append('uploads still go to fixed names in /tmp')
clean = block('private func importUpload()')
if 'importUpload()' not in block('public func closeFileHandleAndClean()'):
    failures.append('-closeFileHandleAndClean no longer imports the upload')
if 'pathComponents.contains("__MACOSX")' not in clean or 'hasPrefix("._")' not in clean:
    failures.append('the zip\'s __MACOSX folder and ._ files are still imported')
if not re.search(r'if let name = POSTfilename \{\s*try\? FileManager\.default\.removeItem\(atPath: name\)', clean.split('multipartData = nil')[0][-400:]):
    failures.append('an upload that is not imported is left behind')
finish = block('private func finishUpload(')
if not 0 <= finish.find('try uploadFile.finish()') < finish.find('importUpload()'):
    failures.append('the file must be complete and closed before import')

answered = block('private func replyToHTTPRequestUnguarded(')
if not 0 <= answered.find('let upload = finishUpload()') < answered.find('answer(upload)') < answered.find('replyWithResponse()'):
    failures.append('an upload is not answered with what became of it')
answer = block('private func answer(_ upload: PortalUploadOutcome)')
if 'status: upload.status' not in answer or 'upload.message' not in answer or '"text/plain; charset=utf-8"' not in answer:
    failures.append('the answer to an upload has not its status and its text')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)


def method(start):
    """The method that starts with `start`, as it is in the source."""
    at = source.index(start)
    return source[at:source.index('\n    }\n', at) + len('\n    }\n')]


IMPORTS = r"""
import Foundation
import IsiXDatabase
import IsiXHTTPServer
import JavaScriptCore

let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let uploads = work.appendingPathComponent("uploads").path, stored = work.appendingPathComponent("stored").path

/// The reader: a file is DICOM when it has the mark of one.
struct DicomFile {
    let name: String
    init?(_ path: String, dicomOnly: Bool) {
        guard let data = FileManager.default.contents(atPath: path), data.count >= 132, data[128..<132] == Data("DICM".utf8) else { return nil }
        name = String(decoding: data[132...], as: UTF8.self)
    }
    func element(forKey key: String) -> Any? { key == "studyID" ? "1.2." + name : "patient" }
}
final class DicomDatabase {
    var takesFiles = true
    var indexed = Set<String>()
    func uniquePathForNewDataFile(withExtension suffix: String) -> String? {
        (takesFiles ? stored : stored + "/missing") + "/" + UUID().uuidString + "." + suffix
    }
}
enum Preset { case upload }
struct DatabaseIngest {
    static let process = DatabaseIngest()
    @discardableResult func index(_ paths: [Any]?, preset: Preset, in database: DicomDatabase) -> [Any]? {
        database.indexed.formUnion(paths as? [String] ?? [])
        return paths
    }
}
enum HorosObjCException { static func perform(_ body: () -> Void) throws { body() } }
func caughtException(_ error: Error) -> NSException? { nil }
func N2LogStackTraceMessage(_ message: String) {}
func addObject(_ object: Any?, to array: NSMutableArray) { array.add(object!) }
struct User { let uploadDICOM: NSNumber? = nil; let name: String? }
enum NetworkPreferences { case webServerTagUploadedStudiesWithUsername }
struct PreferencesSource {
    struct Preferences { var marks = true; subscript(_ key: NetworkPreferences) -> Bool { marks } }
    static var process = PreferencesSource()
    var preferences = Preferences()
}
struct Server { let tlsIdentity: String? = nil }
final class WebPortalConnection {
    static func uploadFolder() -> String { uploads }
    let requiresSecondFactor = false
    let server: Server? = nil
    var user: User?
    var POSTfilename: String?
    var multipartData: NSMutableArray?, postBoundary: NSData?
    let independentDicomDatabase: DicomDatabase? = DicomDatabase()
    func isAuthenticated() -> Bool { false }
    func fillSessionAndUserVariables() {}
    func addUploadedStudy(studyInstanceUID: String, patientUID: String, database: DicomDatabase?) {}
    func outcome(of name: String) -> PortalUploadOutcome? {
        POSTfilename = name
        return importUpload()
    }
IMPORT
COMPARE
MARK
    /// The comment of a study once each of `names` sent a file of it.
    static func comment(_ comment: String?, after names: [String?]) -> String {
        let study = NSMutableDictionary()
        study["comment"] = comment
        for name in names {
            let connection = WebPortalConnection()
            connection.user = User(name: name)
            connection.markUploaded([study])
        }
        return study["comment"] as? String ?? "none"
    }
}

// The page's script, over a page that keeps the text of each element.
let page = JSContext()!
page.evaluateScript("var elements = {}, alerts = 0; function alert() { alerts += 1; }"
    + "var document = { getElementById: function(id) { return elements[id] = elements[id] || { style: {}, textContent: '' }; } };")
page.evaluateScript(try String(contentsOf: work.appendingPathComponent("page.js"), encoding: .utf8))
func shown(status: Int, type: String?, text: String) -> [String: Any] {
    page.setObject(["status": status, "type": type.map { $0 as Any } ?? NSNull(), "text": text] as [String: Any], forKeyedSubscript: "answer" as NSString)
    page.evaluateScript("alerts = 0; uploadComplete({ target: { status: answer.status, responseText: answer.text,"
        + " getResponseHeader: function(name) { return name == 'Content-Type' ? answer.type : null; } } });")
    return ["shown": page.evaluateScript("document.getElementById('progressNumber').textContent").toString() ?? "",
            "alerts": page.evaluateScript("alerts").toInt32(),
            "retry": page.evaluateScript("document.getElementById('upload').style.display").toString() ?? ""]
}

var results: [String: [String: Any]] = [:]
for name in try FileManager.default.contentsOfDirectory(atPath: uploads).sorted() {
    let connection = WebPortalConnection()
    connection.independentDicomDatabase?.takesFiles = !name.hasPrefix("refused")
    guard let outcome = connection.outcome(of: uploads + "/" + name) else { fatalError(name) }
    var result = shown(status: outcome.status, type: "text/plain; charset=utf-8", text: outcome.message)
    result["status"] = outcome.status
    result["message"] = outcome.message
    result["indexed"] = connection.independentDicomDatabase?.indexed.count
    result["left"] = try FileManager.default.contentsOfDirectory(atPath: uploads).filter { $0 == name || $0.hasPrefix("Unzipped ") }.count
    results[name] = result
    for left in try FileManager.default.contentsOfDirectory(atPath: uploads) where left.hasPrefix("Unzipped ") {
        try FileManager.default.removeItem(atPath: uploads + "/" + left)
    }
}
results["another answer"] = shown(status: 413, type: "text/html", text: "<html>")
results["no type"] = shown(status: 401, type: nil, text: "")
results["comments"] = [
    "one account": WebPortalConnection.comment(nil, after: ["ana", "ana", "ana"]),
    "two accounts": WebPortalConnection.comment(nil, after: ["ana", "rui", "ana", "rui"]),
    "after a text": WebPortalConnection.comment("No change.", after: ["ana", "ana"]),
    "nobody": WebPortalConnection.comment("No change.", after: [nil])]
PreferencesSource.process.preferences.marks = false
results["comments"]?["not asked for"] = WebPortalConnection.comment("No change.", after: ["ana"])
print(String(decoding: try JSONSerialization.data(withJSONObject: results), as: UTF8.self))
""".replace('IMPORT\n', method('    private func importUpload()')).replace('COMPARE\n', method('    private func messageCompare(')).replace('MARK\n', method('    private func markUploaded('))


def archive(files):
    made = io.BytesIO()
    with zipfile.ZipFile(made, 'w', zipfile.ZIP_DEFLATED) as target:
        for name, data in files.items():
            target.writestr(name, data)
    return bytearray(made.getvalue())


def dicom(name):
    return bytes(128) + b'DICM' + name.encode()


def huge():
    """A small archive whose directory says it expands to 20 GB."""
    data = archive({f'{index}.dcm': dicom(str(index)) for index in range(5)})
    at = data.find(b'PK\x01\x02')
    while at >= 0:
        struct.pack_into('<I', data, at + 24, 0xfffffff0)
        at = data.find(b'PK\x01\x02', at + 4)
    return data


def protected(folder, plain, secret):
    """An archive of `plain` and, with a password, of `secret`."""
    path = folder / 'made.zip'
    for name, data in {**plain, **secret}.items():
        (folder / name).write_bytes(data)
    if plain:
        subprocess.run(['/usr/bin/zip', '-q', path.name, *plain], cwd=folder, check=True)
    subprocess.run(['/usr/bin/zip', '-q', '-P', 'synthetic', path.name, *secret], cwd=folder, check=True)
    data = path.read_bytes()
    path.unlink()
    return data


main = r"""
import Foundation
import IsiXHTTPServer

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let line = Data("--synthetic-boundary".utf8)
func upload() throws -> PortalUploadFile {
    try PortalUploadFile(folder: folder, firstLine: line, filename: "sample.DCM")
}
for ending in ["", "\r\n"] {
    let trailer = Data(("\r\n--synthetic-boundary--" + ending).utf8)
    for split in 0...trailer.count {
        let payload = Data(repeating: 0x5a, count: HTTPServerLimits.portalRequestBodyPiece - split)
        let file = try upload()
        try file.append(payload + trailer.prefix(split))
        try file.append(trailer.dropFirst(split))
        let url = try file.finish()
        let result = try Data(contentsOf: url)
        precondition(result == payload && url.pathExtension == "dcm")
        try FileManager.default.removeItem(at: url)
    }
}
do {
    let first = try upload(), second = try upload()
    precondition(first.url != second.url)
    try first.append(Data("interrupted".utf8))
    try second.append(Data("missing trailer".utf8))
    do { _ = try second.finish(); fatalError("invalid ending") }
    catch PortalUploadFile.Failure.malformed {}
}
let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path)
precondition(leftovers.isEmpty)
let short = try upload()
try short.append(Data("tiny\r\n--synthetic-boundary--\r\n".utf8))
let bytes = try Data(contentsOf: short.finish())
precondition(bytes == Data("tiny".utf8))
"""
with tempfile.TemporaryDirectory(prefix='portal-upload-') as tmp:
    work = Path(tmp)
    (work / 'uploads').mkdir()
    (work / 'main.swift').write_text(main)
    flags = isix_modules.module_flags('IsiXHTTPServer', work / 'modules')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(work / 'main.swift'), *flags, '-o', str(work / 'upload')], check=True)
    subprocess.run([str(work / 'upload'), str(work / 'uploads')], check=True)

    whole = {'a.dcm': dicom('a'), 'b.dcm': dicom('b')}
    (work / 'made').mkdir()
    files = {
        'password.zip': protected(work / 'made', {}, {'a.dcm': dicom('a')}),
        'partly.zip': protected(work / 'made', {'a.dcm': dicom('a')}, {'b.dcm': dicom('b')}),
        'huge.zip': huge(),
        'damaged.zip': archive(whole)[:120],
        'nested.zip': archive({'inner.zip': bytes(archive(whole))}),
        'other.rar': b'Rar!' + bytes(200),
        'mixed.zip': archive({**whole, 'readme.txt': b'text', 'folder/c.dcm': dicom('a'), '__MACOSX/._a.dcm': b'x', 'DICOMDIR': b'x'}),
        'one.dcm': dicom('one'),
        'whole.zip': archive(whole),
        'refused.dcm': dicom('refused'),
    }
    for name, data in files.items():
        (work / 'uploads' / name).write_bytes(data)
    (work / 'stored').mkdir()
    html = (root / 'Horos/Resources/WebServicesHTML/English/main.html').read_text()
    (work / 'page.js').write_text(next(script for script in re.findall(r'<script type="text/javascript">(.*?)</script>', html, re.S)
                                       if 'function uploadComplete' in script))
    (work / 'imports').mkdir()
    (work / 'imports' / 'main.swift').write_text(IMPORTS)
    flags = isix_modules.module_flags('IsiXDatabase', work / 'modules') + isix_modules.module_flags('IsiXHTTPServer', work / 'modules')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(work / 'imports' / 'main.swift'), *flags, '-o', str(work / 'import')], check=True)
    run = subprocess.run([str(work / 'import'), str(work)], capture_output=True, text=True, timeout=300)
    if run.returncode:
        sys.exit(f'FAIL: the import of the uploads ended with {run.returncode}: {run.stderr[-1500:]}')
    results = json.loads(run.stdout)

comments = {'one account': 'Uploaded by ana', 'two accounts': 'Uploaded by ana\nUploaded by rui', 'after a text': 'No change.\nUploaded by ana',
            'nobody': 'No change.', 'not asked for': 'No change.'}
if results['comments'] != comments:
    failures.append(f'the comments say otherwise who sent a study: {results["comments"]}')
if 'markUploaded(' not in block('private func addUploadedStudy('):
    failures.append('a study received does not say who sent it')

# (status, what the text says, how many files are indexed)
expected = {
    'password.zip': (422, 'is protected by a password', 0),
    'partly.zip': (200, '1 file imported. Part of the ZIP file is protected by a password', 1),
    'huge.zip': (422, 'holds more than this server accepts', 0),
    'damaged.zip': (422, 'could not be expanded', 0),
    'nested.zip': (422, 'there is no DICOM file', 0),
    'other.rar': (422, 'there is no DICOM file', 0),
    'mixed.zip': (200, '3 files imported, 1 file ignored (not DICOM).', 3),
    'one.dcm': (200, '1 file imported.', 1),
    'whole.zip': (200, '2 files imported.', 2),
    'refused.dcm': (500, 'could not store', 0),
}
for name, (status, text, indexed) in expected.items():
    result = results[name]
    if result['status'] != status or text not in result['message'] or result['indexed'] != indexed:
        failures.append(f'{name}: {result}')
    if result['shown'] != result['message'] or result['alerts'] or result['retry'] != 'block':
        failures.append(f'the page does not show what became of {name}: {result}')
    # What the database folder refused is the only copy there is.
    if result['left'] != (name == 'refused.dcm'):
        failures.append(f'{name}: {result["left"]} temporary files left')
for name in ('another answer', 'no type'):
    if results[name]['alerts'] != 1 or results[name]['shown'] != '' or results[name]['retry'] != 'block':
        failures.append(f'the page takes {name} for an upload that went in: {results[name]}')
for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: complete forms, split upload trailers, short files, distinct destinations, interrupted upload cleanup; '
      'each upload is answered with what became of it, and the page shows it; a study says once who sent it')
