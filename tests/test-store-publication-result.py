#!/usr/bin/env python3
"""Exercise the production C-STORE publication hook against real filesystem errors.

The listener's database (SCPDatabaseSession.swift) moves each complete
received file into the incoming folder; its method is compiled here as it is,
with the database's incoming folder given by the test. The DCMTK adapter's
storeRequest (IsiXDCMTKSCPDatabase.mm) refuses the C-STORE with Out of
resources and that message when the publication fails, before any Success.

Every file of an association goes to the database it began in, from the folder
it is received in to the one it is published to, whatever database is opened
meanwhile; an association of a node that a C-MOVE is asking goes to the one the
retrieve began in.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/SCPDatabaseSession.swift').read_text()
ingest = (root / 'Horos/Sources/DatabaseIngest.swift').read_text()


def member(text, signature):
    start = text.index('    ' + signature)
    return text[start:text.index('\n    }\n', start) + 7]


method = ''.join(member(source, signature) for signature in (
    'convenience init(callingAETitle: String) {', 'var receivingDirectory: String {',
    'func publishReceivedFile(atPath path: String) -> String? {', 'func close() {'))
entry = ''.join(member(ingest, signature) for signature in (
    'func publish(fileAt path: String, named name: String, into folder: IngestFolder, preset: IngestPreset) -> IngestPublication {',
    'func listenerFolder(of database: DicomDatabase?) -> IngestFolder {', 'func receivingFolder(of database: DicomDatabase?) -> String {'))

failures = []
adapter = (root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKSCPDatabase.mm').read_text()
store = adapter[adapter.index('OFCondition IsiXDCMTKSCPDatabaseHandle::storeRequest('):]
store = store[:store.index('\n}\n')]
if not re.search(r'NSString \*failure = \[state_->database publishReceivedFileAtPath:file\];\s*if \(failure\) \{\s*'
                 r'status->setStatus\(STATUS_STORE_Refused_OutOfResources\);\s*'
                 r'return makeOFCondition\(OFM_imagectn, 0x001, OF_error, failure\.UTF8String \?: ""\);', store) \
        or store.index('publishReceivedFileAtPath') > store.index('status->setStatus(STATUS_Success)'):
    failures.append('the adapter no longer refuses a C-STORE whose file could not be published, before Success')

code = r'''
import Foundation
import Darwin
import IsiXContracts
nonisolated(unsafe) var incoming = ""
final class DicomDatabase {
    nonisolated(unsafe) static var active = DicomDatabase()
    /// The databases that are open, by their folder.
    nonisolated(unsafe) static var open: [String: DicomDatabase] = [:]
    static func activeLocal() -> DicomDatabase? { active }
    static func existingDatabase(atPath path: String) -> DicomDatabase? { open[path] }
    /// Nil for the one whose incoming folder a scenario says.
    let folder: String?
    init(folder: String? = nil) { self.folder = folder }
    func incomingDirPathC() -> UnsafePointer<CChar>? { UnsafePointer(strdup(folder.map { $0 + "/incoming" } ?? incoming)) }
    func tempDirPathC() -> UnsafePointer<CChar>? { UnsafePointer(strdup((folder ?? ".") + "/temp")) }
}
nonisolated(unsafe) var importsAsked: [String] = []
struct DatabaseIngest {
INGEST
    func requestImport(of database: DicomDatabase?) { importsAsked.append(database?.folder ?? "") }
}
struct ProcessGraph { let databaseIngest = DatabaseIngest() }
final class LogManager: NSObject {
    static func currentLogManager() -> Any? { nil }
    func addLogLine(_ line: NSMutableDictionary) {}
}
final class Session {
    let processGraph = ProcessGraph()
    static let moveArrivals = MoveArrivals()
    let receiver: DicomDatabase?
    var receivedFiles = false, incomplete = false
    var receiveLog: NSMutableDictionary?, retrieveLog: NSMutableDictionary?
    init(callingAETitle: String, receiver: DicomDatabase?) { self.receiver = receiver }
METHOD
}
func writeFile(_ path: String) { precondition(FileManager.default.createFile(atPath: path, contents: Data("synthetic payload".utf8))) }
func exists(_ path: String) -> Bool { access(path, F_OK) == 0 }
precondition(chdir(CommandLine.arguments[1]) == 0 && mkdir("incoming", 0o700) == 0)
let session = Session(callingAETitle: "MODALITY")
incoming = "incoming"
writeFile("received")
precondition(session.publishReceivedFile(atPath: "received") == nil)
precondition(!exists("received") && exists("incoming/received"))
for scenario in 0..<4 {
    writeFile("pending")
    incoming = scenario == 0 ? "missing" : scenario == 1 ? "incoming" : "blocked"
    if scenario == 1 { precondition(chmod("incoming", 0o500) == 0) }
    if scenario == 2 { writeFile("blocked") }
    if scenario == 3 { unlink("blocked"); precondition(mkdir("blocked", 0o700) == 0 && mkdir("blocked/pending", 0o700) == 0) }
    let failure = session.publishReceivedFile(atPath: "pending")
    precondition(failure != nil, "scenario \(scenario) published")
    precondition(failure!.contains(incoming) && failure!.contains("errno"), "scenario \(scenario): \(failure!)")
    precondition(exists("pending"), "the caller still owns cleanup after a failed publication")
    precondition(chmod("incoming", 0o700) == 0)
    unlink("pending")
}
incoming = "incoming"
writeFile("retry")
precondition(session.publishReceivedFile(atPath: "retry") == nil)

// Another local database is opened while an exam arrives.
let a = DicomDatabase(folder: "A"), b = DicomDatabase(folder: "B")
for database in [a, b] {
    DicomDatabase.open[database.folder!] = database
    for folder in ["incoming", "temp"] { try! FileManager.default.createDirectory(atPath: database.folder! + "/" + folder, withIntermediateDirectories: true) }
}
/// A C-STORE of the association, with `during` between its file and its publication.
func store(_ name: String, _ session: Session, during: () -> Void = {}) {
    let file = session.receivingDirectory + "/" + name
    writeFile(file)
    during()
    let failure = session.publishReceivedFile(atPath: file)
    precondition(failure == nil, "\(name): \(failure!)")
}
func received(_ folder: String) -> [String] { try! FileManager.default.contentsOfDirectory(atPath: folder + "/incoming").sorted() }
DicomDatabase.active = a
let arriving = Session(callingAETitle: "MODALITY")
store("1", arriving)
store("2", arriving, during: { DicomDatabase.active = b })
store("3", arriving)
precondition(received("A") == ["1", "2", "3"] && received("B").isEmpty, "the exam was divided: \(received("A")) in A, \(received("B")) in B")
arriving.close()
precondition(importsAsked == ["A"], "what came last waits for the database it came to: \(importsAsked)")
let next = Session(callingAETitle: "MODALITY")
store("4", next)
next.close()
precondition(received("A").count == 3 && received("B") == ["4"], "the next association did not go to the database open now")
precondition(importsAsked == ["A"], "the listener asks by itself for an import by the active database")

// A C-MOVE that began in A: its node opens an association for each request.
let move = Session.moveArrivals.begin(node: "PACS", database: "A")
store("5", Session(callingAETitle: "PACS"))
store("6", Session(callingAETitle: "MODALITY"))
precondition(received("A").contains("5") && received("B") == ["4", "6"], "a C-MOVE did not end in the database it began in")
Session.moveArrivals.end(move)
store("7", Session(callingAETitle: "PACS"))
precondition(received("B") == ["4", "6", "7"], "the node goes on filling the database of a retrieve that ended")
print("PASS: an association and a C-MOVE end in the database they began in")
print("PASS: publication precedes success; missing, read-only and conflicting destinations return refusal and preserve source; retry succeeds")
'''.replace('METHOD', method).replace('INGEST', entry)

if not failures:
    with tempfile.TemporaryDirectory(prefix='horos-store-publication-') as folder:
        p = Path(folder)
        (p / 'work').mkdir()
        (p / 'main.swift').write_text(code)
        built = subprocess.run(['xcrun', 'swiftc', '-module-cache-path', str(p / 'modules'), str(p / 'main.swift'),
                                str(root / 'Modules/IsiXDICOMNetwork/Sources/MoveArrivals.swift'),
                                str(root / 'Modules/IsiXDatabase/Sources/IncomingArrivals.swift'),
                                *isix_modules.module_flags('IsiXContracts', p / 'internal'), '-o', str(p / 'test')],
                               capture_output=True, text=True)
        if built.returncode:
            failures.append('the publication does not compile on its own:\n' + built.stderr[-2000:])
        else:
            run = subprocess.run([str(p / 'test'), str(p / 'work')], capture_output=True, text=True)
            print(run.stdout, end='')
            if run.returncode:
                failures.append('the publication failed: ' + run.stderr[-2000:])

for failure in failures:
    print('FAIL:', failure)
sys.exit(1 if failures else 0)
