#!/usr/bin/env python3
"""The history and the preview of the selected row follow what changes under it.

The history beside the thumbnails was searched again only when another row was
selected. With the patient of the selected study corrected in the metadata
window, it kept the former patient, whose new studies then joined those of the
corrected one, and the preview kept the ID and the age its frames were read
with. A study deleted, or merged into another, stayed in it as a row without a
name and with no image.

Runs, compiled from the sources over Core Data and a table view, the selection
of the study list (showOutlineSelection of BrowserController), the table of
PatientHistoryList and what the metadata window asks of it, what
BrowserPreviewPane remembers of the patient of its thumbnails, and what the
refresh of the study list does with the table. The search is a fetch by the
patient identifier, and the thumbnails are only counted.

- the patient corrected and the list refreshed: the history of the new patient,
  under its name, and the thumbnails made again, once;
- another spelling of the name, the same patient: the title and the thumbnails;
- nothing changed: no search and no thumbnail;
- a study merged into the selected one or deleted: its row goes, the study
  selected stays selected, and no study is selected in the list by it;
- the metadata window: at once, and a study that is not the selected one leaves
  the history, or joins it;
- a study selected that the history does not have, as one of a node before the
  nodes answer or a local one beyond the limit: no row is selected and no other
  study is, in the history or in the list; its row is once it comes.

`<git revision>` as an optional argument takes the sources of that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from importlib import util
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from isix_modules import module_flags  # noqa: E402

spec = util.spec_from_file_location('swift_idiom_indicator', root / 'tools/swift-idiom-indicator.py')
indicator = util.module_from_spec(spec)
spec.loader.exec_module(indicator)
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = f'Horos/Sources/{name}'
    if revision is None:
        return (root / path).read_text(encoding='utf-8')
    return subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')


def member(source, signature, required=True):
    """A declaration of Swift, from the line of `signature` through its closing brace."""
    if signature not in source:
        if required and revision is None:
            sys.exit(f'FAIL: {signature} is gone; this test needs a new look')
        return ''
    at = source.rindex('\n', 0, source.index(signature)) + 1
    code = indicator.swift_code(source)
    depth, index = 0, code.index('(', at)
    while True:
        depth += {'(': 1, ')': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            break
    depth, index = 0, code.index('{', index)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


def line(source, pattern):
    found = re.search(pattern, source, re.MULTILINE)
    return found.group(0) + '\n' if found else ''


history, selection = read('PatientHistoryList.swift'), read('BrowserController+OutlineSelection.swift')
listing, pane, window = read('StudyListContent.swift'), read('BrowserPreviewPane.swift'), read('XMLController.swift')

refresh = member(listing, 'func refresh(whileHidden: Bool) -> String? {')
drawn = re.search(r'databaseOutline\.reloadData\(\)\n(\s*browser\..+)\n', refresh)
if not drawn:
    sys.exit('FAIL: the refresh of the list no longer draws the history after the list; this test needs a new look')
if revision is None and 'browser?.patientHistory.studiesEdited()' not in member(window, 'func updateDB(_ files: NSArray?'):
    sys.exit('FAIL: the metadata window no longer shows the studies it edited in the history')

pieces = {
    'HISTORY': ''.join(member(history, signature) for signature in (
        'func clear() {', 'func selectionChanged(to', 'func selectedStudyRefreshed(', 'func studiesEdited() {', 'func reload() {', 'private func display(_ studies',
        'private func setHeader(', 'private func studyUIDs()')),
    'SELECTION': ''.join(member(selection, signature) for signature in (
        'func isSameRow(', 'private func showOutlineSelection() {')),
    'SHOWS_FORMER': line(pane, r'^    private var thumbnailsPatient: StudyPatient\?$') + member(pane, 'func showsFormerPatient('),
    'THUMBNAILS_SHOWN': line(member(pane, 'func showThumbnails(of item'), r'^\s*thumbnailsPatient = .+$'),
    'NO_THUMBNAILS': line(member(pane, 'func showNoThumbnails() {'), r'^\s*thumbnailsPatient = nil$'),
    'PATIENT_OF_STUDY': member((root / 'Horos/Sources/StudyPatient.swift').read_text(encoding='utf-8'), 'init(of study: DicomStudy) {'),
    'LIST_DRAWN': drawn.group(1),
}

SOURCE = r'''
import AppKit
import CoreData
import IsiXDatabase

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var studyInstanceUID: String?, patientUID: String?, patientID: String?, name: String?, dateOfBirth: Date?, date: Date?
    @objc var type: String { "Study" }
    @objc var noFiles: NSNumber { 2 }
}
struct StudyPatient: Equatable {
    var name: String?, id: String?, birthDate: Date?
PATIENT_OF_STUDY
}
func rowValue(_ item: Any?, _ key: String) -> Any? { (item as? NSObject)?.value(forKey: key) }
func isRowType(_ item: Any?, _ type: String) -> Bool { rowValue(item, "type") as? String == type }
enum BrowserObjC { static func intValue(_ value: Any?) -> Int32 { (value as? NSNumber)?.int32Value ?? 0 } }
final class DicomDatabase {}
enum FederatedStudySearch { static func origin(of item: Any?, besides shown: DicomDatabase?) -> DicomDatabase? { nil } }
enum DatabaseSidebarHeaderView { static func install(in table: NSTableView) {} }
@MainActor final class ViewerController {
    static func getDisplayed2DViewers() -> [Any]? { nil }
    func comparativeRefresh(_ patientUID: String?) {}
}
struct PreferencesSource { static let process = PreferencesSource(); let preferences = Preferences() }
struct Preferences { subscript(_ key: DatabasePreferences) -> Bool { false } }
enum DatabasePreferences { case displaySamePatientWithColorBackground }
extension Notification.Name { static let OsirixNewStudySelected = Notification.Name("OsirixNewStudySelected") }

@MainActor final class PatientHistoryList {
    private unowned let browser: BrowserController
    private var historyOrigin: DicomDatabase?
    private var table: NSTableView? { browser.horos_comparativeTable }
    var searches = 0
    /// Studies the search leaves out: of a node that has not answered, or beyond the limit.
    var absent: Set<String> = []
    init(browser: BrowserController) { self.browser = browser }
    /// The studies of the patient in the store, the latest first, while it is the one shown.
    func search(_ subject: Any?) {
        guard let id = subject as? NSManagedObjectID, let study = try? browser.context.existingObject(with: id) as? DicomStudy,
              let uid = study.patientUID, uid == browser.comparativePatientUID else { return }
        searches += 1
        let request = NSFetchRequest<DicomStudy>(entityName: "Study")
        request.predicate = NSPredicate(format: "patientUID == %@", uid)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        display(try! browser.context.fetch(request).filter { !absent.contains($0.studyInstanceUID ?? "") })
    }
HISTORY
}

@MainActor final class BrowserPreviewPane {
    unowned let browser: BrowserController
    var made = 0
    init(browser: BrowserController) { self.browser = browser }
SHOWS_FORMER
    func showThumbnails(of item: Any, sameRow: Bool) {
        made += 1
THUMBNAILS_SHOWN
    }
    func showNoThumbnails() {
NO_THUMBNAILS
    }
}

@MainActor final class BrowserController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let context: NSManagedObjectContext
    let horos_databaseIvar: DicomDatabase? = DicomDatabase()
    let horos_comparativeTable: NSTableView? = NSTableView()
    let horos_databaseOutline: NSOutlineView? = nil, horos_splitViewVert: NSSplitView? = nil, horos_oMatrix: NSMatrix? = nil
    var horos_cachedFilesForDatabaseOutlineSelectionSelectedFiles: Any?, horos_cachedFilesForDatabaseOutlineSelectionCorrespondingObjects: Any?
    var horos_cachedFilesForDatabaseOutlineSelectionTreeObjects: Any?, horos_cachedFilesForDatabaseOutlineSelectionIndex: Any?
    var horos_previousItem: Any?, horos_previousNoOfFiles = 0, horos_DatabaseIsEdited = false, horos_ROIsAndKeyImagesButtonAvailable = false
    var horos_dontSelectStudyFromComparativeStudies = false, distantStudyMessage = ""
    var comparativePatientUID: String?, comparativeStudies: [Any]?
    lazy var patientHistory = PatientHistoryList(browser: self)
    lazy var previewPane = BrowserPreviewPane(browser: self)
    /// The row selected in the study list, and the studies its history ordered selected there.
    var selected: DicomStudy?, ordered: [DicomStudy] = []

    init(_ context: NSManagedObjectContext) {
        self.context = context
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Cell"))
        horos_comparativeTable!.addTableColumn(column)
        horos_comparativeTable!.dataSource = self
        horos_comparativeTable!.delegate = self
    }
    func numberOfRows(in tableView: NSTableView) -> Int { comparativeStudies?.count ?? 0 }
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? { nil }
    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = horos_comparativeTable!.selectedRow, studies = comparativeStudies ?? []
        if row >= 0, row < studies.count, !horos_dontSelectStudyFromComparativeStudies, let study = studies[row] as? DicomStudy, study !== selected {
            ordered.append(study)
        }
    }
    func selectedOutlineItem() -> Any? { selected }
    func studyOfRow(_ item: Any?) -> Any? { item }
    func isDistantRow(_ item: Any?) -> Bool { false }
    func comparativeSearchObject(_ study: Any?) -> Any? { (study as? DicomStudy)?.objectID }
    func resetROIsAndKeysButton() {}
    func resizeSplitViewVert() {}
    func announceListSelection() { showOutlineSelection() }
SELECTION
    /// What the refresh of the study list does with the history and the selection.
    func refreshList() {
        let browser = self
LIST_DRAWN
        announceListSelection()
    }

    // MARK: What is on the screen

    var rows: [String] { (comparativeStudies ?? []).map { ($0 as? DicomStudy)?.studyInstanceUID ?? "unnamed" } }
    var title: String { horos_comparativeTable!.tableColumns[0].headerCell.stringValue }
    var highlighted: String? { let row = horos_comparativeTable!.selectedRow; return rows.indices.contains(row) ? rows[row] : nil }
}

func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
    let made = NSAttributeDescription()
    made.name = name; made.attributeType = type; made.isOptional = true
    return made
}
let entity = NSEntityDescription()
entity.name = "Study"
entity.managedObjectClassName = "DicomStudy"
entity.properties = ["studyInstanceUID", "patientUID", "patientID", "name"].map { attribute($0, .stringAttributeType) }
    + ["dateOfBirth", "date"].map { attribute($0, .dateAttributeType) }
let model = NSManagedObjectModel()
model.entities = [entity]

var failed = false
@MainActor final class World {
    let what: String, context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    let browser: BrowserController
    init(_ what: String) {
        self.what = what
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        context.persistentStoreCoordinator = coordinator
        browser = BrowserController(context)
    }
    @discardableResult func study(_ uid: String, _ name: String, day: Double) -> DicomStudy {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
        study.studyInstanceUID = uid
        study.date = Date(timeIntervalSinceReferenceDate: day * 86400)
        give(study, name)
        return study
    }
    func give(_ study: DicomStudy, _ name: String) {
        study.name = name; study.patientID = "ID " + name; study.patientUID = "UID " + name
        try! context.save()
    }
    func select(_ study: DicomStudy) { browser.selected = study; browser.announceListSelection() }
    func remove(_ study: DicomStudy) { context.delete(study); try! context.save() }
    func check(_ rows: [String], _ title: String, highlighted: String, searches: Int, thumbnails: Int) {
        let shown = "\(browser.rows) \(browser.title) [\(browser.highlighted ?? "-")] searches \(browser.patientHistory.searches) thumbnails \(browser.previewPane.made) ordered \(browser.ordered.count)"
        let expected = "\(rows) \(title) [\(highlighted)] searches \(searches) thumbnails \(thumbnails) ordered 0"
        if shown != expected { print("failed: \(what):\n  shown    \(shown)\n  expected \(expected)"); failed = true }
    }
}

MainActor.assumeIsolated {
    do {
        let w = World("the patient of the selected study corrected")
        let a = w.study("A", "WRONG", day: 3), _ = w.study("B", "WRONG", day: 2), _ = w.study("C", "RIGHT", day: 1)
        w.select(a)
        w.check(["A", "B"], "WRONG", highlighted: "A", searches: 1, thumbnails: 1)
        w.give(a, "RIGHT")
        w.browser.refreshList()
        w.check(["A", "C"], "RIGHT", highlighted: "A", searches: 2, thumbnails: 2)
        w.browser.refreshList()
        w.check(["A", "C"], "RIGHT", highlighted: "A", searches: 2, thumbnails: 2)
    }
    do {
        let w = World("another spelling of the name")
        let a = w.study("A", "JOSE", day: 1)
        w.select(a)
        a.name = "JOSÉ"
        try! w.context.save()
        w.browser.refreshList()
        w.check(["A"], "JOSÉ", highlighted: "A", searches: 1, thumbnails: 2)
    }
    do {
        let w = World("the selected study absent from the history, then in it")
        _ = w.study("A", "ONE", day: 3); let n = w.study("N", "ONE", day: 2); _ = w.study("B", "ONE", day: 1)
        w.browser.patientHistory.absent = ["N"]
        w.select(n)
        w.check(["A", "B"], "ONE", highlighted: "-", searches: 1, thumbnails: 1)
        w.browser.patientHistory.absent = []
        w.browser.patientHistory.search(n.objectID)
        w.check(["A", "N", "B"], "ONE", highlighted: "N", searches: 2, thumbnails: 1)
        w.browser.patientHistory.absent = ["N"]
        w.browser.patientHistory.search(n.objectID)
        w.check(["A", "B"], "ONE", highlighted: "-", searches: 3, thumbnails: 1)
    }
    do {
        let w = World("studies merged into the selected one, or deleted")
        let a = w.study("A", "ONE", day: 4), b = w.study("B", "ONE", day: 3), c = w.study("C", "ONE", day: 2), d = w.study("D", "ONE", day: 1)
        w.select(c)
        w.check(["A", "B", "C", "D"], "ONE", highlighted: "C", searches: 1, thumbnails: 1)
        w.remove(a)
        w.browser.refreshList()
        w.check(["B", "C", "D"], "ONE", highlighted: "C", searches: 1, thumbnails: 1)
        w.remove(b); w.remove(d)
        w.browser.refreshList()
        w.check(["C"], "ONE", highlighted: "C", searches: 1, thumbnails: 1)
    }
#if EDITS
    do {
        let w = World("studies corrected in the metadata window")
        let a = w.study("A", "ONE", day: 3), b = w.study("B", "ONE", day: 2), c = w.study("C", "TWO", day: 1)
        w.select(a)
        w.give(b, "TWO")
        w.browser.patientHistory.studiesEdited()
        w.check(["A"], "ONE", highlighted: "A", searches: 2, thumbnails: 1)
        w.give(c, "ONE")
        w.browser.patientHistory.studiesEdited()
        w.check(["A", "C"], "ONE", highlighted: "A", searches: 3, thumbnails: 1)
        w.give(a, "TWO")
        w.browser.patientHistory.studiesEdited()
        w.check(["A", "B"], "TWO", highlighted: "A", searches: 4, thumbnails: 2)
    }
#endif
}
print(failed ? "FAILED" : "ok")
exit(failed ? 1 : 0)
'''
source = re.sub(r'^(%s)$' % '|'.join(pieces), lambda found: pieces[found.group(1)].rstrip('\n'), SOURCE, flags=re.MULTILINE)

with tempfile.TemporaryDirectory(prefix='horos-history-edits-') as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(source, encoding='utf-8')
    target = ['-target', 'arm64-apple-macos15.0']
    built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', *target, *module_flags('IsiXDatabase', work / 'modules', target),
                            *(['-D', 'EDITS'] if 'func studiesEdited()' in history else []), str(work / 'main.swift'),
                            '-framework', 'AppKit', '-framework', 'CoreData', '-o', str(work / 'test')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the harness does not compile\n' + built.stderr[-5000:])
    run = subprocess.run([str(work / 'test')], capture_output=True, text=True, timeout=120)
    if run.returncode or not run.stdout.strip().endswith('ok'):
        sys.exit('FAIL\n' + (run.stdout[-6000:] + run.stderr[-1500:]).strip())
print('PASS: the history and the preview of the selected row follow a corrected patient, and the history leaves out the studies deleted or merged')
