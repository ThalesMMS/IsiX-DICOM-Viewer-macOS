#!/usr/bin/env python3
"""The Query window and the distant search ask for the last hours day by day.

A node applies a StudyTime range to each day of the StudyDate range, so the
last hours that began yesterday cannot be one C-FIND: «from yesterday, from
14:00» leaves out this morning. QueryDateFilter gives the queries by day
(QueryWindowRulesTests checks them); this runs what asks them, taken from
QueryController+Query.swift and QueryController+Network.swift, against a node
that matches as the standard says:

- the studies of both days come back once each, and none from before; the old
  pair of filters is asked too, and loses the study of this morning;
- no query keeps the StudyTime of the day before it;
- a query that is cancelled, does not run, or fails ends the search, keeps what
  was found, counts nothing twice and says that the node did not answer;
- on the main thread the answers of a day join those of the day before in the
  window, instead of replacing them.
"""
import private_tmpdir  # noqa: F401
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import build_module, link_flags  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
query = (ROOT / 'Horos/Sources/QueryController+Query.swift').read_text()
network = (ROOT / 'Horos/Sources/QueryController+Network.swift').read_text()
core = (ROOT / 'Horos/Sources/QueryController.swift').read_text()


def member(text, signature):
    """A Swift member from its signature to the brace that closes it."""
    assert text.count(signature) == 1, signature
    at = text.index(signature)
    return text[at:text.index('\n    }\n', at) + 6]


failures = []
window = member(query, 'nonisolated func queryAnswers(')
if window.count('self.ask(manager, days: filters.days, showError: showError)') != 2:
    failures.append('the window does not ask by day, with a name and without one')
distant = member(network, 'nonisolated class func queryStudies(forFilters filters: [AnyHashable: Any], server: [String: Any],')
if 'answers(of: qm, days: days, ask: { qm.performQuery(showErrors) })' not in distant or 'days = parts' not in distant:
    failures.append('the distant search, which also serves the web portal, does not ask by day')
if failures:
    print('\n'.join('FAIL: ' + failure for failure in failures))
    sys.exit(1)

HARNESS = '''
import Foundation
import IsiXDICOMNetwork

final class Study: NSObject {
    @objc let uid: String?
    @objc let numberImages: NSNumber?
    let day: String, time: String
    init(_ uid: String?, _ day: String, _ time: String) { self.uid = uid; self.day = day; self.time = time; numberImages = 1 }
}
class DCMTKQueryNode: NSObject {
    var lastQuerySucceeded = true, _abortAssociation = false
}
/// A node that applies the time range to each day of the date range.
final class QueryArrayController: NSObject {
    let kept = NSMutableDictionary()
    let studies: [Study]
    var asked: [String] = []
    var failsAt = 0, cancelsAt = 0
    private var root: DCMTKQueryNode?
    private var found: NSArray?
    init(_ studies: [Study]) { self.studies = studies }
    func filters() -> NSMutableDictionary! { kept }
    func addFilter(_ filter: Any!, forDescription description: String!) { kept[description!] = filter }
    func rootNode() -> Any! { root }
    func queries() -> NSArray! { found }
    func performQuery(_ showErrors: Bool) -> Bool {
        let date = kept["StudyDate"] as! String, time = kept["StudyTime"] as? String
        asked.append(date + " " + (time ?? "whole"))
        root = DCMTKQueryNode()
        // The real manager keeps the answer to the query before one that was cancelled.
        if asked.count == cancelsAt { Thread.current.cancel(); return true }
        func inside(_ value: String, _ range: String?) -> Bool {
            guard let bounds = range?.components(separatedBy: "-") else { return true }
            return bounds[0] <= value && (bounds[1].isEmpty || value <= bounds[1])
        }
        root!.lastQuerySucceeded = asked.count != failsAt
        found = (asked.count == failsAt ? [] : studies.filter { inside($0.day, date) && inside($0.time, time) }) as NSArray
        return true
    }
}
final class Workers: @unchecked Sendable {
    var isFirstNode = true
    func resetRealtimeUpdate() {}
}
final class QueryController: NSObject {
    nonisolated let workers = Workers()
    nonisolated(unsafe) var manager: QueryArrayController!
    nonisolated(unsafe) var refusesAt = 0
    nonisolated(unsafe) var asks = 0
    nonisolated(unsafe) var events: [String] = []
    @discardableResult nonisolated func performQuery(_ showErrors: NSNumber!) -> Bool {
        asks += 1
        events.append(workers.isFirstNode ? "replaces" : "joins")
        return asks == refusesAt ? false : manager.performQuery(showErrors.boolValue)
    }
    nonisolated func realtimeCFindResults(_ notification: Notification) { events.append("shown") }
    nonisolated func answersOfWindow(_ manager: QueryArrayController, _ days: [QueryDateFilter.DayQuery]) -> (studies: [Any], answered: Bool) {
        self.manager = manager
        return ask(manager, days: days, showError: false)
    }
''' + '\n'.join((member(core, 'nonisolated static func int32('),
                 member(network, 'nonisolated static func queryUID('),
                 member(network, 'nonisolated static func queryImageCount('),
                 member(network, 'nonisolated static func answers(of manager: QueryArrayController, days: [QueryDateFilter.DayQuery],'),
                 member(network, 'nonisolated static func answered(_ manager: QueryArrayController) -> Bool {'),
                 member(query, 'private nonisolated func ask(_ manager: QueryArrayController, days: [QueryDateFilter.DayQuery],'))) + '''
}
'''

DRIVER = r'''
import Foundation
import IsiXDICOMNetwork

nonisolated(unsafe) var failures = 0
func check(_ condition: Bool, _ what: String) { if !condition { failures += 1; print("FAIL: " + what) } }
func uids(_ found: [Any]) -> [String] { found.map { ($0 as! Study).uid ?? "none" }.sorted() }

let studies = [Study("before", "20261222", "130000.000"), Study("yesterday", "20261222", "150000.000"),
               Study("morning", "20261223", "090000.000"), Study(nil, "20261222", "233000.000")]
let now = ISO8601DateFormatter().date(from: "2026-12-23T14:05:00Z")!
let utc = TimeZone(identifier: "UTC")!
func window(_ future: Bool) -> [QueryDateFilter.DayQuery] {
    QueryDateFilter.criteria(tag: 124, from: now, to: now, now: now, allowFutureQuery: future, timeZone: utc).days
}
/// `body` on a thread of its own, which it may cancel.
func onThread(_ body: @escaping @Sendable () -> Void) {
    let done = DispatchSemaphore(value: 0)
    Thread { body(); done.signal() }.start()
    done.wait()
}

// The pair the last 24 hours used to send: this morning is lost.
let former = QueryArrayController(studies)
former.addFilter("20261222-", forDescription: "StudyDate")
former.addFilter("140500.000-", forDescription: "StudyTime")
_ = former.performQuery(false)
check(uids(former.queries() as! [Any]) == ["none", "yesterday"], "the control: one pair of filters loses the study of this morning")

for future in [true, false] {
    let controller = QueryController(), node = QueryArrayController(studies)
    let found = controller.answersOfWindow(node, window(future))
    check(uids(found.studies) == ["morning", "none", "yesterday"] && found.answered, "the last 24 hours, \(future): \(uids(found.studies))")
    check(node.asked == ["20261222-20261222 140500.000-", future ? "20261223- whole" : "20261223-20261223 000000.000-140500.999"],
          "the queries, \(future): \(node.asked)")
    check(controller.events == ["replaces", "shown", "joins"], "the list of the window: \(controller.events)")
}

// Without queries by day the filters are asked as they are.
let single = QueryController(), day = QueryArrayController(studies)
day.addFilter("20261223-20261223", forDescription: "StudyDate")
let once = single.answersOfWindow(day, [])
check(uids(once.studies) == ["morning"] && once.answered && day.asked.count == 1 && single.events == ["replaces"], "one query")

// A failure in the middle, and one at the start.
for (failsAt, wanted) in [(1, []), (2, ["none", "yesterday"])] as [(Int, [String])] {
    let controller = QueryController(), node = QueryArrayController(studies)
    node.failsAt = failsAt
    let found = controller.answersOfWindow(node, window(true))
    check(!found.answered && uids(found.studies) == wanted && node.asked.count == failsAt, "query \(failsAt) fails: \(uids(found.studies))")
}
// The second query does not run, or its thread is cancelled: the answer to the first is not counted again.
let refused = QueryController(), first = QueryArrayController(studies)
refused.refusesAt = 2
let kept = refused.answersOfWindow(first, window(true))
check(!kept.answered && uids(kept.studies) == ["none", "yesterday"], "a query that does not run: \(uids(kept.studies))")
onThread {
    let node = QueryArrayController(studies)
    node.cancelsAt = 2
    let found = QueryController.answers(of: node, days: window(true), ask: { node.performQuery(false) })
    check(!found.answered && uids(found.studies) == ["none", "yesterday"], "a cancelled query: \(uids(found.studies))")
}
print(failures == 0 ? "PASS: the last hours are asked by day and joined" : "\(failures) failures")
exit(failures == 0 ? 0 : 1)
'''

with tempfile.TemporaryDirectory(prefix='isix-query-days-') as folder:
    work = Path(folder)
    build_module('IsiXDICOMNetwork', work / 'modules')
    (work / 'Harness.swift').write_text(HARNESS)
    (work / 'main.swift').write_text(DRIVER)
    built = subprocess.run(['xcrun', 'swiftc', '-I', str(work / 'modules'), str(work / 'Harness.swift'), str(work / 'main.swift'),
                            *link_flags('IsiXDICOMNetwork', work / 'modules'), '-o', str(work / 'test')], capture_output=True, text=True)
    if built.returncode:
        print(built.stderr[-5000:])
        print('FAIL: the harness does not compile')
        sys.exit(1)
    run = subprocess.run([str(work / 'test')], capture_output=True, text=True, timeout=60)
    print((run.stdout + run.stderr[-2000:]).strip())
    sys.exit(1 if run.returncode else 0)
