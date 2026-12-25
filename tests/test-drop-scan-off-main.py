#!/usr/bin/env python3
"""What is dropped on the browser or chosen in Import Files is read off the main thread.

DroppedFilesImport walked a dropped folder, and read its DICOMDIR with a helper
program, on the main thread: the window froze until the import began, for long
on a disc or a network folder. The file is compiled as it is, with the real
rules of IsiXDatabase, on a stand-in browser, database, Activity thread and
import job, and a DICOMDIR reader that says which thread it runs on:

- a drop returns at once, no file of it is looked at on the main thread, and
  all of them are imported into the database shown when it came, though the
  browser has switched to another meanwhile;
- the thread is listed in Activity with its count of files and may be
  cancelled there: nothing is imported then;
- -addFilesAndFolderToDatabase:, which plugins and scripts send, still has
  read everything when it returns;
- the caller is told whether it came to an import, and may have it copy the
  files whatever the settings say;
- a file a DICOMDIR names that is not there is told once, after the import of
  the others;
- a DICOMDIR given alone that names no file there is told with the reason, and
  one in a dropped folder with other files is not;
- a `.sql` file given alone opens its database, in a folder of any name; one
  that is no database is refused with an alert, and neither that one nor one
  that cannot be opened takes the place of the database shown;
- into a shared database the files are copied, for its server, whatever the
  settings say, and nothing is asked: they used to be left out without a word.

The App Store variant of the file is type-checked too.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import subprocess
import tempfile

from isix_modules import module_flags

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'

BRIDGE = '''#import <AppKit/AppKit.h>
#import "HorosObjCException.h"
extern void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);
'''

STUBS = r'''
import AppKit
import IsiXDatabase
import IsiXPreferences
import Synchronization

/// What the stand-ins saw.
struct Seen: Sendable {
    var looksOnMain = 0, looksOffMain = 0
    var dicomdirsOnMain = 0, dicomdirsOffMain = 0
    var imports: [(database: String, files: [String])] = []
    var archives: [String] = []
    var copied: [Bool] = []
    var selected: [Bool] = []
    var began: [Bool] = []
    var told: [String] = []
    var threads: [String] = []
    var status: String?
    var asked = 0
    var opened: [String] = [], refused = 0
    var downloads: [[String]] = []
}
let seen = Mutex(Seen())
/// Holds the reading of a drop at its first file until it is signalled.
let gate = Mutex<DispatchSemaphore?>(nil)
let lastThread = Mutex<ActivityHandle?>(nil)

struct ActivityHandle: @unchecked Sendable { let thread: Thread }
struct ProcessGraph: Sendable { static let process = ProcessGraph() }
struct PreferencesSource: Sendable {
    static let process = PreferencesSource()
    let preferences: any PreferenceStore = MemoryPreferences()
}

final class DicomDatabase {
    let name: String
    let isShared: Bool, isReadOnly: Bool
    init(name: String, isShared: Bool = false, isReadOnly: Bool = false) { (self.name, self.isShared, self.isReadOnly) = (name, isShared, isReadOnly) }
    /// The local database shown before the disc.
    nonisolated(unsafe) static var active: DicomDatabase?
    static func activeLocal() -> DicomDatabase! { active }
    convenience init?(atPath path: String) {
        seen.withLock { $0.opened.append(path) }
        if path.contains("/unopened/") { return nil }
        self.init(name: path)
    }
    static func existingDatabase(atPath path: String) -> DicomDatabase! { path.contains("/open/") ? active : nil }
    func isLocal() -> Bool { !isShared }
    func dataDirPath() -> String! { "/nowhere/" + name + "/DATABASE.noindex" }
}
@MainActor final class ArchiveImport {
    nonisolated static func isOnCD(_ path: String) -> Bool { false }
    func expandIntoIncomingFolder(_ archive: String, of database: DicomDatabase? = nil) {
        seen.withLock { $0.archives.append((database?.name ?? "?") + ":" + (archive as NSString).lastPathComponent) }
    }
}
@MainActor final class BrowserController {
    var database: DicomDatabase?
    var window: NSWindow?
    var horos_urlString: NSTextField?
    var horos_urlWindow: NSWindow?
    let archiveImport = ArchiveImport()
    func addChosenFiles(_ paths: [String], inBackground: Bool) {}
}
enum ArchiveImportLedger {
    static func isArchiveName(_ name: String) -> Bool {
        let main = Thread.isMainThread
        seen.withLock { if main { $0.looksOnMain += 1 } else { $0.looksOffMain += 1 } }
        gate.withLock { $0 }?.wait()
        return name.hasSuffix(".zip")
    }
}
/// Names IM1 beside the DICOMDIR, when it is there, and in "partial" one that is not.
final class DicomDirParser {
    private let folder: String
    private(set) var listingError: (any Error)?
    var continuing: () -> Bool = { true }
    init(_ path: String!) {
        folder = (path as NSString).deletingLastPathComponent
        let main = Thread.isMainThread
        seen.withLock { if main { $0.dicomdirsOnMain += 1 } else { $0.dicomdirsOffMain += 1 } }
    }
    func missingFiles() -> [String] { folder.hasSuffix("/partial") ? [folder + "/IM2"] : [] }
    func parseArray(_ files: NSMutableArray!) {
        listingError = nil
        do {
            if try FileManager.default.contentsOfDirectory(atPath: folder).contains("IM1") { files.add(folder + "/IM1") }
        } catch { listingError = error }
    }
}
enum BrowserObjC {
    static func log(_ exception: NSException, stack: Bool = false, _ function: String) { print("FAIL \(exception)") }
    static func singularPlural(_ count: Int, _ singular: String, _ plural: String) -> String { "\(count) " + (count == 1 ? singular : plural) }
}
extension Thread {
    var status: String? {
        get { seen.withLock { $0.status } }
        set { seen.withLock { $0.status = newValue } }
    }
    var supportsCancel: Bool { get { false } set {} }
}
enum ActivityThread {
    static func startListed(name: String, configure: (Thread) -> Void = { _ in }, _ body: @escaping @Sendable () -> Void) {
        let thread = Thread(block: body)
        thread.name = name
        configure(thread)
        lastThread.withLock { $0 = ActivityHandle(thread: thread) }
        seen.withLock { $0.threads.append(name) }
        thread.start()
    }
    static func startUnlisted(name: String, configure: (Thread) -> Void = { _ in }, _ body: @escaping @Sendable (_ listInActivity: @Sendable () -> Void) -> Void) {
        let thread = Thread { body {} }
        configure(thread)
        thread.start()
    }
}
struct DatabaseIngest: Sendable { static let process = DatabaseIngest() }
struct MediaImportJob: @unchecked Sendable {
    let database: DicomDatabase, request: MediaImportRequest
    init(database: DicomDatabase, request: MediaImportRequest, ingest: DatabaseIngest) { (self.database, self.request) = (database, request) }
    func run() { seen.withLock { $0.imports.append((database.name, request.files)); $0.copied.append(request.copyFiles); $0.selected.append(request.selectStudy) } }
}
struct ImportFeedback: Sendable {
    static let process = ImportFeedback()
    func alertMissingFiles(_ missing: [String]) {
        guard !missing.isEmpty else { return }
        seen.withLock { $0.told.append("\($0.imports.count) imports, missing " + missing.joined()) }
    }
    static func firstLines(of lines: [String], separator: String) -> String { lines.joined(separator: separator) }
    func alertIncompleteImport(_ message: String) { seen.withLock { $0.told.append(message) } }
}
struct URLImportOperation: @unchecked Sendable {
    struct Outcome { let files: [Any], report: String?, succeeded: Bool }
    init(urls: [URL], database: DicomDatabase) {}
    func run() -> Outcome { Outcome(files: [], report: nil, succeeded: false) }
}
final class WADOXML {
    func parseURL(_ url: URL?) {}
    func getWADOUrls() -> [Any] { [] }
}
/// Downloads everything but what is called "absent".
final class WADODownload {
    struct Manifest { let isComplete: Bool }
    private(set) var manifest: Manifest?
    func WADODownload(_ urls: [URL]) {
        seen.withLock { $0.downloads.append(urls.map(\.absoluteString)) }
        manifest = Manifest(isComplete: !urls.contains { $0.lastPathComponent == "absent" })
    }
}
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0, otherResponse = -1
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        seen.withLock { $0.refused += 1 }
        return defaultResponse
    }
    static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        seen.withLock { $0.asked += 1 }
        return defaultResponse
    }
}
@MainActor enum ForeignDatabaseChoice { static func confirmOpening(path: String?) -> Bool { true } }
/// The validator is exercised with real files in test-database-file-safety.py.
func HorosIsDatabaseFile(_ path: String) -> Bool { path.hasSuffix("/Backup of May/Database.sql") || path.hasSuffix("/unopened/Database.sql") }
enum DatabaseLocation { static let indexFileName = "Database.sql" }
extension FileManager { func confirmNoIndexDirectory(atPath path: String!) {} }
extension NSWindow { func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) {} }
'''

MAIN = r'''
import AppKit
import IsiXPreferences
nonisolated(unsafe) var failures = 0
func check(_ condition: Bool, _ what: String) {
    print("\(condition ? "ok  " : "FAIL") \(what)")
    if !condition { failures += 1 }
}
@MainActor func pump(until condition: () -> Bool) -> Bool {
    let limit = Date(timeIntervalSinceNow: 20)
    while !condition() && Date() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return condition()
}
let root = CommandLine.arguments[1]
MainActor.assumeIsolated {
    let browser = BrowserController()
    let shown = DicomDatabase(name: "shown"), other = DicomDatabase(name: "other")
    browser.database = shown
    let importer = DroppedFilesImport(browser: browser, preferences: MemoryPreferences(["COPYDATABASE": true, "COPYDATABASEMODE": 0, "onlyDICOM": true]))

    // The main thread is held at no file: the gate is opened only after the drop returned.
    let held = DispatchSemaphore(value: 0)
    gate.withLock { $0 = held }
    importer.addInBackground([root + "/folder"])
    check(seen.withLock { $0.looksOnMain == 0 && $0.imports.isEmpty && $0.threads.count == 1 }, "the drop returned before its folder was read, on a thread of Activity")
    browser.database = other
    check(pump { seen.withLock { $0.looksOffMain } == 1 }, "the main run loop goes on while the folder is read")
    gate.withLock { $0 = nil }
    held.signal()
    check(pump { seen.withLock { $0.imports.count } == 1 }, "the folder is imported once it was read")
    var now = seen.withLock { $0 }
    check(now.looksOnMain == 0 && now.dicomdirsOnMain == 0 && now.dicomdirsOffMain == 1, "no file and no DICOMDIR was looked at on the main thread")
    check(now.imports.first?.database == "shown" && now.archives == ["shown:more.zip"], "into the database shown when it was dropped")
    let taken = now.imports.first?.files ?? []
    check(taken.count == 200 && Set(taken).count == 200, "all of its files, each once, one that its DICOMDIR names too (\(taken.count))")
    check(now.told.isEmpty, "nothing to tell")
    check(now.status?.hasSuffix(" files") == true, "Activity showed how many files were found")

    // Cancelled while the folder is read.
    gate.withLock { $0 = held }
    importer.addInBackground([root + "/folder"]) { began in seen.withLock { $0.began.append(began) } }
    check(pump { seen.withLock { $0.looksOffMain } > now.looksOffMain }, "the second drop is being read")
    check(seen.withLock { $0.began.isEmpty }, "and has not begun its import")
    lastThread.withLock { $0 }?.thread.cancel()
    gate.withLock { $0 = nil }
    held.signal()
    let looks = seen.withLock { $0.looksOffMain }
    check(pump { lastThread.withLock { $0?.thread.isFinished } == true }, "its thread ended")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    check(seen.withLock { $0.imports.count == 1 && $0.archives.count == 1 && $0.looksOffMain <= looks + 1 }, "cancelled, it stopped there and imported nothing")
    check(seen.withLock { $0.began == [false] }, "and says so to who asked")

    // The selector of plugins and scripts.
    importer.add([root + "/folder"])
    now = seen.withLock { $0 }
    check(now.looksOnMain > 0 && now.archives.count == 2, "-addFilesAndFolderToDatabase: has read the folder when it returns")
    check(pump { seen.withLock { $0.imports.count } == 2 }, "and imports it")

    // The migration of the former application's folder: copied whole, whatever the settings say.
    let linking = DroppedFilesImport(browser: browser, preferences: MemoryPreferences(["COPYDATABASE": false, "onlyDICOM": true]))
    for (copying, count) in [(true, 3), (false, 4)] {
        linking.addInBackground([root + "/folder"], copying: copying) { began in seen.withLock { $0.began.append(began) } }
        check(pump { seen.withLock { $0.imports.count } == count } && seen.withLock { $0.copied.last == copying && $0.began.last == true },
              copying ? "copied when asked to, whatever the settings say" : "linked as the settings say")
    }

    // Into a shared database: a copy goes to its server.
    browser.database = DicomDatabase(name: "shared", isShared: true)
    for (number, settings) in [["COPYDATABASE": false], ["COPYDATABASE": true, "COPYDATABASEMODE": 3], ["COPYDATABASE": true, "COPYDATABASEMODE": 2]].enumerated() {
        let sharing = DroppedFilesImport(browser: browser, preferences: MemoryPreferences((settings as [String: Any]).merging(["onlyDICOM": true]) { $1 }))
        // The second as plugins and scripts do, by -addFilesAndFolderToDatabase:.
        if number == 1 { sharing.add([root + "/folder"]) } else { sharing.addInBackground([root + "/folder"]) }
        check(pump { seen.withLock { $0.imports.count } == 5 + number }
              && seen.withLock { $0.imports.last?.database == "shared" && $0.imports.last?.files.count == 200 && $0.copied.last == true && $0.asked == 0 },
              "a drop on a shared database is copied for its server, not linked nor asked about: \(settings)")
    }
    browser.database = other
    let asking = DroppedFilesImport(browser: browser, preferences: MemoryPreferences(["COPYDATABASE": true, "COPYDATABASEMODE": 3, "onlyDICOM": true]))
    asking.addInBackground([root + "/folder"])
    check(pump { seen.withLock { $0.imports.count } == 8 } && seen.withLock { $0.asked == 1 }, "a local database still asks when the settings say so")

    // A DICOMDIR that names nothing there.
    importer.add([root + "/absent"])
    check(seen.withLock { $0.told.isEmpty }, "not told in a folder whose other files are imported")
    importer.addInBackground([root + "/absent/DICOMDIR"])
    check(pump { seen.withLock { $0.told.count } == 1 } && seen.withLock { $0.told[0].contains("none of the files") }, "told, given alone: its files are not there")
    chmod(root + "/denied", 0o311)
    importer.addInBackground([root + "/denied/DICOMDIR"])
    check(pump { seen.withLock { $0.told.count } == 2 } && seen.withLock { $0.told[1].contains("no access") }, "told, given alone: its folder may not be read")
    chmod(root + "/denied", 0o755)

    // While a disc is browsed: into the active local database, the archive too, and the list is left alone.
    let disc = DicomDatabase(name: "disc", isReadOnly: true)
    DicomDatabase.active = other
    browser.database = disc
    let before = seen.withLock { ($0.imports.count, $0.archives.count) }
    importer.addInBackground([root + "/folder"])
    check(pump { seen.withLock { $0.imports.count } == before.0 + 1 } && seen.withLock { $0.imports.last?.database == "other" && $0.archives.last == "other:more.zip" },
          "what is opened while a disc is browsed goes to the active local database")
    check(seen.withLock { $0.selected.last == false } && browser.database === disc, "the disc stays shown, and no study is looked for in its list")
    importer.importFiles([root + "/folder/IM1"], options: [:])
    check(seen.withLock { $0.imports.last?.database == "other" }, "so do the files of a caller that names no database")
    browser.database = other
    importer.add([root + "/folder"])
    check(pump { seen.withLock { $0.imports.count } == before.0 + 3 } && seen.withLock { $0.imports.last?.database == "other" && $0.selected.last == true },
          "with the local database shown, the study is selected in its list")

    // A .sql file, chosen or dropped on the list.
    let earlier = seen.withLock { ($0.imports.count, $0.threads.count) }
    let foreign = [root + "/sql/backup.sql", root + "/sql/Database.sql"]
    for path in foreign { check(importer.openDatabaseFile([path]), "a .sql file is not left to the import: \(path)") }
    check(importer.addOrOpen([foreign[0]], inBackground: true).isEmpty, "chosen in the panel, it is refused too")
    check(browser.database === other && seen.withLock { $0.refused == 3 && $0.opened.isEmpty }, "one that is no database is refused with an alert, opens nothing and leaves the database shown")
    check(importer.openDatabaseFile([root + "/unopened/Database.sql"]) && browser.database === other && seen.withLock { $0.refused == 3 && $0.opened.count == 1 },
          "a database that cannot be opened leaves the one shown")
    for folder in ["/Backup of May", "/open", "/interrupted"] {
        check(importer.openDatabaseFile([root + folder + "/Database.sql"]) && browser.database?.name == root + folder + "/Database.sql",
              "a database opens whatever its folder is called, one in use or with a journal too: \(folder)")
        browser.database = other
    }
    check(!importer.openDatabaseFile([root + "/folder/IM1"]) && !importer.openDatabaseFile(foreign) && !importer.openDatabaseFile([]), "anything else is for the import")
    check(seen.withLock { $0.imports.count == earlier.0 && $0.threads.count == earlier.1 && $0.refused == 3 }, "and none of them was imported")

    // A folder that is a copy cut short, its DICOMDIR whole.
    let imports = seen.withLock { $0.imports.count }
    importer.addInBackground([root + "/partial"])
    check(pump { seen.withLock { $0.told.count } == 3 } && seen.withLock { $0.told[2] == "\(imports + 1) imports, missing " + root + "/partial/IM2" },
          "the file that is not there is told, after the import of the other")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    check(seen.withLock { $0.told.count } == 3, "once")

    // A list of addresses goes once all it names arrived, and stays to be opened again otherwise.
    @MainActor func download(_ name: String) -> (urls: [String]?, told: [String], kept: Bool) {
        let list = root + "/lists/" + name + ".dcmURLs"
        let earlier = seen.withLock { ($0.downloads.count, $0.told.count) }
        importer.add([list])
        check(pump { lastThread.withLock { $0?.thread.isFinished } == true }, "the download of \(name) ended")
        return seen.withLock { now in
            (now.downloads.count > earlier.0 ? now.downloads.last : nil, Array(now.told.dropFirst(earlier.1)), FileManager.default.fileExists(atPath: list))
        }
    }
    let windows = download("windows")
    check(windows.urls == ["http://h/1", "http://h/2", "http://h/3"] && windows.told.isEmpty && !windows.kept, "a list with the line ends of Windows is downloaded whole, then deleted")
    let incomplete = download("incomplete")
    check(incomplete.urls?.count == 2 && incomplete.told.isEmpty && incomplete.kept, "one whose images did not all arrive is kept: the download tells of it")
    let damaged = download("damaged")
    check(damaged.urls == ["http://h/1", "http://h/3"] && damaged.told.count == 1 && damaged.told[0].contains("http://[::1") && damaged.kept,
          "a line that is no address does not stop the others, is told, and the list is kept")
    let unread = download("unread")
    check(unread.urls == nil && unread.told.count == 1 && unread.told[0].contains("could not be read") && unread.kept, "one that cannot be read is told and kept")
}
exit(failures == 0 ? 0 : 1)
'''

with tempfile.TemporaryDirectory(prefix='horos-drop-scan-') as directory:
    work = Path(directory).resolve()
    (work / 'bridge.h').write_text(BRIDGE)
    (work / 'stubs.swift').write_text(STUBS)
    (work / 'main.swift').write_text(MAIN)
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(SOURCES), str(SOURCES / 'HorosObjCException.m'), '-o', str(work / 'exception.o')], check=True)
    (work / 'n2.m').write_text('#import <Foundation/Foundation.h>\nvoid _N2LogExceptionImpl(NSException* e, BOOL s, const char* f) { NSLog(@"%@", e); }\n')
    subprocess.run(['xcrun', 'clang', '-c', str(work / 'n2.m'), '-o', str(work / 'n2.o')], check=True)
    flags = module_flags('IsiXDatabase', work / 'modules')
    compiled = ['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Horos', '-import-objc-header', str(work / 'bridge.h'), *flags,
                '-Xcc', '-I' + str(SOURCES), *[str(SOURCES / name) for name in ('DroppedFilesImport.swift', 'ImportDestinationChoice.swift', 'SandboxFileAccess.swift', 'MainActorCallbacks.swift',
                                                                                 'HorosObjCException+Guards.swift')],
                str(work / 'stubs.swift'), str(work / 'main.swift')]
    subprocess.run([*compiled, str(work / 'exception.o'), str(work / 'n2.o'), '-o', str(work / 'probe')], check=True)
    subprocess.run([*compiled, '-typecheck', '-D', 'MACAPPSTORE'], check=True)

    data = work / 'data'
    (data / 'interrupted').mkdir(parents=True)
    (data / 'interrupted/Database.sql-journal').write_bytes(b'x')
    for name in ('folder', 'absent', 'denied', 'partial'):
        (data / name).mkdir(parents=True)
        (data / name / 'DICOMDIR').write_bytes(b'')
    for number in range(1, 201):
        (data / 'folder' / f'IM{number}').write_bytes(b'x')
    (data / 'folder/more.zip').write_bytes(b'x')
    (data / 'absent/another').write_bytes(b'x')
    (data / 'partial/IM1').write_bytes(b'x')
    (data / 'lists').mkdir()
    for name, text in (('windows', b'http://h/1\r\nhttp://h/2\r\nhttp://h/3\r\n'), ('incomplete', b'http://h/1\rhttp://h/absent\r'),
                       ('damaged', b'http://h/1\nhttp://[::1\nhttp://h/3\n'), ('unread', b'http://h/1\n')):
        (data / 'lists' / (name + '.dcmURLs')).write_bytes(text)
    (data / 'lists/unread.dcmURLs').chmod(0)
    subprocess.run([str(work / 'probe'), str(data)], check=True, timeout=120)
print('PASS: a drop is read off the main thread, into the database shown when it came, and cancelled it imports nothing')
