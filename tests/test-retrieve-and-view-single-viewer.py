#!/usr/bin/env python3
"""Retrieve & View of a series opens one viewer, whichever path sees it first.

Retrieve & View in the Query window opens the series' viewer from two places
in QueryController+Retrieve.swift: -view: starts a retry that looks for the
series every second (-checkAndView: after a delay), and, with progressive
viewing, each batch the database adds opens the pending item at once
(-observeDatabaseAddNotification: and -openPendingRetrieveAndViewItems...).
When a batch opened the viewer first, the retry still waiting looked again,
found the series and opened a second viewer: a DICOMweb series, imported as
soon as it arrives, always got two.

The methods of the Query window that make that flow are compiled from the
tree (and, when the history reaches it, from the revision before the
correction, which must show the double opening) with RetrieveViewing.swift as
it is, an in-memory Core Data index and stand-ins for the browser, the
database and the outline. Each case begins a Retrieve & View of a series and
lands its images at a given moment:

- before the first retry, then a second batch (as DICOMweb does);
- between two retries;
- found by a retry before any batch is announced (as C-GET and C-MOVE runs
  did);
- the first of these again without progressive viewing (only the retry).

Each must open exactly one viewer of its series.

While a series is awaited the database window may show another database: it is
left on it, since the change closes the viewers, until there is an image to open.

A node may have corrected the patient in its index and still send the files of
the former one. Its study is then here under another patient alone, and no
viewer of it opens: the person is told, once the transfer has ended however
long it took, and at once the next time they ask. The retrieve says so as it
ends, and the window that waited to open the study does not say it again. A
study sent only in part under the former patient is recognised too, by the
instances that arrived and are under that one; an instance that merely failed
to be imported is not taken for that. The members of the query node
that tell it (DCMTKQueryNode+RetrieveInventory.swift) are compiled as they are.

Takes no argument; exits 2 when the toolchain cannot compile the probe.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import history_reference  # noqa: E402
import process_graph_stand_in  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
RETRIEVE = 'Horos/Sources/QueryController+Retrieve.swift'
VIEWING = 'Horos/Sources/RetrieveViewing.swift'
NODE = 'Horos/Sources/DCMTKQueryNode+RetrieveInventory.swift'
TRANSFER = 'Modules/IsiXDICOMNetwork/Sources/StudyTransfer.swift'
CONTRACTS = ['Modules/IsiXContracts/Sources/' + name + '.swift'
             for name in ('LocalStudyReading', 'LocalSeriesReading', 'StudyPatientIdentity')]
# A line of the correction: a viewer that opened cancels the retries of its
# item. The correction wrote it with a delayed perform; the retries are named
# delayed calls of the window now, cancelled the same way.
MARKER = 'NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(self.checkAndView(_:)), object: item)'
CURRENT_MARKER = 'self.deferredCalls.cancel(Self.checkAndViewName(item))'


def member(source, signature):
    """A member from its attributes and signature to the brace that closes it."""
    at = source.index(signature)
    assert source.count(signature) == 1, signature
    start = source.rindex('\n', 0, at) + 1
    # Take the attribute lines above it (@objc, @IBAction) with it.
    while True:
        previous = source.rindex('\n', 0, start - 1) + 1
        if source[previous:start].strip().startswith('@'):
            start = previous
        else:
            break
    depth = 0
    for end in range(source.index('{', at), len(source)):
        depth += {'{': 1, '}': -1}.get(source[end], 0)
        if depth == 0:
            return source[start:end + 1]
    raise ValueError(signature)


SIGNATURES = (
    'public func retrieveAndView(_ sender: Any?) {',
    'public func view(_ sender: Any?) {',
    '    func checkAndView(_ item: Any?) {',
    'private func checkAndView(_ item: Any?, in context: NSManagedObjectContext,',
    'public func openPendingRetrieveAndViewItems(forStudyUIDs studyUIDs: [Any]!) {',
    'nonisolated func observeDatabaseAddNotification(_ notification: Notification) {',
    'private nonisolated static let pendingItems = PendingItems()',
    'private final class PendingItems: @unchecked Sendable {',
    'nonisolated static func progressiveRetrieveViewingEnabled() -> Bool {',
    'nonisolated static func viewingStudyUID(_ item: Any?) -> String {',
    'nonisolated static func viewingSeriesUID(_ item: Any?) -> String {',
    'public nonisolated func addPendingRetrieveAndViewItem(_ item: Any?) {',
    'public nonisolated func removePendingRetrieveAndViewItem(_ item: Any?) {',
    'public nonisolated func pendingRetrieveAndViewItems() -> [Any] {',
)


def controller(source):
    parts = []
    # The name of an item's retries, once they are named delayed calls.
    if 'static func checkAndViewName(' in source:
        parts.append(member(source, 'nonisolated static func checkAndViewName('))
    for signature in SIGNATURES:
        if signature.startswith('private nonisolated static let'):
            line_start = source.rindex('\n', 0, source.index(signature)) + 1
            parts.append(source[line_start:source.index('\n', line_start)])
        else:
            parts.append(member(source, signature))
    return '\n\n'.join(parts)


NODE_SIGNATURES = (
    'func ownCopy(among copies: [DicomStudy]) -> DicomStudy? {',
    'private func sentAsAnothersKey(_ patient: StudyPatientIdentity) -> [String] {',
    'private var isSentAsAnothers: Bool {',
    'var patientOfCopies: StudyPatientIdentity? {',
    'func tellStudySentAsAnothers(copies: [StudyPatientIdentity], endingRetrieve: Bool = false) -> Bool {',
    'func forgetStudySentAsAnothersTold() {',
    'func noteStudySentAsAnothers() -> [StudyPatientIdentity] {',
)

STANDINS = r'''
import AppKit
import CoreData
import IsiXPreferences
import Synchronization

final class ViewerController: NSObject {}
final class DicomImage: NSManagedObject {}
@objc(DicomStudy) final class DicomStudy: NSManagedObject {}
extension StudyPatientIdentity {
    init(_ study: DicomStudy) {
        self.init(patientID: study.value(forKey: "patientID") as? String, name: study.value(forKey: "name") as? String, databaseKey: nil)
    }
}
@objc(DicomSeries) final class DicomSeries: NSManagedObject { @NSManaged var study: DicomStudy! }

class DCMTKQueryNode: NSObject {
    let ownUID: String
    let ownStudyUID: String
    init(uid: String, studyUID: String) { ownUID = uid; ownStudyUID = studyUID }
    @objc func uid() -> String? { ownUID }
    @objc func studyInstanceUID() -> String? { ownStudyUID }
    /// The node answers every study as this patient's.
    let answeredPatient: StudyPatientIdentity? = StudyPatientIdentity(patientID: "own", name: "own", databaseKey: nil)
    var inventoryStudyUID: String? { ownStudyUID }
    func inventoryEndpoint() -> String { "PEER@node:104" }
    func currentRetrieveInventory() -> InventoryStandIn? { InventoryStandIn() }
    nonisolated(unsafe) static var localSeries = LocalSeriesStandIn()
    /// Those of the database of its retrieve, the only one here.
    var localSeries: LocalSeriesStandIn { Self.localSeries }
    /// The notices posted, by the study they are of.
    nonisolated(unsafe) static var told: [String] = []
    static func postNotice(_ title: String, _ message: String) { told.append(message) }

NODE_MEMBERS
}
/// What the retrieve received and does not find in the index: everything, or `awaiting`.
struct InventoryStandIn {
    nonisolated(unsafe) static var awaiting: Set<String>?
    func invalidateImportRefresh() {}
    func awaitsImport(ofAnyOf uids: Set<String>) -> Bool { Self.awaiting.map { !$0.isDisjoint(with: uids) } ?? true }
}
/// The series here, as the driver lands them.
struct LocalSeriesStandIn: LocalSeriesReading {
    var here: [LocalSeriesSnapshot] = []
    func series(ofStudyInstanceUID uid: String) throws -> [LocalSeriesSnapshot] { here.filter { $0.studyInstanceUID == uid } }
    func fileCount(ofStudy study: LocalRecordIdentifier, seriesInstanceUID: String?) throws -> Int { 0 }
}
/// The studies in transfer, as the window records them.
enum RetrieveInTransfer {
    nonisolated(unsafe) static var counts: [StudyTransfer: Int32] = [:]
    static func withLock<T>(_ body: (inout [StudyTransfer: Int32]) -> T) -> T { body(&counts) }
}
final class DCMTKSeriesQueryNode: DCMTKQueryNode {}
final class DCMTKStudyQueryNode: DCMTKQueryNode {}

let OsirixAddToDBNotificationImagesArray = "OsirixAddToDBNotificationImagesArray"

enum HorosObjCException {
    static func perform(_ body: () -> Void) throws { body() }
}

func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext, _ block: () -> Void) {
    context.performAndWait(block)
}

struct DatabaseIngest {
    static let process = DatabaseIngest()
    func requestImport() {}
    func requestImport(of database: DicomDatabase?) {}
}

final class DicomDatabase: NSObject {
    nonisolated(unsafe) static var active: DicomDatabase?
    class func activeLocal() -> DicomDatabase? { active }
    let managedObjectContext: NSManagedObjectContext?
    let managedObjectModel: NSManagedObjectModel?
    init(context: NSManagedObjectContext) {
        managedObjectContext = context
        managedObjectModel = context.persistentStoreCoordinator?.managedObjectModel
    }
    func initiateImportFilesFromIncomingDirUnlessAlreadyImporting() {}
}

/// Opens the images as one command of the database window.
struct ViewerOpenerStandIn {
    func asOneCommand(_ work: () -> Void) { work() }
}

final class BrowserController: NSObject {
    let viewerOpener = ViewerOpenerStandIn()
    var database: DicomDatabase?
    var opened: [String] = []
    func childrenArray(_ item: Any!) -> [Any]! { [item as Any] }
    @discardableResult
    func openViewer(fromImages toOpenArray: [Any]!, movie movieViewer: Bool, viewer: ViewerController!,
                    keyImagesOnly keyImages: Bool) -> ViewerController! {
        for list in toOpenArray ?? [] {
            for series in (list as? [Any]) ?? [] {
                let own = (series as AnyObject).value(forKeyPath: "study.name") as? String == "own"
                opened.append((own ? "" : "another patient's ") + (((series as AnyObject).value(forKey: "seriesDICOMUID") as? String) ?? "?"))
            }
        }
        return ViewerController()
    }
    func findAndSelectFile(_ path: String!, image curImage: DicomImage!, shouldExpand expand: Bool) -> Bool { true }
    func showEntireDatabase() {}
    func refreshStudyList(whileHidden: Bool) {}
    func databaseOpenStudy(_ item: NSManagedObject!) {}
}

final class AppControllerStandIn {
    func checkAllWindowsAreVisible(_ sender: Any?, makeKey: Bool) {}
}

// The class whose -tileWindows: the controller names by #selector.
final class AppController: NSObject {
    @objc(tileWindows:) func tileWindows(_ sender: Any!) {}
}

struct ProcessGraphStandIn {
    var currentBrowser: BrowserController?
    var browserDatabase: DicomDatabase? { currentBrowser?.database }
    var appController: AppControllerStandIn? = AppControllerStandIn()
}

/// The window's preferences: nothing stored, read by text or through the catalog's keys.
final class PreferencesStandIn: PreferenceStore, @unchecked Sendable {
    func bool(forKey key: String) -> Bool { false }
    func object(forKey key: String) -> Any? { nil }
    func set(_ value: Any?, forKey key: String) {}
    func isGivenAsLaunchArgument(_ key: String) -> Bool { false }
}

final class WindowStandIn { var isVisible = true }
final class PopupStandIn { var indexOfSelectedItem = 0 }

final class OutlineStandIn {
    var items: [Any] = []
    var selectedRowIndexes = IndexSet(integer: 0)
    var selectedRow: Int { selectedRowIndexes.first ?? -1 }
    func item(atRow row: Int) -> Any? { row >= 0 && row < items.count ? items[row] : nil }
}

/// The window's delayed calls, as DeferredCalls makes them: each named call
/// runs once from a timer of the run loop's default mode, unless its name is
/// cancelled first.
final class DeferredCalls {
    private var waiting: [String: [Timer]] = [:]
    func perform(_ name: String, after delay: TimeInterval, _ body: @escaping () -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] timer in
            self?.waiting[name]?.removeAll { $0 === timer }
            body()
        }
        waiting[name, default: []].append(timer)
        RunLoop.main.add(timer, forMode: .default)
    }
    func cancel(_ name: String) { waiting.removeValue(forKey: name)?.forEach { $0.invalidate() } }
}

final class QueryController: NSObject {
    let deferredCalls = DeferredCalls()
    var processGraph = ProcessGraphStandIn()
    let preferences = PreferencesStandIn()
    let window: WindowStandIn? = WindowStandIn()
    let sendToPopup = PopupStandIn()
    let outlineView = OutlineStandIn()
    var checkAndViewTry: Int32 = 0

    // What a check that fails is logged with: `describe` before, `log` now.
    static func describe(_ error: Error) -> String { "\(error)" }
    static func log(_ error: Error, _ function: String) {}
    @objc func refresh(_ sender: Any?) {}
    static func stringID(forStudy item: Any!) -> String { (item as? DCMTKQueryNode)?.ownUID ?? "" }
    static func transfer(of item: Any, to thisComputer: Never?) -> StudyTransfer { StudyTransfer(item: stringID(forStudy: item)) }

    /// The window's retrieve: it starts the transfer elsewhere and leaves the
    /// retry counter as the real one does before -view: sets it.
    func retrieve(_ sender: Any?, onlyIfNotAvailable: Bool, forViewing: Bool) {
        checkAndViewTry = -1
    }

CONTROLLER_MEMBERS
}
'''

DRIVER = r'''
import AppKit
import CoreData

func attribute(_ name: String) -> NSAttributeDescription {
    let attribute = NSAttributeDescription()
    attribute.name = name
    attribute.attributeType = .stringAttributeType
    attribute.isOptional = true
    return attribute
}

let model = NSManagedObjectModel()
let image = NSEntityDescription(), series = NSEntityDescription(), study = NSEntityDescription()
image.name = "Image"; series.name = "Series"; study.name = "Study"
let images = NSRelationshipDescription(), seriesOfImage = NSRelationshipDescription()
images.name = "images"; images.destinationEntity = image; images.minCount = 0; images.maxCount = 0; images.deleteRule = .nullifyDeleteRule
seriesOfImage.name = "series"; seriesOfImage.destinationEntity = series; seriesOfImage.maxCount = 1; seriesOfImage.deleteRule = .nullifyDeleteRule
images.inverseRelationship = seriesOfImage; seriesOfImage.inverseRelationship = images
image.properties = [attribute("sopInstanceUID"), seriesOfImage]
let studyOfSeries = NSRelationshipDescription(), seriesOfStudy = NSRelationshipDescription()
studyOfSeries.name = "study"; studyOfSeries.destinationEntity = study; studyOfSeries.maxCount = 1; studyOfSeries.deleteRule = .nullifyDeleteRule
seriesOfStudy.name = "series"; seriesOfStudy.destinationEntity = series; seriesOfStudy.minCount = 0; seriesOfStudy.maxCount = 0; seriesOfStudy.deleteRule = .nullifyDeleteRule
studyOfSeries.inverseRelationship = seriesOfStudy; seriesOfStudy.inverseRelationship = studyOfSeries
series.properties = [attribute("seriesDICOMUID"), images, studyOfSeries]
study.properties = [attribute("studyInstanceUID"), attribute("name"), attribute("patientID"), seriesOfStudy]
study.managedObjectClassName = "DicomStudy"; series.managedObjectClassName = "DicomSeries"
model.entities = [image, series, study]
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
_ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = coordinator
let database = DicomDatabase(context: context)
DicomDatabase.active = database
let otherDatabase = DicomDatabase(context: context)

/// The images of `seriesUID` reach the index, in a study of the patient `name`.
func land(_ seriesUID: String, name: String = "own") {
    let row = NSManagedObject(entity: series, insertInto: context)
    row.setValue(seriesUID, forKey: "seriesDICOMUID")
    let owner = NSManagedObject(entity: study, insertInto: context)
    owner.setValue(name, forKey: "name"); owner.setValue(name, forKey: "patientID")
    DCMTKQueryNode.localSeries.here.append(LocalSeriesSnapshot(studyInstanceUID: String(seriesUID.dropLast(2)), seriesInstanceUID: seriesUID,
        sopInstanceUIDs: [seriesUID + ".1"], patient: StudyPatientIdentity(patientID: name, name: name, databaseKey: nil)))
    row.setValue(owner, forKey: "study")
    let instance = NSManagedObject(entity: image, insertInto: context)
    instance.setValue(seriesUID + ".1", forKey: "sopInstanceUID")
    instance.setValue(row, forKey: "series")
}

/// The database announces a batch of `studyUID`, as OsirixAddToDB does.
func announce(_ controller: QueryController, _ studyUID: String) {
    let batch: NSDictionary = ["series": ["study": ["studyInstanceUID": studyUID]]]
    controller.observeDatabaseAddNotification(Notification(name: Notification.Name("OsirixAddToDB"), object: nil,
                                                           userInfo: [OsirixAddToDBNotificationImagesArray: [batch]]))
}

struct Case {
    let name: String
    let events: [(TimeInterval, (QueryController, String, String) -> Void)]
}

let landAndAnnounce: (QueryController, String, String) -> Void = { controller, studyUID, seriesUID in
    land(seriesUID); announce(controller, studyUID)
}
let landOnly: (QueryController, String, String) -> Void = { _, _, seriesUID in land(seriesUID) }
let announceOnly: (QueryController, String, String) -> Void = { controller, studyUID, _ in announce(controller, studyUID) }

// A copy with the same UIDs under another patient, received before the node corrected it.
let landAnother: (QueryController, String, String) -> Void = { controller, studyUID, seriesUID in
    land(seriesUID, name: "another"); announce(controller, studyUID)
}

// The node sends the former patient's files: the retries of the window have run
// out when the transfer ends, and the person asks again later.
let begins: (QueryController, String, String) -> Void = { controller, _, seriesUID in
    RetrieveInTransfer.counts[StudyTransfer(item: seriesUID)] = 1; controller.checkAndViewTry = 0
}
let ends: (QueryController, String, String) -> Void = { controller, studyUID, seriesUID in
    let node = controller.outlineView.items[0] as! DCMTKQueryNode
    _ = node.tellStudySentAsAnothers(copies: node.noteStudySentAsAnothers(), endingRetrieve: true)
    RetrieveInTransfer.counts[StudyTransfer(item: seriesUID)] = nil
    RetrieveViewing.shared.transferEnded(studyUID: studyUID, seriesUID: seriesUID, cancelled: false, received: 1, expected: 1, failed: 0,
                                         inventoryConfirmed: true, localCount: 1, at: Date.timeIntervalSinceReferenceDate)
    controller.removePendingRetrieveAndViewItem(controller.outlineView.items[0])
}
let asksAgain: (QueryController, String, String) -> Void = { controller, _, _ in controller.retrieveAndView(nil) }
// The window was on another database when the first try looked.
var leftEarly: Set<String> = []
let staysElsewhere: (QueryController, String, String) -> Void = { controller, _, seriesUID in
    if controller.processGraph.currentBrowser?.database === database { leftEarly.insert(seriesUID) }
}
let elsewhere = Case(name: "another database shown", events: [(1.2, staysElsewhere), (1.4, landAndAnnounce)])

let sentAsAnothers = Case(name: "sent under another patient", events: [(0, begins), (0.3, landAnother), (2.3, ends), (3.8, asksAgain)])

let progressive = UserDefaults.standard.bool(forKey: "HorosProgressiveRetrieveViewing")
let cases: [Case] = progressive ? [
    Case(name: "batch before the first retry", events: [(0.3, landAndAnnounce), (0.6, announceOnly)]),
    Case(name: "batch between two retries", events: [(1.4, landAndAnnounce)]),
    Case(name: "retry before any batch", events: [(0.5, landOnly), (1.5, announceOnly)]),
    Case(name: "another patient's copy here first", events: [(0.3, landAnother), (2.5, landAndAnnounce)]),
    elsewhere,
    sentAsAnothers,
] : [
    Case(name: "batch before the first retry, not progressive", events: [(0.3, landAndAnnounce), (0.6, announceOnly)]),
    sentAsAnothers,
]

var browsers: [(String, BrowserController, String)] = []
for (index, each) in cases.enumerated() {
    let studyUID = "1.2.826.0.1.\(index)", seriesUID = "1.2.826.0.1.\(index).1"
    let browser = BrowserController()
    browser.database = each.name == elsewhere.name ? otherDatabase : database
    let controller = QueryController()
    controller.processGraph.currentBrowser = browser
    controller.outlineView.items = [DCMTKSeriesQueryNode(uid: seriesUID, studyUID: studyUID)]
    browsers.append((each.name, browser, seriesUID))
    controller.retrieveAndView(nil)
    for (delay, event) in each.events {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { event(controller, studyUID, seriesUID) }
    }
    // Kept alive by the run loop's timers and the blocks above.
    objc_setAssociatedObject(browser, "controller", controller, .OBJC_ASSOCIATION_RETAIN)
}

/// A study two instances of which arrived, one under each patient, when the retrieve awaits `awaiting`.
func partly(_ studyUID: String, awaiting: String) -> String {
    for name in ["own", "another"] {
        DCMTKQueryNode.localSeries.here.append(LocalSeriesSnapshot(studyInstanceUID: studyUID, seriesInstanceUID: studyUID + ".1", sopInstanceUIDs: [name],
                                                                   patient: StudyPatientIdentity(patientID: name, name: name, databaseKey: nil)))
    }
    InventoryStandIn.awaiting = [awaiting]
    defer { InventoryStandIn.awaiting = nil }
    let node = DCMTKStudyQueryNode(uid: studyUID, studyUID: studyUID), before = DCMTKQueryNode.told.count
    _ = node.tellStudySentAsAnothers(copies: node.noteStudySentAsAnothers(), endingRetrieve: true)
    let told = DCMTKQueryNode.told.dropFirst(before).filter { $0.contains("sent part of it") && $0.contains("another (another)") }.count
    return "\(node.patientOfCopies == nil ? "counts every copy" : "counts its own"), told \(told)"
}
print("sent in part under another patient: " + partly("1.2.826.0.2", awaiting: "another"))
print("not imported: " + partly("1.2.826.0.3", awaiting: "refused"))
DCMTKQueryNode.told = []

// Long enough for every retry still scheduled after the last event.
RunLoop.main.run(until: Date().addingTimeInterval(4.5))
for (name, browser, seriesUID) in browsers {
    let others = browser.opened.contains { $0 != seriesUID }
    let told = name == sentAsAnothers.name ? ", told \(DCMTKQueryNode.told.count)" : ""
    print("\(name): \(browser.opened.filter { $0 == seriesUID }.count) viewer(s)" + told + (leftEarly.contains(seriesUID) ? ", moved before anything came" : "") + (others ? ", and another patient's" : ""))
}
'''


def probe(label, retrieve_source, folder):
    node = (ROOT / NODE).read_text(encoding='utf-8')
    kept = '\n'.join(line for line in node.splitlines() if 'static let sentAsAnothers = Mutex' in line or 'static let toldByRetrieve = Mutex' in line)
    source = STANDINS.replace('CONTROLLER_MEMBERS', controller(retrieve_source)).replace(
        'NODE_MEMBERS', '\n\n'.join([kept] + [member(node, signature) for signature in NODE_SIGNATURES]))
    work = folder / label
    work.mkdir()
    (work / 'Controller.swift').write_text(source)
    (work / 'main.swift').write_text(DRIVER)
    # The class methods read the launch's preferences from PreferencesSource, over a stand-in of the graph.
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(ROOT / VIEWING), str(ROOT / TRANSFER), *(str(ROOT / path) for path in CONTRACTS), str(work / 'Controller.swift'),
                            str(work / 'main.swift'), *process_graph_stand_in.swift_flags(work / 'graph'),
                            '-o', str(work / 'probe')], capture_output=True, text=True)
    if built.returncode != 0:
        return None, built.stderr[-4000:]
    lines = []
    for progressive in ('YES', 'NO'):
        ran = subprocess.run([str(work / 'probe'), '-HorosProgressiveRetrieveViewing', progressive],
                             capture_output=True, text=True, timeout=60)
        if ran.returncode != 0:
            return None, (ran.stdout + ran.stderr)[-2000:]
        lines += ran.stdout.splitlines()
    return lines, None


current = (ROOT / RETRIEVE).read_text(encoding='utf-8')
if MARKER not in current and CURRENT_MARKER not in current:
    print('FAIL: -checkAndView: no longer cancels the retries of an item whose viewer opened')
    sys.exit(1)
# The retrieve thread starts only with the database the window's factory hands
# to the worker threads (performRetrieve returns at once without it). A
# property observer does not run in the class's own initializer, so the
# factory must hand it over itself.
factory = member((ROOT / 'Horos/Sources/QueryController.swift').read_text(encoding='utf-8'),
                 'public convenience init!(autoQuery autoQR: Bool) {')
if 'graphForWorkers.withLock { $0 = processGraph }' not in factory:
    print('FAIL: initAutoQuery: does not hand the process graph to the retrieve and query threads')
    sys.exit(1)
reference = history_reference.before_text_added(RETRIEVE, MARKER)

with tempfile.TemporaryDirectory(prefix='isix-retrieve-and-view-') as directory:
    folder = Path(directory)
    lines, error = probe('current', current, folder)
    if lines is None:
        if 'error:' not in (error or ''):
            print('skipped: the probe could not be built or run here:\n' + (error or ''))
            sys.exit(2)
        print('FAIL: the probe of this tree does not compile or run:\n' + error)
        sys.exit(1)
    previous = None
    if reference:
        previous, error = probe('previous', history_reference.show(reference, RETRIEVE).decode('utf-8'), folder)
        if previous is None:
            print('FAIL: the probe of %s does not compile or run:\n%s' % (reference[:10], error))
            sys.exit(1)

TOLD = 'sent under another patient: 0 viewer(s), told 2'
PARTLY = ['sent in part under another patient: counts every copy, told 1', 'not imported: counts its own, told 0']
failures = [line for line in lines if not line.endswith(': 1 viewer(s)') and line != TOLD and line not in PARTLY]
for line in lines:
    print('  now:    ' + line)
if len(lines) != 12 or lines.count(TOLD) != 2 or [lines.count(line) for line in PARTLY] != [2, 2]:
    failures.append('expected 12 lines, four of a study sent in part, two of them told of the other patient, got %d and %d' % (len(lines), lines.count(TOLD)))
if previous is not None:
    for line in previous:
        print('  before: ' + line)
    # The control: the revision before the correction opened two viewers when
    # a batch came first, and one when the retry did.
    expected = ['batch before the first retry: 2 viewer(s)', 'batch between two retries: 2 viewer(s)',
                'retry before any batch: 1 viewer(s)',
                "another patient's copy here first: 0 viewer(s), and another patient's",
                'another database shown: 2 viewer(s), moved before anything came',
                "sent under another patient: 0 viewer(s), told 1, and another patient's",
                'batch before the first retry, not progressive: 1 viewer(s)',
                "sent under another patient: 0 viewer(s), told 1, and another patient's"]
    if [line for line in previous if line not in PARTLY] != expected:
        failures.append('the revision before the correction (%s) did not show the double opening the cases model'
                        % reference[:10])
if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('PASS: Retrieve & View opens one viewer of its series in every case'
      + (', where %s opened two when a batch came first' % reference[:10] if previous is not None else
         ' (the history does not reach the revision before the correction)'))
