#!/usr/bin/env python3
"""A retrieval that lost instances has to say so, and a C-MOVE did not.

A C-MOVE whose peer cannot send some of its sub-operations does not fail: it
answers `0xB000`, "sub-operations complete, one or more failures", which is a
warning, and the association is released as though the study were whole.
`-[DCMTKQueryNode moveSCU:network:dataset:destination:]` printed the counts to
`stdout` under `_verbose` and told the user nothing.

Measured against `tools/serve-cmove-fixture.py` with two of six sub-operations
failed - a mixed study of 2 CT, 1 MR, 1 US and two ultrasound multiframes of 8
and 12 frames:

    C-Move RSP: MsgID: 1 [Status=Warning: SubOperationsCompleteOneOrMoreFailures]
      NumberOfCompletedSubOperations: 4
      NumberOfFailedSubOperations: 2

    studies: [('CMOVE^FIXTURE', -11)]
    image rows: 11   distinct files: 4

Eleven of twenty-four frames, and the retrieval reported success.

The counts are read now, by the same type the C-GET path uses, so the two cannot
drift apart. The C-MOVE does not turn the shortfall into an error condition:
`setupNetworkWithSyntax:` cancels its thread on one, and an image-level retrieve
would stop fetching the instances still to come.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []
completion = root / 'Horos/Sources/RetrieveCompletion.swift'
# The query node is Swift; the DIMSE responses are read in its DCMTK adapter.
node = (root / 'Horos/Sources/DCMTKQueryNode+Network.swift').read_text()
adapter = (root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKQueryRetrieveSCU.mm').read_text()


def body(signature, source):
    at = source.find(signature)
    if at < 0:
        return ''
    opening = source.index('{', at)
    depth, index = 0, opening
    while index < len(source):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[opening:index + 1]
        index += 1
    return ''


DRIVER = '''
import Foundation

func emit(_ key: String, _ value: String) { print("\\(key)\\t\\(value)") }

func report(_ operation: String, _ status: UInt, _ text: String?,
            _ completed: UInt, _ failed: UInt, _ warnings: UInt, _ remaining: UInt)
    -> RetrieveCompletion {
    return RetrieveCompletion(operation: operation, status: status, statusText: text,
                              completed: completed, failed: failed,
                              warnings: warnings, remaining: remaining)
}

let whole = report("C-MOVE", 0, "Success", 6, 0, 0, 0)
emit("whole", whole.everythingArrived ? "yes" : "no")
emit("wholeSummary", whole.summary)

// What the fixture measured: four of six arrived and the peer called it a warning.
let partial = report("C-MOVE", 0xb000, "Warning: SubOperationsCompleteOneOrMoreFailures",
                     4, 2, 0, 0)
emit("partial", partial.everythingArrived ? "yes" : "no")
emit("partialSummary", partial.summary)
emit("partialAccounted", String(partial.accountedFor))

// A peer that gave up part way still reports what it managed.
let stopped = report("C-MOVE", 0xc000, "Failed: UnableToProcess", 2, 4, 0, 4)
emit("stopped", stopped.everythingArrived ? "yes" : "no")
emit("stoppedSummary", stopped.summary)

// A sub-operation that arrived with a warning arrived, but is not clean.
let warned = report("C-GET", 0xb000, "Warning", 5, 0, 1, 0)
emit("warned", warned.everythingArrived ? "yes" : "no")
emit("warnedSummary", warned.summary)

// A refusal before any sub-operation carries no counts at all.
let refused = report("C-GET", 0xa701, "Refused: OutOfResourcesNumberOfMatches", 0, 0, 0, 0)
emit("refused", refused.everythingArrived ? "yes" : "no")
emit("refusedSummary", refused.summary)

// The three ways a C-MOVE fails have to read differently. Measured against the
// fixture: a destination nothing answers at, and a destination that answers and
// then cannot write what it receives.
emit("unreachableSummary",
     report("C-MOVE", 0xa801, "Failed: MoveDestinationUnknown", 0, 0, 0, 0).summary)
emit("cannotStoreSummary",
     report("C-MOVE", 0xa702, "Refused: OutOfResourcesSubOperations", 0, 6, 0, 0).summary)

emit("cancelConfirmed", RetrieveCompletion.cancellationSummary(operation: "C-MOVE", received: 1, expected: 6, confirmed: true))
emit("cancelPartial", RetrieveCompletion.cancellationSummary(operation: "C-GET", received: 1, expected: 6, confirmed: false))
emit("cancelUnknown", RetrieveCompletion.cancellationSummary(operation: "C-GET", received: 0, expected: 0, confirmed: false))

// And a peer that says nothing about the status still produces a sentence.
emit("silent", report("C-MOVE", 0xb000, nil, 1, 1, 0, 0).summary)

// A status the network layer cannot name gives the number back; saying it twice
// is not saying more.
emit("unnamed", report("C-GET", 0xc000, "Unknown Status: 0xc000", 2, 4, 0, 4).summary)

// The notice's sentences, from the catalogs of the user's language; the
// operation and the status the peer named stay as DICOM names them.
emit("partialNotice", partial.localizedSummary)
emit("cancelNotice", RetrieveCompletion.localizedCancellationSummary(operation: "C-MOVE", received: 1, expected: 6, confirmed: true))
'''

# Two of the notice's sentences in Brazilian Portuguese, as the app's catalog
# has them.
PORTUGUESE = (
    ('%@ incomplete: %lu of %lu sub-operations arrived, %lu failed, %lu with warnings, %lu not attempted (%@)',
     '%@ incompleto: suboperações recebidas: %lu de %lu; com falha: %lu; com avisos: %lu; não tentadas: %lu (%@)'),
    ('%@ cancelled: %lu of %lu instances received.', '%@ cancelado: instâncias recebidas: %lu de %lu.'),
)

results = {}
if not completion.exists():
    failures.append('nothing reads the sub-operation counts a retrieval ends with')
else:
    swiftc = subprocess.run(['xcrun', '--sdk', 'macosx', '-f', 'swiftc'], capture_output=True, text=True)
    if swiftc.returncode != 0:
        failures.append('no swiftc here: %s' % (swiftc.stderr or '').strip())
    else:
        with tempfile.TemporaryDirectory(prefix='horos-cmove-') as directory:
            # Top-level statements are only allowed in a file called main.swift.
            (Path(directory) / 'main.swift').write_text(DRIVER)
            binary = Path(directory) / 'completeness'
            built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary),
                                    str(completion), str(Path(directory) / 'main.swift')],
                                   capture_output=True, text=True)
            if built.returncode != 0:
                failures.append('the completion report does not compile:\n%s' % built.stderr[-1500:])
            else:
                run = subprocess.run([str(binary)], capture_output=True, text=True)
                if run.returncode != 0:
                    failures.append('the driver failed: %s' % run.stderr[-800:])
                for line in run.stdout.splitlines():
                    key, _, value = line.partition('\t')
                    results[key] = value
                # Read in another language, with the catalogs next to the tool
                # as the app's are in its bundle.
                (Path(directory) / 'en.lproj').mkdir()
                (Path(directory) / 'en.lproj/Localizable.strings').write_text('\n', encoding='utf-8')
                (Path(directory) / 'pt-BR.lproj').mkdir()
                (Path(directory) / 'pt-BR.lproj/Localizable.strings').write_text(
                    ''.join('"%s" = "%s";\n' % pair for pair in PORTUGUESE), encoding='utf-8')
                translated = subprocess.run([str(binary), '-AppleLanguages', '(pt-BR)'], capture_output=True, text=True)
                if translated.returncode != 0:
                    failures.append('the driver failed in another language: %s' % translated.stderr[-800:])
                for line in translated.stdout.splitlines():
                    key, _, value = line.partition('\t')
                    results['pt-BR ' + key] = value

if results:
    expected = {
        'cancelConfirmed': 'C-MOVE cancelled: 1 of 6 instances received.',
        'cancelPartial': 'C-GET cancelled: 1 of 6 instances confirmed received in the last response; final count not confirmed.',
        'cancelUnknown': 'C-GET cancelled: 0 instances (total unknown) confirmed received in the last response; final count not confirmed.',

        'whole': 'yes',
        'wholeSummary': 'C-MOVE complete: 6 of 6 sub-operations arrived (status 0x0000 Success)',
        'partial': 'no',
        'partialSummary': 'C-MOVE incomplete: 4 of 6 sub-operations arrived, 2 failed, '
                          '0 with warnings, 0 not attempted '
                          '(status 0xb000 Warning: SubOperationsCompleteOneOrMoreFailures)',
        'partialAccounted': '6',
        'stopped': 'no',
        'stoppedSummary': 'C-MOVE incomplete: 2 of 10 sub-operations arrived, 4 failed, '
                          '0 with warnings, 4 not attempted '
                          '(status 0xc000 Failed: UnableToProcess)',
        'warned': 'no',
        'warnedSummary': 'C-GET incomplete: 5 of 6 sub-operations arrived, 0 failed, '
                         '1 with warnings, 0 not attempted (status 0xb000 Warning)',
        'refused': 'no',
        'refusedSummary': 'C-GET failed: the peer reported no sub-operations '
                          '(status 0xa701 Refused: OutOfResourcesNumberOfMatches)',
        'unreachableSummary': 'C-MOVE failed: the peer reported no sub-operations '
                              '(status 0xa801 Failed: MoveDestinationUnknown)',
        'cannotStoreSummary': 'C-MOVE incomplete: 0 of 6 sub-operations arrived, 6 failed, '
                              '0 with warnings, 0 not attempted '
                              '(status 0xa702 Refused: OutOfResourcesSubOperations)',
        'silent': 'C-MOVE incomplete: 1 of 2 sub-operations arrived, 1 failed, '
                  '0 with warnings, 0 not attempted (status 0xb000)',
        'unnamed': 'C-GET incomplete: 2 of 10 sub-operations arrived, 4 failed, '
                   '0 with warnings, 4 not attempted (status 0xc000)',
    }
    expected.update({
        # Without a catalog of the language the notice says the log's English.
        'partialNotice': expected['partialSummary'], 'cancelNotice': expected['cancelConfirmed'],
        # In Portuguese the notice is in the user's language and the log stays in English.
        'pt-BR partialNotice': 'C-MOVE incompleto: suboperações recebidas: 4 de 6; com falha: 2; com avisos: 0; '
                               'não tentadas: 0 (status 0xb000 Warning: SubOperationsCompleteOneOrMoreFailures)',
        'pt-BR cancelNotice': 'C-MOVE cancelado: instâncias recebidas: 1 de 6.',
        'pt-BR partialSummary': expected['partialSummary'], 'pt-BR cancelConfirmed': expected['cancelConfirmed'],
    })
    for key, want in expected.items():
        got = results.get(key)
        if got != want:
            failures.append('%s: %r, expected %r' % (key, got, want))

# --- the move reports what it lost --------------------------------------------
move = body('private func moveSCU(on association: IsiXDCMTKAssociation', node)
fill = body('static void IsiXDCMTKFillRetrieveResult(', adapter)
if not move:
    failures.append('moveSCU(on:identifier:destination:) is gone')
else:
    if 'RetrieveCompletion(' not in move:
        failures.append('the move does not read the sub-operation counts it came back with, so a '
                        'partial retrieval is reported as a whole study')
    for field, value in (('NumberOfCompletedSubOperations', 'completed'), ('NumberOfFailedSubOperations', 'failed'),
                         ('NumberOfWarningSubOperations', 'warnings'), ('NumberOfRemainingSubOperations', 'remaining')):
        if field not in fill or 'UInt(result.%s)' % value not in move or '%s: %s' % (value, value) not in move:
            failures.append('%s reaches the counters but not the report' % field)
    if 'everythingArrived' not in move:
        failures.append('nothing decides whether the move brought back everything')
    if 'Move Failed' not in move or 'completion.summary' not in move:
        failures.append('an incomplete move is not reported to the user with what it lost')
    if 'NSLocalizedString("Move Failed", comment: ""), "\\(completion.localizedSummary)' not in move:
        failures.append('the notice of an incomplete move is not in the language of the user')
    # 0xB000 is a warning; branching on the status is what missed it.
    if 'DICOM_WARNING_STATUS' in move or '0xb000' in move.lower():
        failures.append('the move still decides by status, which reads 0xB000 as an arrival')
    at = move.find('everythingArrived')
    branch = move[at:at + 1200]
    if 'IsiXDCMTKError' in branch or 'condition = ' in branch:
        failures.append('the shortfall is turned into an error condition, which cancels the '
                        'thread an image-level retrieve is still fetching on')

# --- and the get uses the same words ------------------------------------------
get = body('private func getSCU(on association: IsiXDCMTKAssociation', node)
if not get:
    failures.append('getSCU(on:identifier:) is gone')
else:
    if 'RetrieveCompletion(' not in get or 'completion.summary' not in get:
        failures.append('the C-GET report has drifted away from the C-MOVE one')
    if 'Get Failed' not in get:
        failures.append('an incomplete retrieval is not reported to the user at all')
    if 'NSLocalizedString("Get Failed", comment: ""), "\\(completion.localizedSummary)' not in get:
        failures.append('the notice of an incomplete C-GET is not in the language of the user')
for retrieve in (move, get):
    if any('localizedSummary' in line for line in retrieve.splitlines() if 'NSLog(' in line or 'receiveFailedError' in line):
        failures.append('the log of a retrieve is in the language of the user')

# --- an operation without an answer is not an answer --------------------------
# An aborted association or a time that ran out leaves zero counters: recorded,
# they read as a request the node answered, and the rounds that recover
# omissions asked the same node again at once, with a notice each time.
for name, retrieve in (('C-MOVE', move), ('C-GET', get)):
    if retrieve and ('if result.condition == nil {\n            inventory?.record(operation: "%s"' % name) not in retrieve:
        failures.append('the %s that ended on a condition is recorded as answered by the node' % name)
network = (root / 'Horos/Sources/DCMTKQueryNode+Network.swift').read_text(encoding='utf-8')
aborted = network.find('failure.conditionKind == .peerAbortedAssociation {')
if aborted < 0 or 'if service == .moveStudyRoot || service.isGet { succeed = false }' not in network[aborted:aborted + 600]:
    failures.append('a C-MOVE or C-GET the peer aborted still returns as delivered, and is asked again')
# A C-FIND the peer aborted has part of its answers: it fails as any other, by
# the one notice of the association, and only a retrieve's own listing is not told.
find = body('if service == .findStudyRoot {', network[aborted:network.find('} else if let failure = condition {', aborted)])
told = find.find('throw AssociationFailure(category: .query, reason: reason, translatedReason:')
if told < 0 or 'may be incomplete' not in find or 'NetworkDiagnosis.retrieveExplanation(failure.conditionText, in: .main)' not in find:
    failures.append('a query the peer aborted midway ends as if the list were complete')
elif find[:told].rstrip().endswith('guard listsForRetrieve else {') is False or 'succeed = false' not in find[told:]:
    failures.append('the listing of a retrieve, aborted by the peer, adds a notice to that of the retrieve')
if 'postNotice' in find or '.notify(' in find:
    failures.append('a query the peer aborted is told twice')
for name, listing in (('DCMTKQueryNode+Query.swift', 'func cFind(study studyInstanceUID: String?)'), ('DCMTKQueryNode+Query.swift', 'func wadoCFind()'),
                      ('DCMTKQueryNode+WADO.swift', 'if children() == nil {')):
    if 'listsForRetrieve = true' not in body(listing, (root / 'Horos/Sources' / name).read_text(encoding='utf-8')):
        failures.append('%s: a listing a retrieve makes on the node itself is told as a failed query' % listing)
retrieve_flow = (root / 'Horos/Sources/DCMTKQueryNode+Retrieve.swift').read_text(encoding='utf-8')
if 'requestUnanswered = try retrieveDIMSE(' not in retrieve_flow or '&& !requestUnanswered {' not in retrieve_flow:
    failures.append('the recovery rounds still ask a node that left a request without an answer')
if 'return pass.unanswered' not in retrieve_flow:
    failures.append('the STUDY or SERIES level does not say that a request went unanswered')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: a C-MOVE or C-GET that lost sub-operations names what arrived and what did not, '
      'without cancelling the retrieve that is still running')
