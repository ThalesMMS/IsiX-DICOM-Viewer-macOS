#!/usr/bin/env python3
"""A DICOMweb retrieve lists the node's instances beside its transfer.

The inventory of such a retrieve begins empty, its listing "in progress", and
receives the listing when it ends: confirmed, failed or cancelled. Modelled on
RetrieveInventory itself:
- while the listing runs, nothing is complete and the summary says so;
- a confirmed listing keeps what the attempt received and names, by series,
  only what neither arrived nor is in the index, leaving out what the peer
  declared it cannot send;
- a failed or cancelled listing leaves completeness unknown and names nothing,
  whatever arrived or the peer counted;
- when QIDO stops early, browsing keeps its results but importing every UID
  listed still leaves a cut WADO request to resume.

And in the sources: the move does not list a DICOMweb study before its
transfer; retrieveDICOMweb starts the listing thread first, asks for the whole
study or series at once when nothing of it is local, otherwise for each listed
series' missing instances as their listing ends, falls back to everything when
the listing fails, and asks for what a confirmed listing names that did not
arrive; a DICOMweb node lists the instances of several series in parallel, a
few at a time, while a DIMSE peer keeps one series after the other; the
listing asks only for the SOP Instance and Class UIDs; WADO-URI asks for the
instances the operation has just listed instead of listing the study again.
"""
import subprocess
import sys
import tempfile
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import retrieve_inventory_harness  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


# Exercise the query node's decision after reading the records. The UI and
# thread status below stand in for the app's, with the notice suppressed.
query = (root / 'Horos/Sources/DCMTKQueryNode+Query.swift').read_text()
start = query.index('        if records != nil, error == nil, let warning,')
decision = query[start:query.index('\n    }', start)]
driver = r'''
import Foundation
import CoreData
let directory=CommandLine.arguments[1]
func check(_ ok:Bool,_ what:String){ if !ok { print("FAIL: "+what); exit(1) } }
extension Thread {
    var status: String { get { "" } set {} }
}
enum Query {
    static func postNotice(_ title: String, _ message: String) { fatalError("unexpected notice") }
    static func succeeded(records: [[String: String]]?, error: NSError? = nil, warning: NSString?, listsForRetrieve: Bool) -> Bool {
        let showErrorMessageValue = false
''' + decision + r'''
    }
}
let page = (1...100).map { ["uid": "1.10.\($0)", "series": "1.10"] }
let stopped: NSString = "QIDO repeated a page"
check(Query.succeeded(records: page, warning: stopped, listsForRetrieve: false), "the partial page is still browsable")
check(Query.succeeded(records: page, warning: nil, listsForRetrieve: true), "a complete page is usable as an inventory")
let confirmed = Query.succeeded(records: page, warning: stopped, listsForRetrieve: true)
let cut = RetrieveInventory.begin(study: "1.11", series: "", endpoint: "node", database: directory, instances: [], confirmed: false)
let uids = page.compactMap { $0["uid"] }
for uid in uids { cut.record(uid: uid, status: 0) }
cut.confirm(instances: page, confirmed: confirmed, reported: 0, seriesReported: [:], discovery: confirmed ? "confirmed" : "failed")
cut.updateImportedUIDs(uids)
check(!cut.isComplete && cut.needsAttention, "all 100 listed instances arrived, but the listing stopped early")
let queue = DICOMwebRetrieveQueue(limit: 1)
let request = DICOMwebRetrieveRequest(path: "studies/1.11")
let failure = DICOMwebRequestFailure(kind: .network, code: -1005, objectsHandedOver: 100, underlying: URLError(.networkConnectionLost))
if let action = queue.recovery(of: request, failure: failure) { queue.apply(action, to: request, failure: failure) }
let retry = confirmed ? [] : queue.takeInterrupted()
check(retry.map(\.path) == [request.path], "the interrupted study must be resumed whole")
cut.finish()
let m=RetrieveInventory.begin(study:"1.1",series:"",endpoint:"node",database:directory,instances:[],confirmed:false,reported:5,seriesReported:[:])
m.markDiscovery("in progress")
check(!m.inventoryConfirmed && !m.isComplete && m.discoveryState=="in progress","the listing runs")
check(m.summary.contains("still in progress") && m.summary.contains("cannot be established"),"summary while listing: "+m.summary)
check(m.unreceivedSeries.isEmpty,"nothing named before the listing ends")
m.updateImportedUIDs([])
for uid in ["1.2.1","1.2.2","1.2.3"] { m.record(uid:uid,status:0) }
let listed=[["uid":"1.2.1","series":"A"],["uid":"1.2.2","series":"A"],["uid":"1.2.3","series":"A"],
            ["uid":"1.2.4","series":"B","sopClass":"1.2.840.10008.5.1.4.1.1.2"],["uid":"1.2.5","series":"B"],["uid":"1.2.6","series":"B"]]
m.confirm(instances:listed,confirmed:true,reported:6,seriesReported:["A":3,"B":3],discovery:"confirmed")
check(m.inventoryConfirmed && m.discoveryState=="confirmed" && m.expectedCount==6 && m.expectedInstances["1.2.4"]=="B","confirmed listing")
check(m.unreceivedSeries==["B":["1.2.4","1.2.5","1.2.6"]],"what did not arrive, by series: \(m.unreceivedSeries)")
m.updateImportedUIDs(["1.2.1","1.2.2","1.2.3","1.2.4"])
m.recordPeerFailedUID("1.2.6")
check(m.unreceivedSeries==["B":["1.2.5"]],"imported and unsendable left out: \(m.unreceivedSeries)")
check(!m.isComplete,"two missing")
m.updateImportedUIDs(["1.2.1","1.2.2","1.2.3","1.2.4","1.2.5","1.2.6"])
check(m.isComplete && m.unreceivedSeries.isEmpty,"complete by UIDs")
m.finish()
for state in ["failed","cancelled"] {
 let f=RetrieveInventory.begin(study:"2.\(state)",series:"",endpoint:"node",database:directory,instances:[],confirmed:false,reported:4,seriesReported:[:])
 f.markDiscovery("in progress")
 f.record(uid:"2.1",status:0)
 f.confirm(instances:[["uid":"2.1","series":"S"]],confirmed:false,reported:4,seriesReported:[:],discovery:state)
 check(!f.inventoryConfirmed && !f.isComplete && f.unreceivedSeries.isEmpty && f.discoveryState==state,state+": unknown completeness")
 check(f.summary.contains(state=="failed" ? "listing of the server's instances failed" : "was cancelled"),state+" summary: "+f.summary)
 f.finish()
}
print("PASS: inventory in progress, confirmed after the transfer started, unreceived by series, failed and cancelled listings")
'''

with tempfile.TemporaryDirectory(prefix='horos-inventory-overlap-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(driver)
    (p / 'db').mkdir()
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', *retrieve_inventory_harness.swiftc_arguments(p / 'harness'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    run = subprocess.run([str(p / 'test'), str(p / 'db')], capture_output=True, text=True, timeout=60)
    print((run.stdout + run.stderr).strip())
    check(run.returncode == 0, 'the inventory model check failed')

# The node is Swift, split by responsibility into DCMTKQueryNode+*.swift.
sys.path.insert(0, str(root / 'tests'))
from sources import class_text  # noqa: E402
node = class_text('DCMTKQueryNode')


def block(name):
    start = node.index(name)
    return node[start:node.index('\n    }\n', start)]


move = block('func move(_ dictionary: [AnyHashable: Any]!, retrieveMode: Int32)')
check('if localRetrieve && !dicomweb { beginRetrieveInventory(forCGET: get) }' in move,
      'the move does not list a DICOMweb study before its transfer')
retrieve = block('func retrieveDICOMweb() -> Bool')
# ActivityThread.startUnlisted starts the listing's thread as it makes it.
check(retrieve.index('let listing = ActivityThread.startUnlisted(name: "DICOMweb listing")') < retrieve.index('if whole && !perSeries { session.enqueue(base) }'),
      'the listing starts before the transfer')
check('let whole = localUIDs.isEmpty' in retrieve, 'nothing local: the whole study or series at once')
check('inventory.markDiscovery("in progress")' in retrieve, 'the inventory is in progress during the transfer')
loop = retrieve[retrieve.index('while true {'):retrieve.index('while !listing.isFinished')]
check('collector.drainChildren()' in loop and
      'session.enqueue(DICOMwebRetrieveRequest.path(study: study, series: seriesUID, instance: uid), uid: uid, series: seriesUID)' in loop,
      'each listed series asks for its missing instances while the listing goes on')
requests = (root / 'Modules/IsiXDICOMNetwork/Sources/DICOMwebRetrieveQueue.swift').read_text()
check('path += "/instances/\\(instance)"' in requests, 'an instance is asked for under its series')
after = retrieve[retrieve.index('while !listing.isFinished'):]
check(after.index('inventory.confirm(instances: instances') < after.index('inventory.unreceivedSeries'),
      'the listing is given to the inventory before the second pass')
check('if !succeeded && !whole && plan?.allowsWholeStudy != false {\n                session.enqueue(base)' in after,
      'a failed listing falls back to everything the rules allow')
check('if reason == nil && incomplete && !listed' in move, 'an unconfirmed inventory also ends the log as incomplete')
check('thread.isCancelled ? "cancelled" : succeeded ? "confirmed" : "failed"' in after, 'the listing states')
hierarchy = block('func queryImagesHierarchically(forStudy studyInstanceUID: String?) -> Bool')
check('DICOMwebSources.isDICOMwebServer(extraParameters()) && seriesInstanceUIDs.count > 1' in hierarchy and
      'queryDICOMwebImages(ofSeries:' in hierarchy and 'for seriesInstanceUID in seriesInstanceUIDs {' in hierarchy,
      'parallel listing for DICOMweb only; DIMSE keeps the series loop')
parallel = block('func queryDICOMwebImages(ofSeries seriesInstanceUIDs: [String], study studyInstanceUID: String) -> Bool')
check('collector.listsForRetrieve = true' in retrieve and 'subQuery.listsForRetrieve = listsForRetrieve' in hierarchy
      and 'listing.listsForRetrieve = listsForRetrieve' in parallel,
      'direct, sequential and parallel QIDO listings require every page')
check('min(4, seriesInstanceUIDs.count)' in parallel and 'workers.forEach { $0.cancel() }' in parallel,
      'at most four listings at once, cancelled with the thread')
check('QueryIdentifiers.instanceListing(series: seriesInstanceUID,' in parallel and 'instanceNumbers: false' not in parallel,
      'the parallel listing does not ask for the instance listing')
identifiers = (root / 'Modules/IsiXDICOMNetwork/Sources/QueryIdentifier.swift').read_text()
listing = identifiers[identifiers.index('public static func instanceListing('):]
listing = listing[:listing.index('return identifier')]
asked = [line.split('requestReturn(.')[1].split(')')[0] for line in listing.splitlines() if 'requestReturn(' in line]
check(asked == ['sopInstanceUID', 'sopClassUID', 'instanceNumber'],
      f'the listing asks only for the instance and class UIDs and the Instance Number: {asked}')
wado = block('func wadoRetrieve(study: DCMTKQueryNode?, listing: [String: String]?)')
at = wado.index('if let listing, !listing.isEmpty {')
reuse = wado[at:wado.index('            return\n        }\n', at)]
check('downloader.WADODownload(urlToDownload)' in reuse, 'the listing is not what WADO-URI asks for')
check('wadoCFind' not in reuse and 'query(withValues' not in reuse, 'WADO-URI uses the listing without listing again')
check('inventory?.inventoryConfirmed == true ? inventory?.expectedInstances : nil' in move,
      'only a confirmed listing of this operation is reused')

for failure in failures:
    print('FAIL:', failure)
sys.exit(1 if failures else 0)
