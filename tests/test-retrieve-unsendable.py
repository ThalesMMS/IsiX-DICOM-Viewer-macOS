#!/usr/bin/env python3
"""A retrieve remembers the instances the server declared it cannot send.

A server may answer a C-GET for a file it cannot convert with a failed sub-operation and
no Failed SOP Instance UID List. Each retrieve asked for it again, failed, fetched
the whole study again at STUDY level and warned twice. The instances a C-GET asked
for that neither arrived nor were refused here are recorded, per server, when they
are exactly the failed count; a smart retrieve does not ask for them, does not fall
back to the STUDY level over them and warns only on the attempt that found them. The
query column says how many there are, and Retrieve with Option asks again.
"""
from pathlib import Path
import json
import subprocess
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parent))
import retrieve_inventory_harness  # noqa: E402

root = Path(__file__).resolve().parents[1]

driver = r'''
import Foundation
let directory = CommandLine.arguments[1]
let rows = (1...5).map { ["uid": "1.2.\($0)", "series": $0 <= 3 ? "A" : "B"] }
func begin(_ study: String) -> RetrieveInventory {
    RetrieveInventory.begin(study: study, series: "", endpoint: "PEER@peer:11112", database: directory, instances: rows, confirmed: true)
}

// IMAGE level: 3, 4 and 5 asked, 5 not sent, one failed sub-operation.
let first = begin("10.1")
first.updateImportedUIDs(["1.2.1", "1.2.2"])
precondition(!first.nothingLeftToAsk && first.unsendableUIDs.isEmpty)
first.record(uid: "1.2.3", status: 0); first.record(uid: "1.2.4", status: 0)
first.recordUnsent(requested: ["1.2.3", "1.2.4", "1.2.5"], series: "", status: 0xB000, failed: 1, remaining: 0)
first.updateImportedUIDs(["1.2.1", "1.2.2", "1.2.3", "1.2.4"])
precondition(first.unsendableUIDs == ["1.2.5"] && first.nothingLeftToAsk && !first.isComplete)
precondition(first.needsAttention, "the attempt that found the refusal must say so")
precondition(first.summary.contains("1 missing (1 the server cannot send)"), first.summary)
first.finish()

// The next attempt: nothing to ask, nothing to report.
let second = begin("10.1")
second.updateImportedUIDs(["1.2.1", "1.2.2", "1.2.3", "1.2.4"])
precondition(second.nothingLeftToAsk && !second.needsAttention && second.unsendableUIDs == ["1.2.5"])
second.finish()

// A forced retrieve asks again and reports again.
let forced = begin("10.1")
forced.forgetPeerFailures()
forced.updateImportedUIDs(["1.2.1", "1.2.2", "1.2.3", "1.2.4"])
precondition(!forced.nothingLeftToAsk && forced.unsendableUIDs.isEmpty && forced.needsAttention)
forced.finish()

// Counts that do not match, and sub-operations still remaining, record nothing.
let mismatch = begin("11.1")
mismatch.updateImportedUIDs(["1.2.1", "1.2.2"])
mismatch.record(uid: "1.2.3", status: 0)
mismatch.recordUnsent(requested: ["1.2.3", "1.2.4", "1.2.5"], series: "", status: 0xB000, failed: 1, remaining: 0)
mismatch.recordUnsent(requested: ["1.2.3", "1.2.4", "1.2.5"], series: "", status: 0xB000, failed: 2, remaining: 1)
mismatch.recordUnsent(requested: ["1.2.3", "1.2.4", "1.2.5"], series: "", status: 0, failed: 0, remaining: 0)
// A refusal of the whole request names no instance.
mismatch.recordUnsent(requested: ["1.2.4", "1.2.5"], series: "", status: 0xC000, failed: 2, remaining: 0)
precondition(mismatch.unsendableUIDs.isEmpty && !mismatch.nothingLeftToAsk)
mismatch.finish()

// A store refused here is a failed sub-operation too, and not the peer's refusal.
let refused = begin("12.1")
refused.updateImportedUIDs(["1.2.1", "1.2.2"])
refused.record(uid: "1.2.3", status: 0); refused.record(uid: "1.2.4", status: 0xa700)
refused.recordUnsent(requested: ["1.2.3", "1.2.4", "1.2.5"], series: "", status: 0xB000, failed: 2, remaining: 0)
precondition(refused.unsendableUIDs == ["1.2.5"], "\(refused.unsendableUIDs)")
precondition(!refused.nothingLeftToAsk, "the instance refused here is still to ask for")
refused.finish()

// STUDY level asks for the whole study; SERIES level for the series.
let study = begin("13.1")
study.updateImportedUIDs([])
for i in [1, 2, 3, 4] { study.record(uid: "1.2.\(i)", status: 0) }
study.recordUnsent(requested: [], series: "", status: 0xB000, failed: 1, remaining: 0)
precondition(study.unsendableUIDs == ["1.2.5"])
study.finish()
let series = begin("14.1")
series.updateImportedUIDs([])
series.record(uid: "1.2.4", status: 0)
series.recordUnsent(requested: [], series: "B", status: 0xB000, failed: 1, remaining: 0)
precondition(series.unsendableUIDs == ["1.2.5"] && !series.nothingLeftToAsk)
series.finish()
print(first.path)
'''

column = r'''
import Foundation
let value = LocalCompleteness(localCount: 125, remoteCount: 126)
precondition(value.text == "99% (125/126)")
value.unsendableCount = 1
precondition(value.text == "99% (125/126) · 1 not sendable", value.text)
precondition(value.sortValue < 1 && !value.isComplete)
'''

with tempfile.TemporaryDirectory(prefix='horos-unsendable-') as directory:
    p = Path(directory)
    (p/'main.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', *retrieve_inventory_harness.swiftc_arguments(p/'harness'), str(p/'main.swift'),
                    '-o', str(p/'inventory')], check=True)
    run = subprocess.run([str(p/'inventory'), directory], check=True, capture_output=True, text=True, timeout=20)
    manifest = json.loads(Path(run.stdout.strip()).read_text())
    assert manifest['peerFailed'] == [], 'a forced retrieve kept the refusals it asked again for'
    column_dir = p/'column'
    column_dir.mkdir()
    (column_dir/'main.swift').write_text(column)
    subprocess.run(['xcrun', 'swiftc', str(root/'Horos/Sources/LocalCompleteness.swift'), str(column_dir/'main.swift'),
                    '-o', str(column_dir/'column')], check=True)
    subprocess.run([str(column_dir/'column')], check=True)
print('PASS: refusals are recorded from the failed count, remembered per server, not reported twice, shown in the column and forgotten on a forced retrieve')

sys.path.insert(0, str(root / 'tests'))
from sources import class_text  # noqa: E402
# The query node is Swift; C-MOVE and C-GET share one IMAGE level loop.
node = class_text('DCMTKQueryNode')


def method(signature):
    text = node[node.index(signature):]
    return text[:text.index('\n    }\n')]


get = method('private func getSCU(')
move = method('private func moveSCU(')
assert 'inventory.recordUnsent(requested: instances, series: requested.series, status: status' in get, \
    'a C-GET does not record what it did not receive'
assert get.index('inventory?.record(operation: "C-GET"') < get.index('inventory.recordUnsent(')
assert 'recordUnsent' not in move, 'C-MOVE stores may arrive in another process: nothing to infer'
begin = method('func beginRetrieveInventory(forCGET')
assert 'if noSmartMode { currentRetrieveInventory()?.forgetPeerFailures() }' in begin
move_flow = method('private func askImageLevel(') + method('private func retrieveDIMSE(')
assert '(inventory?.isComplete == true || inventory?.nothingLeftToAsk == true)' in move_flow, \
    'a retrieve still asks when only unsendable instances are missing'
assert move_flow.count('!unsendableUIDs.contains(uid)') == 1 and 'if get {' in move_flow \
    and 'imageLevelRequests(leavingOut: unsendableUIDs.union(localObjectUIDs))' in move_flow, \
    'IMAGE level still asks for unsendable instances'
assert move_flow.count('!RetrieveThreadGroup.anyCancelled(threads) || currentRetrieveInventory()?.nothingLeftToAsk == true') == 1, \
    'an IMAGE level refusal of only unsendable instances still falls back to the STUDY level'
# The series asked after the one that failed are what leaves nothing to ask: the
# worker of the IMAGE level cancels its own thread to report the failure, and a
# request asked on a cancelled thread is given up before the node answers it.
# Which requests follow a failure is the rule of ImageLevelRetrievePass in
# IsiXDICOMNetwork, tested there; here, that the worker asks it after each
# request and reports once, after its loop.
worker = move_flow[move_flow.index('ActivityThread.startUnlisted(name: "IMAGE level retrieve")'):
                   move_flow.index('RetrieveThreadGroup.wait(for: threads')]
loop = worker[worker.index('for (request, report) in zip(requests, reports) {'):worker.index('if pass.failed {')]
assert 'var pass = ImageLevelRetrievePass()' in worker and 'if !pass.asksNext { break }' in loop, \
    'the worker of the IMAGE level does not ask its pass whether the next series is asked'
assert loop.index('let answeredBefore = currentRetrieveInventory()?.answeredOperationCount') < loop.index('setupNetwork(') \
    and 'ImageLevelRetrievePass.Answer(succeeded: succeeded, answered: answered)' in loop, \
    'a request the node answered with a failure is not told from one no association carried'
assert 'Thread.current.cancel()' not in loop and worker.count('Thread.current.cancel()') == 1, \
    'the worker of the IMAGE level cancels its thread before its last request: the following series are given up'
import sys
sys.path.insert(0, str(root / 'tests'))
from sources import class_text  # noqa: E402
query = class_text('QueryController')
retrieve = query[query.index('func retrieve(_ sender: Any?, onlyIfNotAvailable: Bool, forViewing: Bool, items: [Any]!, showGUI: Bool) {'):]
retrieve = retrieve[:retrieve.index('\n    }\n')]
assert 'modifierFlags.contains(.option)' in retrieve and 'node?.noSmartMode = retryEverything' in retrieve, \
    'Retrieve with Option does not ask for everything again'
assert 'value.unsendableCount = inventory.unsendableUIDs.count' in query
print('PASS: C-GET records refusals, the move skips them, and Retrieve with Option asks again')
