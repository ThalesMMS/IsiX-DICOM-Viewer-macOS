#!/usr/bin/env python3
"""A study a search brought from another local database opens by its hanging protocol.

A protocol with rules by plane, image type or sequence reads the headers of the
series before it opens the study, and one with Comparative looks for the prior
studies first. Both preparations looked the study up in the database the window
shows, did not find a study of another one there, and opened nothing, without a
word.

The members of ViewerOpener.swift that prepare such an opening are compiled as
they are, with ComparativeOpening.swift, ActivityThread.swift and
MainActorCallbacks.swift, over two in-memory databases with the same patient in
both and stand-ins of the browser, the history and the headers. For the study of
the database that is not shown:

- a rule by plane opens it with the planes of its own series;
- Comparative opens it with the prior study of its own database, not the one of
  the database shown, and asks no node, which would send to the database shown;
  with "Same Modality" too, although the prior study also has a mask;
- both together open it with the planes of the series of both studies;
- another database shown while the opening is prepared cancels it, either way.

The study of the database shown opens as before: its own prior study, with the
nodes asked.

The comparative study is the one just before the study opened, by date and time,
here or on a node; the later ones only fill the places those before it leave.

Several studies chosen together (ViewerOpener+Navigation.swift, with
StudyOpeningQueue.swift) all open, in the order of the list and without their
saved layouts, whichever of them wait for prior studies or headers. Opened in a
loop, as they were, each took the place of the one that waited. The viewers of a
study select in the list the studies they show, its prior one last, which is not
another row selected by the person. Nor is the study of the viewer in front,
which its series menu (ViewerController+SeriesPopup.swift) selects when it is
built: the menu is built again late, once the windows of a study are marked, and
selects nothing while the next study waits. Another study
asked for meanwhile opens alone, with its layout; another row selected opens
nothing.

What Open Special and the Option key ask is taken when the study is asked for: a
study that waits, and one that opens after another that waited, show the sheets
asked then, although the command has returned and the key was released, or
another was pressed, meanwhile. One that goes on at once reads them as it opens.

An optional argument is the ViewerOpener.swift to read instead of the checkout's.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'
RULES = SOURCES.parents[1] / 'Modules/IsiXImaging/Sources/ViewerOpening'
loader = (SOURCES / 'ViewerSeriesLoader.swift').read_text(encoding='utf-8')
navigation = (SOURCES / 'ViewerOpener+Navigation.swift').read_text(encoding='utf-8')
series_menu = (SOURCES / 'ViewerController+SeriesPopup.swift').read_text(encoding='utf-8')
opener = (Path(sys.argv[1]) if len(sys.argv) > 1 else SOURCES / 'ViewerOpener.swift').read_text(encoding='utf-8')

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)')
    sys.exit(2)


def member(signature, text=None):
    """The declaration that starts with `signature`, through its closing brace."""
    text = text or opener
    if text.count(signature) != 1:
        print('FAIL: ViewerOpener no longer has one `%s`' % signature)
        sys.exit(1)
    start = text.index(signature)
    depth = 0
    for end in range(text.index('{', start), len(text)):
        depth += {'{': 1, '}': -1}.get(text[end], 0)
        if depth == 0:
            return text[start:end + 1]


HELPERS = ('nonisolated private func plistBool(', 'nonisolated private func plistInt(', 'nonisolated private func sameString(',
           'private struct ComparativeOpeningRules: Sendable {')
MEMBERS = ('func open(_ currentStudy: DicomStudy?, withProtocol currentHangingProtocol: [AnyHashable: Any]?, request: ViewerOpeningRequest? = nil) {',
           'private func openPrepared(_ currentStudy: DicomStudy?,', 'private static func needsHeaders(',
           'private static func readMetadata(', 'var selectedOpeningRowID: NSManagedObjectID? {',
           'var isWaitingToOpen: Bool {', 'private func abandonWorkspaceOpening() {',
           'private func notice(ofOpening study: DicomStudy)', 'private func cancelComparativeOpening() {',
           'private func prepareComparativeOpening(')
TOGETHER = ('func openStudies(_ items: [Any]) {', 'private static func isGone(', 'func endingWait(_ work: () -> Void) {')

STAND_INS = r'''
import AppKit
import CoreData
import Synchronization

final class ThreadsManager: @unchecked Sendable {
    static let shared = ThreadsManager()
    class func `default`() -> ThreadsManager! { shared }
    func addThreadAndStart(_ thread: Thread!) { thread.start() }
}
extension Thread { var supportsCancel: Bool { get { true } set {} } }
struct Handed<Value>: @unchecked Sendable { let value: Value }
enum BrowserObjC { static func literallyEqual(_ a: String?, _ b: String?) -> Bool { a != nil && a == b } }

@objc(DicomSeries) final class DicomSeries: NSManagedObject { @NSManaged var name: String? }
@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var studyInstanceUID: String?
    @NSManaged var patientUID: String?
    @NSManaged var name: String?
    @NSManaged var date: Date?
    @NSManaged var series: NSSet?
    var modality: String? { name?.hasSuffix(".prior") == true ? "MR\\SEG" : "MR" }
    var studyName: String? { "KNEE" }
    func imageSeries() -> [Any]? { series?.allObjects }
    func imageSeriesContainingPixels(_ pixels: Bool) -> [Any]? { series?.allObjects }
}
final class DicomDatabase: @unchecked Sendable {
    let title: String, managedObjectContext: NSManagedObjectContext
    var isReadOnly: Bool { false }
    init(_ title: String, _ context: NSManagedObjectContext) { self.title = title; managedObjectContext = context }
    func isLocal() -> Bool { true }
    func object(withID id: NSManagedObjectID) -> Any? {
        guard id.persistentStore?.persistentStoreCoordinator === managedObjectContext.persistentStoreCoordinator else { return nil }
        return managedObjectContext.object(with: id)
    }
    func privateQueueIndependentDatabase() -> Any? {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = managedObjectContext.persistentStoreCoordinator
        return DicomDatabase(title, context)
    }
    func performBlockAndWait(_ block: () -> Void) { managedObjectContext.performAndWait(block) }
}
nonisolated(unsafe) var databases: [DicomDatabase] = []
enum FederatedStudySearch {
    @MainActor static func database(of item: Any?, shown: DicomDatabase?) -> DicomDatabase? {
        databases.first { $0.managedObjectContext === (item as? NSManagedObject)?.managedObjectContext } ?? shown
    }
}
/// A study of a node, dated; what is asked of the node is only listed.
final class DCMTKStudyQueryNode: @unchecked Sendable {
    let uid: String, dated: Date
    init(_ uid: String, _ dated: Date) { self.uid = uid; self.dated = dated }
    var comparativeIdentity: Identity? { nil }
    func studyInstanceUID() -> String? { uid }
    func date() -> NSDate! { dated as NSDate }
    func modality() -> String? { nil }
    func studyName() -> String? { nil }
    func patientUID() -> String? { nil }
}
struct Identity { func hasDifferentIssuer(from other: Identity) -> Bool { false }; func corroborates(_ other: Identity) -> Bool { false } }
struct Asked: Sendable { var database = "", nodes = false }
let asked = Mutex(Asked())
let onNodes = Mutex<[DCMTKStudyQueryNode]>([]), retrieved = Mutex<[String]>([])
enum PatientHistoryList {
    static func historyNow(of subject: Any?, in database: DicomDatabase?, browser: Browser, search: Int, preferences: Int,
                           updatesTable: Bool = true, asksNodes: Bool = true) -> [Any]? {
        asked.withLock { $0 = Asked(database: database?.title ?? "", nodes: asksNodes) }
        // The latest first, those of the nodes among them, as the history has them.
        let local = (try? database?.managedObjectContext.fetch(NSFetchRequest<DicomStudy>(entityName: "Study"))) ?? []
        guard local.contains(where: { $0.date != nil }) else { return local }
        func date(_ study: Any) -> Date { (study as? DicomStudy)?.date ?? (study as? DCMTKStudyQueryNode)?.dated ?? .distantPast }
        return (local as [Any] + onNodes.withLock { $0 }).sorted { date($0) > date($1) }
    }
    static func comparativeIdentity(of study: DicomStudy, in database: DicomDatabase) -> Identity? { nil }
}
enum MRThumbnailLabels {
    @MainActor static func protocolMetadata(_ series: DicomSeries) async -> HangingSeriesPlan.Values {
        try? await Task.sleep(for: .milliseconds(30))
        return ["plane": series.name ?? "?"]
    }
}
enum HangingSeriesPlan { typealias Values = [String: String]; static let preferenceKey = "SeriesRules" }
enum NetworkPreferences { static let searchesComparativeStudiesOnDICOMNodes = "nodes" }
enum ViewerPreferences { static let autoTiling = "AUTOTILING", viewerWindowSize = "size", automaticWorkspaceLoad = "layout" }
struct Preferences { subscript(_ key: String) -> Bool { true } }
struct StoredPreference { init(_ key: String) {}; func whileWorking(_ body: () -> Void) { body() } }
nonisolated(unsafe) var loadsLayouts = true
enum TemporaryPreferenceWork {
    static func during(_ key: String, at value: Bool, _ body: () -> Void) {
        let before = loadsLayouts
        if key == ViewerPreferences.automaticWorkspaceLoad { loadsLayouts = value }
        body()
        loadsLayouts = before
    }
}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
enum OutlineSelectionRestore {
    @MainActor static func select(_ item: Any?, in outline: NSOutlineView, extending: Bool) {
        outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: item)), byExtendingSelection: extending)
    }
}
final class Rows: NSObject, NSOutlineViewDataSource {
    let studies: [DicomStudy]
    init(_ studies: [DicomStudy]) { self.studies = studies }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? studies.count : 0 }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { studies[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
}
struct Wait { func abandon() {} }
final class OpeningCommand {}
struct Retrieves { func retrieveNow(_ node: DCMTKStudyQueryNode, in database: DicomDatabase) { retrieved.withLock { $0.append(node.uid) } } }
struct State { let retrieves = Retrieves() }
struct Flags: OptionSet { let rawValue: Int; static let option = Flags(rawValue: 1) }
struct Event { var modifierFlags: Flags }
@MainActor final class Application { var currentEvent: Event? }
@MainActor enum NSApplication { static let shared = Application() }
typealias BrowserController = Browser
final class Browser: @unchecked Sendable {
    @MainActor var horos_openSubSeriesFlag = false, horos_openReparsedSeriesFlag = false
    let comparativeState = State()
    @MainActor var horos_databaseOutline: NSOutlineView?
    @MainActor var database: DicomDatabase?
    @MainActor weak var viewerOpener: ViewerOpener!
    @MainActor func selectThisStudy(_ study: Any!, switchingDatabase: Bool) -> Bool {
        OutlineSelectionRestore.select(study, in: horos_databaseOutline!, extending: false)
        return true
    }
    @MainActor func childrenArray(_ study: DicomStudy) -> [Any]? { study.series?.allObjects }
}
struct Graph: Sendable { let pacsOnDemand = 0, preferences = 0; var activeLocalDatabase: DicomDatabase? { databases.first } }

/// The database window as the series menu of a viewer has it.
@MainActor struct SeriesMenu {
    let currentBrowser: Browser?
    MENU
}

HELPERS

REQUEST

@MainActor final class ViewerOpener {
    let browser = Browser(), processGraph = Graph(), preferences = Preferences()
    var database: DicomDatabase? { browser.database }
    private var comparativeOpening: ComparativeOpening?
    private var metadataOpening: (id: UUID, task: Task<Void, Never>)?
    private var waitingNotice: (text: String, row: NSManagedObjectID?)? { didSet { if waitingNotice != nil { noticed = true } } }
    var noticed = false
    /// What opened: each study, its database and the plane read of its series.
    var opened: [String] = []
    /// The sheets each opening showed.
    var sheets: [String] = []
    /// The studies that opened with their saved layout, and their protocols.
    var layouts: [String] = [], protocols: [String: [AnyHashable: Any]] = [:]
    var studyQueue: (studies: StudyOpeningQueue<Any>, command: OpeningCommand?)?, command: OpeningCommand?
    private var workspaceOpening: (wait: Wait, study: NSManagedObjectID)?
    func asOneCommand(choosing items: [Any] = [], _ work: () -> Void) {
        let outer = command
        command = outer ?? OpeningCommand()
        work()
        command = outer
    }
    func openStudy(_ item: NSManagedObject?, request: ViewerOpeningRequest? = nil) {
        abandonWorkspaceOpening()
        cancelComparativeOpening()
        open(item as? DicomStudy, withProtocol: (item as? DicomStudy)?.name.flatMap { protocols[$0] }, request: request)
    }
    private func hasDisplayedSeries(from series: [Any]) -> Bool { false }
    private func openTiled(_ currentStudy: DicomStudy?, withProtocol currentHangingProtocol: [AnyHashable: Any]?,
                           comparatives studies: [DicomStudy], metadata: [NSManagedObjectID: HangingSeriesPlan.Values],
                           request: ViewerOpeningRequest?) {
        let asked = request ?? ViewerOpeningRequest(of: browser)
        sheets.append([asked.choosesImages ? "images" : nil, asked.cutsSeries ? "sub-series" : nil].compactMap { $0 }.joined(separator: "+"))
        if loadsLayouts, let name = currentStudy?.name { layouts.append(name) }
        // Each viewer selects its study in the list as it loads, the prior one last.
        if let outline = browser.horos_databaseOutline, let shown = studies.last ?? currentStudy {
            OutlineSelectionRestore.select(shown, in: outline, extending: false)
        }
        opened.append(([currentStudy].compactMap { $0 } + studies).map { study in
            let planes = study.series!.compactMap { metadata[($0 as! DicomSeries).objectID]?["plane"] }.sorted().joined(separator: "+")
            return study.name! + (planes.isEmpty ? "" : "[" + planes + "]")
        }.joined(separator: " beside "))
    }

MEMBERS
}
'''.replace('MENU', member('func select(_ study: DicomStudy) -> Bool {', series_menu)).replace('REQUEST', member('extension ViewerOpeningRequest {', loader)).replace('HELPERS', '\n\n'.join(map(member, HELPERS))).replace('MEMBERS', '\n\n'.join(['    ' + member(each) for each in MEMBERS] + ['    ' + member(each, navigation) for each in TOGETHER]))

DRIVER = r'''
import AppKit
import CoreData

let study = NSEntityDescription(), series = NSEntityDescription()
study.name = "Study"; study.managedObjectClassName = "DicomStudy"
series.name = "Series"; series.managedObjectClassName = "DicomSeries"
func text(_ name: String) -> NSAttributeDescription {
    let attribute = NSAttributeDescription()
    attribute.name = name; attribute.attributeType = .stringAttributeType; attribute.isOptional = true
    return attribute
}
let all = NSRelationshipDescription(), owner = NSRelationshipDescription()
all.name = "series"; all.destinationEntity = series; all.minCount = 0; all.maxCount = 0
owner.name = "study"; owner.destinationEntity = study; owner.maxCount = 1
all.inverseRelationship = owner; owner.inverseRelationship = all
let date = NSAttributeDescription()
date.name = "date"; date.attributeType = .dateAttributeType; date.isOptional = true
study.properties = ["studyInstanceUID", "patientUID", "name"].map(text) + [date, all]
series.properties = [text("name"), owner]
let model = NSManagedObjectModel()
model.entities = [study, series]

@MainActor func database(_ title: String) -> (DicomDatabase, DicomStudy) {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    let studies = ["now", "prior"].map { when in
        let row = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
        row.studyInstanceUID = "1.2." + when; row.patientUID = "P"; row.name = title + "." + when
        for plane in ["axial", "sagittal"] {
            let one = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context)
            one.setValue(plane, forKey: "name"); one.setValue(row, forKey: "study")
        }
        return row
    }
    try! context.save()
    return (DicomDatabase(title, context), studies[0])
}

@MainActor func run() {
    let (shown, local) = database("shown"), (other, foreign) = database("other")
    databases = [shown, other]
    let planes: [AnyHashable: Any] = ["SeriesRules": [["plane": "sagittal"]]]
    let prior: [AnyHashable: Any] = ["Comparative": true, "NumberOfComparativeToDisplay": 2, "PreviousStudySameModality": true]
    let both = planes.merging(prior) { a, _ in a }
    func opening(_ label: String, _ study: DicomStudy, _ options: [AnyHashable: Any], leaving: Bool = false) {
        asked.withLock { $0 = Asked() }
        let opener = ViewerOpener()
        opener.browser.database = shown
        opener.open(study, withProtocol: options)
        if leaving { opener.browser.database = other }
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let history = asked.withLock { $0 }
        print("\(label): \(opener.opened)" + (history.database.isEmpty ? "" : ", history of \(history.database)")
              + (history.nodes ? ", nodes asked" : "") + (opener.noticed ? ", notice" : ""))
    }
    opening("planes", foreign, planes)
    opening("comparative", foreign, prior)
    opening("both", foreign, both)
    opening("planes, another database shown", foreign, planes, leaving: true)
    opening("comparative, another database shown", foreign, prior, leaving: true)
    opening("own planes", local, planes)
    opening("own comparative", local, prior)

    // Four exams of a patient, two of them of one day.
    func exam(_ day: String, _ hour: Int = 9) -> Date { ISO8601DateFormatter().date(from: "\(day)T\(hour < 10 ? "0" : "")\(hour):00:00Z")! }
    let (sequence, first) = database("exam")
    let second = try! sequence.managedObjectContext.fetch(NSFetchRequest<DicomStudy>(entityName: "Study")).first { $0 !== first }!
    databases = [sequence]
    var exams = [first, second]
    for _ in 0..<2 {
        let row = NSEntityDescription.insertNewObject(forEntityName: "Study", into: sequence.managedObjectContext) as! DicomStudy
        row.patientUID = "P"; row.series = []
        exams.append(row)
    }
    for (row, (name, date)) in zip(exams, [("2022", exam("2022-03-01")), ("8 h", exam("2023-03-01", 8)), ("14 h", exam("2023-03-01", 14)),
                                           ("2025", exam("2025-03-01"))]) {
        row.studyInstanceUID = "1.2." + name; row.name = name; row.date = date
    }
    try! sequence.managedObjectContext.save()
    func beside(_ label: String, _ study: DicomStudy, _ limit: Int, nodes: [DCMTKStudyQueryNode] = []) {
        onNodes.withLock { $0 = nodes }
        retrieved.withLock { $0 = [] }
        let opener = ViewerOpener()
        opener.browser.database = sequence
        opener.open(study, withProtocol: ["Comparative": true, "NumberOfComparativeToDisplay": limit])
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let asked = retrieved.withLock { $0 }
        print("\(label): \(opener.opened)" + (asked.isEmpty ? "" : ", retrieved \(asked)"))
        onNodes.withLock { $0 = [] }
    }
    beside("the one before", exams[1], 1)
    beside("the one before, of the same day", exams[2], 1)
    beside("all before", exams[3], 9)
    beside("none before", exams[0], 1)
    beside("before, then after", exams[1], 2)
    beside("the one before, on a node", exams[1], 1, nodes: [DCMTKStudyQueryNode("node.2022", exam("2022-09-01")), DCMTKStudyQueryNode("node.2024", exam("2024-09-01"))])
    databases = [shown, other]

    let earlier = try! shown.managedObjectContext.fetch(NSFetchRequest<DicomStudy>(entityName: "Study")).first { $0 !== local }!
    let rows = Rows([local, earlier])
    func together(_ label: String, _ protocols: [[AnyHashable: Any]], open: @MainActor (ViewerOpener, [Any]) -> Void = { $0.openStudies($1) },
                  meanwhile: @MainActor (ViewerOpener) -> Void = { _ in }) {
        let opener = ViewerOpener(), outline = NSOutlineView()
        outline.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
        outline.dataSource = rows
        outline.reloadData()
        opener.browser.database = shown
        opener.browser.horos_databaseOutline = outline
        opener.browser.viewerOpener = opener
        opener.protocols = ["shown.now": protocols[0], "shown.prior": protocols[1]]
        open(opener, rows.studies)
        meanwhile(opener)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        print("\(label): \(opener.opened)" + (opener.layouts.isEmpty ? "" : ", saved layouts of \(opener.layouts)")
              + (opener.studyQueue == nil ? "" : ", the queue stays") + (loadsLayouts ? "" : ", the layouts stay off"))
    }
    together("both wait", [prior, prior])
    together("both wait, in a loop", [prior, prior], open: { opener, studies in
        for study in studies {
            OutlineSelectionRestore.select(study, in: opener.browser.horos_databaseOutline!, extending: false)
            opener.openStudy(study as? NSManagedObject)
        }
    })
    together("the first waits", [prior, [:]])
    together("the second waits", [[:], prior])
    together("the first waits for its headers", [planes, [:]])
    together("the first waits for both", [both, planes])
    together("none waits", [[:], [:]])
    together("another study meanwhile", [prior, [:]], meanwhile: {
        OutlineSelectionRestore.select(earlier, in: $0.browser.horos_databaseOutline!, extending: false)
        $0.openStudy(earlier)
    })
    together("another row meanwhile", [prior, [:]], meanwhile: {
        OutlineSelectionRestore.select(earlier, in: $0.browser.horos_databaseOutline!, extending: false)
    })
    // The series menu of the viewer in front, of the first study or of the prior one, built once the windows are marked.
    together("the menu selects its study while the first waits", [prior, [:]], meanwhile: {
        _ = SeriesMenu(currentBrowser: $0.browser).select(earlier)
    })
    together("the menu selects its study while the second waits", [[:], prior], meanwhile: {
        _ = SeriesMenu(currentBrowser: $0.browser).select(local)
    })
    together("the menu selects its study when none waits", [[:], [:]], meanwhile: {
        _ = SeriesMenu(currentBrowser: $0.browser).select(local)
        print("selected row: \($0.browser.horos_databaseOutline!.selectedRow)")
    })

    /// What is asked when the studies are, and what is by the time they open.
    func request(_ label: String, _ options: [[AnyHashable: Any]], sub: Bool = false, reparsed: Bool = false, option: Bool = false,
                 optionLater: Bool = false) {
        let opener = ViewerOpener()
        opener.browser.database = shown
        opener.protocols = ["shown.now": options[0], "shown.prior": options.last!]
        (opener.browser.horos_openSubSeriesFlag, opener.browser.horos_openReparsedSeriesFlag) = (sub, reparsed)
        NSApplication.shared.currentEvent = Event(modifierFlags: option ? .option : [])
        opener.openStudies(options.count > 1 ? [local, earlier] : [local])
        (opener.browser.horos_openSubSeriesFlag, opener.browser.horos_openReparsedSeriesFlag) = (false, false)
        NSApplication.shared.currentEvent = Event(modifierFlags: optionLater ? .option : [])
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        NSApplication.shared.currentEvent = nil
        print("\(label): \(opener.sheets)")
    }
    for (name, options) in [("at once", [:]), ("after the prior studies", prior), ("after the headers", planes), ("after both", both)] {
        request("Sub-Selection \(name)", [options], sub: true)
        request("Reparsed Series \(name)", [options], reparsed: true)
        request("Option \(name)", [options], option: true)
        request("Option only \(name)", [options], optionLater: true)
    }
    request("Sub-Selection of two, the first waits", [prior, [:]], sub: true)
    request("nothing asked of two, Option meanwhile", [prior, [:]], optionLater: true)
}
MainActor.assumeIsolated { run() }
'''
EXPECTED = '''\
planes: ["other.now[axial+sagittal]"]
comparative: ["other.now beside other.prior"], history of other
both: ["other.now[axial+sagittal] beside other.prior[axial+sagittal]"], history of other
planes, another database shown: []
comparative, another database shown: [], history of other
own planes: ["shown.now[axial+sagittal]"]
own comparative: ["shown.now beside shown.prior"], history of shown, nodes asked, notice
the one before: ["8 h beside 2022"]
the one before, of the same day: ["14 h beside 8 h"]
all before: ["2025 beside 14 h beside 8 h beside 2022"]
none before: ["2022 beside 8 h"]
before, then after: ["8 h beside 2022 beside 14 h"]
the one before, on a node: ["8 h"], retrieved ["node.2022"]
both wait: ["shown.now beside shown.prior", "shown.prior beside shown.now"]
both wait, in a loop: ["shown.prior beside shown.now"], saved layouts of ["shown.prior"]
the first waits: ["shown.now beside shown.prior", "shown.prior"]
the second waits: ["shown.now", "shown.prior beside shown.now"]
the first waits for its headers: ["shown.now[axial+sagittal]", "shown.prior"]
the first waits for both: ["shown.now[axial+sagittal] beside shown.prior[axial+sagittal]", "shown.prior[axial+sagittal]"]
none waits: ["shown.now", "shown.prior"]
another study meanwhile: ["shown.prior"], saved layouts of ["shown.prior"]
another row meanwhile: []
the menu selects its study while the first waits: ["shown.now beside shown.prior", "shown.prior"]
the menu selects its study while the second waits: ["shown.now", "shown.prior beside shown.now"]
selected row: 0
the menu selects its study when none waits: ["shown.now", "shown.prior"]
Sub-Selection at once: ["images"]
Reparsed Series at once: ["sub-series"]
Option at once: ["images+sub-series"]
Option only at once: [""]
Sub-Selection after the prior studies: ["images"]
Reparsed Series after the prior studies: ["sub-series"]
Option after the prior studies: ["images+sub-series"]
Option only after the prior studies: [""]
Sub-Selection after the headers: ["images"]
Reparsed Series after the headers: ["sub-series"]
Option after the headers: ["images+sub-series"]
Option only after the headers: [""]
Sub-Selection after both: ["images"]
Reparsed Series after both: ["sub-series"]
Option after both: ["images+sub-series"]
Option only after both: [""]
Sub-Selection of two, the first waits: ["images", "images"]
nothing asked of two, Option meanwhile: ["", ""]
'''

with tempfile.TemporaryDirectory(prefix='isix-federated-protocol-') as folder:
    folder = Path(folder)
    (folder / 'Opener.swift').write_text(STAND_INS)
    (folder / 'main.swift').write_text(DRIVER)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(folder / 'Opener.swift'), str(folder / 'main.swift'),
                            str(RULES / 'ViewerOpeningRules.swift'), str(RULES / 'StudyOpeningQueue.swift'), str(RULES / 'ViewerOpeningRequest.swift'), str(RULES / 'HangingComparatives.swift'),
                            *(str(SOURCES / name) for name in ('ComparativeOpening.swift', 'ActivityThread.swift', 'MainActorCallbacks.swift')),
                            '-o', str(folder / 'probe')], capture_output=True, text=True)
    if built.returncode:
        print('FAIL: the opening does not compile with its stand-ins:\n' + '\n'.join(
            line for line in built.stderr.splitlines() if 'error:' in line)[:3000])
        sys.exit(1)
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=120)
print(ran.stdout, end='')
if ran.returncode or ran.stdout != EXPECTED:
    print('FAIL: expected\n' + EXPECTED + ran.stderr[-1500:])
    sys.exit(1)
print('PASS: a study of another local database opens by the planes of its series and beside the prior studies of its own database, '
      'the exam just before it first; '
      'the studies chosen together all open')
