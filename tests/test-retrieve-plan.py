#!/usr/bin/env python3
"""A retrieve asks for its series in a planned order, the operator's first.

RetrievePlan, compiled alone:
- as listed keeps the node's order; by series number orders by number, then
  UID; fewest instances first orders by the node's instance count, an
  estimate (a multiframe instance counts as one), then number, then UID;
- a series without a number or count goes after those that have one, and
  equal keys give the same order on every run, whatever the listing order;
- a series given priority goes first among what has not started, a new
  priority replaces it, and every series stays in the plan;
- URLs are deduplicated keeping the first of each in order, and ordered by
  the plan stably, a request of no series before the others;
- a running plan is found by node and study, and no longer once it has ended;
- a stored order outside the known ones reads as "as listed".

The members of the query window that give a series to a running retrieve and
end its viewing, compiled as they are with RetrieveViewing: a retrieve that no
window asked for ends the viewing of each series given to it, once what it
received was judged, and nothing stays kept; while another retrieve of the
study goes on, it does not.

And in the sources: DICOMweb asks for the study in one request when the order
is the node's own and for each series in the plan's order otherwise, and its
request pool starts the first pending request of the plan's order; WADO-URI
keeps its list's order when deduplicating and reorders what has not started
when a priority arrives; the query window gives a series of a study being
retrieved to that retrieve instead of a second one; the viewer's frame order
is not touched; both node editors offer the order, localized in every catalog.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


driver = r'''
import Foundation
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); exit(1) } }
func plan(_ order: RetrieveOrder, _ series: [(String, Int?, Int?)]) -> RetrievePlan {
    let plan = RetrievePlan(order: order)
    for (uid, number, count) in series { plan.add(series: uid, number: number.map { NSNumber(value: $0) }, instances: count.map { NSNumber(value: $0) }) }
    return plan
}
// Series: (UID, number, instance count). "1.4" is one multiframe instance of
// 300 frames: its count is 1, an estimate, not its size.
let listed: [(String, Int?, Int?)] = [("1.3", 3, 12), ("1.1", 1, 12), ("1.4", 4, 1), ("1.2", 2, nil), ("1.5", nil, 2), ("1.0", nil, nil)]
check(plan(.asListed, listed).orderedSeries == ["1.3", "1.1", "1.4", "1.2", "1.5", "1.0"], "as listed")
check(plan(.seriesNumber, listed).orderedSeries == ["1.1", "1.2", "1.3", "1.4", "1.0", "1.5"], "by number: \(plan(.seriesNumber, listed).orderedSeries)")
check(plan(.fewestInstances, listed).orderedSeries == ["1.4", "1.5", "1.1", "1.3", "1.2", "1.0"], "fewest: \(plan(.fewestInstances, listed).orderedSeries)")
check(plan(.fewestInstances, listed).isEstimate && !plan(.seriesNumber, listed).isEstimate, "fewest instances is an estimate")
// Equal keys: the same order whatever the listing order.
let ties: [(String, Int?, Int?)] = [("2.9", 1, 5), ("2.1", 1, 5), ("2.5", nil, 5)]
for order in [RetrieveOrder.seriesNumber, .fewestInstances] {
    check(plan(order, ties).orderedSeries == plan(order, ties.reversed()).orderedSeries, "stable tie-break \(order)")
}
check(plan(.fewestInstances, ties).orderedSeries == ["2.1", "2.9", "2.5"], "ties by number then UID")
// Priority: first among the rest, replaced by a new one, nothing dropped.
let p = plan(.fewestInstances, listed)
let before = p.revision
p.prioritize(series: "1.3")
check(p.orderedSeries.first == "1.3" && p.revision != before && Set(p.orderedSeries) == Set(listed.map { $0.0 }), "the chosen series first, all kept")
p.prioritize(series: "1.0")
check(p.orderedSeries == ["1.0", "1.4", "1.5", "1.1", "1.3", "1.2"], "a new choice: \(p.orderedSeries)")
check(p.rank(of: "1.0") == 0 && p.rank(of: "9.9") == listed.count, "ranks")
p.add(series: "1.0", number: 9, instances: 9)
check(p.orderedSeries.count == listed.count, "a series added twice is one")
// URLs: unique in order, then the plan's order, stable within a series.
func url(_ series: String, _ object: String) -> URL { URL(string: "http://h/wado?requestType=WADO&studyUID=9&seriesUID=\(series)&objectUID=\(object)")! }
let urls = [url("1.1", "a"), url("1.4", "b"), url("1.1", "a"), url("1.1", "c"), url("1.5", "d"), URL(string: "http://h/other")!]
let unique = RetrievePlan.unique(urls)
check(unique == [url("1.1", "a"), url("1.4", "b"), url("1.1", "c"), url("1.5", "d"), URL(string: "http://h/other")!], "unique keeps the first, in order")
let q = plan(.fewestInstances, listed)
check(q.order(urls: unique) == [URL(string: "http://h/other")!, url("1.4", "b"), url("1.5", "d"), url("1.1", "a"), url("1.1", "c")], "the plan's order, stable")
q.prioritize(series: "1.1")
check(q.order(urls: unique).dropFirst().first == url("1.1", "a"), "a priority reorders what has not started")
// A running retrieve is found by node and study until it ends.
check(!RetrievePlan.prioritize(series: "1.1", study: "9", endpoint: "node"), "nothing running")
q.begin(endpoint: "node", study: "9")
check(RetrievePlan.prioritize(series: "1.5", study: "9", endpoint: "node") && q.prioritySeries == "1.5", "the running retrieve takes the choice")
check(!RetrievePlan.prioritize(series: "1.5", study: "9", endpoint: "other"), "another node's retrieve is apart")
q.end(endpoint: "node", study: "9")
check(!RetrievePlan.prioritize(series: "1.5", study: "9", endpoint: "node"), "ended")
check(RetrievePlan.order(forStoredValue: nil) == .asListed && RetrievePlan.order(forStoredValue: NSNumber(value: 7)) == .asListed &&
      RetrievePlan.order(forStoredValue: "2") == .fewestInstances, "stored values")
check(!RetrievePlan(order: .asListed).controlsSeries && RetrievePlan(order: .seriesNumber).controlsSeries, "only a planned order controls the series")
// What the series count, as the total of a retrieve: once listed, of the
// series asked for, and only when each of them has a count.
let counting = plan(.asListed, [("3.1", 1, 40), ("3.2", 2, 25), ("3.3", 3, 7)])
check(counting.countedInstances == 0, "a count before the series are listed")
counting.markSeriesListed()
check(counting.countedInstances == 72, "counted \(counting.countedInstances), not 72")
let ruled = RetrievePlan(order: .asListed)
ruled.exclude(matching: ["scout"])
ruled.add(series: "4.1", number: 1, instances: 3, description: "Scout")
ruled.add(series: "4.2", number: 2, instances: 50, description: "Axial")
ruled.markSeriesListed()
check(ruled.countedInstances == 50, "the series a rule leaves out are counted")
let partial = plan(.asListed, [("5.1", 1, 40), ("5.2", 2, nil)])
partial.markSeriesListed()
check(partial.countedInstances == 0, "a total from series that do not all count")
print("PASS: orders, estimate, missing keys, stable ties, priority, all series kept, ordered dedup, running retrieves, counted instances")
'''

with tempfile.TemporaryDirectory(prefix='horos-retrieve-plan-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(root / 'Horos/Sources/RetrievePlan.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True, timeout=300)
    run = subprocess.run([str(p / 'test')], capture_output=True, text=True, timeout=60)
    print((run.stdout + run.stderr).strip())
    check(run.returncode == 0, 'the plan check failed')

# A series opened during a retrieve that does not go through the window (PACS
# On-Demand, XML-RPC, the web portal).
window = (root / 'Horos/Sources/QueryController+Retrieve.swift').read_text(encoding='utf-8')


def member(signature):
    """A member from its signature to the brace that closes it."""
    start = window.rindex('\n', 0, window.index(signature)) + 1
    depth = 0
    for end in range(window.index('{', start), len(window)):
        depth += {'{': 1, '}': -1}.get(window[end], 0)
        if depth == 0:
            return window[start:end + 1]
    raise ValueError(signature)


taken = '    private nonisolated static let seriesTakenByRunningRetrieve = SeriesTakenByRunningRetrieve()'
check(taken in window, 'the series given to a running retrieve are kept elsewhere')
members = '\n\n'.join([taken] + [member(signature) for signature in (
    'private final class SeriesTakenByRunningRetrieve:', 'nonisolated static func runningRetrieveKey(',
    'nonisolated static func giveSeriesToRunningRetrieve(', 'nonisolated static func seriesTakenByRetrieve(',
    'private nonisolated static func seriesTakenByEndedRetrieve(', 'nonisolated func studyTransferDidFinish(', 'nonisolated static func viewingStudyUID(', 'nonisolated static func viewingSeriesUID(')])
viewing_driver = r'''
import Foundation
class DCMTKQueryNode: NSObject {
    let ownUID: String
    init(_ uid: String) { ownUID = uid }
    @objc func uid() -> String? { ownUID }
    func inventoryEndpoint() -> String { "node" }
}
final class DCMTKStudyQueryNode: DCMTKQueryNode {}
final class DCMTKSeriesQueryNode: DCMTKQueryNode { func studyInstanceUID() -> String? { "9" } }
final class QueryController: NSObject {
MEMBERS
    static func progressiveRetrieveViewingEnabled() -> Bool { true }
    static var kept: Int { seriesTakenByRunningRetrieve.series.values.reduce(0) { $0 + $1.count } }
    /// The viewings ended, with every image of theirs here.
    var settled: [String] = []
    func settleRetrieveViewing(forItems items: [Any]!, cancelled: Bool) {
        for case let node as DCMTKQueryNode in items {
            settled.append(node.ownUID + (cancelled ? " cancelled" : ""))
            RetrieveViewing.shared.transferEnded(studyUID: Self.viewingStudyUID(node), seriesUID: Self.viewingSeriesUID(node), cancelled: cancelled,
                                                 received: 4, expected: 4, failed: 0, inventoryConfirmed: true, localCount: 4, at: 2)
        }
    }
}
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); exit(1) } }
let series = DCMTKSeriesQueryNode("9.1"), viewing = RetrieveViewing.shared
let windows = [QueryController(), QueryController()]
for window in windows {
    NotificationCenter.default.addObserver(window, selector: #selector(QueryController.studyTransferDidFinish(_:)),
                                           name: RetrieveViewing.studyTransferDidFinishNotification, object: nil)
}
/// What the query node tells once a retrieve of the study was judged.
func ends(settles: Bool = false, cancelled: Bool = false) {
    viewing.transferFinished(studyUID: "9", seriesUID: "", settles: settles, resumes: false, cancelled: cancelled, expected: 40, failed: 0,
                             inventoryConfirmed: true, localCount: 40, at: 2)
}
func settled() -> [String] { windows.flatMap(\.settled) }
func open() {
    viewing.begin(studyUID: "9", seriesUID: "9.1", at: 0)
    check(QueryController.giveSeriesToRunningRetrieve(series), "the running retrieve does not take the series")
    viewing.viewerOpened(studyUID: "9", seriesUID: "9.1", localCount: 1, at: 1)
}
let onDemand = RetrievePlan(order: .asListed)
onDemand.begin(endpoint: "node", study: "9")
open()
// The plan ends before what arrived is in the index: the state is not read yet.
onDemand.end(endpoint: "node", study: "9")
ends(settles: true)
check(viewing.state(studyUID: "9", seriesUID: "9.1")?.phase == .receiving && settled().isEmpty, "ended before the retrieve was judged, or by one of the window")
ends()
check(settled() == ["9.1"] && viewing.state(studyUID: "9", seriesUID: "9.1")?.phase == .complete, "still in transfer after the retrieve: \(settled())")
check(QueryController.kept == 0, "a series stays kept after the retrieve")
ends()
check(settled() == ["9.1"], "a retrieve that took nothing ends a viewing: \(settled())")
// Another retrieve of the study that began meanwhile brings the series.
viewing.forgetAll()
onDemand.begin(endpoint: "node", study: "9")
open()
ends()
check(settled() == ["9.1"] && QueryController.kept == 1, "ended while the retrieve that took it goes on: \(settled())")
onDemand.end(endpoint: "node", study: "9")
let stopped = Thread { Thread.current.cancel(); ends(cancelled: true) }
stopped.start()
while !stopped.isFinished { usleep(1000) }
check(settled() == ["9.1", "9.1 cancelled"] && viewing.state(studyUID: "9", seriesUID: "9.1")?.phase == .interrupted, "stopped: \(settled())")
print("PASS: a retrieve that no window asked for ends the viewing of what was given to it")
'''
with tempfile.TemporaryDirectory(prefix='horos-retrieve-plan-window-') as tmp:
    p = Path(tmp)
    # Its @objc name is on the line above the member.
    (p / 'main.swift').write_text(viewing_driver.replace('MEMBERS', members.replace(
        '    nonisolated func studyTransferDidFinish(', '    @objc nonisolated func studyTransferDidFinish(')))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(root / 'Horos/Sources/RetrievePlan.swift'),
                            str(root / 'Horos/Sources/RetrieveViewing.swift'), str(p / 'main.swift'), '-o', str(p / 'test')],
                           capture_output=True, text=True, timeout=300)
    if built.returncode:
        check(False, 'the window probe does not compile: ' + built.stderr[-3000:])
    else:
        run = subprocess.run([str(p / 'test')], capture_output=True, text=True, timeout=60)
        print((run.stdout + run.stderr).strip())
        check(run.returncode == 0, 'the viewing of a series given to a retrieve check failed')

# The query node is Swift, split by responsibility into DCMTKQueryNode+*.swift;
# the DICOMweb requests run on DICOMwebRetrieveSession, in +DICOMweb.
sys.path.insert(0, str(root / 'tests'))
from sources import class_text  # noqa: E402
node = class_text('DCMTKQueryNode')


def block(name):
    start = node.index(name)
    return node[start:node.index('\n    }\n', start)]


check('selector: #selector(studyTransferDidFinish(_:)), name: RetrieveViewing.studyTransferDidFinishNotification' in
      (root / 'Horos/Sources/QueryController.swift').read_text(encoding='utf-8'), 'the window does not hear that a retrieve from elsewhere ended')
retrieve = block('func retrieveDICOMweb() -> Bool')
check('let perSeries = whole && plan?.controlsSeries == true' in retrieve and 'if whole && !perSeries { session.enqueue(base) }' in retrieve,
      'one request for the study unless the order is planned')
check('for seriesUID in ordered {\n                        session.enqueue(DICOMwebRetrieveRequest.path(study: study, series: seriesUID), series: seriesUID,' in retrieve,
      'each series in one multipart request, in the plan order')
check('if plan.wholeStudySuffices || (ordered.isEmpty && !plan.excludesEverything) {\n                    session.enqueue(base)' in retrieve,
      'no series listed: the whole study')
# The requests' order and what an object must be are the module's queue,
# which the session gives the plan's series order.
queue = (root / 'Modules/IsiXDICOMNetwork/Sources/DICOMwebRetrieveQueue.swift').read_text()
check('queue = DICOMwebRetrieveQueue(limit: limit, orderedSeries: { [plan] in plan?.orderedSeries })' in node
      and 'if pending.count > 1, let ordered = orderedSeries {' in queue and 'if rank < best { best = rank; index = position }' in queue,
      'the pool starts the first pending request of the plan')
check('(request.series == nil || actualSeries == request.series)' in queue and 'DICOMwebRetrieveQueue.belongs(' in node,
      'a series request accepts only its series')
check(retrieve.index('plan?.begin(endpoint: endpoint, study: study)') < retrieve.index('let listing = ActivityThread.startUnlisted(name: "DICOMweb listing")') and
      'plan?.end(endpoint: endpoint, study: study)' in retrieve, 'the plan runs for the retrieve')
hierarchy = block('func queryImagesHierarchically(forStudy studyInstanceUID: String?) -> Bool')
identifiers = (root / 'Modules/IsiXDICOMNetwork/Sources/QueryIdentifier.swift').read_text()
listing = identifiers[identifiers.index('public static func seriesListing('):]
listing = listing[:listing.index('return identifier')]
check('.seriesNumber' in listing and 'QueryIdentifiers.seriesListing(study: studyInstanceUID)' in hierarchy and
      'plan.add(series: uid, number: seriesNumbersStorage?[uid] as? NSNumber,\n                             instances: seriesInstanceCountsStorage?[uid] as? NSNumber' in hierarchy,
      'the series listing gives the plan numbers and counts, before any pixel')
check('retrievePlan?.markSeriesListed()' in hierarchy
      and 'retrievePlan?.markSeriesListed(partial: !confirmed && !seriesInstanceUIDs.isEmpty)' in hierarchy,
      'the plan learns the listing ended and which answers were partial')
wado = block('func wadoRetrieve(study: DCMTKQueryNode?, listing: [String: String]?)')
check(wado.count('downloader.retrievePlan = plan') == 2 and wado.count('plan.order(urls: urlToDownload)') == 2,
      'WADO-URI study retrieves follow the plan')
download = (root / 'Horos/Sources/WADODownload.swift').read_text()
check('NSSet(array:' not in download and download.count('RetrievePlan.unique(') == 2, 'deduplicated in order')
check('if let plan = self.retrievePlan, plan.revision != revision {' in download and 'remaining = plan.order(urls: remaining)' in download,
      'a priority reorders what has not started')
query = (root / 'Horos/Sources/QueryController+Retrieve.swift').read_text(encoding='utf-8')
check('if destination == nil && !retryEverything && QueryController.giveSeriesToRunningRetrieve(item) {' in query and
      'unstarted.removeObjects(in: takenItems)' in query and 'QueryController.seriesTakenByRetrieve(of: item)' in query,
      'a series of a running retrieve goes first in it, and its viewing ends with it')
viewer = ''.join((root / 'Horos/Sources' / name).read_text(errors='ignore') for name in
                 ('ViewerController+RetrieveAndView.swift', 'RetrieveViewing.swift'))
check('RetrievePlan' not in viewer, 'the viewer frame order is not the network order')
pane = (root / 'Preference Panes/OSILocationsPreferencePane/OSILocationsPreferencePanePref.swift').read_text()
check('key: "WADOSeriesOrder"' in pane and 'forKey: RetrievePlan.wadoKey as NSString' in pane, 'the WADO sheet edits and saves the order')
editor = (root / 'Horos/Sources/DICOMwebNodeEditor.swift').read_text()
check('cell.addItems(withTitles: RetrievePlan.orderTitles)' in editor and 'node.seriesOrder = index' in editor, 'the DICOMweb table edits the order')
# The stored form is the module's record.
dicomweb_node = (root / 'Horos/Sources/DICOMwebNode.swift').read_text() + (root / 'Modules/IsiXDICOMNetwork/Sources/DICOMwebNodeRecord.swift').read_text()
check('node[Key.seriesOrder] = .integer(seriesOrder)' in dicomweb_node, 'a DICOMweb node keeps its order')
keys = ['Series Order', 'Series Order:', 'As Listed', 'Series Number', 'Fewest Instances First (estimate)']
for catalog in sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    data = catalog.read_bytes()
    text = data.decode('utf-16') if data[:2] in (b'\xff\xfe', b'\xfe\xff') else data.decode('utf-8')
    missing = [key for key in keys if f'"{key}" =' not in text]
    check(not missing and "The order this node's series are asked for in." in text, f'{catalog.parent.name}: {missing}')

for failure in failures:
    print('FAIL:', failure)
sys.exit(1 if failures else 0)
