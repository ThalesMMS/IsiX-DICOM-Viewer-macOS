#!/usr/bin/env python3
"""Each send owns its state: options, temporary copies, TLS layer and report.

Sends run in parallel (the send queue's activity threads, routing, Bonjour,
the portal). What one send uses belongs to it alone: the network syntax and its
quality, the timeouts, the folder of its converted copies (removed when the
send ends, also when it raises), the TLS layer of its association and the
report that names the original paths. Checked in DCMTKStoreSCU*.swift and in
the adapter; the folder of the copies is also run here, two sends at once and
with a database whose temporary folder cannot be written.
"""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
sources = {name: (root / 'Horos/Sources' / name).read_text()
           for name in ('DCMTKStoreSCU.swift', 'DCMTKStoreSCU+Association.swift', 'DCMTKStoreSCU+File.swift')}
everything = '\n'.join(sources.values())
code = '\n'.join(line.split('//')[0] for line in everything.splitlines())

# No state shared between sends but the TLS lock.
statics = [line.strip() for line in code.splitlines()
           if re.search(r'\bstatic\s+(var|let)\b', line) and not re.search(r'static let \w+ = "[^"]*"$', line.strip())]
assert statics == ['private static let secureTransportLock = NSLock()'], statics
assert 'nonisolated(unsafe)' not in code

send = sources['DCMTKStoreSCU.swift']
# -run: raises what the send returns; the send removes its copies before it
# returns, so they never outlive a send that raises or that fails.
run = send[send.index('public func run('):send.index('func sendFiles(')]
throwing = send[send.index('func sendFiles('):send.index('func sendReportingFailure(')]
reporting = send[send.index('func sendReportingFailure('):send.index('/// The send itself')]
assert run.index('try sendFiles(operation)') < run.index('.raise()'), 'the send must end before -run: raises'
assert throwing.index('sendReportingFailure(operation)') < throwing.index('throw failure'), 'the send must end before it throws'
assert 'let files = StoreTemporaryFiles()' in reporting
assert reporting.index('files.remove()') < reporting.index('return failure'), 'the copies outlive a send that raises'
assert 'let network = StoreSendSyntax.network(forSetting: Int(transferSyntax))' in send
assert 'StoreFileSender(association: association, report: report, network: network, temporaryFiles: temporaryFiles)' in send

store = sources['DCMTKStoreSCU+File.swift']
assert 'report.recordSent(path: path,' in store and 'storedPath' not in store, 'reports must keep the original path'
# A copy only for a file that is converted: a send that converts nothing works
# with a database whose folder cannot be written. No NSException, which nothing
# around a send catches.
assert store.index('if let conversion {') < store.index('try temporaryFiles.nextPath()') < store.index('file.writeCopy(')
assert 'tmpDirectoryPath' not in code

association = sources['DCMTKStoreSCU+Association.swift']
assert 'private let uniqueStringID = UUID().uuidString' in association
assert association.count('Self.secureTransportLock.lock()') == 2
# The TLS layer is the association's own, made and destroyed by the adapter.
adapter = (root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKQueryRetrieveSCU.mm').read_text()
assert 'static DcmTLSTransportLayer' not in adapter and 'DcmTLSTransportLayer *_layer;' in adapter
assert 'IsiXDCMTKConfigureClientTLS(*_layer, parameters)' in adapter
assert 'HorosConfigureTLSCipherSuites(layer, parameters.cipherSuites)' in (
    root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKClientTLS.hpp').read_text()
print('ok: each send keeps its options, copies, TLS files and layer, and report to itself')

# The folder of the copies, run: two sends at once, unique names, removal, and
# what a send does when the database's temporary folder cannot be written.
folder_class = send[send.index('final class StoreTemporaryFiles {'):]
driver = folder_class + r'''
// The database of the send: its temporary folder, nil for no database.
struct Database { let path: String; func tempDirPath() -> String! { path } }
struct BrowserDatabaseSource {
    nonisolated(unsafe) static var process = BrowserDatabaseSource()
    var activeLocalDatabase: Database?
}
let root = CommandLine.arguments[1], locked = CommandLine.arguments[2]
func left(in folder: String) -> [String] { try! FileManager.default.contentsOfDirectory(atPath: folder) }

BrowserDatabaseSource.process.activeLocalDatabase = Database(path: root)
let first = StoreTemporaryFiles(), second = StoreTemporaryFiles()
precondition(left(in: root).isEmpty, "a send that converted nothing made a folder")
var paths = Set<String>()
for _ in 0..<50 {
    for files in [first, second] {
        let path = try! files.nextPath()
        precondition(path.hasPrefix(root + "/"), "the copy is not in the database's folder: \(path)")
        precondition(paths.insert(path).inserted, "a copy name was given twice")
        FileManager.default.createFile(atPath: path, contents: Data("x".utf8))
    }
}
first.remove()
precondition(FileManager.default.fileExists(atPath: (try! second.nextPath() as NSString).deletingLastPathComponent))
second.remove()
precondition(left(in: root).isEmpty, "copies left behind: \(left(in: root))")
print("ok: two sends name their copies apart and each removes its own folder")

// A database folder that cannot be written, one that cannot be made, and no database.
for database in [Database(path: locked), Database(path: locked + "/gone/TEMP.noindex"), nil] {
    BrowserDatabaseSource.process.activeLocalDatabase = database
    let files = StoreTemporaryFiles(), path = try! files.nextPath()
    let folder = (path as NSString).deletingLastPathComponent
    precondition(path.hasPrefix(NSTemporaryDirectory()), "not in the system's temporary folder: \(path)")
    precondition(FileManager.default.createFile(atPath: path, contents: Data("x".utf8)))
    let mode = try! FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as! NSNumber
    precondition(mode.intValue == 0o700, "the copies can be read by others: \(String(mode.intValue, radix: 8))")
    files.remove()
    precondition(!FileManager.default.fileExists(atPath: folder), "the system's temporary folder keeps the copies")
}
print("ok: a database that cannot be written leaves the copies to the system's temporary folder")

// Neither: an error with its reason, and a new try for the next file.
var parents = [locked, locked + "/gone"]
let none = StoreTemporaryFiles(parents: { parents })
do {
    let path = try none.nextPath()
    fatalError("a folder was made in a locked one: \(path)")
} catch {
    precondition(StoreTemporaryFiles.reason(of: error) == "Permission denied", StoreTemporaryFiles.reason(of: error))
}
parents = [root]
precondition(try! none.nextPath().hasPrefix(root + "/"))
none.remove()
print("ok: with no folder to write to, a copy ends in an error that says why")
'''
with tempfile.TemporaryDirectory(prefix='horos-store-context-') as temporary:
    folder = Path(temporary)
    (folder / 'main.swift').write_text('import Foundation\n' + driver)
    (folder / 'copies').mkdir()
    (folder / 'locked').mkdir(mode=0o555)
    built = subprocess.run(['xcrun', 'swiftc', str(folder / 'main.swift'), '-o', str(folder / 'probe')],
                           capture_output=True, text=True)
    assert built.returncode == 0, built.stderr[-3000:]
    ran = subprocess.run([str(folder / 'probe'), str(folder / 'copies'), str(folder / 'locked')], capture_output=True, text=True, timeout=60)
    assert ran.returncode == 0, ran.stdout + ran.stderr
    print(ran.stdout, end='')
