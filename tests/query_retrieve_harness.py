"""The members of QueryController+Retrieve.swift that start, run and end a
retrieve, compiled as they are with RetrieveQueue.swift and
RetrieveListenerRequirement.swift over stand-ins of the nodes, of the browser
and of the transfer itself, with what is in transfer by the module's own rules
(StudyTransfer, AutoretrieveInTransfer): `run(driver)` builds them with a main.swift, runs
it and exits with 2 when the toolchain cannot, 1 when it fails."""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
source = (SOURCES / 'QueryController+Retrieve.swift').read_text(encoding='utf-8')


def member(signature):
    """A member from its signature to the brace that closes it."""
    assert source.count(signature) == 1, signature
    at = source.index(signature)
    start = source.rindex('\n', 0, at) + 1
    depth = 0
    for end in range(source.index('{', at), len(source)):
        depth += {'{': 1, '}': -1}.get(source[end], 0)
        if depth == 0:
            return source[start:end + 1]
    raise ValueError(signature)


MEMBERS = (
    'nonisolated static func comesOnlyHere(_ item: Any) -> Bool {',
    'nonisolated static func isSource(_ destination: DICOMNode, of item: DCMTKQueryNode) -> Bool {',
    'nonisolated static func isSameNode(_ one: DICOMNode, _ other: DICOMNode) -> Bool {',
    'nonisolated static func isAvailable(_ destination: DICOMNode) -> Bool {',
    'nonisolated static func tellUnavailable(_ destination: DICOMNode) {',
    'private func itemsToRetrieve(of items: [Any], to destination: DICOMNode, telling: Bool) -> [Any] {',
    'private nonisolated func isGone(_ destination: DICOMNode?, for given: [Any]) -> Bool {',
    'nonisolated func performQueuedRetrieve(_ items: [Any], to destination: DICOMNode?, ticket: RetrieveQueue.Ticket, status: String) {',
    'func retrieve(_ sender: Any?, onlyIfNotAvailable: Bool, forViewing: Bool, items: [Any]!, showGUI: Bool) {',
    'private func markInTransfer(_ item: Any, to destination: DICOMNode?, reported: Int32, into selectedItems: NSMutableArray) -> Bool {',
    'nonisolated static func transfer(of item: Any, to destination: DICOMNode?) -> StudyTransfer {',
    'nonisolated static func comingHere(_ items: [Any], to destination: DICOMNode?) -> [Any] {',
    'private func tellInTransfer(_ items: [Any], to destination: DICOMNode?) {',
    'private nonisolated static func listed(_ items: [Any]) -> [String] {',
    'private nonisolated static var databaseBeingRebuilt: String {',
    'nonisolated func forgetRetrieveInTransfer(_ items: [Any]!, to destination: DICOMNode?) {',
    'nonisolated func performRetrieve(_ array: [Any], to destination: DICOMNode?, turns: RetrieveQueue.Turns, getRefusals: GetBatchRefusal) {',
    'nonisolated func performRetrieve(_ array: [Any], to destination: DICOMNode?) {',
    'nonisolated static func status(_ status: String, to destination: DICOMNode?) -> String {',
    'nonisolated static func name(ofDestination node: DICOMNode) -> String {',
    'public nonisolated func performRetrieve(_ array: [Any]!) {',
    'private nonisolated func performRetrieveOnThisThread(_ given: [Any], to destination: DICOMNode?, turns: RetrieveQueue.Turns?, getRefusals: GetBatchRefusal?) {',
    'private nonisolated func refusesRetrieve(_ given: [Any], to destination: DICOMNode?) -> Bool {',
    'private nonisolated func stopLookingForImages(of items: [Any]) {',
    'nonisolated static func checkAndViewName(_ item: Any?) -> String {',
)

STANDINS = r'''
import AppKit

class DCMTKQueryNode: NSObject, @unchecked Sendable {
    let uidOfStudy: String
    let mode: Int
    let _hostname: String!, _port: Int32 = 104
    init(_ name: String, mode: Int = 0, host: String = "pacs") { uidOfStudy = name; self.mode = mode; _hostname = host }
    /// What the node reports.
    var reported = 12
    @objc func numberImages() -> NSNumber! { NSNumber(value: reported) }
    /// The node itself, or a copy to be sent elsewhere.
    func nodeToAsk(for transfer: StudyTransfer) -> DCMTKQueryNode {
        guard transfer.destination != nil else { return self }
        let node = DCMTKQueryNode(uidOfStudy, mode: mode, host: _hostname)
        (node.shows, node.reported) = (shows, reported)
        return node
    }
    func name() -> String? { "DOE^" + uidOfStudy }
    func theDescription() -> String? { "CT" }
    var shows = true, noSmartMode = false
    func showErrorMessage() -> Bool { shows }
    func setShowErrorMessage(_ value: Bool) { shows = value }
    var retrieveInventory: InventoryStandIn?
    /// Whether what is missing is all of series the node's rules leave out.
    var leavesTheRestOut = false
    func leavesNothingToAsk(_ inventory: InventoryStandIn) -> Bool { inventory.isSatisfied || leavesTheRestOut }
    func refreshRetrieveInventory() -> Bool { false }
    func extraParameters() -> [AnyHashable: Any]! { ["retrieveMode": mode] }
    nonisolated(unsafe) static var told: [String] = []
    @objc(errorMessage:) class func errorMessage(_ message: [Any]) { told.append("\(message[1])") }
    static func postNotice(_ title: String, _ message: String) { told.append(message) }
}

final class DCMTKSeriesQueryNode: DCMTKQueryNode, @unchecked Sendable {}
struct InventoryStandIn {
    var unlistedCount = 0, isSatisfied = false
    func invalidateImportRefresh() {}
    func standsByPeerCounters(reported: Int) -> Bool { false }
    func matchesReportedCount(_ count: Int) -> Bool { count == 12 }
}
extension UserDefaults { static func defaultAETitle() -> String? { "THISMAC" } }
enum DICOMwebSources { static func isDICOMwebServer(_ server: Any?) -> Bool { (server as? [AnyHashable: Any])?["retrieveMode"] as? Int == 3 } }
enum HorosAlertPanel {
    static let defaultResponse = 1
    /// The answer of the user to the next alerts.
    nonisolated(unsafe) static var response = 1
    nonisolated(unsafe) static var shown: [String] = []
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        shown.append(message)
        return response
    }
}
final class WaitRendering {
    init(_ text: String) {}
    func showWindow(_ sender: Any?) {}
    func close() {}
}
struct RetrieveRequestSummary {
    struct Item { init(isSeries: Bool, patientName: String?, seriesLabel: String? = nil) {} }
    init(items: [Item]) {}
    func text(studyCount: (Int) -> String, seriesCount: (Int) -> String) -> String { "" }
}
enum RetrieveQueueActivity {
    static func waitingStatus(_ status: String, position: Int) -> String { "" }
    static func resumingStatus(_ status: String, position: Int) -> String { "" }
}
extension Thread {
    var status: String? { get { nil } set {} }
    var progress: CGFloat { get { 0 } set {} }
    var progressDetails: String? { get { nil } set {} }
}
enum ActivityThread {
    @discardableResult
    static func startUnlisted(name: String, configure: (Thread) -> Void, _ body: @escaping @Sendable (Thread) -> Void) -> Thread {
        let thread = Thread { body(Thread.current) }
        configure(thread)
        thread.start()
        return thread
    }
}
/// A node of Locations.
struct DICOMNode: Equatable, Sendable {
    var nodeDescription: String?, aeTitle: String?, address: String?, port = 104
    var associationPort: Int32 { Int32(port) }
}
enum DICOMNodeService {
    /// The nodes of Locations.
    nonisolated(unsafe) static var nodes: [DICOMNode] = []
    static func dicomNodes(sendOnly: Bool, queryRetrieveOnly: Bool) -> [DICOMNode] { nodes }
}
struct WindowStateStandIn { var sendToNode: DICOMNode? }
final class OutlineStandIn { func parent(forItem item: Any?) -> Any? { nil } }
final class WorkersStandIn { func recordStudy(_ study: AnyObject, ofSeries series: AnyObject) {} }

enum DICOMRetrieveMode: Int { case cMove = 0, cGet, wado, dicomWeb }
final class GetBatchRefusal: Sendable {}
struct QueryAnswers: @unchecked Sendable { let items: [Any] }
final class DicomDatabase {}
struct ListenerStandIn { var isListening: Bool }
struct ProcessGraph: @unchecked Sendable {
    var browserDatabase: DicomDatabase? = DicomDatabase()
    var dicomListener = ListenerStandIn(isListening: true)
}
/// The studies in transfer, as the window records them; one named by itself
/// comes to this computer.
extension StudyTransfer: ExpressibleByStringLiteral {
    public init(stringLiteral item: String) { self.init(item: item) }
}
enum RetrieveInTransfer {
    nonisolated(unsafe) static var counts: [StudyTransfer: Int32] = [:]
    static let lock = NSLock()
    static func withLock<T>(_ body: (inout [StudyTransfer: Int32]) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(&counts) }
}
final class DeferredCalls {
    var cancelled: [String] = []
    func cancel(_ name: String) { cancelled.append(name) }
}

final class QueryController: NSObject, @unchecked Sendable {
    var workerGraph: ProcessGraph? = ProcessGraph()
    let deferredCalls = DeferredCalls()
    /// What the end of each retrieve said of its viewings.
    var settled: [String] = []
    /// What the nodes were asked for.
    var asked: [String] = []
    /// Where each was to be sent.
    var sentTo: [String] = []
    /// The window's own view of the graph.
    var processGraph: ProcessGraph! { workerGraph }
    /// What the retrieve menu shows, and what the threads read of the window.
    var menu: DICOMNode?, windowState = WindowStateStandIn()
    let outlineView = OutlineStandIn(), workers = WorkersStandIn()
    var checkAndViewTry: Int32 = 0
    func captureWindowState() { windowState.sendToNode = menu }
    var filesHere = 0
    func localFileCount(forItem item: Any) -> Int { filesHere }
    static func int32(_ value: Any?) -> Int32 { (value as? NSNumber)?.int32Value ?? 0 }
    static func singularPluralCount(_ count: Int, _ one: String, _ several: String) -> String { "" }
    static func giveSeriesToRunningRetrieve(_ item: Any) -> Bool { false }
    /// The studies whose thread the window started.
    var started: [String] = []
    func startRetrieveThread(of items: QueryAnswers, to destination: DICOMNode?, ticket: RetrieveQueue.Ticket?, status: String, shown: String) {
        started += (items.items as! [DCMTKQueryNode]).map(\.uidOfStudy)
        lines.append(status)
        if runs {
            Thread {
                if let ticket {
                    self.performQueuedRetrieve(items.items, to: destination, ticket: ticket, status: status)
                } else {
                    self.performRetrieve(items.items, to: destination)
                }
                self.ended.signal()
            }.start()
        } else if let ticket { RetrieveQueue.shared.finish(ticket) }
    }
    /// Whether the thread runs, what Activity says of each, and their ends.
    var runs = false, lines: [String] = []
    let ended = DispatchSemaphore(value: 0)
    static func stringID(forStudy item: Any!) -> String { (item as! DCMTKQueryNode).uidOfStudy }
    func settleRetrieveViewing(forItems items: [Any]!, cancelled: Bool) {
        settled.append((items as! [DCMTKQueryNode]).map(\.uidOfStudy).joined(separator: ",") + (cancelled ? " cancelled" : " ended"))
    }
    /// What the transfer of a study does, until it returns or is cancelled.
    var transfer: (DCMTKQueryNode) -> Void = { _ in }
    /// The transfer.
    func askNodes(for given: [Any], to destination: DICOMNode?, turns: RetrieveQueue.Turns?, getRefusals: GetBatchRefusal?) {
        for case let node as DCMTKQueryNode in given where turns?.hasEnded(node) != true {
            asked.append(node.uidOfStudy)
            sentTo.append(destination?.aeTitle ?? "here")
            transfer(node)
            if Thread.current.isCancelled { break }
            turns?.markEnded(node)
        }
    }

MEMBERS
}
'''


def run(driver):
    with tempfile.TemporaryDirectory(prefix='isix-retrieve-ends-') as directory:
        work = Path(directory)
        (work / 'Window.swift').write_text(STANDINS.replace('MEMBERS', '\n\n'.join(member(signature) for signature in MEMBERS)))
        (work / 'main.swift').write_text(driver)
        # The retrieve modes are stand-ins here, not the module's.
        listener = re.sub(r'^import IsiX\w+\n', '', (SOURCES / 'RetrieveListenerRequirement.swift').read_text(), flags=re.M)
        (work / 'Listener.swift').write_text(listener)
        network = ROOT / 'Modules/IsiXDICOMNetwork/Sources'
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(SOURCES / 'RetrieveQueue.swift'),
                                str(network / 'StudyTransfer.swift'), str(network / 'AutoretrieveImportGrace.swift'),
                                str(work / 'Listener.swift'), str(work / 'Window.swift'), str(work / 'main.swift'),
                                '-o', str(work / 'probe')], capture_output=True, text=True)
        if built.returncode:
            if 'error:' not in built.stderr:
                print('skipped: the probe could not be built here:\n' + built.stderr[-2000:])
                sys.exit(2)
            print('FAIL: the probe does not compile:\n' + built.stderr[-4000:])
            sys.exit(1)
        ran = subprocess.run([str(work / 'probe')], capture_output=True, text=True, timeout=60)
        print(ran.stdout.strip())
        if ran.returncode:
            print(ran.stderr[-1000:])
            sys.exit(1)
