#!/usr/bin/env python3
"""Deleting the local images from the query window deletes the studies asked for
there, and no other study the database window has selected.

The query window selected each study in the study list and then deleted the
list's selection. The list kept its former rows when the study asked for was
the last one of a multiple selection, and all of its selection when the study
was not in the list, so those studies were deleted too.

Runs, compiled from the sources over an in-memory store and two real
NSOutlineViews, the deletion of the query window (QueryController), the
deletion of the studies handed over with its question and that of the list's
selection (StudyDeletionJob), the search of a study in the list
(ViewerOpener+Navigation) and the children of a row (DatabaseItemChildren).
What is recorded is what would be deleted:
- three studies selected in the list, whichever was selected last, and one of
  them, another one or two asked for: those asked for, and the list keeps its
  selection;
- a study that is not in the list, one whose first series has no image, one
  without any image, which is handed over as a row with the images of the others
  and still there while the questions about them can end the deletion, one whose
  images cannot be read, which stays, one without a local copy among others;
- the question names the patient of a single study and counts several, Cancel
  deletes nothing, and a study gone while the question was up is left out;
- a study found in the list without extending the selection ends as the only
  row selected.

`<git revision>` as an optional argument reads the sources of that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = f'Horos/Sources/{name}'
    if revision:
        return subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def function(text, signature, where, required=True):
    """The function that starts with `signature`, to its closing brace."""
    start = text.find(signature)
    end = text.find('\n    }\n', start)
    if start < 0 or end < 0:
        if required:
            sys.exit(f'FAIL: {where}: {signature!r} is gone')
        return ''
    return text[start:end + len('\n    }\n')]


query = read('QueryController.swift')
deletion = read('StudyDeletionJob.swift')
navigation = read('ViewerOpener+Navigation.swift')
children = read('DatabaseItemChildren.swift')
QUERY = function(query, 'func deleteSelection(_ sender: Any?)', 'QueryController')
# An earlier revision has the question of the selected rows, or no method for the studies.
DELETION = function(deletion, 'func deleteSelection(sender: Any?', 'StudyDeletionJob') + '\n'.join(
    function(deletion, signature, 'StudyDeletionJob', required=not revision)
    for signature in ('func deleteStudies(_ requested: [DicomStudy])', 'private func question(naming studies: [DicomStudy])',
                      'private func grouped(_ rows: [Any])', 'private func naming(_ databases: [DicomDatabase])',
                      'private func present(_ asked:', 'private func firstRow(of rows:', 'private func selectRow(_ row:',
                      'private func naming(_ studies: [DicomStudy])', 'private func subject(of studies: [DicomStudy])', 'private func study(ofRow row: Any)')) \
    + function(deletion, 'private func questionNamingSelectedStudies()', 'StudyDeletionJob', required=False)
NAVIGATION = function(navigation, 'private func isSelected(', 'ViewerOpener+Navigation', required=not revision) \
    + function(navigation, 'func findAndSelectFile(', 'ViewerOpener+Navigation')
CHILDREN = children[children.index('enum DatabaseItemChildren {'):]

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc) and AppKit', file=sys.stderr)
    sys.exit(SKIPPED)

DRIVER = r'''
import AppKit
import CoreData
import IsiXDatabase

let HorosAlertDefaultResponse = 1, HorosAlertAlternateResponse = 0, HorosAlertOtherResponse = -1

/// The alerts, answered with `answer` and kept, and what happens while one is up.
@MainActor enum HorosAlertPanel {
    static var answer = HorosAlertDefaultResponse
    static var messages: [String] = []
    static var meanwhile: () -> Void = {}
    @discardableResult static func runInformational(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message)
        meanwhile()
        return answer
    }
    @discardableResult static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        runInformational(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
}
enum HorosObjCException {
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func perform(_ body: () -> Void) throws { body() }
}
enum BrowserObjC {
    static func log(_ exception: NSException, stack: Bool, _ function: String) { print("exception:", exception) }
    static func singularPlural(_ count: Int, _ singular: String, _ plural: String) -> String { "\(count) \(count == 1 ? singular : plural)" }
}
extension NSMutableArray {
    func removeDuplicatedObjects() { let all = NSOrderedSet(array: self as! [Any]).array; removeAllObjects(); addObjects(from: all) }
}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) { body() }
func isDistantRow(_ item: Any?) -> Bool { !(item is NSManagedObject) }
func rowValue(_ item: Any?, _ key: String) -> Any? { (item as AnyObject?)?.value(forKey: key) }
func objcBoolValue(_ value: Any?) -> Bool { (value as? NSNumber)?.boolValue ?? false }
extension UserDefaults {
    static func dateFormatter() -> DateFormatter! {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "dd/MM/yyyy"
        return formatter
    }
}

@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var series: DicomSeries?
}
@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var number: NSNumber!
    @NSManaged var study: DicomStudy?
    @NSManaged var images: NSSet?
    /// The study whose images the store does not answer.
    nonisolated(unsafe) static var unreadable: DicomStudy?
    @objc func isDistant() -> Bool { false }
    func sortedImages() -> [Any]! { study === DicomSeries.unreadable ? nil : images?.allObjects }
}
@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var name: String!
    @NSManaged var date: Date!
    @NSManaged var lockedStudy: NSNumber!
    @NSManaged var series: NSSet?
    @objc func isDistant() -> Bool { false }
    func allSeries() -> NSArray! {
        ((series?.allObjects ?? []) as? [DicomSeries] ?? []).sorted { $0.number.intValue < $1.number.intValue } as NSArray
    }
    func imageSeries() -> NSArray! { allSeries() }
    class func imagesBeforeDocuments(_ series: NSArray) -> NSArray { series }
}
@objc(DicomAlbum) final class DicomAlbum: NSManagedObject {}

final class DicomDatabase {
    let managedObjectContext: NSManagedObjectContext?
    let isReadOnly = false, name: String? = nil, baseDirPath: String! = nil
    init(_ context: NSManagedObjectContext) { managedObjectContext = context }
    func isLocal() -> Bool { true }
    static func activeLocal() -> DicomDatabase? { shown }
}
enum FederatedStudySearch { static func database(of item: Any?, shown: DicomDatabase?) -> DicomDatabase? { shown } }
enum FederatedSearch { static func displayOrigin(name: String?, path: String?) -> String { "" } }
let model: NSManagedObjectModel = {
    func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = type
        attribute.isOptional = true
        return attribute
    }
    func entity(_ name: String, _ attributes: [NSAttributeDescription]) -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = name
        entity.managedObjectClassName = "Dicom" + name
        entity.properties = attributes
        return entity
    }
    func relate(_ parent: NSEntityDescription, _ many: String, _ child: NSEntityDescription, _ one: String) {
        let down = NSRelationshipDescription(), up = NSRelationshipDescription()
        (down.name, down.destinationEntity, down.maxCount, down.deleteRule) = (many, child, 0, .cascadeDeleteRule)
        (up.name, up.destinationEntity, up.maxCount, up.deleteRule) = (one, parent, 1, .nullifyDeleteRule)
        (down.isOptional, up.isOptional) = (true, true)
        (down.inverseRelationship, up.inverseRelationship) = (up, down)
        parent.properties.append(down)
        child.properties.append(up)
    }
    let study = entity("Study", [attribute("name", .stringAttributeType), attribute("date", .dateAttributeType),
                                  attribute("lockedStudy", .booleanAttributeType)])
    let series = entity("Series", [attribute("number", .integer32AttributeType)]), image = entity("Image", [])
    relate(study, "series", series, "study")
    relate(series, "images", image, "series")
    let model = NSManagedObjectModel()
    model.entities = [study, series, image]
    return model
}()
@MainActor func openStore() -> NSManagedObjectContext {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    return context
}
nonisolated(unsafe) let store = MainActor.assumeIsolated { openStore() }
nonisolated(unsafe) let shown: DicomDatabase? = DicomDatabase(store)

@discardableResult func addStudy(_ name: String, imagesOfSeries: [Int]) -> DicomStudy {
    let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: store) as! DicomStudy
    study.name = name
    study.date = Date(timeIntervalSince1970: 1_773_273_600) // 12 March 2026
    for (number, count) in imagesOfSeries.enumerated() {
        let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: store) as! DicomSeries
        series.number = NSNumber(value: number)
        series.study = study
        for _ in 0..<count {
            (NSEntityDescription.insertNewObject(forEntityName: "Image", into: store) as! DicomImage).series = series
        }
    }
    return study
}

@MainActor func makeOutline(_ rows: NSOutlineViewDataSource) -> NSOutlineView {
    let outline = NSOutlineView()
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.allowsMultipleSelection = true
    outline.dataSource = rows
    outline.reloadData()
    return outline
}

/// The database window: its study list, and the selection the deletion used to go by.
@MainActor final class BrowserController: NSObject, NSOutlineViewDataSource {
    var horos_outlineViewArray: [Any]?
    var horos_databaseOutline: NSOutlineView?
    var database: DicomDatabase? = shown
    var horos_databaseIvar: DicomDatabase? { database }
    let horos_oMatrix: NSMatrix? = nil
    let horos_animationCheck: NSButton? = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let horos_albumTable: NSTableView? = nil
    let horos_comparativeTable: NSTableView? = nil
    let window: NSWindow? = nil
    lazy var deletion = StudyDeletionJob(browser: self)
    lazy var viewerOpener = ViewerOpener(browser: self)

    init(_ studies: [DicomStudy]) {
        horos_outlineViewArray = studies
        super.init()
        horos_databaseOutline = makeOutline(self)
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? horos_outlineViewArray?.count ?? 0 : (item as? DicomStudy)?.allSeries().count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? DicomStudy)?.allSeries()[index] ?? horos_outlineViewArray![index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is DicomStudy }
    func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? { nil }

    // The list is built again with the rows that were selected.
    func showEntireDatabase() {
        let selected = horos_databaseOutline!.selectedRowIndexes
        horos_databaseOutline!.reloadData()
        horos_databaseOutline!.selectRowIndexes(selected, byExtendingSelection: false)
    }
    func childrenArray(_ item: Any!, onlyImages: Bool) -> [Any]! { DatabaseItemChildren.children(of: item, onlyImages: onlyImages) }
    func childrenArray(_ item: Any!) -> [Any]! { DatabaseItemChildren.children(of: item) }
    func studyOfRow(_ item: Any?) -> Any? { (item as? DicomSeries)?.study ?? item }
    func albumArray() -> [Any]? { [] }
    func outlineViewSelectionDidChange(_ notification: Notification?) {}
    func matrixDisplayIcons(_ sender: Any?) {}
    func matrixPressed(_ sender: Any?) {}
    func isThumbnailMenuItem(_ sender: Any?) -> Bool { false }
    func files(forDatabaseMatrixSelection images: NSMutableArray, onlyImages: Bool) -> [Any] { [] }
    func files(forDatabaseOutlineSelection images: NSMutableArray, treeObjects: NSMutableSet, onlyImages: Bool) -> [Any] {
        let rows = horos_databaseOutline!.selectedRowIndexes.map { horos_databaseOutline!.item(atRow: $0) as! NSManagedObject }
        SelectedRowImages.gather(rows, images: images, tree: treeObjects, onlyImages: onlyImages, browser: self)
        return []
    }
    func delItem(_ sender: Any?) { deletion.deleteSelection(sender: sender) }
    func findAndSelectFile(_ path: String!, image: DicomImage!, shouldExpand: Bool, extendingSelection: Bool) -> Bool {
        viewerOpener.findAndSelectFile(path, image: image, expand: shouldExpand, extendingSelection: extendingSelection)
    }
}

/// The images of rows of the list; the real one is run by tests/test-list-delete-empty-studies.py.
@MainActor enum SelectedRowImages {
    static func gather(_ rows: [NSManagedObject], images: NSMutableArray, tree: NSMutableSet, onlyImages: Bool, browser: BrowserController) {
        for item in rows {
            for each in item is DicomStudy ? browser.childrenArray(item, onlyImages: onlyImages) ?? [] : [item] {
                images.addObjects(from: browser.childrenArray(each, onlyImages: onlyImages) ?? [])
            }
            tree.add(item)
        }
    }
}

@MainActor final class StudyDeletionJob {
    let browser: BrowserController
    /// The patients of the images handed over, and those of the rows without one.
    var deleted: Set<String> = [], rows: Set<String> = []
    init(browser: BrowserController) { self.browser = browser }
    /// The questions follow, about locked studies, albums, sends and linked files
    /// (tests/test-list-delete-empty-studies.py): any may end the deletion here.
    @discardableResult func delete(_ objects: NSMutableArray?, tree: NSMutableSet?, in target: DicomDatabase? = nil) -> Bool {
        deleted.formUnion((objects as? [DicomImage] ?? []).compactMap { $0.series?.study?.name })
        rows.formUnion((tree?.allObjects as? [DicomStudy] ?? []).map(\.name))
        if store.hasChanges { deleted.insert("(deleted before the questions)") }
        return true
    }
    func proceedDelete(_ objects: [Any]?, tree: NSSet?) -> Bool {
        deleted.insert("(deleted before the questions)")
        try! store.save()
        return true
    }
    func removeFromAlbum(_ album: DicomAlbum?, in database: DicomDatabase?) {}
    func removeFromAlbum(_ album: DicomAlbum?, rows: [NSManagedObject], in database: DicomDatabase?) {}

    //DELETION
}

@MainActor final class ViewerOpener {
    let browser: BrowserController
    init(browser: BrowserController) { self.browser = browser }
    func image(atPath path: String) -> DicomImage? { nil }

    //NAVIGATION
}

class DCMTKStudyQueryNode: NSObject {
    let study: DicomStudy?
    init(_ study: DicomStudy?) { self.study = study }
}

/// The index of the local studies, forgotten when the deletion shows another database.
enum LocalStudyIndex { static func set(_ index: [String: [NSManagedObjectID]]?) {} }

/// The query window: its results, each with its local study or none.
@MainActor final class QueryController: NSObject, NSOutlineViewDataSource {
    struct Graph { let currentBrowser: BrowserController? }
    let processGraph: Graph
    var results: [DCMTKStudyQueryNode]
    lazy var outlineView: NSOutlineView = makeOutline(self)
    init(_ results: [DCMTKStudyQueryNode], browser: BrowserController) {
        self.results = results
        processGraph = Graph(currentBrowser: browser)
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? results.count : 0 }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { results[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
    func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? { nil }
    func localStudy(_ item: Any?, context: NSManagedObjectContext?) -> [Any]? { (item as? DCMTKStudyQueryNode)?.study.map { [$0] } ?? [] }
    static func log(_ error: Error, _ function: String) { print("error:", error) }

    //QUERY
}

//CHILDREN

MainActor.assumeIsolated {
    _ = NSApplication.shared
    var failures = 0
    func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: " + what); failures += 1 } }

    let listed = (0..<8).map { addStudy("Listed \($0)", imagesOfSeries: [2, 1]) }
    let unlisted = addStudy("Unlisted", imagesOfSeries: [2])
    let emptyFirst = addStudy("Empty first series", imagesOfSeries: [0, 2])
    let empty = addStudy("Empty", imagesOfSeries: [0])
    let gone = addStudy("Gone", imagesOfSeries: [1])
    let percent = addStudy("100%@ %d", imagesOfSeries: [1])
    percent.date = nil
    let emptyToo = addStudy("Empty too", imagesOfSeries: [0, 0])
    let emptyLocked = addStudy("Empty and locked", imagesOfSeries: [0])
    emptyLocked.lockedStudy = true
    try! store.save()
    let browser = BrowserController(listed + [emptyFirst, empty])
    let list = browser.horos_databaseOutline!
    let results = listed + [unlisted, emptyFirst, empty, gone, percent, emptyToo, emptyLocked]
    // Then a study that is not local, and one of the list again, from another node.
    let notLocal = results.count, listed5Again = notLocal + 1
    let window = QueryController(results.map { DCMTKStudyQueryNode($0) } + [DCMTKStudyQueryNode(nil), DCMTKStudyQueryNode(listed[5])], browser: browser)

    /// Selects `rows` in the study list, `last` after the others.
    @MainActor func select(_ rows: IndexSet, last: Int) {
        list.selectRowIndexes(rows.subtracting([last]), byExtendingSelection: false)
        list.selectRowIndexes([last], byExtendingSelection: true)
        precondition(list.selectedRowIndexes == rows && list.selectedRow == last, "the outline does not say which row was selected last")
    }
    /// What is deleted when the query window asks for `asked`, rows of its results.
    @MainActor func delete(_ asked: IndexSet, answer: Int = HorosAlertDefaultResponse) -> Set<String> {
        window.outlineView.selectRowIndexes(asked, byExtendingSelection: false)
        HorosAlertPanel.answer = answer
        HorosAlertPanel.messages = []
        browser.deletion.deleted = []
        browser.deletion.rows = []
        browser.horos_animationCheck?.state = .on
        window.deleteSelection(nil)
        check(browser.horos_animationCheck?.state == .on, "the thumbnails' animation stays off")
        return browser.deletion.deleted
    }
    @MainActor func names(_ rows: IndexSet) -> Set<String> { Set(rows.map { results[$0].name }) }

    // The studies asked for, wherever they are in the list's selection.
    for last in 2...4 {
        for asked in [[2], [3], [4], [4, 6], [6], [2, 4], [2, 3, 4]] as [IndexSet] {
            select([2, 3, 4], last: last)
            let deleted = delete(asked)
            let label = "2, 3, 4 selected, \(last) last, and \(asked.map(String.init).joined(separator: ", ")) asked"
            check(deleted == names(asked), "\(label): \(deleted.sorted()) deleted")
            check(list.selectedRowIndexes == [2, 3, 4], "\(label): the list has \(Array(list.selectedRowIndexes)) selected")
            check(HorosAlertPanel.messages.count == 1, "\(label): \(HorosAlertPanel.messages.count) questions")
        }
    }

    // Studies the list, or the first series, does not lead to.
    select([2, 3], last: 3)
    var deleted = delete([8])
    check(deleted == ["Unlisted"], "a study that is not in the list: \(deleted.sorted()) deleted")
    deleted = delete([1, 8])
    check(deleted == ["Listed 1", "Unlisted"], "one of the list and one that is not in it: \(deleted.sorted()) deleted")
    select([2, 3], last: 3)
    deleted = delete([9])
    check(deleted == ["Empty first series"], "a study whose first series has no image: \(deleted.sorted()) deleted")
    select([2, 3], last: 3)
    deleted = delete([10])
    check(deleted.isEmpty && browser.deletion.rows == ["Empty"], "a study without any image: \(deleted.sorted()) and the rows \(browser.deletion.rows.sorted()) deleted")
    deleted = delete([5, 13, 14])
    check(deleted == ["Listed 5"] && browser.deletion.rows == ["Empty too", "Empty and locked"],
          "two without any image and one with some: \(deleted.sorted()) and the rows \(browser.deletion.rows.sorted()) deleted")
    check([empty, emptyToo, emptyLocked].allSatisfy { $0.managedObjectContext != nil && !$0.isDeleted }, "a study without images went before the questions")
    select([2, 3], last: 3)
    DicomSeries.unreadable = listed[7]
    deleted = delete([6, 7])
    DicomSeries.unreadable = nil
    check(deleted == ["Listed 6"] && browser.deletion.rows.isEmpty && listed[7].managedObjectContext != nil,
          "one whose images could not be read: \(deleted.sorted()) deleted, and \(listed[7].managedObjectContext == nil ? "itself" : "not itself")")
    select([2, 3], last: 3)
    deleted = delete([5, notLocal])
    check(deleted == ["Listed 5"], "one that is not local among those asked for: \(deleted.sorted()) deleted")
    select([2, 3], last: 3)
    deleted = delete([notLocal])
    check(deleted.isEmpty && HorosAlertPanel.messages.isEmpty, "none is local: \(deleted.sorted()) deleted, \(HorosAlertPanel.messages)")

    // The question, and its answer.
    select([2, 3, 4], last: 4)
    deleted = delete([4], answer: HorosAlertAlternateResponse)
    check(deleted.isEmpty && browser.deletion.rows.isEmpty, "Cancel: \(deleted.sorted()) deleted")
    let one = "Are you sure you want to delete the local images of this study?\r\r"
    check(HorosAlertPanel.messages == [one + "Listed 4 \u{2014} 12/03/2026"], "the question about one study: \(HorosAlertPanel.messages)")
    _ = delete([12], answer: HorosAlertAlternateResponse)
    check(HorosAlertPanel.messages == [one + "100%@ %d"], "a name with percent signs and no date: \(HorosAlertPanel.messages)")
    _ = delete([5, listed5Again], answer: HorosAlertAlternateResponse)
    check(HorosAlertPanel.messages == [one + "Listed 5 \u{2014} 12/03/2026"], "one study found on two nodes: \(HorosAlertPanel.messages)")
    _ = delete([4, 6, 8], answer: HorosAlertAlternateResponse)
    check(HorosAlertPanel.messages == ["Are you sure you want to delete the local images of 3 studies?"],
          "the question about three studies: \(HorosAlertPanel.messages)")
    HorosAlertPanel.meanwhile = {
        store.delete(gone)
        try! store.save()
    }
    deleted = delete([6, 11])
    HorosAlertPanel.meanwhile = {}
    check(deleted == ["Listed 6"], "a study gone while the question was up: \(deleted.sorted()) deleted")

    // The list's own deletion takes its selection, with its own question.
    select([2, 3, 4], last: 4)
    HorosAlertPanel.messages = []
    browser.deletion.deleted = []
    browser.delItem(nil)
    check(browser.deletion.deleted == names([2, 3, 4]), "the list's own deletion: \(browser.deletion.deleted.sorted())")
    let selectedLines = "Are you sure you want to delete the selected images? (Selected Lines)\r\r"
    check(HorosAlertPanel.messages == [selectedLines + "3 studies"], "the list's own question: \(HorosAlertPanel.messages)")

    // The list is made again while its question is up, without the study
    // selected: the outline has another one selected when the user agrees.
    for (asked, left) in [(3, [3]), (7, [7]), (3, [2, 3, 4])] as [(Int, [Int])] {
        let before = browser.horos_outlineViewArray
        select([asked], last: asked)
        HorosAlertPanel.messages = []
        browser.deletion.deleted = []
        browser.deletion.rows = []
        HorosAlertPanel.meanwhile = {
            browser.horos_outlineViewArray = (before as! [DicomStudy]).filter { study in !left.contains { listed[$0] === study } }
            list.reloadData()
            list.selectRowIndexes([1], byExtendingSelection: false)
        }
        browser.delItem(nil)
        HorosAlertPanel.meanwhile = {}
        check(browser.deletion.deleted == ["Listed \(asked)"] && browser.deletion.rows == ["Listed \(asked)"],
              "\(asked) asked about, and \(left) out of the list meanwhile: \(browser.deletion.deleted.sorted()) deleted")
        check(HorosAlertPanel.messages == [selectedLines + "Listed \(asked) \u{2014} 12/03/2026"], "the question about one row: \(HorosAlertPanel.messages)")
        browser.horos_outlineViewArray = before
        list.reloadData()
    }
    // One that went meanwhile, from the database too, is not looked for again.
    let leaving = addStudy("Leaving", imagesOfSeries: [1])
    try! store.save()
    browser.horos_outlineViewArray = [leaving] + (browser.horos_outlineViewArray ?? [])
    list.reloadData()
    select([0], last: 0)
    browser.deletion.deleted = []
    browser.deletion.rows = []
    HorosAlertPanel.meanwhile = {
        browser.horos_outlineViewArray?.removeFirst()
        store.delete(leaving)
        try! store.save()
        list.reloadData()
    }
    browser.delItem(nil)
    HorosAlertPanel.meanwhile = {}
    check(browser.deletion.deleted.isEmpty && browser.deletion.rows.isEmpty, "the row in the place of one that went: \(browser.deletion.deleted.sorted()) deleted")
    // The row of a series: its study is named, and its images alone go.
    list.expandItem(listed[5])
    let seriesRow = list.row(forItem: listed[5].allSeries()[0])
    select([seriesRow], last: seriesRow)
    HorosAlertPanel.messages = []
    browser.delItem(nil)
    check(browser.deletion.deleted == ["Listed 5"] && HorosAlertPanel.messages == [selectedLines + "Listed 5 \u{2014} 12/03/2026"],
          "a series: \(browser.deletion.deleted.sorted()) deleted, \(HorosAlertPanel.messages)")
    list.collapseItem(listed[5])

    // A study found in the list is the only row selected, unless the selection is extended.
    func image(of study: DicomStudy, series: Int = 0) -> DicomImage {
        ((study.allSeries()[series] as! DicomSeries).images!.anyObject() as! DicomImage)
    }
    for last in 2...4 {
        select([2, 3, 4], last: last)
        _ = browser.findAndSelectFile(nil, image: image(of: listed[4]), shouldExpand: false, extendingSelection: false)
        check(list.selectedRowIndexes == [4], "found, with 2, 3, 4 selected and \(last) last: \(Array(list.selectedRowIndexes))")
    }
    select([2, 3, 4], last: 4)
    _ = browser.findAndSelectFile(nil, image: image(of: listed[6]), shouldExpand: false, extendingSelection: true)
    check(list.selectedRowIndexes == [2, 3, 4, 6], "found, extending the selection: \(Array(list.selectedRowIndexes))")
    check(!browser.findAndSelectFile(nil, image: image(of: unlisted), shouldExpand: false, extendingSelection: false)
          && list.selectedRowIndexes == [2, 3, 4, 6], "a study that is not in the list changes its selection: \(Array(list.selectedRowIndexes))")
    list.expandItem(listed[7])
    let row = list.row(forItem: listed[7].allSeries()[1])
    select([2, row], last: row)
    _ = browser.findAndSelectFile(nil, image: image(of: listed[7], series: 1), shouldExpand: true, extendingSelection: false)
    check(list.selectedRowIndexes == [row], "a series found, with another row selected: \(Array(list.selectedRowIndexes))")

    if failures > 0 { exit(1) }
    print("PASS: the query window deletes the studies it asked for, whatever the study list has selected or lists; "
          + "its question names the study or counts them; a study found in the list is the only row selected")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-query-delete-') as tmp:
    work = Path(tmp)
    source = DRIVER.replace('//DELETION', DELETION).replace('//NAVIGATION', NAVIGATION).replace('//QUERY', QUERY).replace('//CHILDREN', CHILDREN)
    (work / 'main.swift').write_text(source, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(work / 'main.swift'),
                            str(root / 'Horos/Sources/OutlineSelectionRestore.swift'),
                            *isix_modules.module_flags('IsiXDatabase', work / 'modules'), '-o', str(work / 'driver')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit('FAIL: does not compile:\n' + built.stderr[-3500:])
    done = subprocess.run([str(work / 'driver')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(done.stdout)
    if done.returncode:
        sys.exit(f'FAIL: ended with {done.returncode}\n{done.stderr[-2000:]}')
