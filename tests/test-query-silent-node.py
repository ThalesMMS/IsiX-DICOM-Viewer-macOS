#!/usr/bin/env python3
"""A node that does not answer one cycle does not take its studies off the list.

The automatic query, and the refresh of the Query window, joined the answers of
the nodes without noting which ones had answered: a node that was off for one
cycle lost its studies, and with a single node the list was empty, as if there
were no exam. The rule is QueryNodeAnswers of IsiXDICOMNetwork, with tests of
its own. This runs the real query of the window over nodes that answer or not:
queryAnswers, ask, showResults (QueryController+Query.swift), studiesToList and
silentNodes (QueryController+AutoQuery.swift), answered and the merge
(QueryController+Network.swift), in Swift 6 as the application has them:
- a refresh keeps the studies of the silent node, says which it is, and drops
  those of one that answers with none;
- what the query hands over, which the automatic retrieve decides on, has only
  the studies of this cycle;
- a query of the user lists only what was answered to it;
- a node that had more studies than the list takes is named with that limit, by
  the user's query and by a refresh, and one that had as many is not.

Static: the scheduler receives the studies of the cycle, and the footer names
the silent nodes before the count.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]


def read(name):
    return (root / f'Horos/Sources/{name}.swift').read_text(encoding='utf-8')


def member(text, signature):
    """A Swift member from its signature to the brace that closes it."""
    assert text.count(signature) == 1, signature
    at = text.index(signature)
    return text[at:text.index('\n    }\n', at) + 6]


query, auto, network = read('QueryController+Query'), read('QueryController+AutoQuery'), read('QueryController+Network')
ports, core = read('QueryWindowAutoQueryPorts'), read('QueryController')
failures = []
run = member(ports, 'func runQuery(of instance: AutoQueryInstance) async throws -> [AutoQueryStudy] {')
if 'return found.items.compactMap' not in run or 'keepAutoQueryAnswers(found, to: prepared.run.filters, of: instance.id)' not in run:
    failures.append('the automatic retrieve does not receive the studies of the cycle alone')
if 'studiesToList(of: answers, to: filters, for: id)' not in member(auto, 'func keepAutoQueryAnswers('):
    failures.append('the automatic query lists only what the last cycle found')
footer = member(read('QueryController+Results'), 'func updateStudyCountLabel()')
if '(missing + [found]).joined' not in footer or 'silentNodes.map' not in footer:
    failures.append('the footer does not name the nodes that did not answer')
if 'cutNodes.map' not in footer:
    failures.append('the footer does not name the nodes whose list is cut')
for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
if shutil.which('xcrun') is None:
    print('skipped: the runtime part needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

HARNESS = r'''
import AppKit
import IsiXContracts
import IsiXDICOMNetwork
import IsiXPreferences

final class Study: NSObject {
    @objc let uid: String
    @objc let numberImages: NSNumber = 1
    init(_ uid: String) { self.uid = uid }
}
class DCMTKQueryNode: NSObject { var lastQuerySucceeded = true, _abortAssociation = false }

/// What each node, by its name, answers now; nil when it is silent.
enum Nodes {
    nonisolated(unsafe) static var answers: [String: [String]?] = [:]
    static let limit = 4
}
final class QueryArrayController: NSObject {
    private let name: String, kept = NSMutableDictionary()
    private var root: DCMTKQueryNode?
    private var found: NSArray?
    private(set) var cutAt: Int?
    init(callingAET: String?, distantServer: NSDictionary?) { name = distantServer?["Description"] as? String ?? "" }
    func filters() -> NSMutableDictionary! { kept }
    func addFilter(_ filter: Any!, forDescription description: String!) { kept[description!] = filter }
    func rootNode() -> Any! { root }
    func queries() -> NSArray! { found }
    func performQuery(_ showErrors: Bool) {
        root = DCMTKQueryNode()
        let answer = Nodes.answers[name] ?? nil
        root!.lastQuerySucceeded = answer != nil
        // As the root node takes them: at most Nodes.limit.
        found = (answer ?? []).prefix(Nodes.limit).map(Study.init) as NSArray
        cutAt = (answer ?? []).count > Nodes.limit ? Nodes.limit : cutAt
    }
}
enum HorosObjCException { static func perform(_ body: () -> Void) throws { body() } }
extension UserDefaults { class func defaultAETitle() -> String! { "HERE" } }
let HorosAlertDefaultResponse = 1
@MainActor enum HorosAlertPanel {
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { 1 }
}
enum QueryLog { static func term(key: String?, value: Any?) -> String { "" } }
extension NSString { class func encoding(forDICOMCharacterSet characterSet: String!) -> UInt { String.Encoding.utf8.rawValue } }

func onMainActor(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(body) } else { DispatchQueue.main.async(execute: body) }
}
struct QueryAnswers: @unchecked Sendable {
    let items: [Any]
    var replies: [QueryNodeAnswers<AnyObject>.Reply] = []
}
final class Workers: @unchecked Sendable {
    var isFirstNode = true
    func beginRealtimeAnswers(showing: Bool) {}
    func endRealtimeAnswers() {}
    func cancelQueryThreads() {}
    func resetRealtimeUpdate() {}
}

@MainActor final class QueryController: NSObject {
    nonisolated let workers = Workers()
    nonisolated(unsafe) let preferences = UserDefaults.standard
    nonisolated let autoQueryLock = NSRecursiveLock()
    nonisolated(unsafe) var queryManager: QueryArrayController?
    let windowRefreshID = UUID(), autoQueryValue = false
    let shownAutoQRInstance: AutoQueryInstance? = nil
    var answersByNode: [UUID: QueryNodeAnswers<AnyObject>] = [:]
    var listed: [String] = []

    func refreshList(_ studies: [Any]!) { listed = studies.map { ($0 as! Study).uid }.sorted() }
    func showCompletedResults(_ studies: [Any], selectingFirst: Bool) { refreshList(studies) }
    nonisolated func sortArray() -> [NSSortDescriptor] { [NSSortDescriptor(key: "uid", ascending: true)] }
    nonisolated func realtimeCFindResults(_ notification: Notification) {}
    nonisolated func addFilters(of run: QueryWindowRun, to manager: QueryArrayController, showError: Bool)
        -> (asksForSomething: Bool, days: [QueryDateFilter.DayQuery], patientName: String?, nameAlternatives: [String], givenUp: Bool) {
        (true, [], run.filters.patientName, [], false)
    }
    @discardableResult nonisolated func performQuery(_ showErrors: NSNumber!) -> Bool {
        queryManager?.performQuery(false)
        return true
    }
    nonisolated static func log(_ error: Error, _ function: String) {}

''' + '\n    '.join((member(core, 'nonisolated static func int32('),
                     *(member(network, signature) for signature in (
                         'nonisolated static func queryUID(', 'nonisolated static func queryImageCount(',
                         'nonisolated static func answers(of manager: QueryArrayController, days: [QueryDateFilter.DayQuery],',
                         'nonisolated static func answered(_ manager: QueryArrayController) -> Bool {')),
                     *(member(query, signature) for signature in (
                         'nonisolated func queryAnswers(', 'private nonisolated func ask(', 'nonisolated func showResults(',
                         'nonisolated static func mergeAnswers(_ answers: [Any], into results: NSMutableArray)',
                         'nonisolated static func mergeAnswers(_ answers: [AnyObject], into results: inout [AnyObject])')),
                     member(auto, 'func studiesToList(of answers:'), member(auto, 'var silentNodes:'), member(auto, 'var cutNodes:'))) + '''
}
'''

DRIVER = r'''
import AppKit
import IsiXDICOMNetwork

@MainActor func test() {
    var failures = 0
    func check(_ condition: Bool, _ what: String) { if !condition { failures += 1; print("FAIL: " + what) } }
    let controller = QueryController()

    /// One query of these nodes, on the main thread for the user's or on
    /// another: what it hands over, once the window lists its answers.
    func ask(_ names: [String], patient: String? = nil, byUser: Bool = false) -> [String] {
        var filters = QueryWindowFilters()
        filters.patientName = patient
        var run = QueryWindowRun(filters: filters, customFieldKeyword: nil, sources: QueryWindowState())
        run.checkedSources = names.map {
            QueryWindowSource(addressAndPort: $0 + ":104", aeTitle: $0, activated: true, server: DICOMNode(entry: ["Description": .string($0)]))
        }
        if byUser { return controller.queryAnswers(false, run: run, showing: true).items.map { ($0 as! Study).uid } }
        nonisolated(unsafe) var found: [String]?
        let asked = run
        Thread.detachNewThread {
            let answers = controller.queryAnswers(false, run: asked, showing: true)
            DispatchQueue.main.async { found = answers.items.map { ($0 as! Study).uid } }
        }
        while found == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return found!
    }
    func silent() -> [String] { controller.silentNodes.map { $0.name + ($0.lastAnswer == nil ? "" : " has a list") } }

    let both = ["PACS", "Clinic"]
    Nodes.answers = ["PACS": ["1", "2"], "Clinic": ["3"]]
    check(ask(both, byUser: true) == ["1", "2", "3"] && controller.listed == ["1", "2", "3"] && silent().isEmpty, "both answer: \(controller.listed)")

    Nodes.answers = ["PACS": nil, "Clinic": ["4"]]
    var found = ask(both)
    check(controller.listed == ["1", "2", "4"] && silent() == ["PACS has a list"], "PACS silent: \(controller.listed), \(silent())")
    check(found == ["4"], "the studies of the cycle: \(found)")
    Nodes.answers = ["PACS": nil, "Clinic": nil]
    found = ask(both)
    check(controller.listed == ["1", "2", "4"] && found.isEmpty && silent().count == 2, "both silent: \(controller.listed), \(silent())")
    Nodes.answers = ["PACS": [], "Clinic": ["4"]]
    _ = ask(both)
    check(controller.listed == ["4"] && silent().isEmpty, "PACS answers with no study: \(controller.listed), \(silent())")

    // By the name of the patient, and then another name.
    Nodes.answers = ["PACS": ["5"], "Clinic": ["6"]]
    _ = ask(both, patient: "doe")
    Nodes.answers = ["PACS": nil, "Clinic": ["7"]]
    _ = ask(both, patient: "doe")
    check(controller.listed == ["5", "7"] && silent() == ["PACS has a list"], "a name, PACS silent: \(controller.listed), \(silent())")
    _ = ask(both, patient: "roe")
    check(controller.listed == ["7"] && silent() == ["PACS"], "another name, PACS silent: \(controller.listed), \(silent())")

    // The user's own query lists only what answered it.
    Nodes.answers = ["PACS": ["1"], "Clinic": ["2"]]
    _ = ask(both)
    Nodes.answers = ["PACS": nil, "Clinic": ["2"]]
    _ = ask(both, byUser: true)
    check(controller.listed == ["2"] && silent() == ["PACS"], "the user's query, PACS silent: \(controller.listed), \(silent())")

    // More studies than the list takes of a node.
    func cut() -> [String] { controller.cutNodes.map { "\($0.name) \($0.limit)" } }
    Nodes.answers = ["PACS": ["1", "2", "3", "4", "5"], "Clinic": ["6", "7", "8", "9"]]
    _ = ask(both, byUser: true)
    check(controller.listed.count == 8 && cut() == ["PACS 4"], "the user's query, cut: \(controller.listed), \(cut())")
    _ = ask(both)
    check(cut() == ["PACS 4"], "a refresh, cut: \(cut())")
    Nodes.answers = ["PACS": ["1", "2", "3", "4"], "Clinic": []]
    _ = ask(both)
    check(controller.listed.count == 4 && cut().isEmpty, "as many as the list takes: \(controller.listed), \(cut())")
    print(failures == 0 ? "PASS: a node that does not answer keeps its studies in the list, and only there" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
MainActor.assumeIsolated { test() }
'''

with tempfile.TemporaryDirectory(prefix='isix-query-silent-') as folder:
    work = Path(folder)
    (work / 'Harness.swift').write_text(HARNESS)
    (work / 'main.swift').write_text(DRIVER)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(work / 'Harness.swift'), str(work / 'main.swift'),
                            *isix_modules.module_flags('IsiXDICOMNetwork', work / 'modules'), '-o', str(work / 'test')], capture_output=True, text=True)
    if built.returncode:
        print(built.stderr[-6000:])
        print('FAIL: the harness does not compile')
        sys.exit(1)
    run = subprocess.run([str(work / 'test')], capture_output=True, text=True, timeout=60)
    print((run.stdout + run.stderr[-2000:]).strip())
    sys.exit(1 if run.returncode else 0)
