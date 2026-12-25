#!/usr/bin/env python3
""""Regenerate Auto Comments" on a selection walks each selected row once and fills each study once.

AutoCommentRegenerator.swift's selection walk and its comment pass (from the
doc comment of `selection()` to the end of the class, and the settings struct)
are compiled as they are, with doubles for the browser, the database objects
and the DICOM file, against the real IsiXDatabase (AutoCommentRule), and
driven as the menu item drives them:
- rows: an outline of eight rows with 1, 2 and 3 non-contiguous rows selected
  must give exactly those rows, in ascending order, each once. The walk took
  the first row and then asked `integerGreaterThan(0)` again for every further
  row, so a second and third row repeated one of them.
- study and series: a study selected together with one of its series, then
  two series of one study, then a study and a series of another study. Each
  study and series must be listed once, and the study's comment must be the
  one read from its first image after the pass. A study listed twice was
  filled twice: the second time the candidate is no longer than the text
  just written, AutoCommentRule answers nil, and the comment was cleared.
- Cancel in the middle, study by study and series by series: the studies not
  reached yet keep their comments, in the database too, and no save on the way
  has a study without one. Run to its end, a study without series is cleared.
- the annotations SR of a study keeps its comments, and brings them back when a
  file is indexed: it is archived again, once for each study whose comment, or
  that of a series, is another one, when it has one already, also after Cancel.
- whose comments they are: the ones filled are marked in the folder of the
  database as copied from the files, which the automatic cleanup does not take
  for work of the user. One that already had that text is not.

`<git revision>` as an optional argument reads AutoCommentRegenerator.swift
from that revision, the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import isix_modules
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
PATH = 'Horos/Sources/AutoCommentRegenerator.swift'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

text = (subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{PATH}']).decode()
        if revision else (root / PATH).read_text())

settings = re.search(r'^private struct AutoCommentSettings\b.*?^}\n', text, re.M | re.S)
# From the question and the subjects it is about, where the revision has them together.
start = next(filter(None, (re.search(r'^    ///[^\n]*\n(?:    ///[^\n]*\n)*    private func ' + name + r'\(', text, re.M)
                           for name in ('askedSubjects', 'selection'))), None)
end = text.rstrip().rfind('\n}')
if not (settings and start and end > start.start()):
    print(f'FAIL: {PATH} has no AutoCommentSettings or selection() to compile', file=sys.stderr)
    sys.exit(1)
# The members are private to the class; the driver below, in the same file, calls them.
members = re.sub(r'\bprivate\b', 'fileprivate', text[start.start():end])

DOUBLES = r'''
import AppKit
import CoreData
import IsiXDatabase
import Synchronization

/// The files read, and at which of them the work is cancelled, as from Activity.
enum Reading {
    static let state = Mutex((count: 0, cancelledAt: 0))
}

final class BrowserController {
    var horos_databaseOutline: NSOutlineView?
}

final class DicomDatabase {
    let managedObjectContext: NSManagedObjectContext?
    init(_ context: NSManagedObjectContext) { managedObjectContext = context }
}

/// The question, and what happens while it is up.
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1
    static var answer = 1
    static var meanwhile: () -> Void = {}
    static func runInformational(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        meanwhile()
        return answer
    }
}

/// The real one reads the file; here an image's path is "comment:<text>".
final class DicomFile {
    let comment: String?
    init?(_ path: String?) {
        guard let path, path.hasPrefix("comment:") else { return nil }
        if Reading.state.withLock({ $0.count += 1; return $0.count == $0.cancelledAt }) { Thread.current.cancel() }
        comment = String(path.dropFirst("comment:".count))
    }
    func element(forKey key: String) -> Any? { key == "commentsAutoFill" ? comment : nil }
}

enum DICOMSOPClass {
    static func isImageStorage(_ uid: String?) -> Bool { true }
    static func isPDF(_ uid: String?) -> Bool { false }
}

// The guards of HorosObjCException+Guards.swift, running each body.
enum HorosObjCException {
    @discardableResult
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func caught(_ body: () -> Void, catch handler: (NSException) -> Void) { body() }
    @discardableResult
    static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
    @discardableResult
    static func synchronized<T>(_ object: AnyObject?, _ body: () -> T) -> T { body() }
    @discardableResult
    static func raisingToCaller<T>(_ body: () -> T) -> T { body() }
    static func throwing<T, Failure: Error>(_ failure: (NSException) -> Failure, _ body: () throws -> T) throws -> T { try body() }
}

enum BrowserObjC {
    static func attempt(_ body: () -> Void) -> NSException? { body(); return nil }
    static func log(_ exception: NSException, _ context: String) {}
    static func log(_ exception: NSException, stack: Bool, _ context: String) {}
}

extension Thread {
    var progress: CGFloat { get { 0 } set {} }
}

@objc(DicomImage) final class DicomImage: NSObject {
    let path: String
    init(_ path: String) { self.path = path }
    func completePath() -> String? { path }
}

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var name: String?
    @NSManaged var series: NSSet?
    var studyInstanceUID: String! { name }
    /// The studies without an annotations SR, and the comments with which the others archived theirs.
    nonisolated(unsafe) static var withoutSR: Set<String> = []
    nonisolated(unsafe) static var archived: [String] = []
    func annotationsSRImage() -> DicomImage! { Self.withoutSR.contains(name ?? "") ? nil : DicomImage("") }
    func archiveAnnotationsAsDICOMSR() {
        Self.archived.append("\(name!): " + ([self] + (imageSeries() as! [NSManagedObject])).map { $0.value(forKey: "comment") as? String ?? "(none)" }.joined(separator: ", "))
    }
    func imageSeries() -> NSArray! {
        ((series?.allObjects as? [DicomSeries]) ?? []).sorted { ($0.name ?? "") < ($1.name ?? "") } as NSArray
    }
}

@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var name: String?
    @NSManaged var study: DicomStudy?
    @NSManaged var seriesSOPClassUID: String?
    var seriesInstanceUID: String! { name }
    var images: NSSet? = nil
}
'''

DRIVER = r'''
@MainActor final class AutoCommentRegenerator {
    fileprivate unowned let browser: BrowserController
    init(browser: BrowserController) { self.browser = browser }
''' + members + r'''
}

/// An outline whose rows are the items given, flat.
final class Rows: NSObject, NSOutlineViewDataSource {
    var items: [AnyObject]
    init(_ items: [AnyObject]) { self.items = items }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? items.count : 0 }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { items[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
}

@MainActor func outline(_ rows: Rows, selecting selected: [Int]) -> NSOutlineView {
    let view = NSOutlineView(frame: NSRect(x: 0, y: 0, width: 200, height: 400))
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
    view.addTableColumn(column)
    view.outlineTableColumn = column
    view.allowsMultipleSelection = true
    view.dataSource = rows
    view.reloadData()
    view.selectRowIndexes(IndexSet(selected), byExtendingSelection: false)
    return view
}

func model() -> NSManagedObjectModel {
    func attribute(_ name: String) -> NSAttributeDescription {
        let a = NSAttributeDescription(); a.name = name; a.attributeType = .stringAttributeType; a.isOptional = true; return a
    }
    let study = NSEntityDescription(), series = NSEntityDescription()
    study.name = "Study"; study.managedObjectClassName = "DicomStudy"
    series.name = "Series"; series.managedObjectClassName = "DicomSeries"
    let toSeries = NSRelationshipDescription(), toStudy = NSRelationshipDescription()
    toSeries.name = "series"; toSeries.destinationEntity = series; toSeries.minCount = 0; toSeries.maxCount = 0
    toSeries.deleteRule = .cascadeDeleteRule; toSeries.isOptional = true
    toStudy.name = "study"; toStudy.destinationEntity = study; toStudy.maxCount = 1; toStudy.isOptional = true
    toSeries.inverseRelationship = toStudy; toStudy.inverseRelationship = toSeries
    study.properties = [attribute("name"), attribute("comment"), toSeries]
    series.properties = [attribute("name"), attribute("comment"), attribute("seriesSOPClassUID"), toStudy]
    let model = NSManagedObjectModel(); model.entities = [study, series]
    return model
}

var failures = 0
@MainActor func check(_ ok: Bool, _ what: String) {
    print((ok ? "ok    " : "FAIL  ") + what)
    if !ok { failures += 1 }
}

// rows: 1, 2 and 3 non-contiguous rows of eight.
let plain = Rows((0..<8).map { "row \($0)" as NSString })
for selected in [[2], [1, 4], [0, 3, 6]] {
    let walked = AutoCommentRegenerator.rows(of: outline(plain, selecting: selected))
    check(walked == selected, "rows \(selected) walked as \(walked)")
}
check(AutoCommentRegenerator.rows(of: outline(plain, selecting: [])) == [], "no selection, no rows")

// study and series: two studies of two series each, flat in the outline.
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model())
_ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = coordinator

@MainActor func make(_ name: String) -> (DicomStudy, DicomSeries, DicomSeries) {
    let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
    study.name = name
    func series(_ number: Int) -> DicomSeries {
        let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context) as! DicomSeries
        series.name = "\(name) \(number)"
        series.study = study
        series.images = NSSet(object: DicomImage("comment:\(name) DESCRIPTION \(number)"))
        return series
    }
    return (study, series(1), series(2))
}
let (a, a1, a2) = make("A")
let (b, b1, _) = make("B")
try! context.save()
let flat = Rows([a, a1, a2, b, b1])
let folder = ProcessInfo.processInfo.environment["TMPDIR"]! // private_tmpdir's, of this run
func isCopied(_ object: NSManagedObject, _ study: DicomStudy) -> Bool {
    CommentsFromFiles(in: folder).include(["comment": object.value(forKey: "comment") as? String ?? "(none)"], study: study.name, series: (object as? DicomSeries)?.name)
}
fileprivate let studyLevel = AutoCommentSettings(field: "comment", studyLevel: true, seriesLevel: false, fromImages: true)

for (selected, what, filled) in [([0, 1], "study A and its series A 1", [a]),
                                 ([1, 2], "series A 1 and A 2", [a]),
                                 ([0, 4], "study A and series B 1", [a, b])] {
    for study in [a, b] { study.setValue("by hand", forKey: "comment") }
    let browser = BrowserController()
    browser.horos_databaseOutline = outline(flat, selecting: selected)
    let subjects = AutoCommentRegenerator(browser: browser).selection()
    check(subjects.studies == filled.map(\.objectID), "\(what): studies listed once each (\(subjects.studies.count))")
    check(Set(subjects.series).count == subjects.series.count, "\(what): series listed once each (\(subjects.series.count))")
    AutoCommentRegenerator.regenerate(studies: subjects.studies, series: subjects.series, settings: studyLevel, in: context, folder: folder)
    for study in filled {
        let comment = study.value(forKey: "comment") as? String
        check(comment == "\(study.name!) DESCRIPTION 1", "\(what): study \(study.name!) comment \(comment ?? "nil")")
        check(isCopied(study, study), "\(what): the comment of study \(study.name!) is marked as copied")
    }
    if !filled.contains(b) {
        check(b.value(forKey: "comment") as? String == "by hand", "\(what): study B untouched")
    }
}


// whose comments: B 1 already had the text of its file, written by hand or by an earlier version.
b.setValue(nil, forKey: "comment")
a1.setValue("by hand", forKey: "comment"); b1.setValue("B DESCRIPTION 1", forKey: "comment")
//QUESTION
AutoCommentRegenerator.regenerate(studies: [], series: [a1.objectID, b1.objectID],
                                  settings: AutoCommentSettings(field: "comment", studyLevel: false, seriesLevel: true, fromImages: true), in: context, folder: folder)
check(a1.value(forKey: "comment") as? String == "A DESCRIPTION 1" && isCopied(a1, a), "the comment of series A 1 is marked as copied")
check(b1.value(forKey: "comment") as? String == "B DESCRIPTION 1" && !isCopied(b1, b), "a comment that was there already is not marked")
a1.setValue("A DESCRIPTION 1, seen", forKey: "comment")
check(!isCopied(a1, a), "nor is one edited afterwards")

//ANNOTATIONS
// Cancel: a hundred and one studies of one series, and one without any.
final class Many: @unchecked Sendable {
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model())
    var studies: [NSManagedObjectID] = [], series: [NSManagedObjectID] = []

    init() {
        _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        context.persistentStoreCoordinator = coordinator
        context.performAndWait {
            var rows: [NSManagedObject] = [], series: [NSManagedObject] = []
            for index in 0...101 {
                let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
                study.setValue("S\(index)", forKey: "name"); study.setValue("by hand", forKey: "comment")
                rows.append(study)
                if index == 101 { continue }
                let one = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context)
                one.setValue("S\(index) 1", forKey: "name"); one.setValue("by hand", forKey: "comment"); one.setValue(study, forKey: "study")
                (one as? DicomSeries)?.images = NSSet(object: DicomImage("comment:NEW"))
                series.append(one)
            }
            kept = series // their images are not in the store
            try! context.save()
            studies = rows.map(\.objectID); self.series = series.map(\.objectID)
        }
    }
    var kept: [NSManagedObject] = []

    /// The comments in the store, not in the context of the work.
    func stored(_ ids: [NSManagedObjectID]) -> [String] {
        let reader = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        reader.persistentStoreCoordinator = coordinator
        return reader.performAndWait { ids.map { reader.object(with: $0).value(forKey: "comment") as? String ?? "(none)" } }
    }

    var changed = 0

    /// Runs the work on a thread of its own, cancelled as it reads that file. Answers the comments after its first save.
    fileprivate func run(_ settings: AutoCommentSettings, cancelledAt: Int, folder: String) -> [String] {
        Reading.state.withLock { $0 = (0, cancelledAt) }
        let done = DispatchSemaphore(value: 0), first = Mutex<[String]?>(nil)
        let observer = NotificationCenter.default.addObserver(forName: .NSManagedObjectContextDidSave, object: context, queue: nil) { _ in
            if first.withLock({ $0 == nil }) { let now = self.stored(self.studies); first.withLock { $0 = now } }
        }
        Thread {
            self.context.performAndWait {
                let outcome = AutoCommentRegenerator.regenerate(studies: self.studies, series: self.series, settings: settings, in: self.context, folder: folder)
                //CHANGED
            }
            done.signal()
        }.start()
        done.wait()
        NotificationCenter.default.removeObserver(observer)
        return first.withLock { $0 } ?? []
    }
}
for (settings, what) in [(studyLevel, "study by study"),
                         (AutoCommentSettings(field: "comment", studyLevel: true, seriesLevel: true, fromImages: true), "series by series")] {
    let many = Many()
    let onTheWay = many.run(settings, cancelledAt: 100, folder: folder)
    check(!onTheWay.contains("(none)"), "\(what): \(onTheWay.filter { $0 == "(none)" }.count) studies without a comment in the first save")
    let cancelled = many.stored(many.studies)
    check(cancelled[..<100].allSatisfy { $0 == "NEW" }, "\(what), cancelled: the studies reached are filled")
    check(cancelled[100...].allSatisfy { $0 == "by hand" }, "\(what), cancelled: the others keep their comments (\(cancelled[100...]))")
    check(many.stored(many.series).last == "by hand", "\(what), cancelled: so does a series not reached")
    check(many.changed == 100, "\(what), cancelled: \(many.changed) studies have their annotations archived again")
    _ = many.run(settings, cancelledAt: 0, folder: folder)
    let all = many.stored(many.studies)
    check(all[...100].allSatisfy { $0 == "NEW" } && all[101] == "(none)", "\(what), to the end: all filled, and the study without images cleared")
}

exit(failures == 0 ? 0 : 1)
'''

# The list is made again while the question is up, without the study selected.
QUESTION = r'''
let (c, c1, _) = make("C")
try! context.save()
for (deleted, what) in [(false, "a study out of the list meanwhile"), (true, "one deleted meanwhile")] {
    let shown = Rows([a, c, b]), list = outline(shown, selecting: [1]), browser = BrowserController()
    browser.horos_databaseOutline = list
    list.allowsEmptySelection = false
    HorosAlertPanel.meanwhile = {
        shown.items = [a, b]
        if deleted { context.delete(c); try! context.save() }
        list.reloadData()
    }
    let database = DicomDatabase(context), id = c.objectID, series = Set((c.series?.allObjects as? [DicomSeries] ?? []).map(\.objectID))
    let asked = AutoCommentRegenerator(browser: browser).askedSubjects(selectionOnly: true, in: database)
    check(list.selectedRow == 1, "\(what): another row is selected when the question is answered")
    check(asked?.studies == (deleted ? [] : [id]) && asked.map { Set($0.series) } == (deleted ? [] : series), "\(what): \(asked?.studies.count ?? -1) studies filled")
    HorosAlertPanel.meanwhile = {}
    HorosAlertPanel.answer = 0
    check(AutoCommentRegenerator(browser: browser).askedSubjects(selectionOnly: true, in: database) == nil, "Cancel fills nothing")
    HorosAlertPanel.answer = 1
}
check(AutoCommentRegenerator(browser: BrowserController()).askedSubjects(selectionOnly: false, in: DicomDatabase(context))?.studies.count == 2, "the whole database")
'''
ANNOTATIONS = r'''
// The annotations SRs: read in a context of its own, after the save.
@MainActor func archived(_ studies: [DicomStudy], _ level: (study: Bool, series: Bool)) -> [String] {
    let series = studies.flatMap { ($0.imageSeries() as! [DicomSeries]).map(\.objectID) }
    let changed = AutoCommentRegenerator.regenerate(studies: studies.map(\.objectID), series: series, settings: AutoCommentSettings(field: "comment", studyLevel: level.study, seriesLevel: level.series, fromImages: true), in: context, folder: folder).changedStudies
    let reader = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    reader.persistentStoreCoordinator = coordinator
    DicomStudy.archived = []
    AutoCommentRegenerator.archiveAnnotations(of: changed, in: reader)
    return DicomStudy.archived.sorted()
}
let (d, d1, d2) = make("D"), (e, e1, e2) = make("E")
for each in [d, d1, d2, e, e1, e2] as [NSManagedObject] { each.setValue("by hand", forKey: "comment") }
try! context.save()
DicomStudy.withoutSR = ["E"]
let once = archived([d, e], (true, true))
check(once == ["D: D DESCRIPTION 1, D DESCRIPTION 1, D DESCRIPTION 2"], "archived again: \(once)")
let same = archived([d, e], (true, true))
check(same == [], "with the same comments, archived again: \(same)")
d2.setValue("by hand", forKey: "comment")
let ofSeries = archived([d, e], (true, true))
check(ofSeries == once, "with another comment in a series, archived again: \(ofSeries)")
DicomStudy.withoutSR = []
let cleared = archived([d, e], (false, true))
check(cleared == ["D: (none), D DESCRIPTION 1, D DESCRIPTION 2", "E: (none), E DESCRIPTION 1, E DESCRIPTION 2"], "with the comments of the studies cleared, archived again: \(cleared)")
'''
DRIVER = DRIVER.replace('//ANNOTATIONS\n', ANNOTATIONS if 'func archiveAnnotations' in members else 'check(false, "the annotations SRs are not archived again")\n')
DRIVER = DRIVER.replace('//QUESTION\n', QUESTION if 'func askedSubjects' in members else '')

DRIVER = DRIVER.replace('//CHANGED\n', 'self.changed = outcome.changedStudies.count\n' if 'changedStudies' in members else '_ = outcome\n')

if 'folder: String?' not in members:  # a revision before the marks
    DRIVER = DRIVER.replace(', folder: folder)', ')')

with tempfile.TemporaryDirectory(prefix='horos-auto-comment-') as tmp:
    tmp = Path(tmp)
    flags = isix_modules.module_flags('IsiXDatabase', tmp / 'modules')
    (tmp / 'doubles.swift').write_text(DOUBLES)
    (tmp / 'main.swift').write_text('import AppKit\nimport CoreData\nimport IsiXDatabase\nimport Synchronization\n\n' + settings.group(0) + DRIVER)
    binary = tmp / 'harness'
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Harness', *flags,
                            str(tmp / 'doubles.swift'), str(tmp / 'main.swift'), '-o', str(binary)],
                           capture_output=True, text=True, timeout=600)
    if build.returncode:
        print(build.stdout + build.stderr, file=sys.stderr)
        print(f'FAIL: {PATH} ({revision or "working tree"}) does not compile in the harness', file=sys.stderr)
        sys.exit(1)
    result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
    print(result.stdout + result.stderr, end='')
    print(('PASS' if result.returncode == 0 else 'FAIL') + f': {PATH} ({revision or "working tree"})')
    sys.exit(0 if result.returncode == 0 else 1)
