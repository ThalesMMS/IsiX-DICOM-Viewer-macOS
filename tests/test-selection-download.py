#!/usr/bin/env python3
"""The files of a selection in a shared database are downloaded whatever fails.

The two readers of the browser's selection, of the list and of the thumbnails,
fetched the files in a loop of their own under an exception guard. A file that
did not come raised an exception, which went through the loop: the
«Downloading files...» window stayed on screen with its modal session open, so
that no other window answered, and the part of the list made so far was
remembered as the files of the selection. A cancelled download was remembered
too, as a selection without files.

SelectionDownload.swift is compiled with the two readers, taken from
BrowserController, against a progress window that opens a real modal session at
its first step, as Wait does, and a source of files that raises, answers nothing
or stops answering at a given image:
- the window is closed and no modal window is left, from the first image, from
  a second batch and after a cancellation, in the list and in the thumbnails;
- the other files are still fetched, and stay in step with their images; the
  frames of a missing file ask for it once and count it once;
- once the server no longer answers, only the files already here are taken;
- the person is told how many files are missing, and nothing after a
  cancellation or a whole download;
- the list answers a whole download again without another one, and downloads
  again after one that was cancelled or incomplete;
- the study selected, which a menu asks for as it opens, is that of the last
  thumbnail, else of the last row of the list, and nothing is downloaded for it;
- images of a shared database dropped on a DICOM node are downloaded the same
  way before the send window opens on that node, without those that are missing,
  and it does not open after a cancellation; those of a local one go at once.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]
SOURCES = root / 'Horos/Sources'


def member(name, signature):
    """A member of a BrowserController file from `signature` through its closing brace."""
    text = (SOURCES / name).read_text(encoding='utf-8')
    start = text.index(signature)
    depth, at = 0, text.index('{', start)
    while True:
        depth += {'{': 1, '}': -1}.get(text[at], 0)
        at += 1
        if depth == 0:
            return text[start:at]


LIST = member('BrowserController+SelectionFiles.swift',
              'func files(forDatabaseOutlineSelection correspondingManagedObjects: NSMutableArray!, treeObjects')
THUMBNAILS = member('BrowserController+SplitView.swift',
                    'func files(forDatabaseMatrixSelection correspondingManagedObjects: NSMutableArray!, onlyImages: Bool)')
STUDY = member('BrowserController+Autorouting.swift', 'func selectedStudy() -> DicomStudy! {')
JOB = (SOURCES / 'SourceCopyJob.swift').read_text(encoding='utf-8')
DESTINATION = JOB[JOB.index('    @MainActor\n    private static func sendDestination(of node:'):JOB.index('    /// Copies `images`, all of `database`, which')].replace('private static ', '', 1)
TO_NODE = JOB[JOB.index('        case .toNode:\n            //') + len('        case .toNode:\n'):JOB.index('        case .localToLocal:\n            // The destination')]

STANDINS = r'''
import AppKit
import CoreData

/// The progress window: a modal session from the first step, as the application's.
@MainActor final class Wait {
    static var closed = 0, cancelsAt: Int?
    private let window = NSWindow(contentRect: NSMakeRect(0, 0, 40, 40), styleMask: [.titled], backing: .buffered, defer: true)
    private var session: NSApplication.ModalSession?, steps = 0, isAborted = false
    init!(string: String!) { window.isReleasedWhenClosed = false }
    func showWindow(_ sender: Any?) {}
    func setCancel(_ cancels: Bool) {}
    func progress() -> NSProgressIndicator! { nil }
    func aborted() -> Bool { isAborted }
    func increment(by delta: Double) {
        if session == nil { session = NSApp.beginModalSession(for: window) }
        steps += 1
        if steps == Self.cancelsAt { isAborted = true; NSApp.stopModal() }
    }
    func close() {
        Self.closed += 1
        window.orderOut(nil)
        if let session { NSApp.endModalSession(session) }
        session = nil
    }
}

@MainActor enum HorosAlertPanel {
    static var told: [String] = []
    static func runCritical(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        precondition(NSApp.modalWindow == nil, "the alert is under the progress window")
        told.append(message ?? "")
        return 1
    }
}

/// A row of a series: `file` is the number of its file, one per image but for the frames of a file.
final class Row: NSManagedObject {}
@MainActor var fileOf: [ObjectIdentifier: Int] = [:]
@MainActor var folder = ""

/// The database shown, and what its server does.
@MainActor final class DicomDatabase {
    var managedObjectContext: NSManagedObjectContext?
    var isShared = true
    func isLocal() -> Bool { !isShared }
    var missing: Set<Int> = [], raises: Set<Int> = [], stopsAt: Int?, asked: [Int] = [], answers = true
}

@MainActor struct ShownDatabaseFiles: SelectionFileSource {
    let database: DicomDatabase?
    private func number(_ image: Any) -> Int { fileOf[ObjectIdentifier(image as AnyObject)]! }
    func path(of image: Any) -> String? { folder + "/\(number(image)).dcm" }
    /// Fifty files a request, as the application asks for them.
    func file(of image: Any) -> String? {
        let database = database!, wanted = number(image), path = path(of: image)!
        if FileManager.default.fileExists(atPath: path) { return path }
        database.asked.append(wanted)
        if let stop = database.stopsAt, wanted >= stop { database.answers = false }
        if !database.answers || database.raises.contains(wanted) {
            NSException(name: .genericException, reason: "no file \(wanted)", userInfo: nil).raise()
        }
        for each in wanted ..< wanted + 50 where !database.missing.contains(each) && !database.raises.contains(each) {
            FileManager.default.createFile(atPath: folder + "/\(each).dcm", contents: Data([1]))
        }
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }
    func isAnswering() -> Bool {
        if !database!.answers { NSException(name: .genericException, reason: "not connected", userInfo: nil).raise() }
        return true
    }
}

@MainActor func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) { body() }
enum BrowserObjC { static func log(_ exception: NSException, stack: Bool, _ function: String) { print("raised in", function) } }
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) { print("raised in", function) }
func objcAdd(_ array: NSMutableArray, _ object: Any?) { array.add(object!) }
extension NSMutableArray { func removeDuplicatedObjects() {} }

/// The rows of the list, all given by its one selected row.
@MainActor enum SelectedRowImages {
    static func gather(_ rows: [NSManagedObject], images: NSMutableArray, tree: NSMutableSet, onlyImages: Bool, browser: BrowserController) {
        images.addObjects(from: browser.rows)
        tree.addObjects(from: browser.rows)
    }
}
@MainActor final class Outline { var selectedRow = 0, selectedRowIndexes = IndexSet(integer: 0); var items: [Any] = [NSObject()]; func item(atRow row: Int) -> Any? { items[row] } }
@MainActor final class Matrix { var selectedCells = [NSCell()] }
@objc final class SeriesRow: NSObject { @objc let type = "Series" }
@MainActor enum ViewerOpener { static func thumbnailRow(_ cell: NSCell, of array: [Any]?) -> Any? { array?.first } }

final class DicomStudy: NSObject {}
final class DicomSeries: NSObject { var study: DicomStudy?; init(_ study: DicomStudy) { self.study = study } }
final class DicomImage: NSObject { var series: DicomSeries?; init(_ study: DicomStudy) { series = DicomSeries(study) } }

@MainActor final class BrowserController {
    var database: DicomDatabase? = DicomDatabase()
    var rows: [Row] = []
    var horos_databaseOutline: Outline? = Outline(), horos_oMatrix: Matrix? = Matrix(), horos_matrixViewArray: [Any]?
    var horos_cachedFilesForDatabaseOutlineSelectionIndex: IndexSet?
    var horos_cachedFilesForDatabaseOutlineSelectionSelectedFiles: NSMutableArray?
    var horos_cachedFilesForDatabaseOutlineSelectionTreeObjects: NSMutableSet?
    var horos_cachedFilesForDatabaseOutlineSelectionCorrespondingObjects: NSMutableArray?
    func imagesArray(_ item: Any?, onlyImages: Bool) -> [Any]! { rows }

    @LIST@

    @THUMBNAILS@

    @STUDY@

    /// The images the send window opened with, and the node chosen then.
    var sent: [Any]?
    func selectServer(_ images: [Any]!) { sent = images }
}

/// What a drop on a DICOM node does.
struct Node { let propertyList: [String: String] }
/// A row of the Sources list; test-source-list-bonjour.py asks the node itself for its place among the destinations.
class DataNodeIdentifier { let title: String; init(title: String) { self.title = title }; var description: String! { title }; var location: String! { title } }
final class DicomNodeIdentifier: DataNodeIdentifier {
    let entered = false
    var aetitle: String! { title }
    func index(among servers: [[String: String]], alsoAt hosts: [String]) -> Int? { hosts == ["host of " + title] ? servers.lastIndex { $0["AETitle"] == title } : nil }
}
enum DICOMNodeService {
    static func dicomNodes(sendOnly: Bool, queryRetrieveOnly: Bool) -> [Node] { ["ONE", "TWO", "THREE"].map { Node(propertyList: ["AETitle": $0]) } }
    static func hosts(ofServiceNamed name: String) -> [String] { ["host of " + name] }
}
enum NetworkPreferences { case lastSendServer }
@MainActor final class Preferences { var chosen: Int?; func set(_ index: Int, for key: NetworkPreferences) { chosen = index } }
@MainActor func toNode(_ images: [Any], of database: DicomDatabase?, to destination: DataNodeIdentifier, from browser: BrowserController, preferences: Preferences) -> Bool {
@NODE@
}
@DESTINATION@
'''

MAIN = r'''
import AppKit
import CoreData

@MainActor func run() {
    _ = NSApplication.shared
    let entity = NSEntityDescription(), type = NSAttributeDescription()
    (type.name, type.attributeType, type.isOptional) = ("type", .stringAttributeType, true)
    (entity.name, entity.managedObjectClassName, entity.properties) = ("Series", NSStringFromClass(Row.self), [type])
    let model = NSManagedObjectModel()
    model.entities = [entity]
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    let series = Row(entity: entity, insertInto: context)
    series.setValue("Series", forKey: "type")
    let images = (0..<120).map { number in
        let row = Row(entity: entity, insertInto: context)
        fileOf[ObjectIdentifier(row)] = number
        return row
    }
    var failures = 0
    func check(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAIL:", message) } }

    for thumbnails in [false, true] {
        let place = thumbnails ? "thumbnails" : "list"
        /// A browser on a server without any file here yet, and what its reader of the selection answers.
        func browser(_ setUp: (DicomDatabase) -> Void) -> BrowserController {
            try? FileManager.default.removeItem(atPath: folder)
            try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let browser = BrowserController()
            (browser.rows, browser.horos_matrixViewArray, Wait.cancelsAt) = (images, [series], nil)
            setUp(browser.database!)
            return browser
        }
        func select(_ browser: BrowserController, _ what: String) -> (numbers: [Int], told: [String]) {
            let selected = NSMutableArray(), closed = Wait.closed
            HorosAlertPanel.told = []
            browser.database!.asked = []
            let files = (thumbnails ? browser.files(forDatabaseMatrixSelection: selected, onlyImages: true)
                                    : browser.files(forDatabaseOutlineSelection: selected, treeObjects: nil, onlyImages: true)) as? [String] ?? []
            check(NSApp.modalWindow == nil, "\(place), \(what): a modal window is left")
            check(Wait.closed <= closed + 1 && (browser.database!.asked.isEmpty || Wait.closed == closed + 1), "\(place), \(what): the progress window was closed \(Wait.closed - closed) times")
            let numbers = selected.map { fileOf[ObjectIdentifier($0 as AnyObject)]! }
            check(files == numbers.map { folder + "/\($0).dcm" }, "\(place), \(what): \(files.count) files for \(numbers.count) images, or not in step")
            return (numbers, HorosAlertPanel.told)
        }
        func says(_ told: [String], _ count: Int) -> Bool { told.count == 1 && told[0].contains(": \(count).") }

        let gone = browser { $0.stopsAt = 0 }
        var got = select(gone, "no server")
        check(got.numbers.isEmpty && says(got.told, 120) && gone.database!.asked == [0], "\(place): a server that is gone: \(got), asked \(gone.database!.asked.count) times")
        (gone.database!.stopsAt, gone.database!.answers) = (nil, true)
        got = select(gone, "the server back")
        check(got.numbers == Array(0..<120) && got.told.isEmpty, "\(place): an incomplete selection was answered again")

        let first = browser { $0.raises = [0] }
        got = select(first, "the first image raises")
        check(got.numbers == Array(1..<120) && says(got.told, 1), "\(place): the first image raised: \(got.numbers.count) images, \(got.told)")

        let second = browser { $0.stopsAt = 50 }
        got = select(second, "the second batch fails")
        check(got.numbers == Array(0..<50) && says(got.told, 70) && second.database!.asked == [0, 50], "\(place): a connection lost: \(got), asked \(second.database!.asked)")

        let middle = browser { $0.missing = [70] }
        got = select(middle, "a file missing")
        check(got.numbers == Array(0..<70) + Array(71..<120) && says(got.told, 1), "\(place): a file the server lost: \(got.numbers.count) images, \(got.told)")
        for row in images[70..<80] { fileOf[ObjectIdentifier(row)] = 70 }
        got = select(middle, "the frames of a file missing")
        check(got.numbers == Array(0..<70) + Array(80..<120) && says(got.told, 1) && middle.database!.asked == [70],
              "\(place): ten frames of a file the server lost: \(got.numbers.count) images, \(got.told), asked \(middle.database!.asked)")
        for (number, row) in images.enumerated() { fileOf[ObjectIdentifier(row)] = number }

        let cancelled = browser { _ in }
        Wait.cancelsAt = 10
        got = select(cancelled, "cancelled")
        check(got.numbers.isEmpty && got.told.isEmpty, "\(place): cancelled: \(got)")
        Wait.cancelsAt = nil
        got = select(cancelled, "after the cancellation")
        check(got.numbers == Array(0..<120) && got.told.isEmpty && !cancelled.database!.asked.isEmpty, "\(place): a cancelled selection was answered again: \(got.numbers.count) images")

        let closed = Wait.closed
        got = select(cancelled, "whole, again")
        check(got.numbers == Array(0..<120) && got.told.isEmpty, "\(place): the whole selection again: \(got.numbers.count) images")
        if !thumbnails { check(Wait.closed == closed, "list: a whole selection was downloaded again") }
    }

    let opened = BrowserController(), closed = Wait.closed, studies = (0..<4).map { _ in DicomStudy() }
    HorosAlertPanel.told = []
    (opened.horos_databaseOutline!.items, opened.horos_databaseOutline!.selectedRowIndexes) = ([studies[0], DicomSeries(studies[1]), NSObject()], IndexSet(0..<3))
    opened.horos_matrixViewArray = [DicomImage(studies[2])]
    check(opened.selectedStudy() === studies[2], "the study of the thumbnail selected is not the one answered")
    opened.horos_matrixViewArray = [DicomSeries(studies[3])]
    check(opened.selectedStudy() === studies[3], "the study of the series selected in the thumbnails is not the one answered")
    opened.horos_oMatrix!.selectedCells = []
    check(opened.selectedStudy() === studies[1], "the study of the last row of the list is not the one answered")
    opened.horos_databaseOutline!.selectedRowIndexes = IndexSet()
    check(opened.selectedStudy() == nil, "a study is answered without a selection")
    check(opened.database!.asked.isEmpty && Wait.closed == closed && HorosAlertPanel.told.isEmpty, "the study selected was asked for its files")

    /// The images of a drop on the second node, and what its server does: those the send window has, or nil when it did not open.
    func dropped(on title: String = "TWO", _ setUp: (DicomDatabase) -> Void) -> [Int]? {
        try? FileManager.default.removeItem(atPath: folder)
        try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let browser = BrowserController(), preferences = Preferences()
        (Wait.cancelsAt, HorosAlertPanel.told) = (nil, [])
        setUp(browser.database!)
        check(toNode(images, of: browser.database, to: DicomNodeIdentifier(title: title), from: browser, preferences: preferences), "a drop on a node is not taken")
        check(NSApp.modalWindow == nil, "a modal window is left after a drop on a node")
        check(preferences.chosen == (browser.sent == nil ? nil : 1), "the send window does not open on the node of the drop")
        return browser.sent?.map { fileOf[ObjectIdentifier($0 as AnyObject)]! }
    }
    check(dropped { $0.missing = [70] } == Array(0..<70) + Array(71..<120) && HorosAlertPanel.told.count == 1, "a drop on a node with a file missing")
    check(dropped { _ in Wait.cancelsAt = 10 } == nil && HorosAlertPanel.told.isEmpty, "the send window opened after a cancellation")
    check(dropped { $0.stopsAt = 0 } == nil && HorosAlertPanel.told.count == 1, "the send window opened without a file")
    let closedBefore = Wait.closed
    check(dropped { $0.isShared = false } == Array(0..<120) && Wait.closed == closedBefore, "the images of a local database are downloaded for a drop on a node")
    // The window would open on the destination of the last send.
    for isShared in [true, false] {
        check(dropped(on: "FOUR") { $0.isShared = isShared } == nil && HorosAlertPanel.told.count == 1 && HorosAlertPanel.told[0].hasPrefix("FOUR "), "the send window opened for a node that is no destination")
    }
    check(Wait.closed == closedBefore, "images are downloaded for a node that is no destination")
    exit(failures == 0 ? 0 : 1)
}
folder = CommandLine.arguments[1] + "/cache"
run()
'''

with tempfile.TemporaryDirectory(prefix='horos-selection-download-') as temporary:
    work = Path(temporary)
    (work / 'standins.swift').write_text(STANDINS.replace('@LIST@', LIST).replace('@THUMBNAILS@', THUMBNAILS).replace('@STUDY@', STUDY).replace('@NODE@', TO_NODE).replace('@DESTINATION@', DESTINATION), encoding='utf-8')
    (work / 'main.swift').write_text(MAIN, encoding='utf-8')
    exception = subprocess.run(['xcrun', 'clang', '-fno-objc-arc', '-fobjc-exceptions', '-c', str(SOURCES / 'HorosObjCException.m'),
                                '-o', str(work / 'exception.o')], capture_output=True, text=True)
    built = exception if exception.returncode else subprocess.run(
        ['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', '-import-objc-header', str(SOURCES / 'HorosObjCException.h'),
         str(SOURCES / 'SelectionDownload.swift'), str(SOURCES / 'HorosObjCException+Guards.swift'), *isix_modules.log_text_sources(),
         str(work / 'standins.swift'), str(work / 'main.swift'), str(work / 'exception.o'), '-o', str(work / 'probe')],
        capture_output=True, text=True)
    if built.returncode:
        print('FAIL: the readers of the selection do not build:\n' + built.stderr[-4000:])
        sys.exit(1)
    ran = subprocess.run([str(work / 'probe'), str(work)], capture_output=True, text=True, timeout=120)
    if ran.returncode:
        print(ran.stdout.strip() or f'FAIL: the probe ended with {ran.returncode}: {ran.stderr[-1500:]}')
        sys.exit(1)
print('PASS: the download of a selection ends with its window closed, without the files that are missing, and only a whole one is remembered')
