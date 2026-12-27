#!/usr/bin/env python3
"""Drive the real alert bridge without presenting UI; preserve 1/0/-1 and button order."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
annotations_source = (root / "Preference Panes/OSICustomImageAnnotations/OSICustomImageAnnotations+CAPI.m").read_text()
annotations_bridges = annotations_source[annotations_source.index("NSInteger CIARunAlertPanel("):]
program = r'''
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import "HorosAlertPanel.h"
#include <assert.h>
ANNOTATIONS_BRIDGES
static void check(BOOL value) { if (!value) abort(); }
static NSModalResponse answer;
static NSArray *titles;
static NSAlertStyle style;
static int invocations;
static BOOL deferred;
static void (^pending)(NSModalResponse);
static void inspect(NSAlert *alert) {
    [titles release];
    titles = [[alert.buttons valueForKey:@"title"] copy];
    style = alert.alertStyle;
    check([alert.messageText isEqual:@"Title"]);
    check([alert.informativeText isEqual:@"100% literal %@"]);
    invocations++;
}
// The selected position comes from the driver; AppKit returns the actual
// configured NSButton.tag, not a synthetic NSAlertFirstButtonReturn + position.
static NSModalResponse buttonResponse(NSAlert *alert, NSModalResponse selection) {
    NSInteger index = selection - NSAlertFirstButtonReturn;
    if (index < 0 || index >= (NSInteger)alert.buttons.count) return selection;
    NSButton *button = alert.buttons[index];
    NSInteger expected = [button.title isEqual:@"Other"] ? NSAlertThirdButtonReturn
        : [button.title isEqual:@"Cancel"] ? NSAlertSecondButtonReturn : NSAlertFirstButtonReturn;
    if (button.tag != expected) fprintf(stderr, "SDK button tag %ld, expected %ld\n", (long)button.tag, (long)expected);
    check(button.tag == expected);
    return button.tag;
}
static NSModalResponse run(NSAlert *alert, SEL selector) { inspect(alert); return buttonResponse(alert, answer); }
static void begin(NSAlert *alert, SEL selector, NSWindow *window, void (^completion)(NSModalResponse)) {
    inspect(alert);
    if (deferred) pending = [^(NSModalResponse selection) { completion(buttonResponse(alert, selection)); } copy];
    else completion(buttonResponse(alert, answer));
}
int main(void) { @autoreleasepool {
    method_setImplementation(class_getInstanceMethod(NSAlert.class, @selector(runModal)), (IMP)run);
    method_setImplementation(class_getInstanceMethod(NSAlert.class, @selector(beginSheetModalForWindow:completionHandler:)), (IMP)begin);
    check(HorosAlertPanel.defaultResponse == 1 && HorosAlertPanel.alternateResponse == 0 && HorosAlertPanel.otherResponse == -1);
    for (int index = 0; index < 3; index++) {
        answer = NSAlertFirstButtonReturn + index;
        NSInteger result = [HorosAlertPanel runWithTitle:@"Title" message:@"100% literal %@" defaultButton:@"Confirm" alternateButton:@"Cancel" otherButton:@"Other"];
        check(result == (NSInteger[]){1,0,-1}[index]);
        check([titles isEqual:@[@"Confirm", @"Cancel", @"Other"]]);
        check(style == NSAlertStyleWarning);
        check(CIARunAlertPanel(@"Title", @"100% literal %@", @"Confirm", @"Cancel", @"Other") == (NSInteger[]){1,0,-1}[index]);
        check(style == NSAlertStyleWarning && [titles isEqual:@[@"Confirm", @"Cancel", @"Other"]]);
        check(CIARunInformationalAlertPanel(@"Title", @"100% literal %@", @"Confirm", @"Cancel", @"Other") == (NSInteger[]){1,0,-1}[index]);
        check(style == NSAlertStyleInformational && [titles isEqual:@[@"Confirm", @"Cancel", @"Other"]]);
        __block int callbacks = 0;
        [HorosAlertPanel beginWithTitle:@"Title" message:@"100% literal %@" defaultButton:@"Confirm" alternateButton:@"Cancel" otherButton:@"Other" modalForWindow:(NSWindow *)@"unused" completionHandler:^(NSInteger response) {
            callbacks++; check(response == (NSInteger[]){1,0,-1}[index]);
        }];
        check(callbacks == 1);
    }
    answer = NSAlertSecondButtonReturn;
    check([HorosAlertPanel runInformationalWithTitle:@"Title" message:@"100% literal %@" defaultButton:@"Confirm" alternateButton:nil otherButton:@"Other"] == -1);
    check([titles isEqual:@[@"Confirm", @"Other"]] && style == NSAlertStyleInformational);
    answer = NSModalResponseAbort;
    check([HorosAlertPanel runCriticalWithTitle:@"Title" message:@"100% literal %@" defaultButton:nil alternateButton:nil otherButton:nil] == 0);
    check(titles.count == 1 && style == NSAlertStyleCritical);
    __block int delayedCallbacks = 0;
    deferred = YES;
    @autoreleasepool {
        [HorosAlertPanel beginWithTitle:@"Title" message:@"100% literal %@" defaultButton:@"Confirm" alternateButton:@"Cancel" otherButton:nil modalForWindow:(NSWindow *)@"unused" completionHandler:^(NSInteger response) {
            delayedCallbacks++; check(response == HorosAlertAlternateResponse);
        }];
    }
    check(delayedCallbacks == 0);
    pending(NSAlertSecondButtonReturn);
    [pending release]; pending = nil;
    check(delayedCallbacks == 1);
    deferred = NO;
    [HorosAlertPanel beginWithTitle:@"Title" message:@"100% literal %@" defaultButton:@"Confirm" alternateButton:nil otherButton:nil modalForWindow:(NSWindow *)@"unused" completionHandler:nil];
    check(invocations == 16);
    answer = NSAlertFirstButtonReturn;
    check(HorosRunAlertPanel(@"Title", @"%ld%% %@ %%@", @"Confirm", @"Cancel", @"Other", (long)100, @"literal") == 1);
    check(style == NSAlertStyleWarning && [titles isEqual:@[@"Confirm", @"Cancel", @"Other"]]);
    answer = NSAlertSecondButtonReturn;
    check(HorosRunInformationalAlertPanel(@"Title", @"%@", @"Confirm", nil, @"Other", @"100% literal %@") == -1);
    check(style == NSAlertStyleInformational);
    check(HorosRunCriticalAlertPanel(@"Title", @"%@", @"Confirm", @"Cancel", @"Other", @"100% literal %@") == 0);
    check(style == NSAlertStyleCritical);
    answer = NSModalResponseAbort;
    check(HorosRunAlertPanel(@"Title", @"%@", nil, nil, nil, @"100% literal %@") == 0);
    check(invocations == 20);
    puts("PASS: button order, styles, literal messages, historical responses, abort and one deferred sheet completion after pool drain");
} }
'''
# The SQL rebuild is DatabaseMaintenance, in BrowserController+DatabaseMaintenance.swift:
# -rebuildSQLFile: forwards to its askSQLRebuild(), which reads the browser's
# database and window and starts the rebuild with startSQLRebuild().
maintenance = (root / 'Horos/Sources/BrowserController+DatabaseMaintenance.swift').read_text()
def swift_method(signature):
    start = maintenance.index(signature)
    opening = maintenance.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += {'{': 1, '}': -1}.get(maintenance[end], 0)
        end += 1
    return maintenance[start:end]

# What -shouldTerminate: asks is BrowserQuitAgreement.swift; it runs against
# peers with the real alert bridge (HorosAlertPanel.m).
def window_method(file, signature):
    source = (root / 'Horos/Sources' / file).read_text()
    start = source.index(signature)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += {'{': 1, '}': -1}.get(source[end], 0)
        end += 1
    return source[start:end]

browser_program = r'''
import AppKit
import ObjectiveC
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); exit(1) } }
nonisolated(unsafe) var answer = NSApplication.ModalResponse.alertFirstButtonReturn
nonisolated(unsafe) var threadCount = 0
nonisolated(unsafe) var drainDuringAlert = false
nonisolated(unsafe) var modalCalls = 0
nonisolated(unsafe) weak var lastFrame: NSView?
let run: @convention(block) (NSAlert) -> NSApplication.ModalResponse = { alert in
    modalCalls += 1
    MainActor.assumeIsolated {
        check(alert.messageText == "Background Operations", "title")
        check(alert.informativeText.contains("will be cancelled"), "message")
        check(alert.buttons.map { $0.title } == ["Cancel", "Quit"], "buttons")
        lastFrame = alert.window.contentView?.superview
        check(lastFrame != nil, "missing alert frame")
        // Model a temporary AppKit reference held until the current pool drains.
        _ = Unmanaged.passRetained(alert).autorelease()
    }
    if drainDuringAlert { threadCount = 0 }
    return answer
}
method_setImplementation(class_getInstanceMethod(NSAlert.self, #selector(NSAlert.runModal))!, imp_implementationWithBlock(run))
final class NSFullScreenWindow: NSWindow {}
final class DatabasePeer: NSObject {
    var saves = 0
    func save(_ error: Any?) -> Bool { saves += 1; return true }
}
@MainActor enum ViewerController {
    static var closures = 0
    static func closeAllWindows() { closures += 1 }
    struct Registry { let displayedViewers = [1, 2] }
    static let viewerRegistry = Registry()
}
/// The ROIs drawn on images that no file has: whether they may go is the user's answer.
@MainActor enum ViewerUnstoredROIs {
    static var allows = true, asked = 0
    static func allowsLeaving(_ viewers: [Int]) -> Bool { asked += viewers.count; return allows }
}
final class ThreadsManager: NSObject {
    nonisolated(unsafe) static let manager = ThreadsManager()
    static func `default`() -> ThreadsManager? { manager }
    func threadsCount() -> Int { threadCount }
}
enum SendController { static func sendControllerObjects() -> Int { 0 } }
// No rebuild of the index is under way here; test-sql-rebuild-direct-writer.py
// covers the wait for one.
enum DatabaseModelUpgrade { @MainActor static let copying: Set<String> = [] }
enum DatabaseRebuildService { @MainActor static func waitForRebuildsBeforeQuitting() -> Bool { true } }
// No report editor is open: test-quit-report-drafts.py covers their drafts.
enum UnsavedDrafts { @MainActor static func allowQuit(asking: Bool) -> Bool { true } }
// The databases of the rows of other local databases are saved with the one
// shown: test-federated-row-edit-and-quit-saves.py reads which. Counted here.
nonisolated(unsafe) var originSaves: [(rows: Int, shownSavedFirst: Bool)] = []
nonisolated(unsafe) var openSaves: [Int] = []
enum FederatedStudySearch {
    @MainActor static func saveOrigins(of rows: [Any], besides shown: DatabasePeer?) {
        originSaves.append((rows.count, (shown?.saves ?? 0) == originSaves.count + 1))
    }
    // After those of the rows, the open databases no row is of.
    @MainActor static func saveOpenDatabases(besides shown: DatabasePeer?) {
        openSaves.append(originSaves.count)
    }
}
/// The annotations made on discs being browsed: whether the quit goes on is the user's answer.
@MainActor final class SourceListPeer {
    final class Annotations { var allows = true, asked = 0, goesOn = false; func allowsQuit(goesOn: Bool) -> Bool { asked += 1; self.goesOn = goesOn; return allows } }
    let discAnnotations = Annotations()
}
/// The reports of the browser, which keep copies for the next launch while a quit lets the database go.
@MainActor final class ReportsPeer { var isLeavingToQuit = false }
/// The files being deleted from the disk: a move of the database waits for them, with the database still there.
@MainActor final class TransferPeer { final class Queue { var waits = 0; func waitForBatch() { waits += 1 } }; let deleteQueue = Queue() }
@MainActor final class BrowserPeer: NSObject {
    let transferState = TransferPeer()
    let reports = ReportsPeer()
    let sourceList = SourceListPeer()
    /// Whether each time the database went it was for a quit.
    var leftToQuit = true
    var horos_databaseIvar: DatabasePeer?
    var horos_outlineViewArray: [Any]? = ["shown", "of another database"]
    var horos_originalOutlineViewArray: [Any]? = ["set aside by a filter"]
    var detached = 0
    var database: DatabasePeer? {
        get { horos_databaseIvar }
        set { horos_databaseIvar = newValue; if newValue == nil { detached += 1; leftToQuit = leftToQuit && reports.isLeavingToQuit } }
    }
    CALLBACK
}
typealias BrowserController = BrowserPeer
METHOD
@MainActor final class LifecyclePeer {
    let browser: BrowserController
    init(_ browser: BrowserController) { self.browser = browser }
    func agree() -> Bool {
        let agrees: (Bool) -> Bool = AGREEMENT
        return agrees(true)
    }
}
MainActor.assumeIsolated {
    _ = NSApplication.shared
    let database = DatabasePeer()
    let browser = BrowserPeer()
    for scenario in 0..<6 {
        browser.database = database
        threadCount = scenario == 2 ? 0 : 2
        drainDuringAlert = scenario == 3 || scenario == 4
        // The timer requests Quit when the operations finish. Cancel remains
        // a refusal even if the last operation ends as the button is clicked.
        answer = scenario == 5 ? .abort : ([1, 3].contains(scenario) ? .alertSecondButtonReturn : .alertFirstButtonReturn)
        let shouldQuit = [1, 2, 3].contains(scenario)
        let before = browser.detached, calls = modalCalls
        let result = BrowserQuitAgreement(browser: browser).given(asking: true)
        check(result == shouldQuit, "result for response scenario \(scenario)")
        check(browser.detached == before + (shouldQuit ? 1 : 0), "detached")
        check(ViewerController.closures == browser.detached, "cancel closed the viewers")
        check(database.saves == browser.detached, "cancel saved the database")
        check(browser.transferState.deleteQueue.waits == browser.detached, "the database is let go for a move while its files are deleted, or a refusal waits for them")
        check(modalCalls == calls + (scenario != 2 ? 1 : 0), "asked")
        check(browser.leftToQuit && !browser.reports.isLeavingToQuit, "the reports are not told, while the database goes only, that it is for a quit")
    }
    // The end of the session puts no question: the operations are given up,
    // as the Quit button answers, whatever the alert would have been told.
    browser.database = database
    threadCount = 2
    drainDuringAlert = false
    answer = .alertFirstButtonReturn
    let before = browser.detached, calls = modalCalls
    check(BrowserQuitAgreement(browser: browser).given(asking: false), "result without asking")
    check(browser.detached == before + 1, "detached without asking")
    check(modalCalls == calls, "asked at the end of the session")
    check(database.saves == 4 && ViewerController.closures == 4, "saved and closed")
    check(browser.sourceList.discAnnotations.asked == 6, "the annotations made on discs are asked about at each quit, but the end of the session")
    browser.sourceList.discAnnotations.allows = false
    check(!BrowserQuitAgreement(browser: browser).given(asking: true) && modalCalls == calls && database.saves == 4, "a quit goes on while annotations of a disc are copied")
    check(!browser.sourceList.discAnnotations.goesOn, "a move of the database, or an update, quits by itself once a disc was copied")
    browser.sourceList.discAnnotations.allows = true
    // Each time, after the database shown: the rows listed and those a filter set aside.
    check(originSaves.count == 4 && originSaves.allSatisfy { $0.rows == 3 && $0.shownSavedFirst }, "databases of the rows saved")
    check(openSaves == [1, 2, 3, 4], "the other open databases saved, each time after those of the rows")
    let closed = ViewerController.closures, askedOf = ViewerUnstoredROIs.asked
    ViewerUnstoredROIs.allows = false
    threadCount = 0
    check(!BrowserQuitAgreement(browser: browser).given(asking: true) && ViewerController.closures == closed && ViewerUnstoredROIs.asked == askedOf + 2,
          "a quit takes the ROIs the user keeps, or asks about them more than once")
    check(BrowserQuitAgreement(browser: browser).allowsQuit(asking: false) && ViewerUnstoredROIs.asked == askedOf + 2, "the end of the session asks about ROIs")
    ViewerUnstoredROIs.allows = true
    // Before the database window exists there is nothing to ask, close or save.
    let asked = modalCalls
    check(BrowserQuitAgreement(browser: nil).given(asking: true), "result with no database window")
    check(BrowserQuitAgreement(browser: nil).given(asking: false), "result with no database window, not asking")
    check(modalCalls == asked && database.saves == 4 && originSaves.count == 4 && openSaves.count == 4, "asked or saved with no database window")
    // On a regular quit the import can still time out after the agreement.
    browser.database = database
    threadCount = 1
    answer = .alertSecondButtonReturn
    let regular = BrowserQuitAgreement(browser: browser)
    let lifecycle = LifecyclePeer(browser)
    autoreleasepool {
        check(lifecycle.agree(), "regular quit refused after agreement")
        check(browser.sourceList.discAnnotations.goesOn, "a regular quit does not go on once a disc was copied")
        check(lastFrame == nil, "background alert frame still alive entering the termination loop")
    }
    check(browser.database === database && database.saves == 4 && ViewerController.closures == 4, "timed-out quit would lose the viewer or database")
    threadCount = 0
    regular.closeViewersAndDetachDatabase()
    check(browser.database == nil && ViewerController.closures == 5 && database.saves == 5, "drained quit did not close and save once")
    check(originSaves.count == 5 && openSaves.last == 5, "drained quit did not save the other databases")
    // Exercise the real callback without showing a window or stopping a
    // modal session belonging to another alert.
    let window = NSAlert().window
    let nested = NSAlert().window
    let timer = Timer(timeInterval: 1, target: browser, selector: #selector(BrowserPeer.shouldTerminateCallback(_:)),
                      userInfo: ObjectIdentifier(window), repeats: true)
    defer { timer.invalidate() }
    var current: NSWindow? = nested
    var responses: [Int] = []
    let modal: @convention(block) (NSApplication) -> NSWindow? = { _ in current }
    let stop: @convention(block) (NSApplication, Int) -> Void = { _, code in responses.append(code) }
    let modalMethod = class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.modalWindow))!
    let stopMethod = class_getInstanceMethod(NSApplication.self, #selector(NSApplication.stopModal(withCode:)))!
    let oldModal = method_setImplementation(modalMethod, imp_implementationWithBlock(modal))
    let oldStop = method_setImplementation(stopMethod, imp_implementationWithBlock(stop))
    defer {
        method_setImplementation(modalMethod, oldModal)
        method_setImplementation(stopMethod, oldStop)
    }
    browser.shouldTerminateCallback(timer)
    current = nil
    browser.shouldTerminateCallback(timer)
    current = window
    threadCount = 1
    browser.shouldTerminateCallback(timer)
    check(responses.isEmpty, "stopped an unrelated modal session or stopped while busy")
    threadCount = 0
    browser.shouldTerminateCallback(timer)
    check(responses == [NSApplication.ModalResponse.alertSecondButtonReturn.rawValue], "did not end the quit panel")
    print("PASS: Browser Cancel, Quit, abort, completed work, nested panel and end-of-session guards")
}
'''.replace('CALLBACK', window_method('BrowserController+Window.swift', '@objc(shouldTerminateCallback:)')).replace(
    'METHOD', window_method('BrowserQuitAgreement.swift', '@MainActor struct BrowserQuitAgreement')).replace(
    'AGREEMENT', window_method('ApplicationLifecycle.swift', 'agrees: { [unowned self] asking in').removeprefix('agrees: '))

# The rebuild runs in Swift against peers; an Objective-C trampoline catches
# the exception a refused rebuild raises, which Swift cannot.
catch_header = r'''
#import <Foundation/Foundation.h>
NSString *_Nullable CatchException(void (NS_NOESCAPE ^_Nonnull block)(void));
'''
catch_source = r'''
#import "Catch.h"
NSString *CatchException(void (NS_NOESCAPE ^block)(void)) {
    @try { block(); } @catch (NSException *error) { return error.name; }
    return nil;
}
'''
rebuild_program = r'''
import AppKit
import ObjectiveC
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); exit(1) } }
nonisolated(unsafe) var completion: ((NSApplication.ModalResponse) -> Void)?
nonisolated(unsafe) var sheets = 0, modals = 0
nonisolated(unsafe) var answer = NSApplication.ModalResponse.alertFirstButtonReturn
@MainActor func inspect(_ alert: NSAlert) {
    check(alert.alertStyle == .informational, "style")
    check(alert.informativeText.contains("SQL index"), "message")
    check(alert.buttons.map { $0.title } == ["OK", "Cancel"], "buttons")
}
let begin: @convention(block) (NSAlert, NSWindow?, ((NSApplication.ModalResponse) -> Void)?) -> Void = { alert, window, handler in
    MainActor.assumeIsolated { inspect(alert) }; check(window != nil, "a sheet on no window"); sheets += 1; completion = handler
}
let run: @convention(block) (NSAlert) -> NSApplication.ModalResponse = { alert in
    MainActor.assumeIsolated { inspect(alert) }; modals += 1; return answer
}
method_setImplementation(class_getInstanceMethod(NSAlert.self, #selector(NSAlert.beginSheetModal(for:completionHandler:)))!,
                         imp_implementationWithBlock(begin))
method_setImplementation(class_getInstanceMethod(NSAlert.self, #selector(NSAlert.runModal))!, imp_implementationWithBlock(run))

struct RebuildingPeer {
    let rebuildAllowed: Bool
}
final class DatabasePeer: NSObject {
    var allowed = true
    var rebuilding: RebuildingPeer { RebuildingPeer(rebuildAllowed: allowed) }
}
@MainActor final class BrowserPeer: NSObject {
    var database: DatabasePeer?
    var window: NSWindow?
    var rebuilds = 0
    func startSQLRebuild() -> Thread! { rebuilds += 1; return nil }
}
extension BrowserPeer {
METHOD
}
MainActor.assumeIsolated {
    _ = NSApplication.shared
    let database = DatabasePeer()
    let browser = BrowserPeer()
    browser.database = database
    browser.window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    for response in [NSApplication.ModalResponse.alertFirstButtonReturn, .alertSecondButtonReturn, .alertThirdButtonReturn] {
        let before = browser.rebuilds
        browser.askSQLRebuild()
        check(browser.rebuilds == before && completion != nil, "the rebuild did not wait for the answer")
        completion?(response); completion = nil
        check(browser.rebuilds == before + (response == .alertFirstButtonReturn ? 1 : 0), "only OK rebuilds")
    }
    check(sheets == 3 && modals == 0, "the question is a sheet on the browser window")
    // No window: asked app-modally, as AppKit does for a sheet on no window.
    browser.window = nil
    answer = .alertSecondButtonReturn
    browser.askSQLRebuild()
    answer = .alertFirstButtonReturn
    browser.askSQLRebuild()
    check(modals == 2 && browser.rebuilds == 2, "without a window the answer is still asked for and kept")
    database.allowed = false
    let before = sheets + modals
    let raised = CatchException { browser.askSQLRebuild() }
    check(raised == NSExceptionName.genericException.rawValue && sheets + modals == before, "a refused rebuild asks or does not raise")
    print("PASS: actual Browser rebuild OK-only/deferred/no-window/refusal")
}
'''.replace('METHOD', swift_method('    func askSQLRebuild('))

with tempfile.TemporaryDirectory(prefix='horos-alert-responses-') as folder:
    path = Path(folder)
    (path / 'main.m').write_text(program.replace('ANNOTATIONS_BRIDGES', annotations_bridges))
    subprocess.run(['xcrun', 'clang', '-fblocks', '-Werror', '-Wdeprecated-declarations', '-I', str(root / 'Horos/Sources'), str(path / 'main.m'), str(root / 'Horos/Sources/HorosAlertPanel.m'), '-framework', 'AppKit', '-o', str(path / 'test')], check=True)
    subprocess.run([str(path / 'test')], check=True)

    (path / 'browser.swift').write_text(browser_program)
    subprocess.run(['xcrun', 'clang', '-c', '-fblocks', '-I', str(root / 'Horos/Sources'), str(root / 'Horos/Sources/HorosAlertPanel.m'), '-o', str(path / 'HorosAlertPanel.o')], check=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-import-objc-header', str(root / 'Horos/Sources/HorosAlertPanel.h'), str(path / 'browser.swift'),
                    str(path / 'HorosAlertPanel.o'), '-o', str(path / 'browser')], check=True)
    subprocess.run([str(path / 'browser')], check=True)

    (path / 'Catch.h').write_text(catch_header)
    (path / 'Catch.m').write_text(catch_source)
    (path / 'rebuild.swift').write_text(rebuild_program)
    subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', '-I', str(path), str(path / 'Catch.m'), '-o', str(path / 'Catch.o')], check=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-import-objc-header', str(path / 'Catch.h'), str(path / 'rebuild.swift'),
                    str(path / 'Catch.o'), '-o', str(path / 'rebuild')], check=True)
    subprocess.run([str(path / 'rebuild')], check=True)
