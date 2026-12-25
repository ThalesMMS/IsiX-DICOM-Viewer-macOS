#!/usr/bin/env python3
"""Run the browser's archive Activity job with real threads and unzip processes.

The Activity job, the password coordinator and the error report are
ArchiveImport's (ArchiveImport.swift, on the IsiXDatabase password rule), on a
thread ActivityThread starts; the extraction is ArchiveImport.unzip, in the
same file. Both run verbatim against a recording database, thread manager and
alert; only the user's answers are simulated.

The offer to delete the archive waits for the import to say what became of each
of its files (ImportedArchiveTracker of IsiXDatabase). The import is simulated
here by its answer; test-archive-import-outcome.py runs the scan that gives it.
Nothing goes to the real Trash: the call that moves the archive there is recorded.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import warnings
import zipfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402

source = (root / 'Horos/Sources/ArchiveImport.swift').read_text()
# The extraction and the offer to delete the archive: an extension of the type.
start = source.index('extension ArchiveImport {\n\n    // MARK: Extraction')
extraction = source[start:source.index('\n}\n', start) + 3]
# The progress window of an expansion on the main thread, a type of the same file.
extraction += '\n' + source[source.index('/// The progress window of an expansion on the main thread'):]

# The archive and the password request handed to the thread, the type with
# what it is made with, and its archives section.
start = source.index('/// An archive and the database it goes into')
end = source.index('/// Numbers the web portal', start)
request = source[start:end]
start = source.index('@MainActor final class ArchiveImport {')
end = source.index('    // MARK: Archives', start)
made = source[start:end]
start = end
end = source.index('    // MARK: Encrypted archives of a CD', start)
# The stand-in window is no NSWindow: the offer to delete and the notice are alerts of their own.
archives = source[start:end]
for told in ('ArchiveImport.offerToDelete(archive, in: self.browser.window, ', 'ArchiveImport.tellKept(archive, outcome: outcome, in: self.browser.window)'):
    assert told in archives, 'the import of an archive no longer ends with ' + told
    archives = archives.replace(told, told.replace('self.browser.window', 'nil'))
trash = 'try FileManager.default.trashItem(at: URL(fileURLWithPath: file), resultingItemURL: nil)'
assert extraction.count(trash) == 1 and 'removeItem(atPath: file)' not in source, 'the archive is deleted for good, not moved to the Trash'
# Which database an archive goes into without one named; the sheet that says so needs the browser's window.
choice = (root / 'Horos/Sources/ImportDestinationChoice.swift').read_text()
start = choice.index('    static func database(shown: DicomDatabase?) -> DicomDatabase? {')
choice = '@MainActor enum ImportDestinationChoice {\n' + choice[start:choice.index('\n    }\n', start) + 7] + '}\n'
extraction = extraction.replace(trash, 'try moveToTheTrash(file)')
activity = request + made + '}\n\nextension ArchiveImport {\n' + archives + '}\n'

header = r'''#import <AppKit/AppKit.h>
#import "HorosObjCException.h"
NS_ASSUME_NONNULL_BEGIN
void HarnessSetWorkingDirectory(NSString *path);
@interface NSThread (ActivityTest)
@property(nonatomic,copy,nullable) NSString *status;
@property(nonatomic) float progress;
@property(nonatomic) BOOL supportsCancel;
@end
@interface ThreadsManager : NSObject
@property(nonatomic,retain) NSMutableArray<NSThread*> *threads;
+ (nullable ThreadsManager*)defaultManager NS_SWIFT_NAME(default());
- (void)addThreadAndStart:(NSThread*)thread;
@end
@interface DicomDatabase : NSObject
@property(nonatomic,copy) NSString *incomingFolder;
@property(nonatomic) unsigned importRequests;
@property(nonatomic) BOOL isReadOnly;
@property(class,nonatomic,retain,nullable) DicomDatabase *active;
+ (nullable DicomDatabase*)activeLocalDatabase NS_SWIFT_NAME(activeLocal());
- (BOOL)isLocal;
- (nullable NSString*)incomingDirPath;
- (void)initiateImportFilesFromIncomingDirUnlessAlreadyImporting;
@end
NS_SWIFT_UI_ACTOR
@interface BrowserController : NSObject
+ (nullable BrowserController*)currentBrowser;
@property(nonatomic,retain,nullable) DicomDatabase *database;
@property(nonatomic,retain,nullable) id window;
@end
@interface WaitRendering : NSObject
@property(nonatomic,retain,nullable) NSWindow *window;
- (id)init:(NSString*)title;
- (void)showWindow:(nullable id)sender;
- (void)close;
@end
@interface NSFileManager (TestTemporaryDirectory)
- (NSString*)tmpDirPath;
@end
void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);
void DicomDatabaseLogError(const char* function, const char* file, int line, NSString* message);
NS_ASSUME_NONNULL_END
'''

native = r'''#import "Harness.h"
#import <objc/runtime.h>
static NSString *workingDirectory;
void HarnessSetWorkingDirectory(NSString *path) { workingDirectory = [path copy]; }
static void check(BOOL ok, const char *message) {
    if (!ok) { fprintf(stderr,"FAIL: %s\n",message); exit(1); }
}
void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf) { NSLog(@"%s: %@", pf, e); }
void DicomDatabaseLogError(const char* function, const char* file, int line, NSString* message) { NSLog(@"%s: %@", function, message); }
@implementation NSThread (ActivityTest)
- (void)setStatus:(NSString*)v { objc_setAssociatedObject(self,@selector(status),v,OBJC_ASSOCIATION_COPY); }
- (NSString*)status { return objc_getAssociatedObject(self,@selector(status)); }
- (void)setProgress:(float)v { objc_setAssociatedObject(self,@selector(progress),@(v),OBJC_ASSOCIATION_RETAIN); }
- (float)progress { return [objc_getAssociatedObject(self,@selector(progress)) floatValue]; }
- (void)setSupportsCancel:(BOOL)v { objc_setAssociatedObject(self,@selector(supportsCancel),@(v),OBJC_ASSOCIATION_RETAIN); }
- (BOOL)supportsCancel { return [objc_getAssociatedObject(self,@selector(supportsCancel)) boolValue]; }
@end
@implementation NSFileManager (TestTemporaryDirectory)
- (NSString*)tmpDirPath { return workingDirectory; }
@end
@implementation ThreadsManager
+ (ThreadsManager*)defaultManager { static ThreadsManager *m; if (!m) { m=[ThreadsManager new];m.threads=[NSMutableArray array]; } return m; }
- (void)addThreadAndStart:(NSThread*)thread {
    check(NSThread.isMainThread,"Activity registration must happen on main");
    check([thread.name isEqualToString:@"Uncompressing..."] && thread.progress==-1 && thread.supportsCancel,
          "Activity needs an indeterminate, cancellable extraction task");
    [self.threads addObject:thread]; [thread start];
}
@end
@implementation DicomDatabase
static DicomDatabase *activeDatabase;
+ (DicomDatabase*)active { return activeDatabase; }
+ (void)setActive:(DicomDatabase*)database { activeDatabase = [database retain]; }
+ (DicomDatabase*)activeLocalDatabase { return activeDatabase; }
- (BOOL)isLocal { return YES; }
- (NSString*)incomingDirPath { return self.incomingFolder; }
- (void)initiateImportFilesFromIncomingDirUnlessAlreadyImporting { self.importRequests++; }
@end
@implementation WaitRendering
- (id)init:(NSString*)title { check(NO,"Activity extraction created a modal progress window");return nil; }
- (void)showWindow:(id)sender { check(NO,"Activity extraction displayed a modal window"); }
- (void)close {}
@end
@interface HorosArchiveImportLedger : NSObject
+ (BOOL)unzipExpandedWholeArchive:(NSString*)archive status:(int)status into:(NSString*)destination;
@end
#define N2LogExceptionWithStackTrace(e) NSLog(@"%@",e)
@implementation BrowserController
+ (BrowserController*)currentBrowser { return nil; }
@end
'''

driver = r'''import AppKit
import IsiXDatabase
import IsiXPreferences
// The single entry asks the database's own method, as DatabaseIngest does.
struct DatabaseIngest {
    static let process = DatabaseIngest()
    func requestImport(of database: DicomDatabase?) { database?.initiateImportFilesFromIncomingDirUnlessAlreadyImporting() }
    struct Folder {
        let path: String
        func hiddenPath(named name: String) -> String { (path as NSString).appendingPathComponent("." + name) }
        func path(named name: String) -> String { (path as NSString).appendingPathComponent(name) }
    }
    func admissionFolder(of database: DicomDatabase?) -> Folder { Folder(path: database?.incomingDirPath() ?? "") }
}
func check(_ ok: Bool, _ message: String) { if !ok { FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)); exit(1) } }
nonisolated(unsafe) var prompts = 0, errors = 0, ticks = 0
// What the last alert that only reports said.
nonisolated(unsafe) var lastError = ""
// Each prompt takes the next answer; nil leaves the sheet open; none left: "secret".
nonisolated(unsafe) var answers: [String?] = []

// What the alerts about an imported archive said, and the button pressed on them: Return's when nil.
struct Told { let title: String, text: String, buttons: [String] }
nonisolated(unsafe) var told: [Told] = []
nonisolated(unsafe) var pressed: String?
nonisolated(unsafe) var trashed: [String] = []
nonisolated(unsafe) var trashFails = false
func moveToTheTrash(_ file: String) throws {
    if trashFails { throw CocoaError(.featureUnsupported) }
    trashed.append((file as NSString).lastPathComponent)
}

// Only user decisions are simulated: this NSAlert stands in for AppKit's in
// the code under test, records what it is asked and answers like a user.
@MainActor final class FakeWindow: NSObject {
    weak var owner: NSAlert?
    var sheetParent: FakeWindow?
    func makeFirstResponder(_ responder: Any?) { check(Thread.isMainThread, "password field accessed off main") }
    func endSheet(_ sheet: FakeWindow, returnCode: NSApplication.ModalResponse) {
        check(Thread.isMainThread, "password sheet dismissed off main")
        let callback = sheet.owner?.completion
        sheet.sheetParent = nil
        callback?(returnCode)
    }
}
@MainActor final class NSAlert: NSObject {
    var messageText = "", informativeText = ""
    var accessoryView: NSView?
    var showsSuppressionButton = false
    var suppressionButton: NSButton? { nil }
    let window = FakeWindow()
    var completion: ((NSApplication.ModalResponse) -> Void)?
    override init() { super.init(); window.owner = self }
    var buttons: [String] = []
    @discardableResult func addButton(withTitle title: String) -> NSButton? { buttons.append(title); return nil }
    // Only the offer to delete an imported archive and what tells of one kept have no window here.
    func runModal() -> NSApplication.ModalResponse {
        check(Thread.isMainThread, "alert shown off main")
        told.append(Told(title: messageText, text: informativeText, buttons: buttons))
        guard let pressed, let index = buttons.firstIndex(of: pressed) else { return .alertFirstButtonReturn }
        return NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index)
    }
    func beginSheetModal(for parent: Any, completionHandler: ((NSApplication.ModalResponse) -> Void)?) {
        check(Thread.isMainThread, "alert created off main")
        guard let completionHandler else { errors += 1; lastError = informativeText; return }
        prompts += 1
        completion = completionHandler
        window.sheetParent = parent as? FakeWindow
        let answer: String? = answers.isEmpty ? "secret" : answers.removeFirst()
        guard let answer else { return } // The user leaves the password sheet open.
        (accessoryView as? NSTextField)?.stringValue = answer
        DispatchQueue.main.async { self.window.sheetParent?.endSheet(self.window, returnCode: .alertFirstButtonReturn) }
    }
}

/// The application's preferences, which give the budget of an expansion.
struct PreferencesSource {
    static let process = PreferencesSource()
    var preferences: UserDefaults { .standard }
}

ACTIVITY

EXTRACTION

@MainActor func pumpUntil(_ ready: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 10)
    while !ready() && deadline.timeIntervalSinceNow > 0 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
    check(ready(), "background operation or password callback timed out")
}
@MainActor func lastThread() -> Thread { ThreadsManager.default()!.threads.lastObject as! Thread }
@MainActor func finish(_ thread: Thread) {
    pumpUntil { thread.isFinished }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
}
func entries(_ path: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] }

let arguments = CommandLine.arguments
MainActor.assumeIsolated {
    _ = NSApplication.shared
    UserDefaults.standard.setVolatileDomain(["HideZIPSuppressionMessage": true, "deleteZIPfile": false], forName: UserDefaults.argumentDomain)
    let root = arguments[1], zip = arguments[2], encrypted = arguments[3], corrupt = arguments[4], warned = arguments[6]
    let backslashes = arguments[7], overwritten = arguments[8]
    let files = FileManager.default
    let working = (root as NSString).appendingPathComponent("working")
    try? files.createDirectory(atPath: working, withIntermediateDirectories: true)
    HarnessSetWorkingDirectory(working)
    let original = DicomDatabase(), other = DicomDatabase()
    original.incomingFolder = (root as NSString).appendingPathComponent("original")
    other.incomingFolder = (root as NSString).appendingPathComponent("other")
    let originalIncoming = original.incomingFolder, otherIncoming = other.incomingFolder
    for path in [originalIncoming, otherIncoming] { try? files.createDirectory(atPath: path, withIntermediateDirectories: true) }
    func stagingFolders() -> [String] {
        [originalIncoming, otherIncoming].flatMap { incoming in
            entries(incoming).filter { $0.hasPrefix(".horos-extract-") }.map { (incoming as NSString).appendingPathComponent($0) }
        }
    }
    let browser = BrowserController()
    browser.database = original
    browser.window = FakeWindow()
    let archives = ArchiveImport(browser: browser, preferences: UserDefaults.standard)
    let timer = Timer(timeInterval: 0.01, repeats: true) { _ in ticks += 1 }
    RunLoop.main.add(timer, forMode: .common)
    let before = Date.timeIntervalSinceReferenceDate
    archives.expandIntoIncomingFolder(zip); let first = lastThread()
    check(Date.timeIntervalSinceReferenceDate - before < 0.1, "Import blocked the main thread")
    browser.database = other
    finish(first)
    check(ticks > 0, "main loop did not respond while extraction ran")
    check(entries(originalIncoming).count == 1 && entries(otherIncoming).isEmpty, "switching database redirected extraction")
    let folder = (originalIncoming as NSString).appendingPathComponent(entries(originalIncoming)[0])
    let payload = (try? Data(contentsOf: URL(fileURLWithPath: (folder as NSString).appendingPathComponent("image.dcm")))) ?? Data()
    check(payload.count == 64 * 1024 * 1024 && payload.last == UInt8(ascii: "x"), "published incomplete data")
    let permissions = ((try? files.attributesOfItem(atPath: folder))?[.posixPermissions] as? Int) ?? 0
    check(permissions & 0o777 == 0o700, "staging lost private permissions")
    check(original.importRequests == 1 && other.importRequests == 0, "import resumed in another database")

    browser.database = original
    archives.expandIntoIncomingFolder(zip); let second = lastThread()
    archives.expandIntoIncomingFolder(zip); let third = lastThread()
    finish(second); finish(third)
    check(entries(originalIncoming).count == 3, "concurrent archives collided")

    // A disc being browsed is shown through an index that goes with it.
    let disc = DicomDatabase()
    disc.incomingFolder = (root as NSString).appendingPathComponent("disc"); disc.isReadOnly = true
    try? files.createDirectory(atPath: disc.incomingFolder, withIntermediateDirectories: true)
    DicomDatabase.active = other
    browser.database = disc
    archives.expandIntoIncomingFolder(zip); finish(lastThread())
    check(entries(disc.incomingFolder).isEmpty && disc.importRequests == 0, "an archive opened while a disc is browsed went into the index of the disc")
    check(entries(otherIncoming).count == 1 && other.importRequests == 1, "it did not go to the active local database")
    try? files.removeItem(atPath: (otherIncoming as NSString).appendingPathComponent(entries(otherIncoming)[0]))
    browser.database = original

    let oldErrors = errors, oldPrompts = prompts
    archives.expandIntoIncomingFolder(corrupt); finish(lastThread())
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    check(errors == oldErrors + 1 && prompts == oldPrompts, "corrupt ZIP requested a password instead of an error")
    check(entries(originalIncoming).count == 3 && stagingFolders().isEmpty, "partial corrupt extraction was published or left behind")

    // unzip warns and ends with 1, having extracted every entry: imported, no error, no password.
    archives.expandIntoIncomingFolder(warned); finish(lastThread())
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    check(errors == oldErrors + 1 && prompts == oldPrompts && entries(originalIncoming).count == 4,
          "an archive unzip only warned about was refused")
    let warnedFolder = entries(originalIncoming).map { (originalIncoming as NSString).appendingPathComponent($0) }
        .first { files.fileExists(atPath: ($0 as NSString).appendingPathComponent("abs/IMG1.dcm")) }
    check(warnedFolder != nil && files.fileExists(atPath: (warnedFolder! as NSString).appendingPathComponent("ok/IMG2.dcm")),
          "the warned archive was not published whole")

    // A wrong password leaves the encrypted entry out of a mixed archive, also with 1.
    answers = ["wrong", "secret"]
    archives.expandIntoIncomingFolder(encrypted); finish(lastThread())
    check(prompts == oldPrompts + 2 && entries(originalIncoming).count == 5, "password retry did not extract successfully")

    // ZIP's short password check can accept an incorrect password, then fail CRC.
    let promptsBeforeCRC = prompts
    answers = [arguments[5], "secret"]
    archives.expandIntoIncomingFolder(encrypted); finish(lastThread())
    check(prompts == promptsBeforeCRC + 2 && entries(originalIncoming).count == 6,
          "password producing a CRC error did not allow another attempt")

    answers = [nil]
    let promptBefore = prompts
    archives.expandIntoIncomingFolder(encrypted); let waiting = lastThread()
    pumpUntil { prompts > promptBefore }; waiting.cancel(); finish(waiting)
    check(entries(originalIncoming).count == 6 && stagingFolders().isEmpty, "cancelling a password request leaked staging or published data")

    archives.expandIntoIncomingFolder(zip); let running = lastThread()
    pumpUntil { stagingFolders().contains { files.fileExists(atPath: ($0 as NSString).appendingPathComponent("image.dcm")) } }
    running.cancel(); finish(running)
    check(entries(originalIncoming).count == 6 && stagingFolders().isEmpty, "cancelling unzip published partial data or left staging")

    // A Windows tool's archive, with \ between folders and an entry for the folder
    // itself: unzip puts the names right, warns and ends with 1. Imported, no error.
    let errorsBefore = errors
    archives.expandIntoIncomingFolder(backslashes); finish(lastThread())
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    let backslashFolder = entries(originalIncoming).map { (originalIncoming as NSString).appendingPathComponent($0) }
        .first { files.fileExists(atPath: ($0 as NSString).appendingPathComponent("ST_1/IM1.dcm")) }
    check(errors == errorsBefore && entries(originalIncoming).count == 7 && backslashFolder != nil
          && files.fileExists(atPath: (backslashFolder! as NSString).appendingPathComponent("ST_1/IM2.dcm")),
          "an archive with backslashes between folders and an entry for its folder was refused")

    // The same with one image listed twice: the second is written over the first,
    // so a file the archive lists is not there. Refused, and the alert says why.
    archives.expandIntoIncomingFolder(overwritten); finish(lastThread())
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    check(errors == errorsBefore + 1 && entries(originalIncoming).count == 7 && stagingFolders().isEmpty,
          "an archive with backslashes between folders was published with a file missing")
    check(lastError.hasSuffix("Not every file in the ZIP file could be extracted. (unzip: 1)"),
          "the refusal does not say that files are missing: \(lastError)")
    // The import, by its answer: what is no DICOM is refused, as with the factory settings.
    func published() -> Set<String> { Set(entries(originalIncoming).filter { $0.hasPrefix("unzip-") }) }
    /// Expands `name` with `preferences`; the end of its import is what the closure answered makes.
    @MainActor func expand(_ name: String, _ preferences: MemoryPreferences) -> () -> Void {
        let already = published()
        let archives = ArchiveImport(browser: browser, preferences: preferences)
        archives.expandIntoIncomingFolder((root as NSString).appendingPathComponent(name)); finish(lastThread())
        guard let added = published().subtracting(already).first else { check(false, "\(name) was not published"); return {} }
        let folder = (originalIncoming as NSString).appendingPathComponent(added)
        return {
            let paths = ImportedArchiveTracker.contents(of: folder).map { (folder as NSString).appendingPathComponent($0) }
            let isDICOM = { (path: String) in (path as NSString).lastPathComponent.hasPrefix("IM") }
            ImportedArchiveTracker.shared.refused(paths.filter { !isDICOM($0) })
            ImportedArchiveTracker.shared.accepted(paths.filter(isDICOM))
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }
    // The report and the photo are only in the archive: no offer, and they are named.
    let factory = MemoryPreferences()
    let mixed = expand("mixed.zip", factory)
    check(told.isEmpty, "the archive was settled before its import: \(told)")
    mixed()
    check(told.count == 1 && told[0].title == "The ZIP file was kept" && told[0].buttons.isEmpty
          && told[0].text == "These files of mixed.zip were not imported:\n\ndocs/foto.jpg\nlaudo.pdf" && trashed.isEmpty,
          "an archive with files the import refused was not kept with their names: \(told) \(trashed)")

    // A remembered deletion deletes neither that archive nor one with no DICOM.
    told = []
    let remembered = MemoryPreferences(["HideZIPSuppressionMessage": true, "deleteZIPfile": true])
    expand("mixed.zip", remembered)()
    expand("documents.zip", remembered)()
    check(told.map(\.title) == ["The ZIP file was kept", "The ZIP file was kept"] && told[1].text.hasSuffix("laudo.pdf") && trashed.isEmpty,
          "a remembered deletion took an archive with files the import refused: \(told) \(trashed)")

    // An archive the database has whole is offered, after its import; Return keeps it.
    for name in ["dicom.zip", "cd.zip"] {
        told = []; trashed = []; pressed = nil
        let asked = MemoryPreferences()
        let imported = expand(name, asked)
        check(told.isEmpty, "\(name) was offered for deletion before its import")
        imported()
        check(told.count == 1 && told[0].title == "Delete ZIP file" && told[0].text.contains(name) && told[0].buttons == ["No", "Yes"] && trashed.isEmpty,
              "\(name): the offer is not made with No as its default: \(told) \(trashed)")
        pressed = "Yes"
        expand(name, asked)()
        check(told.count == 2 && trashed == [name], "\(name): Yes did not move the archive to the Trash: \(told) \(trashed)")
        // Remembered, without a question.
        expand(name, MemoryPreferences(["HideZIPSuppressionMessage": true, "deleteZIPfile": true]))()
        check(told.count == 2 && trashed == [name, name], "\(name): the remembered answer was not followed: \(told) \(trashed)")
        // A volume without a Trash keeps the archive, and the user knows.
        trashFails = true
        expand(name, MemoryPreferences(["HideZIPSuppressionMessage": true, "deleteZIPfile": true]))()
        trashFails = false
        check(told.count == 3 && told[2].title == "The ZIP file was kept" && trashed.count == 2, "\(name): an archive that stays is not told of: \(told)")
    }

    for file in [zip, encrypted, corrupt, warned, backslashes, overwritten] { check(files.fileExists(atPath: file), "source archive deleted") }
    timer.invalidate()
    print("PASS: Activity returns immediately; main loop, pinned database, concurrent jobs, private complete files, corrupt ZIP, archive with warnings, archive with backslashes between folders, password retry and both cancellation paths work; the archive is offered for deletion only after the import took all of it")
}
'''.replace('ACTIVITY', activity + choice).replace('EXTRACTION', extraction)

with tempfile.TemporaryDirectory(prefix='horos-archive-activity-') as temporary:
    folder = Path(temporary)
    with zipfile.ZipFile(folder/'input.zip', 'w', compression=zipfile.ZIP_DEFLATED) as zipped:
        zipped.writestr('image.dcm', b'x'*(64*1024*1024))
    (folder/'image.dcm').write_bytes(b'encrypted synthetic DICOM')
    (folder/'plain.dcm').write_bytes(b'plain synthetic DICOM')
    subprocess.run(['/usr/bin/zip','-q',str(folder/'encrypted.zip'),'plain.dcm'],cwd=folder,check=True)
    subprocess.run(['/usr/bin/zip','-q','-P','secret',str(folder/'encrypted.zip'),'image.dcm'],cwd=folder,check=True)
    # Find an incorrect password accepted by ZIP's one-byte header check.
    # Use the real archive reader to select it, then confirm unzip reports 2.
    crc_password = None
    with zipfile.ZipFile(folder/'encrypted.zip') as zipped:
        for attempt in range(8192):
            candidate = f'incorrect-{attempt}'
            try:
                zipped.read('image.dcm', pwd=candidate.encode())
            except zipfile.BadZipFile:
                probe = subprocess.run(['/usr/bin/unzip','-qq','-o','-P',candidate,
                                        str(folder/'encrypted.zip'),'-d',str(folder/'probe')],
                                       stdin=subprocess.DEVNULL, capture_output=True)
                if probe.returncode == 2:
                    crc_password = candidate
                    break
            except RuntimeError:
                pass
    assert crc_password is not None, 'could not reproduce incorrect-password CRC status'
    with zipfile.ZipFile(folder/'corrupt.zip','w') as zipped:
        zipped.writestr('valid.dcm',b'valid synthetic DICOM')
        zipped.writestr('broken.dcm',b'CRC must fail')
    with zipfile.ZipFile(folder/'corrupt.zip') as zipped:
        info=zipped.getinfo('broken.dcm')
        offset=info.header_offset+30+len(info.filename.encode())+len(info.extra)
    damaged=bytearray((folder/'corrupt.zip').read_bytes());damaged[offset]^=1
    (folder/'corrupt.zip').write_bytes(damaged)
    # An entry under an absolute path and bytes before the archive: unzip warns
    # about both, extracts everything and ends with 1.
    with zipfile.ZipFile(folder/'absolute.zip','w') as zipped:
        zipped.writestr('/abs/IMG1.dcm',b'first synthetic DICOM')
        zipped.writestr('ok/IMG2.dcm',b'second synthetic DICOM')
    (folder/'warned.zip').write_bytes(b'preamble'+(folder/'absolute.zip').read_bytes())
    # Entries a Windows tool wrote: made on a FAT system (0), with \ between
    # folders and the folder as an entry of its own. unzip warns that the archive
    # "appears to use backslashes as path separators" and ends with 1 on both; the
    # second lists one image twice, so one file fewer comes out than it lists.
    images = [('ST_1\\IM1.dcm', b'first synthetic DICOM'), ('ST_1\\IM2.dcm', b'second synthetic DICOM')]
    for name, repeated in (('backslashes.zip', []), ('overwritten.zip', [('ST_1\\IM2.dcm', b'third synthetic DICOM')])):
        with warnings.catch_warnings():
            warnings.simplefilter('ignore', UserWarning)  # zipfile tells of the name written twice
            with zipfile.ZipFile(folder/name, 'w') as zipped:
                for entry, content in [('ST_1\\', b'')] + images + repeated:
                    info = zipfile.ZipInfo(entry)
                    info.create_system, info.external_attr = 0, 0x20 if content else 0x10
                    zipped.writestr(info, content)
    # What the database takes of an archive decides whether it is offered for deletion.
    for name, contents in (('mixed.zip', ('IM1', 'laudo.pdf', 'docs/foto.jpg')), ('documents.zip', ('laudo.pdf',)), ('dicom.zip', ('IM1', 'IM2')),
                           ('cd.zip', ('DICOMDIR', 'ST/IM1', '.DS_Store', '__MACOSX/ST/._IM1'))):
        with zipfile.ZipFile(folder/name, 'w') as zipped:
            for entry in contents:
                zipped.writestr(entry, b'synthetic ' + entry.encode())
    (folder/'Harness.h').write_text(header)
    (folder/'native.m').write_text(native)
    (folder/'main.swift').write_text(driver)
    sources = root/'Horos/Sources'
    for command in (['xcrun','clang','-c','-fblocks','-I',str(folder),'-I',str(sources),str(folder/'native.m'),'-o',str(folder/'native.o')],
                    ['xcrun','clang','-c','-fobjc-arc','-I',str(sources),str(sources/'HorosObjCException.m'),'-o',str(folder/'exception.o')],
                    ['xcrun','swiftc','-swift-version','6','-import-objc-header',str(folder/'Harness.h'),'-Xcc','-I','-Xcc',str(sources),
                     *isix_modules.module_flags('IsiXDatabase', folder/'modules'),
                     str(sources/'ArchiveImportLedger.swift'),
                     str(sources/'BrowserController+DatabaseSupport.swift'),str(sources/'HorosObjCException+Guards.swift'),
                     str(sources/'MainActorCallbacks.swift'),
                     str(sources/'ActivityThread.swift'),str(folder/'main.swift'),
                     str(folder/'native.o'),str(folder/'exception.o'),'-framework','AppKit','-o',str(folder/'check')],
                    [str(folder/'check'),str(folder),str(folder/'input.zip'),str(folder/'encrypted.zip'),str(folder/'corrupt.zip'),crc_password,
                     str(folder/'warned.zip'),str(folder/'backslashes.zip'),str(folder/'overwritten.zip')]):
        result=subprocess.run(command,capture_output=True,text=True,timeout=300)
        if result.returncode:
            print(result.stdout);print(result.stderr);raise SystemExit(result.returncode)
        if result.stdout:print(result.stdout.strip())
