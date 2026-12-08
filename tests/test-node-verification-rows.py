#!/usr/bin/env python3
"""A node's row says how its verification stands, and why it failed.

Verify in Settings > Locations used to mark every row as answered at the
click, and then to mark the failures as each echo ended: a node that did not
answer was shown as verified first and as failed a moment later, with nothing
to say why. A row is now "verifying" from the click until its own answer, and
a row that failed keeps the sentence of its reason for its tooltip.

The rule (the number a row keeps, how it is drawn, the reason an association
gives) is NodeVerification of IsiXDICOMNetwork, with its own Swift tests.
This reads what those tests cannot: that the pane, the window of the queries
and the table's controller use the rule, that no row keeps a result where the
list of the nodes is stored, that the echo path hands over what it stopped on, and that every
sentence of the rule is in the catalogs of the eleven translations, in the
language of each and with the argument it takes.

The rows of Locations also warn, without blocking, of an AE title that another
activated node has or that is the one of this computer's listener: the title
is drawn in orange and the tooltip says why (NodeAETitleClash, with its own
Swift tests). This reads that the pane turns the warnings on with the
listener's title, that the table draws and says them, and that their
sentences are in the catalogs.
"""
import json
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
failures = []

rule = (root / 'Modules/IsiXDICOMNetwork/Sources/NodeVerification.swift').read_text()
clash_rule = (root / 'Modules/IsiXDICOMNetwork/Sources/NodeAETitleClash.swift').read_text()
pane = (root / 'Preference Panes/OSILocationsPreferencePane/OSILocationsPreferencePanePref.swift').read_text()
controller = (root / 'Horos/Sources/DNDArrayController.swift').read_text()
window = (root / 'Horos/Sources/QueryController+Query.swift').read_text()
window_network = (root / 'Horos/Sources/QueryController+Network.swift').read_text()
network = (root / 'Horos/Sources/DCMTKQueryNode+Network.swift').read_text()
adapter = (root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKQueryRetrieveSCU.mm').read_text()
header = (root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKQueryRetrieveSCU.h').read_text()


def live(text):
    return re.sub(r'//[^\n]*', '', text)


def body(text, start, end):
    begin = text.index(start)
    return live(text[begin:text.index(end, begin)])


# --- the pane -----------------------------------------------------------------
action = body(pane, '@IBAction public func test(_ sender: Any?)', '@IBAction func activateAllNone(')
if 'showVerification(.verifying, ofRow:' not in action:
    failures.append('Verify does not mark the rows as verifying')
if re.search(r'NSNumber\(value: 0\b', action) or 'answered' in action:
    failures.append('Verify marks a row as answered before its node answered')

thread = body(pane, 'nonisolated func testThread(_ serverList: NSArray)', '@objc private func testDidEnd()')
if 'verificationOutcome(of: aServer)' not in thread or 'outcome.state.rawValue' not in thread:
    failures.append('the result of a row does not come from the outcome of its own verification')
if 'outcome.text {' not in thread or 'showVerification(state, reason:' not in thread:
    failures.append('a row that failed does not keep the sentence of its reason')
# One node after the other: an association of each at a time, on one thread.
for concurrent in ('concurrentPerform', 'DispatchQueue.global', 'detachNewThread', 'OperationQueue', 'Task {', 'Task.detached'):
    if concurrent in thread:
        failures.append('the nodes are no longer verified one after the other: ' + concurrent)
if 'for element in NSArray(array: serverList' not in thread:
    failures.append('the nodes are no longer verified in the order of the list')

outcome = body(pane, 'class func verificationOutcome(of server: NSDictionary)', 'func enableControls(')
for needed in ('NodeVerificationEvidence(step: .inactive)', 'QueryController.verificationOutcome(ofServer:'):
    if needed not in outcome:
        failures.append('the verification of a row lost: ' + needed)

# One outcome for every window that verifies a node: asked from this process,
# and a verification that raised or could not be made is a failure.
shared = body(window_network, 'class func verificationOutcome(ofServer server:', '@objc(dicomEcho:)')
for needed in ('var evidence: NodeVerificationEvidence? = NodeVerificationEvidence(step: .association)',
               'evidence = DCMTKQueryNode.verificationEvidence(ofServer: server)',
               'evidence = DCMTKQueryNode.verifyDICOMServer(server) ? nil : NodeVerificationEvidence(step: .association)',
               'return NodeVerificationOutcome(evidence: evidence)'):
    if needed not in shared:
        failures.append('the outcome of a verification lost: ' + needed)
if re.search(r'evidence = nil\b', shared) or 'Process(' in shared:
    failures.append('a verification that was not made can read as an answer')

# --- the window of the queries ------------------------------------------------
verify = body(window, 'public func verify(_ sender: Any?)', '// MARK: The nodes of the window')
for needed in ('table.showVerification(.verifying, ofRow: row)', '!table.isVerifying',
               'QueryController.verificationOutcome(ofServer: node.server)', 'outcome.state', 'outcome.text {',
               'showVerification(state, reason: reason, ofRow: row.value)', 'ActivityThread.startUnlisted('):
    if needed not in verify:
        failures.append('Verify of the query window lost: ' + needed)
if re.search(r'NSNumber\(value: 0\b', verify) or 'dicomEcho(' in verify:
    failures.append('Verify of the query window marks a row by its own count, not by the outcome')
echo = body(window_network, '// MARK: Verification', 'nonisolated class func verificationOutcome(ofServer')
if 'return verificationOutcome(ofServer: serverParameters).state == .answered' not in echo:
    failures.append('the echo of the query window is not the verification of the node')
# A tool that is not there, a task that does not start, an exception: none of
# them is an answer. The echo launches nothing and has no "yes" of its own.
for forbidden in ('Process(', 'fileExists', 'return true', 'answered = true', 'resourcePath'):
    if forbidden in echo:
        failures.append('the echo of the query window can answer without asking the node: ' + forbidden)

reset = body(pane, '@objc public func resetTest()', '@IBAction public func OsiriXDBsaveAs(')
if 'forgetVerifications()' not in reset:
    failures.append('resetting the rows leaves a state or a reason behind')

# --- a result is not a setting of the node --------------------------------------
# A list bound to its preference writes every key of its rows when one of them
# is edited, so a result kept in a row went to the preference with the node.
# The rows hold nothing of a verification: the table's controller keeps it
# beside them, and what an older list still holds is taken out when it is read.
for name, text in (('Locations', pane), ('the query window', window), ('the table', controller)):
    if re.search(r'set(Object|Value)\([^\n]*NodeVerificationState\.(rowKey|reasonRowKey)', live(text)) \
            or re.search(r'forKey: "test(Reason)?"', live(text)):
        failures.append(name + ' keeps the result of a verification in the entry of the node')
if 'removeObjects(forKeys: NodeVerificationState.rowKeys)' not in reset:
    failures.append('a list read with a result in its entries keeps it, and writes it again')
selected = body(pane, 'private func willSelectOnMainActor()', 'public override func willUnselect()')
if 'NodeVerificationState.removingStoredResults(from: stored)' not in selected \
        or 'UserDefaults.standard.set(nodes, forKey: "SERVERS")' not in selected:
    failures.append('a preference that holds results of a verification keeps them')
kept = body(controller, 'private let verifications = NSMapTable', 'private func verificationState(atRow')
for needed in ('.weakMemory', '.objectPointerPersonality', 'func showVerification(_ state: NodeVerificationState',
               'func forgetVerifications()', 'NodeVerificationState.isVerifying('):
    if needed not in kept:
        failures.append('the table no longer keeps the verifications beside its rows: ' + needed)

# --- the table ----------------------------------------------------------------
display = body(controller, '@objc(tableView:willDisplayCell:forTableColumn:row:)', '@objc(tableView:toolTipForCell:')
if '.tint ?? .plain' not in display or 'case .plain: color = plainAddressColor' not in display:
    failures.append('a row with no state keeps the colour of the row drawn before it')
if 'case .pending:' not in display:
    failures.append('a row that is being verified is drawn as any other')
if 'NSColor.black' in display:
    failures.append('a row whose node answered is drawn in a fixed colour, which a dark window hides')
if '@objc(tableView:toolTipForCell:rect:tableColumn:row:mouseLocation:)' not in controller:
    failures.append('the rows have no tooltip')
else:
    tooltip = body(controller, '@objc(tableView:toolTipForCell:rect:tableColumn:row:mouseLocation:)',
                   'public override func awakeFromNib()')
    if 'state.textKey' not in tooltip or 'shown.reason' not in tooltip:
        failures.append('the tooltip of a row does not say its state or its reason')

# --- the warnings of the AE titles ---------------------------------------------
if 'dicomNodes?.warnOfSharedAETitles(listenerAETitle: listenerAETitle)' not in selected \
        or 'ListenerAETitleRules.trimmed(PreferencesSource.process.preferences[NetworkPreferences.aeTitle])' not in selected:
    failures.append('Locations does not warn of the AE titles with the title of the listener')
warned = body(controller, 'private var listenerAETitleForWarnings: String?', '@objc(tableView:willDisplayCell:')
if 'NodeAETitleClash.clashes(ofEntries:' not in warned or 'guard let listenerAETitleForWarnings else { return [] }' not in warned:
    failures.append('the warnings of the rows do not come from the rule, or show in the other tables')
if 'identifier == "AETitle", listenerAETitleForWarnings != nil' not in display or 'NSColor.orange : plainAETitleColor' not in display:
    failures.append('a row whose AE title warns is not drawn apart, or keeps the colour of the row drawn before it')
if 'clashes != drawnAETitleClashes' not in display:
    failures.append('an edit of one row does not draw again the other rows whose warning changed')
if 'aeTitleClash(atRow: rowIndex).text {' not in tooltip:
    failures.append('the tooltip of a row does not say what it warns of its AE title')

# --- the echo path ------------------------------------------------------------
if '_rejectionReason = (NSInteger)rejection.reason;' not in adapter or 'rejectionReason;' not in header:
    failures.append('the association no longer keeps the source and reason of a rejection')
entry = body(network, 'class func verificationEvidence(ofServer', '// MARK: The association')
if 'node.verificationEvidence' not in entry or 'NodeVerificationEvidence(step: .node)' not in entry:
    failures.append('a verification no longer answers with what it stopped on')
setup = live(network.split('// MARK: The association', 1)[-1].split('func find(on association:', 1)[0])
for needed in ('rejection: association.rejectionReason', 'connectError: diagnosis.connectError',
               'NodeVerificationEvidence(step: .presentationContexts)', 'NodeVerificationEvidence(step: .echo, status: status)',
               'NodeVerificationEvidence(step: .echo, condition: failure.conditionDescription)',
               'if verifying && verificationEvidence == nil { verificationEvidence = failure.evidence }'):
    if needed not in setup:
        failures.append('the association lost the evidence of a verification: ' + needed)

# --- the sentences ------------------------------------------------------------
keys = [json.loads('"' + literal + '"') for literal in re.findall(r'return "((?:\\.|[^"\\])*)"', rule)]
if len(keys) < 20 or len(set(keys)) != len(keys):
    failures.append('the sentences of the rule were not read: %d' % len(keys))
clash_keys = [json.loads('"' + literal + '"') for literal in re.findall(r'return "((?:\\.|[^"\\])*)"', clash_rule)]
if len(clash_keys) != 2:
    failures.append('the sentences of the AE title warnings were not read: %d' % len(clash_keys))
keys += clash_keys
LANGUAGES = ('ar', 'de', 'es', 'fr', 'hi', 'it-IT', 'ja-JP', 'ko', 'pt-BR', 'ru', 'zh-Hans')
OWN_SCRIPT = {'ar': r'[؀-ۿ]', 'hi': r'[ऀ-ॿ]', 'ja-JP': r'[぀-ヿ一-鿿]',
              'ko': r'[가-힯]', 'ru': r'[Ѐ-ӿ]', 'zh-Hans': r'[一-鿿]'}
for language in LANGUAGES:
    catalog = json.loads(subprocess.check_output(
        ['plutil', '-convert', 'json', '-o', '-', str(root / f'Horos/Resources/{language}.lproj/Localizable.strings')]))
    for key in keys:
        value = catalog.get(key)
        if not value:
            failures.append(f'{language}: {key!r} is not in the catalog')
        elif value == key:
            failures.append(f'{language}: {key!r} is left in English')
        elif value.count('%@') != key.count('%@') or value.count('%') != key.count('%'):
            failures.append(f'{language}: {key!r} changed its argument')
        elif language in OWN_SCRIPT and not re.search(OWN_SCRIPT[language], value):
            failures.append(f'{language}: {key!r} has no letter of the language')

# Nodes that share an AE title are marked in their rows; the pane no longer
# stops each visit with a modal alert about them.
check_unique = body(pane, 'func checkUniqueAETitle() {', '// Check for unique description')
if 'NSAlert' in check_unique or 'Same AETitle' in pane:
    failures.append('Locations still stops its visit with a modal alert about AE titles that clash')
for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: %d sentences in %d catalogs; rows verify one after the other, from verifying to their own answer' % (len(keys), len(LANGUAGES)))
