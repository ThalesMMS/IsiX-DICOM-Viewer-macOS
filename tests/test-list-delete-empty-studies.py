#!/usr/bin/env python3
"""«Delete» in the study list and the studies without images.

A study whose images were all deleted stayed in the list, with 0 images, when
an image series without any image was beside them: such a series was counted as
one left. And a selected study without any image was deleted while the images of
the selection were gathered, before the lock was looked at and before the
questions that can still cancel, and also by the commands that only read the
selection, an export or a routing.

Runs, compiled from the sources over a store in memory, the deletion of the
list's selection with its questions (StudyDeletionJob), what gathers the
selection (BrowserController+SelectionFiles), the children of a row
(DatabaseItemChildren) and the rules of both (StudyListRules, StudyListRowRules):
- a study goes with its last image, whatever empty series it has, and stays
  while another image series has one;
- a series without images goes by its row, and its study stays with the others;
- a locked study without images stays, alone, with others, selected by its
  series or with hidden documents only, and the user is told;
- Cancel deletes nothing, at any of the questions, and the studies of albums
  the user asks to keep stay, those without images too;
- an unlocked study without images goes after the questions, also beside a
  locked one, and comes back when the database cannot record the deletion;
- gathering the selection deletes no study;
- a study of another database, which a search listed, is deleted there, beside
  one of the database shown, and the question names both databases; a Cancel at
  a question about one of them ends the deletion in the next;
- images that a DICOM send has yet to read are deleted only when the user says
  so, told where they go and how many, and the originals of linked ones wait
  for the send in the delete queue;
- the file of a linked multiframe stays while the database has other frames of it,
  and the user is told; it goes with the last one, and waits in the delete queue
  when the index cannot be asked;
- a viewer closes with any series of its images, in a phase that is not on screen or
  after those of another series, and one of another series of the study stays and
  lists the series that are left;
- only the reports of the studies that went are not checked any more against
  their SR, once the database recorded the deletion.

`<git revision>` as an optional argument reads the sources of that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def functions(text, where, indent, *signatures, required=True):
    """The functions that start with `signatures`, each to its closing brace."""
    found = []
    for signature in signatures:
        start = text.find(indent + signature)
        end = text.find(f'\n{indent}}}\n', start)
        if start >= 0 and end >= 0:
            found.append(text[start:end + len(f'\n{indent}}}\n')])
        elif required:
            sys.exit(f'FAIL: {where}: {signature!r} is gone')
    return '\n'.join(found)


deletion = read('Horos/Sources/StudyDeletionJob.swift')
selection = read('Horos/Sources/BrowserController+SelectionFiles.swift')
children = read('Horos/Sources/DatabaseItemChildren.swift')
HELPERS = functions(deletion, 'StudyDeletionJob', '', 'private func described(', 'private func objcBoolValue(', 'private func kept(') \
    + functions(selection, 'BrowserController+SelectionFiles', '', 'nonisolated private func isType(') \
    + functions(selection, 'BrowserController+SelectionFiles', '', 'nonisolated private func addObject(', required=False) \
    + functions(selection, 'BrowserController+SelectionFiles', '', '@MainActor enum SelectedRowImages {', required=not revision)
DELETION = functions(deletion, 'StudyDeletionJob', '    ', 'func deleteSelection(sender: Any?)', 'func delete(_ objectsToDelete: NSMutableArray?',
                     'private func deleteAfterAsking(', 'func proceedDelete(') \
    + functions(deletion, 'StudyDeletionJob', '    ', 'private func study(ofRow', 'private func isWithoutImages(',
                'private func grouped(_ rows: [Any])', 'private func naming(_ databases: [DicomDatabase])', 'private func present(_ asked:',
                'private func firstRow(of rows:', 'private func selectRow(_ row:', 'private func naming(_ studies: [DicomStudy])',
                'private func subject(of studies: [DicomStudy])', 'private func tell(of left:', 'func showFailures(',
                'nonisolated static func leftover(of study: DicomStudy)', required=not revision)
SELECTION = functions(selection, 'BrowserController+SelectionFiles', '    ', 'nonisolated func childrenArray(_ item: Any!, onlyImages: Bool)',
                      'nonisolated func imagesArray(_ item: Any!, preferredObject: Int32, onlyImages: Bool)',
                      'nonisolated func imagesArray(_ item: Any!, onlyImages: Bool)',
                      'func files(forDatabaseOutlineSelection correspondingManagedObjects: NSMutableArray!, treeObjects')
# The question about the images still being sent, where the revision has it.
if 'private func deletesImagesBeingSent(' in deletion:
    DELETION += functions(deletion, 'StudyDeletionJob', '    ', 'private func deletesImagesBeingSent(') \
        + '\n    private var queue: DeleteQueue { browser.deleteQueue }\n'
MISSING = functions((root / 'Modules/IsiXDICOMNetwork/Sources/DICOMSendQueue.swift').read_text(encoding='utf-8'), 'DICOMSendQueue', '    ', 'public static func missing(')
CHILDREN = children[children.index('enum DatabaseItemChildren {'):]

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc) and AppKit', file=sys.stderr)
    sys.exit(SKIPPED)

DRIVER = r'''
import AppKit
import CoreData

let BONJOURPACKETS = 50
let HorosAlertDefaultResponse = 1, HorosAlertAlternateResponse = 0, HorosAlertOtherResponse = -1

/// The alerts: `answers` in turn, then the default, by the title of each.
@MainActor enum HorosAlertPanel {
    static var answers: [String: Int] = [:]
    static var titles: [String] = []
    static var last = (message: "", defaultButton: "")
    @discardableResult static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        titles.append(title)
        last = (message, defaultButton ?? "")
        return answers[title] ?? HorosAlertDefaultResponse
    }
    @discardableResult static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        runInformational(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
    @discardableResult static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        runInformational(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
}
enum HorosObjCException {
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}
enum BrowserObjC {
    static func log(_ exception: NSException, stack: Bool, _ function: String) { print("exception:", exception) }
    static func logStackTrace(_ text: String) {}
    static func literallyEqual(_ a: String?, _ b: String?) -> Bool { a == b }
    static func intValue(_ value: Any?) -> Int32 { (value as? NSNumber)?.int32Value ?? 0 }
    static func singularPlural(_ count: Int, _ singular: String, _ plural: String) -> String { "\(count) \(count == 1 ? singular : plural)" }
}
/// The DICOM sends that are not over, and the queue of the files to delete.
struct DICOMUnfinishedSend {
    let destination: String
    let files: Set<String>
//MISSING
}
final class ProcessGraph {
    @MainActor static let process = ProcessGraph()
    struct Queue { var unfinishedSends: [DICOMUnfinishedSend] = [] }
    var dicomSendQueue = Queue()
}
@MainActor struct PreferencesSource { static let process = PreferencesSource(); let processGraph = ProcessGraph.process }
@MainActor final class DeleteQueue {
    var queued: [String] = []
    func filesBeingSent() -> Set<String> { Set(ProcessGraph.process.dicomSendQueue.unfinishedSends.flatMap(\.files)) }
    func add(_ file: String, in folder: String?) { queued.append(file) }
}
/// Which files the images left in the database use, as a test answers it.
@MainActor enum IndexedDataFiles {
    static var named: ([String]) -> Set<String>? = { _ in [] }
    static func stillNamed(among files: [String], inDatabaseAt folder: String?) -> Set<String>? { named(files) }
}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) { body() }
func isDistantRow(_ item: Any?) -> Bool { !(item is NSManagedObject) }
func rowValue(_ item: Any?, _ key: String) -> Any? { (item as AnyObject?)?.value(forKey: key) }
enum NetworkPreferences { static let hidesListenerErrors = "hidden" }
struct Preferences { subscript(_ key: String) -> Bool { false } }
enum ExcludedSeries { static func forget(study: String, database: String) {} }
extension UserDefaults { static func dateFormatter() -> DateFormatter! { DateFormatter() } }
extension NSException { func printStackTrace() -> String { "" } }
extension NSMutableArray {
    func removeDuplicatedObjects() { let all = NSOrderedSet(array: self as! [Any]).array; removeAllObjects(); addObjects(from: all) }
}
@MainActor final class WaitRendering {
    let window: NSWindow? = nil
    init?(_ text: String) {}
    func showWindow(_ sender: Any?) {}
    func close() {}
}
// The files of a shared database are fetched first (test-selection-download.py); no database here is one.
struct ShownDatabaseFiles { let database: DicomDatabase? }
@MainActor enum SelectionDownload {
    static func run(_ images: [Any], from source: ShownDatabaseFiles, sender: Any?) -> (images: [Any], files: [String], missing: Set<String>, isWhole: Bool) {
        fatalError("a selection of a local database is downloaded")
    }
    static func tellMissing(_ count: Int) {}
}
@MainActor final class Wait {
    init?(string: String) {}
    func showWindow(_ sender: Any?) {}
    func setCancel(_ value: Bool) {}
    func progress() -> NSProgressIndicator? { nil }
    func aborted() -> Bool { false }
    func increment(by value: Double) {}
    func close() {}
}
@MainActor final class ViewerController {
    @MainActor final class Window {
        var isOpen = true
        func close() { isOpen = false }
    }
    static var displayed: [ViewerController] = []
    let window: Window? = Window()
    /// The images of each phase, and the phase on screen.
    let phases: [[DicomImage]], shown: Int
    /// The series the study had each time the list was built.
    var listed: [Set<String>] = []
    init(_ phases: [[DicomImage]], shown: Int = 0) { (self.phases, self.shown) = (phases, shown) }
    func maxMovieIndex() -> Int16 { Int16(phases.count) }
    func fileList() -> NSMutableArray! { fileList(shown) }
    func fileList(_ phase: Int) -> NSMutableArray! { NSMutableArray(array: phases[phase]) }
    func buildMatrixPreview() {
        listed.append(Set((phases[0].first?.series?.study?.series?.allObjects as? [DicomSeries] ?? []).map(\.name)))
    }
    static func getDisplayed2DViewers() -> NSMutableArray! { NSMutableArray(array: displayed.filter { $0.window!.isOpen }) }
}
@MainActor final class QueryController {
    static func current() -> QueryController? { nil }
    static func currentAuto() -> QueryController? { nil }
    func executeRefresh(_ sender: Any?) {}
}
@MainActor final class PatientHistory { func search(_ study: Any?) {} }

/// No series here is of a class the app does not know: test-deletion-stored-count.py has them.
enum DICOMSOPClass { static func isUnrecognized(_ uid: String?) -> Bool { false } }
@objc(DicomAlbum) final class DicomAlbum: NSManagedObject {}
@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var series: DicomSeries?
    @objc func type() -> String { "Image" }
    /// Where a test put the file; one path for the others.
    var file = "/nowhere/image.dcm"
    @objc func completePath() -> String! { file }
    func width() -> NSNumber! { 512 }
    func height() -> NSNumber! { 512 }
}
@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var id: NSNumber!
    @NSManaged var name: String!
    @NSManaged var seriesSOPClassUID: String?
    @NSManaged var numberOfImages: NSNumber!
    @NSManaged var thumbnail: Data!
    @NSManaged var study: DicomStudy!
    @objc func type() -> String { "Series" }
    @objc func isDistant() -> Bool { false }
    /// Without those deleted in the context, as the application's.
    @objc var images: NSSet? {
        willAccessValue(forKey: "images"); defer { didAccessValue(forKey: "images") }
        return (primitiveValue(forKey: "images") as? NSSet)?.filtered(using: NSPredicate { image, _ in !(image as! NSManagedObject).isDeleted }) as NSSet?
    }
    func sortedImages() -> [Any]! { images?.allObjects }
}
@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var name: String!
    @NSManaged var numberOfImages: NSNumber!
    @NSManaged var modality: String!
    @NSManaged var lockedStudy: NSNumber!
    @NSManaged var albums: NSSet!
    var patientUID: String? { nil }
    var date: Date? { nil }
    var patientID: String? { name }
    var studyInstanceUID: String? { name }
    @objc func type() -> String { "Study" }
    @objc func isDistant() -> Bool { false }
    @objc var series: NSSet! {
        willAccessValue(forKey: "series"); defer { didAccessValue(forKey: "series") }
        return (primitiveValue(forKey: "series") as? NSSet)?.filtered(using: NSPredicate { series, _ in !(series as! NSManagedObject).isDeleted }) as NSSet?
    }
    func allSeries() -> NSArray! { (series?.allObjects ?? []) as NSArray }
    /// The series the list shows: not the ROIs, nor the marker of the albums.
    func imageSeries() -> NSArray! {
        (series?.allObjects as? [DicomSeries] ?? []).filter { $0.seriesSOPClassUID != "SR" && $0.name != SelectionImages.noAutodeletionName } as NSArray
    }
    class func imagesBeforeDocuments(_ series: NSArray) -> NSArray { series }
    func modalities() -> String! { "CT" }
    @discardableResult func noFiles() -> NSNumber! { numberOfImages }
}

final class DicomDatabase {
    let managedObjectContext: NSManagedObjectContext?
    var isReadOnly = false, name: String? = "shown"
    let dataBaseDirPath: String? = nil, baseDirPath: String! = "/base"
    /// The store does not take what is saved.
    var refusesToRecord = false
    init(_ context: NSManagedObjectContext) { managedObjectContext = context }
    func isLocal() -> Bool { true }
    func save(_ error: NSErrorPointer) -> Bool {
        if refusesToRecord { return false }
        try! managedObjectContext!.save()
        return true
    }
}
/// A search across the databases brought the rows of `others`.
enum FederatedStudySearch {
    nonisolated(unsafe) static var others: [DicomDatabase] = []
    static func database(of item: Any?, shown: DicomDatabase?) -> DicomDatabase? {
        others.first { $0.managedObjectContext === (item as? NSManagedObject)?.managedObjectContext } ?? shown
    }
}
enum FederatedSearch { static func displayOrigin(name: String?, path: String?) -> String { name ?? "" } }
@MainActor final class Outline {
    var rows: [NSManagedObject] = []
    var selectedRowIndexes = IndexSet()
    var selectedRow: Int { selectedRowIndexes.last ?? -1 }
    let menu: NSMenu? = nil
    var numberOfRows: Int { rows.count }
    func item(atRow row: Int) -> Any? { rows.indices.contains(row) ? rows[row] : nil }
    func row(forItem item: Any?) -> Int { rows.firstIndex { $0 === item as AnyObject? } ?? -1 }
    func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection: Bool) { selectedRowIndexes = indexes }
}
@MainActor final class OpenReports {
    var watched: Set<NSManagedObjectID> = []
    func forget(rows: Set<NSManagedObjectID>) { watched.subtract(rows) }
    func removeAllObjects() { watched = [] }
}
@MainActor final class BrowserController: NSObject {
    let database: DicomDatabase?
    var horos_databaseIvar: DicomDatabase? { database }
    let horos_databaseOutline: Outline? = Outline()
    let horos_comparativeTable: NSTableView? = nil, horos_albumTable: NSTableView? = nil
    let horos_animationCheck: NSButton? = nil
    let window: NSWindow? = nil
    var horos_cachedFilesForDatabaseOutlineSelectionIndex: IndexSet?
    var horos_cachedFilesForDatabaseOutlineSelectionSelectedFiles: NSMutableArray?, horos_cachedFilesForDatabaseOutlineSelectionCorrespondingObjects: NSMutableArray?
    var horos_cachedFilesForDatabaseOutlineSelectionTreeObjects: NSMutableSet?
    let horos_reportFilesToCheck: OpenReports? = OpenReports()
    let deleteQueue = DeleteQueue()
    var horos_databaseBaseDirPath: String? { "/base" }
    var horos_previousItem: Any?
    var comparativePatientUID: String?
    let patientHistory = PatientHistory()
    lazy var deletion = StudyDeletionJob(browser: self)
    init(_ database: DicomDatabase) { self.database = database }
    func albumArray() -> [Any]? { [] }
    func isThumbnailMenuItem(_ sender: Any?) -> Bool { false }
    func refreshMatrix(_ sender: Any?) {}
    func outlineViewRefresh() {}
    func refreshAlbums() {}
    func studyOfRow(_ item: Any?) -> Any? { item }
    func selectedOutlineItem() -> Any? { nil }
    func comparativeSearchObject(_ item: Any?) -> Any? { item }
    func getLocalDCMPath(_ image: NSManagedObject?, _ packets: Int) -> String? { nil }
    func files(forDatabaseMatrixSelection images: NSMutableArray, onlyImages: Bool) -> NSMutableArray! { [] }

//SELECTION
}

//HELPERS
//CHILDREN

@MainActor final class StudyDeletionJob {
    unowned let browser: BrowserController
    let preferences = Preferences()
    init(browser: BrowserController) { self.browser = browser }
    func removeFromAlbum(_ album: DicomAlbum?, in database: DicomDatabase?) {}
    func removeFromAlbum(_ album: DicomAlbum?, rows: [NSManagedObject], in database: DicomDatabase?) {}

//DELETION
}

let model: NSManagedObjectModel = {
    func entity(_ name: String, _ attributes: [(String, NSAttributeType)]) -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = name
        entity.managedObjectClassName = "Dicom" + name
        entity.properties = attributes.map {
            let attribute = NSAttributeDescription()
            (attribute.name, attribute.attributeType, attribute.isOptional) = ($0.0, $0.1, true)
            return attribute
        }
        return entity
    }
    func relate(_ parent: NSEntityDescription, _ many: String, _ child: NSEntityDescription, _ back: String, owns: Bool) {
        let down = NSRelationshipDescription(), up = NSRelationshipDescription()
        (down.name, down.destinationEntity, down.maxCount, down.deleteRule) = (many, child, 0, owns ? .cascadeDeleteRule : .nullifyDeleteRule)
        (up.name, up.destinationEntity, up.maxCount, up.deleteRule) = (back, parent, owns ? 1 : 0, .nullifyDeleteRule)
        (down.isOptional, up.isOptional) = (true, true)
        (down.inverseRelationship, up.inverseRelationship) = (up, down)
        parent.properties.append(down)
        child.properties.append(up)
    }
    let study = entity("Study", [("name", .stringAttributeType), ("numberOfImages", .integer32AttributeType), ("modality", .stringAttributeType),
                                 ("lockedStudy", .booleanAttributeType)])
    let series = entity("Series", [("id", .integer32AttributeType), ("name", .stringAttributeType), ("seriesSOPClassUID", .stringAttributeType),
                                   ("numberOfImages", .integer32AttributeType), ("thumbnail", .binaryDataAttributeType)])
    let image = entity("Image", [("inDatabaseFolder", .booleanAttributeType)]), album = entity("Album", [("name", .stringAttributeType)])
    relate(study, "series", series, "study", owns: true)
    relate(series, "images", image, "series", owns: true)
    relate(album, "studies", study, "albums", owns: false)
    let model = NSManagedObjectModel()
    model.entities = [study, series, image, album]
    return model
}()

var failures = 0

/// A database with one study for each name, and its study list.
@MainActor final class World {
    let label: String, context: NSManagedObjectContext, database: DicomDatabase, browser: BrowserController
    var studies: [String: DicomStudy] = [:]
    init(_ label: String) {
        self.label = label
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
        context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        database = DicomDatabase(context)
        browser = BrowserController(database)
        HorosAlertPanel.answers = [:]
    }
    /// `series`: the class or "marker", and the number of images.
    @discardableResult func add(_ name: String, _ series: [(String, Int)], locked: Bool = false, album: Bool = false, linked: Bool = false) -> DicomStudy {
        func insert<T: NSManagedObject>(_ entity: String) -> T { NSEntityDescription.insertNewObject(forEntityName: entity, into: context) as! T }
        let study: DicomStudy = insert("Study")
        (study.name, study.lockedStudy) = (name, NSNumber(value: locked))
        if album { study.albums = NSSet(object: insert("Album") as DicomAlbum) }
        for (kind, count) in series {
            let row: DicomSeries = insert("Series")
            (row.name, row.id) = kind == "marker" ? (SelectionImages.noAutodeletionName, NSNumber(value: SelectionImages.noAutodeletionID)) : (kind, 1)
            (row.seriesSOPClassUID, row.study) = (kind, study)
            for _ in 0..<count {
                let image: DicomImage = insert("Image")
                image.setValue(!linked, forKey: "inDatabaseFolder")
                image.series = row
            }
        }
        try! context.save()
        studies[name] = study
        browser.horos_databaseOutline!.rows.append(study)
        return study
    }
    /// What the store holds of a kind.
    func count(_ entity: String) -> Int {
        let other = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        other.persistentStoreCoordinator = context.persistentStoreCoordinator
        return try! other.count(for: NSFetchRequest<NSManagedObject>(entityName: entity))
    }
    /// Deletes the rows selected, all unless told, and checks the studies the
    /// store still has and the questions asked after the first.
    func delete(rows: IndexSet? = nil, leaves expected: Set<String>, asking titles: [String] = [], _ what: String = "") {
        let outline = browser.horos_databaseOutline!
        outline.selectedRowIndexes = rows ?? IndexSet(outline.rows.indices)
        HorosAlertPanel.titles = []
        browser.deletion.deleteSelection(sender: nil)
        let other = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        other.persistentStoreCoordinator = context.persistentStoreCoordinator
        let left = Set(try! other.fetch(NSFetchRequest<NSManagedObject>(entityName: "Study")).map { $0.value(forKey: "name") as! String })
        check(left == expected, "\(what) \(left.sorted()) left, not \(expected.sorted())")
        check(Array(HorosAlertPanel.titles.dropFirst()) == titles, "\(what) asked \(HorosAlertPanel.titles)")
        check(!context.hasChanges, "\(what) changes left in the context")
    }
    func check(_ condition: Bool, _ what: String) {
        if !condition { print("FAIL: \(label): \(what)"); failures += 1 }
    }
}

MainActor.assumeIsolated {
    setvbuf(stdout, nil, _IONBF, 0)
    let locked = "Locked Studies", albums = "Images in Albums", links = "Delete/Remove images", failed = "Delete Failed"

    var world = World("an empty series beside the images")
    world.add("A", [("CT", 2), ("CT", 0), ("SR", 1)])
    world.add("B", [("CT", 1)])
    world.delete(rows: [0], leaves: ["B"])
    world.check(world.count("Series") == 1 && world.count("Image") == 1, "\(world.count("Series")) series and \(world.count("Image")) images left")

    world = World("one series of two, with an empty one")
    let kept = world.add("A", [("CT", 2), ("MR", 1), ("PT", 0)])
    let mr = (kept.series.allObjects as! [DicomSeries]).first { $0.name == "MR" }!
    world.browser.horos_databaseOutline!.rows = [mr]
    world.delete(leaves: ["A"])
    world.check(world.count("Image") == 2, "\(world.count("Image")) images left")
    world.browser.horos_databaseOutline!.rows = [(kept.series.allObjects as! [DicomSeries]).first { $0.name == "CT" }!]
    world.delete(leaves: [], "then the last one:")

    world = World("a series without images by its row")
    @MainActor func series(_ name: String) -> DicomSeries { (world.studies["A"]!.series.allObjects as! [DicomSeries]).first { $0.name == name }! }
    world.add("A", [("CT", 2), ("MR", 0), ("PT", 1), ("US", 0)])
    world.browser.horos_databaseOutline!.rows = [series("MR")]
    HorosAlertPanel.answers = ["Delete images": HorosAlertAlternateResponse]
    world.delete(leaves: ["A"], "Cancel:")
    world.check(world.count("Series") == 4, "Cancel: \(world.count("Series")) series left")
    HorosAlertPanel.answers = [:]
    world.delete(leaves: ["A"], "OK:")
    world.check(Set((world.studies["A"]!.series.allObjects as! [DicomSeries]).map(\.name)) == ["CT", "PT", "US"] && world.count("Series") == 3 && world.count("Image") == 3,
                "OK: \(world.count("Series")) series and \(world.count("Image")) images left")
    world.browser.horos_databaseOutline!.rows = [series("CT"), series("US")]
    world.delete(leaves: ["A"], "with another that has images:")
    world.check(world.count("Series") == 1 && world.count("Image") == 1, "with another: \(world.count("Series")) series and \(world.count("Image")) images left")

    for series in [[], [("CT", 0)], [("CT", 0), ("SR", 0)], [("marker", 0)]] {
        world = World("only a locked study without images, \(series)")
        let study = world.add("L", series, locked: true, album: true)
        world.delete(leaves: ["L"], asking: [locked])
        world.check(study.albums?.count == 1 && world.count("Series") == series.count, "it lost its album or its series")

        world = World("only a study without images, \(series)")
        world.add("E", series)
        HorosAlertPanel.answers = ["Delete images": HorosAlertAlternateResponse]
        world.delete(leaves: ["E"], "Cancel:")
        HorosAlertPanel.answers = [:]
        world.delete(leaves: [], "OK:")
    }

    world = World("a locked study by its empty series")
    world.browser.horos_databaseOutline!.rows = [world.add("L", [("CT", 0), ("MR", 1)], locked: true).series.allObjects.first { ($0 as! DicomSeries).name == "CT" } as! DicomSeries]
    world.delete(leaves: ["L"], asking: [locked])
    world.check(world.count("Series") == 2, "\(world.count("Series")) series left")

    world = World("locked ones among others")
    world.add("L", [("CT", 0)], locked: true)
    world.add("LSR", [("SR", 1)], locked: true)
    world.add("LCT", [("CT", 1), ("CT", 0)], locked: true)
    world.add("E", [("CT", 0)])
    world.add("A", [("CT", 1)])
    world.delete(leaves: ["L", "LSR", "LCT"], asking: [locked])
    world.check(world.count("Image") == 2, "\(world.count("Image")) images left")

    world = World("a study without images and a locked one with some")
    world.add("LCT", [("CT", 1)], locked: true)
    world.add("E", [("CT", 0)])
    world.delete(leaves: ["LCT"], asking: [locked])

    world = World("a question about albums")
    for (name, count, album) in [("E", 0, false), ("EA", 0, true), ("A", 1, false), ("AA", 1, true)] { world.add(name, [("CT", count)], album: album) }
    world.add("SRA", [("SR", 1)], album: true)
    HorosAlertPanel.answers = [albums: HorosAlertAlternateResponse]
    world.delete(leaves: ["E", "EA", "A", "AA", "SRA"], asking: [albums], "Cancel:")
    HorosAlertPanel.answers = [albums: HorosAlertOtherResponse]
    world.delete(leaves: ["EA", "AA", "SRA"], asking: [albums], "Only if not stored in an album:")
    world.browser.horos_databaseOutline!.rows = ["EA", "AA", "SRA"].map { world.studies[$0]! }.filter { $0.managedObjectContext != nil }
    HorosAlertPanel.answers = [:]
    world.delete(leaves: [], asking: [albums], "All:")

    world = World("a question about linked files")
    world.add("E", [("CT", 0)])
    world.add("A", [("CT", 1)], linked: true)
    HorosAlertPanel.answers = [links: HorosAlertAlternateResponse]
    world.delete(leaves: ["E", "A"], asking: [links], "Cancel:")
    HorosAlertPanel.answers = [:]
    world.delete(leaves: [], asking: [links], "Remove the links:")

    world = World("a deletion the database cannot record")
    world.add("E", [("CT", 0)])
    world.database.refusesToRecord = true
    world.delete(leaves: ["E"], asking: [failed])

    world = World("reports open in the editor")
    let opened = ["A", "B", "C"].map { world.add($0, [("CT", 1), ("MR", 1)]).objectID }
    let openReports = world.browser.horos_reportFilesToCheck!
    openReports.watched = Set(opened)
    world.browser.horos_databaseOutline!.rows = ["CT"].map { name in (world.studies["A"]!.series.allObjects as! [DicomSeries]).first { $0.name == name }! }
    world.delete(leaves: ["A", "B", "C"], "a series:")
    world.check(openReports.watched == Set(opened), "deleting a series leaves \(openReports.watched.count) reports checked, not 3")
    world.browser.horos_databaseOutline!.rows = [world.studies["B"]!]
    world.database.refusesToRecord = true
    world.delete(leaves: ["A", "B", "C"], asking: [failed], "not recorded:")
    world.check(openReports.watched == Set(opened), "a deletion that is undone leaves \(openReports.watched.count) reports checked, not 3")
    world.database.refusesToRecord = false
    world.delete(leaves: ["A", "C"], "recorded:")
    world.check(openReports.watched == [opened[0], opened[2]], "deleting a study leaves \(openReports.watched.count) reports checked, not the 2 of the others")

    let sending = "DICOM Sending - STORE"
    world = World("images still being sent")
    let sent = world.add("A", [("CT", 3)]), linkedStudy = world.add("L", [("CT", 1)], linked: true)
    world.add("B", [("CT", 1)])
    for (index, image) in (sent.allSeries() as! [DicomSeries]).flatMap({ $0.sortedImages() as! [DicomImage] }).enumerated() { image.file = "/nowhere/\(index).dcm" }
    let original = FileManager.default.temporaryDirectory.appendingPathComponent("original.dcm").path
    FileManager.default.createFile(atPath: original, contents: Data())
    ((linkedStudy.allSeries() as! [DicomSeries])[0].sortedImages() as! [DicomImage])[0].file = original
    ProcessGraph.process.dicomSendQueue.unfinishedSends = [
        DICOMUnfinishedSend(destination: "PACS", files: ["/nowhere/0.dcm", "/nowhere/1.dcm", "/elsewhere/9.dcm"]),
        DICOMUnfinishedSend(destination: "WORKSTATION", files: ["/nowhere/1.dcm"]),
        DICOMUnfinishedSend(destination: "PACS", files: ["/nowhere/1.dcm", original])]
    world.delete(rows: [0], leaves: ["A", "B", "L"], asking: [sending], "the default button, Cancel:")
    world.check(HorosAlertPanel.last.message.contains("PACS: 2 images\nWORKSTATION: 1 image\n") && HorosAlertPanel.last.defaultButton == "Cancel",
                "asked \(HorosAlertPanel.last)")
    HorosAlertPanel.answers = [sending: HorosAlertAlternateResponse, links: HorosAlertOtherResponse]
    world.delete(rows: [0], leaves: ["B", "L"], asking: [sending], "Delete:")
    // The original of a linked image waits for the send too.
    world.browser.horos_databaseOutline!.rows = [linkedStudy]
    world.delete(leaves: ["B"], asking: [sending, links], "a linked one:")
    world.check(FileManager.default.fileExists(atPath: original) && world.browser.deleteQueue.queued == [original], "the original of a linked image goes before it is sent")
    world.browser.horos_databaseOutline!.rows = [world.studies["B"]!]
    world.delete(leaves: [], "not being sent:")
    ProcessGraph.process.dicomSendQueue.unfinishedSends = []

    world = World("frames of a linked multiframe file")
    let frames = (world.add("A", [("US", 4)], linked: true).allSeries() as! [DicomSeries])[0].sortedImages() as! [DicomImage]
    let multiframe = FileManager.default.temporaryDirectory.appendingPathComponent("multiframe.dcm").path
    FileManager.default.createFile(atPath: multiframe, contents: Data())
    for frame in frames { frame.file = multiframe }
    let index: ([String]) -> Set<String>? = { files in Set(frames.filter { $0.managedObjectContext != nil && !$0.isDeleted }.map(\.file)).intersection(files) }
    IndexedDataFiles.named = index
    @MainActor func deleteFrames(_ range: Range<Int>, asking titles: [String], stays: Bool, _ what: String) {
        HorosAlertPanel.titles = []
        world.browser.deletion.delete(NSMutableArray(array: Array(frames[range])), tree: nil)
        world.check(HorosAlertPanel.titles == titles && FileManager.default.fileExists(atPath: multiframe) == stays,
                    "\(what): asked \(HorosAlertPanel.titles), and the file is \(stays ? "gone" : "still there")")
    }
    HorosAlertPanel.answers = [links: HorosAlertOtherResponse]
    deleteFrames(0..<2, asking: [links, "Some original files were kept"], stays: true, "two of four")
    world.check(HorosAlertPanel.last.message.contains(multiframe) && world.count("Image") == 2, "the file is not named, or \(world.count("Image")) images are left")
    // The index cannot be asked: the file waits in the queue, which asks again.
    IndexedDataFiles.named = { _ in nil }
    deleteFrames(2..<3, asking: [links], stays: true, "without an answer of the index")
    world.check(world.browser.deleteQueue.queued == [multiframe], "the queue has \(world.browser.deleteQueue.queued)")
    IndexedDataFiles.named = index
    deleteFrames(3..<4, asking: [links], stays: false, "the last one")
    IndexedDataFiles.named = { _ in [] }

    world = World("open viewers")
    world.add("A", [("P1", 2), ("P2", 2), ("P3", 2), ("X", 2), ("Y", 1)])
    world.add("B", [("Z", 1)])
    let otherStudy = world.studies["B"]!.allSeries() as! [DicomSeries], ofA = world.studies["A"]!.allSeries() as! [DicomSeries]
    @MainActor func images(_ name: String) -> [DicomImage] { (ofA + otherStudy).first { $0.name == name }!.sortedImages() as! [DicomImage] }
    // One series for each phase, with the second or the first on screen; two series in one phase; another series; another study.
    let movie = ViewerController([images("P1"), images("P2"), images("P3")], shown: 1), first = ViewerController([images("P2"), images("P3"), images("P1")])
    let combined = ViewerController([images("X") + images("P1")]), sibling = ViewerController([images("X")]), stranger = ViewerController([images("Z")])
    ViewerController.displayed = [movie, first, combined, sibling, stranger]
    world.browser.horos_databaseOutline!.rows = [images("P1")[0].series!]
    world.delete(leaves: ["A", "B"])
    world.check(!movie.window!.isOpen && !first.window!.isOpen, "a 4D viewer with a deleted series in a phase that is not on screen stays open")
    world.check(!combined.window!.isOpen, "a viewer with a deleted series after another in its list stays open")
    world.check(sibling.window!.isOpen && sibling.listed == [["P2", "P3", "X", "Y"]], "the viewer of another series is closed, or lists \(sibling.listed)")
    world.check(stranger.window!.isOpen && stranger.listed.isEmpty, "the viewer of another study is closed, or lists again")
    ViewerController.displayed = []

    world = World("a study of the database shown and one of another")
    world.add("A", [("CT", 1)])
    let archive = World("the other database")
    archive.database.name = "archive"
    archive.add("B", [("CT", 2), ("MR", 1)])
    archive.add("C", [("CT", 1)])
    FederatedStudySearch.others = [archive.database]
    world.browser.horos_databaseOutline!.rows += [archive.studies["B"]!]
    HorosAlertPanel.answers = ["Delete images": HorosAlertAlternateResponse]
    world.delete(leaves: ["A"], "Cancel:")
    world.check(HorosAlertPanel.last.message.hasSuffix(": shown, archive") && archive.count("Study") == 2,
                "the question names \(HorosAlertPanel.last.message), and \(archive.count("Study")) studies are left in the other")
    HorosAlertPanel.answers = [:]
    archive.database.refusesToRecord = true
    world.delete(leaves: [], asking: [failed], "the other cannot record it:")
    world.check(archive.count("Study") == 2 && !archive.context.hasChanges, "a deletion the other database did not record is half done")
    archive.database.refusesToRecord = false
    world.browser.horos_databaseOutline!.rows = [archive.studies["B"]!]
    archive.database.isReadOnly = true
    world.delete(leaves: [])
    world.check(HorosAlertPanel.titles.isEmpty && archive.count("Study") == 2, "a read-only database is asked to delete")
    archive.database.isReadOnly = false
    world.delete(leaves: [])
    world.check(archive.count("Study") == 1 && archive.count("Image") == 1 && !archive.context.hasChanges, "\(archive.count("Study")) studies left in the other")

    // A Cancel at a question about one database ends the deletion in the next too.
    world.add("L", [("CT", 1)], linked: true)
    archive.add("D", [("CT", 1)])
    world.browser.horos_databaseOutline!.rows = [world.studies["L"]!, archive.studies["D"]!]
    HorosAlertPanel.answers = [links: HorosAlertAlternateResponse]
    world.delete(leaves: ["L"], asking: [links], "Cancel at the linked images:")
    world.check(archive.count("Study") == 2, "a deletion cancelled in one database went on in the other")
    // The question names what loses images when a row of a read-only database stays.
    HorosAlertPanel.answers = ["Delete images": HorosAlertAlternateResponse]
    archive.database.isReadOnly = true
    world.delete(leaves: ["L"], "beside a read-only database:")
    world.check(HorosAlertPanel.last.message.hasSuffix(": shown"), "beside a read-only database the question is \(HorosAlertPanel.last.message)")
    FederatedStudySearch.others = []

    world = World("gathering the selection")
    world.add("E", [("CT", 0)])
    world.add("L", [], locked: true)
    world.add("A", [("CT", 1), ("marker", 0)])
    for onlyImages in [false, true] {
        let images = NSMutableArray(), tree = NSMutableSet()
        world.browser.horos_databaseOutline!.selectedRowIndexes = [0, 1, 2]
        _ = world.browser.files(forDatabaseOutlineSelection: images, treeObjects: tree, onlyImages: onlyImages)
        world.check(images.count == 1 && tree.count == 3 && world.count("Study") == 3,
                    "\(images.count) images and \(tree.count) rows given, \(world.count("Study")) studies left")
        world.check(world.count("Series") == 2, "the marker of a study that has images is still there")
    }

    if failures > 0 { exit(1) }
    print("PASS: a study goes with its last image, one without images goes after the questions, and a locked one stays")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-list-delete-') as tmp:
    work = Path(tmp)
    (work / 'main.swift').write_text(DRIVER.replace('//DELETION', DELETION).replace('//SELECTION', SELECTION)
                                     .replace('//MISSING', MISSING).replace('//HELPERS', HELPERS).replace('//CHILDREN', CHILDREN), encoding='utf-8')
    # The rules as the same revision has them.
    rules = []
    names = ['StudyListRules', 'StudyListRowRules', 'StudyListColumnTitles', 'FederatedListOrigins', 'FileRules']
    if 'StoredBirthDate.' in read('Modules/IsiXDatabase/Sources/StudyListRowRules.swift'):
        names.append('StoredBirthDate')
    for name in names:
        rules.append(work / f'{name}.swift')
        rules[-1].write_text(read(f'Modules/IsiXDatabase/Sources/{name}.swift'), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(work / 'main.swift'), *map(str, rules),
                            '-o', str(work / 'driver')], capture_output=True, text=True, timeout=400)
    if built.returncode:
        sys.exit('FAIL: does not compile:\n' + built.stderr[-3500:])
    done = subprocess.run([str(work / 'driver')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(done.stdout)
    if done.returncode:
        sys.exit(f'FAIL: ended with {done.returncode}\n{done.stderr[-2000:]}')
