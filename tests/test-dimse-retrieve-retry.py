#!/usr/bin/env python3
"""Bounded IMAGE-level recovery uses only confirmed missing identities.

A local DIMSE retrieve (C-MOVE or C-GET) whose listing was confirmed asks again,
in at most two IMAGE-level rounds, for the instances that did not arrive; a
DICOMweb or WADO retrieve and a cancelled one are not retried. The source
checks name where the application does it, and the compiled driver runs the
inventory's rules for the rounds.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
import sys
sys.path.insert(0, str(ROOT / 'tests'))
from sources import class_text  # noqa: E402
import retrieve_inventory_harness  # noqa: E402
node = class_text('DCMTKQueryNode')
recovery = node[node.index('private func retryMissingDIMSEInstances('):node.index('// MARK: Series left out by a rule')]
assert 'Thread.isMainThread' in recovery
assert 'waitForReceivedImports(refreshing:' in recovery
assert 'retrySeries(afterRound: round' in recovery and 'for round in 0..<2' in recovery
assert 'QueryIdentifiers.retrieve(instances: uids, series: seriesUID, study: inventoryStudyUID)' in recovery
# A list of UIDs too long for one request goes in several, here and at the IMAGE level.
assert 'for uids in QueryIdentifiers.requestLists(of: missing) {' in recovery
image_level = node[node.index('private func askImageLevel('):node.index('private func retrieveDIMSE(')]
assert image_level.index('QueryIdentifiers.requestLists(of: part.instances)') < image_level.index('let requests = wanted.map {') \
    < image_level.index('RetrievePartProgress.parts(here: here, asked: wanted.map')
identifiers = (ROOT / 'Modules/IsiXDICOMNetwork/Sources/QueryIdentifier.swift').read_text()
instances = identifiers[identifiers.index('public static func retrieve(instances'):]
instances = instances[:instances.index('return identifier')]
assert '.studyInstanceUID' in instances and '.seriesInstanceUID' in instances and '.sopInstanceUID' in instances
assert 'get ? .getStudyRoot : .moveStudyRoot' in recovery
assert 'if Thread.current.isCancelled { return }' in recovery
# A series the node answered with a failure leaves the following ones asked;
# only a request no association carried ends the recovery.
assert 'identifier: request, destination: destination) { return }' not in recovery
assert 'var pass = ImageLevelRetrievePass()' in recovery and 'if !pass.asksNext { return }' in recovery
assert 'ImageLevelRetrievePass.Answer(succeeded: succeeded, answered: inventory.answeredOperationCount > answeredBefore)' in recovery
assert recovery.index('var pass = ImageLevelRetrievePass()') < recovery.index('for seriesUID in series.keys.sorted() {')
# Only sub-operations refused for want of resources are left to the recovery
# rounds: the warning that some failed (0xB000) fails the request as a failure
# does, and the series with something left are asked at the SERIES level.
assert 'let recoverablePartial = inventory?.inventoryConfirmed == true && status == 0xa702' in node
assert '!Thread.current.isCancelled && !recoverablePartial' in node
# What the node named is what it said failed: the rest it did not send is not
# counted as refused by it.
assert 'failed: failed, remaining: remaining, named: answer.failedUIDs)' in node
# A C-GET that failed or ended incomplete is told once, never again by the
# notice of the association that carried the request («Query Failed (1)»).
get = node[node.index('private func getSCU('):node.index('static var storageClassesOfferedByCGET')]
assert 'userInfo: failure.userInfo.merging([toldByGetKey: true]) { $1 })' in node
# A failure of the exchange: in its «Get Failed» notice, with the listing
# confirmed or not.
failed = get[get.index('if let failure = result.condition {'):get.index('} else {', get.index('if let failure = result.condition {'))]
told = failed[failed.index('if showErrorMessageValue && !Thread.current.isCancelled {'):]
assert told.index('Self.postNotice(NSLocalizedString("Get Failed"') < told.index('condition = Self.toldByGet(failure as NSError)')
assert 'inventoryConfirmed' not in failed
# What did not arrive: with a confirmed listing in the summary of the retrieve,
# without one in its «Get Failed» notice.
incomplete = get[get.index('} else if !completion.everythingArrived {'):]
assert 'let toldNow = showErrorMessageValue && inventory?.inventoryConfirmed != true && !Thread.current.isCancelled' in incomplete
assert 'condition = inventory?.inventoryConfirmed == true || toldNow ? Self.toldByGet(failure) : failure' in incomplete
told = incomplete[incomplete.index('if toldNow {'):]
assert told.index('Self.postNotice(NSLocalizedString("Get Failed"') < told.index('}')
assert incomplete.count('NSLocalizedString("Get Failed"') == 1
# Both ends of the association a C-GET's failure can take read the mark.
teardown = node[node.index('} else if let failure = condition, failure.conditionKind == .peerRequestedRelease {'):]
teardown = teardown[:teardown.index('} catch is StorageRolesRefused {')]
assert teardown.count('toldByGet: (failure as NSError).userInfo[Self.toldByGetKey] != nil)') == 2
assert 'if !held && !failure.toldByGet { Self.postNotice(NSLocalizedString("Query Failed (1)"' in node
# The recovery follows a local DIMSE retrieve only: never a DICOMweb or WADO one,
# whose mode is the module's DICOMRetrieveMode, nor a cancelled one.
assert 'localRetrieve && !dicomweb && Int(retrieveMode) != DICOMRetrieveMode.wado.rawValue && !Thread.current.isCancelled' in node
# What the node named as failed in the answer of a request it failed is not
# asked again by the recovery: the request's status goes with the names.
assert node.count('recordFailedIdentifiers(result.failedSOPInstanceUIDs, status: status)') == 1
assert 'recordFailedIdentifiers(answer.failedUIDs.joined(separator: "\\\\"), status: status)' in get
assert 'inventory.recordPeerFailedUID(uid, requestStatus: status)' in node
# The level after the IMAGE level asks what is left, by series, not the study
# again; a forced retrieve asks for everything.
level = node[node.index('// The STUDY or SERIES level.'):node.index('private func retryMissingDIMSEInstances(')]
assert 'let fallback: RetrieveFallback = noSmartMode ? .whole : currentRetrieveInventory()?.fallback ?? .whole' in level
assert 'case .series(let series): requests = series.map { QueryIdentifiers.retrieve(series: $0, study: inventoryStudyUID) }' in level
assert 'case .nothing: requests = []' in level and 'case .whole: requests = [moveIdentifier()]' in level
assert level.count('moveIdentifier()') == 1 and 'if !pass.asksNext { break }' in level
modes = (ROOT / 'Modules/IsiXDICOMNetwork/Sources/DICOMRetrieveMode.swift').read_text()
assert 'case wado = 2' in modes

driver = r'''
import Foundation
let database = CommandLine.arguments[1]
let rows = [["uid":"1","series":"A"],["uid":"2","series":"A"],
            ["uid":"3","series":"B"],["uid":"4","series":"B"],
            ["uid":"5","series":"C","offered":"NO"]]
func begin(_ study: String, confirmed: Bool = true) -> RetrieveInventory {
    RetrieveInventory.begin(study:study,series:"",endpoint:"PACS@127.0.0.1:104",database:database,
                            instances:rows,confirmed:confirmed)
}
let inventory = begin("1")
inventory.updateImportedUIDs(["1"])
inventory.record(uid:"2",status:0) // received, not indexed: never resend it
assert(inventory.retrySeries(afterRound:0,cancelled:false) == ["B":["3","4"]])
assert(inventory.retrySeries(afterRound:1,cancelled:false) == ["B":["3","4"]])
assert(inventory.retrySeries(afterRound:2,cancelled:false).isEmpty)
assert(inventory.retrySeries(afterRound:-1,cancelled:false).isEmpty)
assert(inventory.retrySeries(afterRound:0,cancelled:true).isEmpty)
// A partial retry imports one UID; the next round asks only for the other.
inventory.record(uid:"3",status:0)
inventory.updateImportedUIDs(["1","2","3"])
assert(inventory.retrySeries(afterRound:1,cancelled:false) == ["B":["4"]])
assert(inventory.needsAttention)
inventory.record(uid:"4",status:0)
inventory.updateImportedUIDs(["1","2","3","4"])
assert(inventory.retrySeries(afterRound:1,cancelled:false).isEmpty)
inventory.finish()
let unknown = begin("2",confirmed:false)
assert(unknown.retrySeries(afterRound:0,cancelled:false).isEmpty)
unknown.finish()
let refused = begin("3")
refused.updateImportedUIDs(["1","2","3"])
refused.recordUnsent(requested:["4"],series:"B",status:0xA702,failed:1,remaining:0)
assert(refused.retrySeries(afterRound:0,cancelled:false) == ["B":["4"]])
assert(refused.retrySeries(afterRound:1,cancelled:false) == ["B":["4"]])
assert(refused.retrySeries(afterRound:2,cancelled:false).isEmpty)
assert(refused.needsAttention) // persistent refusal is reported after the recovery budget
refused.finish()
let historical = begin("3")
historical.updateImportedUIDs(["1","2","3"])
// Resource failures may clear before a later retrieve of the same study.
assert(historical.retrySeries(afterRound:0,cancelled:false) == ["B":["4"]])
historical.finish()
let transient = begin("5")
transient.updateImportedUIDs(["1","2","3"])
transient.recordUnsent(requested:["4"],series:"B",status:0xB000,failed:1,remaining:0)
assert(transient.retrySeries(afterRound:0,cancelled:false) == ["B":["4"]])
transient.record(uid:"4",status:0)
transient.updateImportedUIDs(["1","2","3","4"])
assert(transient.retrySeries(afterRound:1,cancelled:false).isEmpty && !transient.needsAttention)
transient.finish()
// Multiple series are separated, and nothing local is included.
let multiple = begin("4")
multiple.updateImportedUIDs(["1"])
assert(multiple.retrySeries(afterRound:0,cancelled:false) == ["A":["2"],"B":["3","4"]])
multiple.finish()
// A request the node failed names what it cannot send: not asked again in
// this retrieve, and the series level after the IMAGE level leaves it out.
let named = begin("6")
named.updateImportedUIDs(["1"])
named.record(uid:"2",status:0)
assert(named.fallback == .series(["B"]))
named.recordPeerFailedUID("3",requestStatus:0xC000)
assert(named.retrySeries(afterRound:0,cancelled:false) == ["B":["4"]])
named.recordPeerFailedUID("4",requestStatus:0xC000)
assert(named.retrySeries(afterRound:0,cancelled:false).isEmpty && named.fallback == .nothing && named.needsAttention)
named.finish()
// The warning that some sub-operations failed takes the same path, and a node
// that names one failure and counts the rest of its request as failed leaves
// that rest to be asked again.
let warned = begin("7")
warned.updateImportedUIDs(["1"])
warned.record(uid:"2",status:0)
warned.recordPeerFailedUID("3",requestStatus:0xB000)
warned.recordUnsent(requested:["3","4"],series:"B",status:0xB000,failed:2,remaining:0,named:["3"])
assert(!warned.nothingLeftToAsk && warned.fallback == .series(["B"]))
assert(warned.retrySeries(afterRound:0,cancelled:false) == ["B":["4"]])
warned.finish()
print("ok: two bounded selective rounds, pending imports, cancellation, unknown inventory and unavailable classes")
'''
with tempfile.TemporaryDirectory(prefix='dimse-retry-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(driver)
    subprocess.run(['xcrun','swiftc',*retrieve_inventory_harness.swiftc_arguments(folder / 'harness'),str(folder / 'main.swift'),
                    '-o',str(folder / 'test')],check=True)
    subprocess.run([str(folder / 'test'),directory],check=True,timeout=20)
