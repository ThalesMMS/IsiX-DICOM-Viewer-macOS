#!/usr/bin/env python3
"""OpenDB leaves the database shown when the one asked for does not open.

The method handed what DicomDatabase(atPath:) answered to the browser, nil
included: the viewers were closed, the list was left without a database and the
caller was answered success. It also opened a Database.sql that is no index,
and a Horos database nobody had agreed to convert.

openDatabase (XMLRPCInterface+Windows.swift) is compiled as it is, with the
real DatabaseLocation.swift, the real check of an index
(HorosDatabaseFileValidation.h) and the messages of RISRequestAlert.swift, over
doubles of DicomDatabase and of the browser. The double of DicomDatabase makes
the data folder where the real one does, and is nil when it cannot. The folders
and the files are real.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import importlib.util
from pathlib import Path
import plistlib
import sqlite3
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import isix_modules  # noqa: E402

spec = importlib.util.spec_from_file_location('indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def member(source, signature):
    """A declaration of Swift, from `signature` through its closing brace."""
    at = source.index(signature)
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index]


def read(name):
    return (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8')


windows, alert = read('XMLRPCInterface+Windows.swift'), read('RISRequestAlert.swift')
methods = '\n\n'.join(member(windows, signature) for signature in (
    'public func openDatabase(', 'private func reportNotOpened(', 'private func showInBrowser('))
messages = '\n\n'.join(member(alert, signature) for signature in (
    'enum DatabaseRefusal: String {', 'static func databaseNotOpened('))

DRIVER = r'''
import Foundation
import IsiXPreferences

final class DicomDatabase: NSObject {
    let path: String
    init?(atPath path: String) {
        let base = ((DatabaseLocation.baseDirectory(forPath: path) ?? path) as NSString).resolvingSymlinksInPath
        self.path = base
        do {
            try FileManager.default.createDirectory(atPath: (base as NSString).appendingPathComponent("INCOMING.noindex"),
                                                    withIntermediateDirectories: true)
        } catch { return nil }
    }
    nonisolated(unsafe) static var open: DicomDatabase?
    static func existingDatabase(atPath path: String) -> DicomDatabase? {
        open?.path == DatabaseLocation.baseDirectory(forPath: path) ? open : nil
    }
}

final class Browser {
    var viewersOpen = true
    var database: DicomDatabase? { didSet { viewersOpen = false } }
}
struct BrowserWindow { let browser: Browser }
final class ProcessGraph { var browserWindow: BrowserWindow? }
struct UncheckedSendableBox<Value>: @unchecked Sendable { let value: Value; init(_ value: Value) { self.value = value } }
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { MainActor.assumeIsolated(body) }
enum RISRequestRules { static func nonEmptyText(_ value: Any?) -> String? { value as? String } }
enum RISRequestAlert {
    nonisolated(unsafe) static var reported: [String] = []
    static func report(_ message: String, code: Int) { reported.append("\(code) \(message)") }

    MESSAGES
}

final class XMLRPCInterface: NSObject {
    let processGraph = ProcessGraph()
    static func parameter(_ request: NSDictionary?, _ name: String) -> Any? { request?[name] }
    static func answer(_ code: Int) -> NSDictionary { ["error": "\(code)"] }
    static func fail(_ code: Int) throws -> Never { throw CocoaError(.fileNoSuchFile) }
    static func answering(_ error: NSErrorPointer, _ body: () throws -> NSDictionary?) -> NSDictionary? { try? body() }

    METHODS
}

// The adopted Horos folder is the second argument, given as a registered default: nothing is written.
let path = CommandLine.arguments[1]
UserDefaults.standard.register(defaults: [DatabasePreferences.adoptedHorosDirectories.name: [CommandLine.arguments[2]]])
let interface = XMLRPCInterface()
let browser = Browser()
interface.processGraph.browserWindow = BrowserWindow(browser: browser)
if CommandLine.arguments[3] == "open" { DicomDatabase.open = DicomDatabase(atPath: path) }
let answer = interface.openDatabase(["path": path], error: nil)
print("\(answer?["error"] ?? "none")|\(browser.viewersOpen ? "kept" : browser.database?.path ?? "NO DATABASE")|\(RISRequestAlert.reported.joined())")
'''

failures = []


def index(folder):
    """A Database.sql with the metadata Core Data leaves in the index of a database."""
    folder.mkdir(parents=True)
    hashes = {name: b'x' for name in ('Study', 'Series', 'Image', 'Album')}
    with sqlite3.connect(folder / 'Database.sql') as store:
        store.execute('CREATE TABLE Z_METADATA (Z_VERSION INTEGER PRIMARY KEY, Z_UUID VARCHAR(255), Z_PLIST BLOB)')
        store.execute('INSERT INTO Z_METADATA VALUES (1, ?, ?)', ('u', plistlib.dumps({'NSStoreModelVersionHashes': hashes})))
    store.close()
    return folder


with tempfile.TemporaryDirectory(prefix='horos-open-db-') as folder:
    folder = Path(folder).resolve()
    (folder / 'main.swift').write_text(DRIVER.replace('METHODS', methods).replace('MESSAGES', messages))
    built = subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXPreferences', folder / 'modules'),
                            *isix_modules.module_flags('IsiXStorage', folder / 'modules'),
                            '-import-objc-header', str(ROOT / 'Horos/Sources/HorosDatabaseFileValidation.h'), '-lsqlite3',
                            str(ROOT / 'Horos/Sources/DatabaseLocation.swift'), str(folder / 'main.swift'),
                            '-suppress-warnings', '-o', str(folder / 'probe')], capture_output=True, text=True)
    if built.returncode != 0:
        sys.exit('the probe did not compile:\n' + built.stderr[-4000:])

    def ask(what, path, code, shown, adopted='/none', reason='', state='closed'):
        run = subprocess.run([str(folder / 'probe'), str(path), str(adopted), state], capture_output=True, text=True, timeout=60)
        got = run.stdout.strip().split('|')
        wanted = [str(code), str(shown)]
        if got[:2] != wanted or (reason not in got[2] if reason else got[2]):
            failures.append('%s: %s, expected %s and a report with %r\n%s' % (what, got, wanted, reason, run.stderr[-500:]))

    data = folder / 'data'
    data.mkdir()
    (data / 'x.txt').write_text('no folder')
    ask('a file', data / 'x.txt', -1, 'kept', reason='could not be opened or created')
    ask('nothing there', data / 'missing', -1, 'kept')
    closed = data / 'closed'
    closed.mkdir()
    closed.chmod(0o555)
    ask('a folder that cannot be written', closed, -1, 'kept', reason='could not be opened or created')
    closed.chmod(0o755)

    junk = data / 'junk/IsiX Data'
    junk.mkdir(parents=True)
    (junk / 'Database.sql').write_text('not an index')
    ask('an unrecognized index', junk.parent, -1, 'kept', reason='is not a database index')
    if (junk / 'Database.sql').read_text() != 'not an index' or len(list(junk.iterdir())) != 1:
        failures.append('an unrecognized index was touched')

    horos = index(data / 'horos/Horos Data')
    before = (horos / 'Database.sql').read_bytes()
    ask('a Horos database', horos, -1, 'kept', reason='made by Horos')
    ask('the index of a Horos database', horos / 'Database.sql', -1, 'kept', reason='made by Horos')
    link = data / 'Archive'
    link.symlink_to(horos)
    ask('a link to a Horos database', link, -1, 'kept', reason='made by Horos')
    if (horos / 'Database.sql').read_bytes() != before or len(list(horos.iterdir())) != 1:
        failures.append('a Horos database not adopted was touched')
    ask('an adopted Horos database', horos, 0, horos, adopted=horos)
    ask('a link to an adopted Horos database', link, 0, horos, adopted=horos)
    ask('the folder holding a Horos database', horos.parent, 0, horos.parent / 'IsiX Data')

    ask('a database', index(data / 'own/IsiX Data').parent, 0, data / 'own/IsiX Data')
    ask('a renamed database', index(data / 'Backup of May'), 0, data / 'Backup of May')
    (data / 'empty').mkdir()
    ask('an empty folder', data / 'empty', 0, data / 'empty/IsiX Data')

    # A write under way locks an index that is open, and a crash leaves a journal: neither is an unrecognized index.
    busy = index(data / 'busy/IsiX Data')
    lock = sqlite3.connect(busy / 'Database.sql', isolation_level=None)
    lock.execute('BEGIN EXCLUSIVE')
    ask('an open database being written', busy.parent, 0, busy, state='open')
    lock.close()
    (busy / 'Database.sql-journal').write_bytes(b'\xd9\xd5\x05\xf9\x20\xa1\x63\xd7' + bytes(504))
    (busy / 'Database.sql').write_bytes(b'')
    ask('an index with a journal', busy.parent, 0, busy)

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('ok: OpenDB opens first and shows after, and says why it kept the database shown')
