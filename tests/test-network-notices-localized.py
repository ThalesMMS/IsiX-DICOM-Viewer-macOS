#!/usr/bin/env python3
"""The notices of the network say the user's language; the log keeps English.

A send that failed titled its alert with the fixed name of what failed, the
name its exception carries. A retrieve that ended short told how it stands,
and a C-MOVE or C-GET how it ended or was cancelled, in English sentences
built from pieces. The Modality Worklist window put the whole diagnosis of a
node that did not answer on its status line.

Now the alert's title, the inventory's summary and the retrieve's sentences
are each one key of the catalogs, whole, with the counts and names as
arguments; the log keeps the English key as it was. The status line of the
Worklist gives the first sentence of the reason, and its tooltip all of it.

The same holds where English was left: the node line of the autorouting
alert, the failures of a plug-in's send and C-FIND, the reasons a DICOM send
gives its alert - the report of the files that did not arrive and each step of
the association - and the tooltip of a retrieved row. Nothing the user's
catalogs give goes to the log.

The sentences of IsiXDICOMNetwork, of RetrieveCompletion and of the send's
report are given to a translator by their English, not by a literal
NSLocalizedString, so the collector of the catalogs does not see them: this
reads them in the source and checks every catalog has each, in its language,
with the arguments it takes. The rules themselves - which sentence for which
standing, the first sentence in every script - have their own Swift tests;
test-cmove-completeness.py and test-store-diagnosis.py run RetrieveCompletion
and the send's report in another language.
"""
import json
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
failures = []


def read(path):
    return (root / path).read_text()


def live(text):
    return re.sub(r'//[^\n]*', '', text)


def body(text, start):
    """The braces of the declaration that starts with `start`."""
    at = text.find(start)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return live(text[opening:index + 1])
    return ''


LITERAL = r'"((?:\\.|[^"\\])*)"'


def literal(text):
    return json.loads('"' + text + '"')


def calls(text, start):
    """Each call that starts with `start`, up to its closing parenthesis."""
    found, at = [], text.find(start)
    while at >= 0:
        depth = 0
        for index in range(at + len(start) - 1, len(text)):
            depth += {'(': 1, ')': -1}.get(text[index], 0)
            if depth == 0:
                found.append(text[at:index + 1])
                break
        at = text.find(start, at + 1)
    return found


# --- the sentences, as the sources ask for them -------------------------------
inventory = body(read('Modules/IsiXDICOMNetwork/Sources/RetrieveInventoryState.swift'),
                 'func summary(localized: (String) -> String, listener: MoveDestinationAddress) -> String')
inventory_keys = [literal(key) for key in re.findall(r'say\(' + LITERAL, inventory)]
standings = [literal(key) for key in re.findall(LITERAL, inventory) if 'unique instances imported' in literal(key)]
if len(inventory_keys) != 22 or len(standings) != 5:
    failures.append('the sentences of the inventory were not read: %d and %d standings'
                    % (len(inventory_keys), len(standings)))
if 'String(format: localized(state), arguments: counts)' not in inventory:
    failures.append('the standing of a confirmed inventory is not asked for whole')

completion_source = read('Horos/Sources/RetrieveCompletion.swift')
completion = (body(completion_source, 'private func summary(localized: (String) -> String) -> String')
              + body(completion_source, 'private static func cancellationSummary('))
completion_keys = [literal(key) for key in re.findall(LITERAL, completion) if '%' in literal(key)]
if len(completion_keys) != 10:
    failures.append('the sentences of a C-MOVE or C-GET were not read: %d' % len(completion_keys))
if 'NSLocalizedString(key, comment:' not in body(completion_source, 'private static func translated('):
    failures.append('the sentences of a C-MOVE or C-GET are not looked up in the catalogs')

report_source = read('Horos/Sources/StoreReport.swift')
report = (body(report_source, 'private func summary(localized: (String) -> String) -> String')
          + body(report_source, 'private func detail(limit: Int, localized:')
          + body(report_source, 'private func sentence(naming name: String, _ outcome: Outcome, localized:'))
report_keys = [literal(key) for key in re.findall(r'(?:localized|count|say)\(' + LITERAL, report)]
if len(report_keys) != 14:
    failures.append('the sentences of the report of a send were not read: %d' % len(report_keys))
if 'NSLocalizedString(key, comment:' not in body(report_source, 'private static func translated('):
    failures.append('the sentences of the report of a send are not looked up in the catalogs')

keys = inventory_keys + standings + completion_keys + report_keys
if len(set(keys)) != len(keys):
    failures.append('a sentence is asked for twice')

# --- each in every catalog, in its language, with its arguments ---------------
LANGUAGES = ('ar', 'de', 'es', 'fr', 'hi', 'it-IT', 'ja-JP', 'ko', 'pt-BR', 'ru', 'zh-Hans')
OWN_SCRIPT = {'ar': r'[؀-ۿ]', 'hi': r'[ऀ-ॿ]', 'ja-JP': r'[぀-ヿ一-鿿]',
              'ko': r'[가-힯]', 'ru': r'[Ѐ-ӿ]', 'zh-Hans': r'[一-鿿]'}
# Where the language writes the same as English.
SAME = {('pt-BR', 'status 0x%@ %@'), ('pt-BR', 'status 0x%@')}
# English words a translation in these languages has no use for (Italian
# writes «server» as English does).
ENGLISH = re.compile(r'\b(the|of|and|instances|received|cancelled|incomplete|missing|unexpected|'
                     r'listing|failed|warnings)\b')
FORMAT = re.compile(r'%(?:(\d+)\$)?[-+#0 ]*(?:\d+|\*)?(?:\.(?:\d+|\*))?(hh|ll|[hljztLq])?([@diuoxXfFeEgGaAcCsSpn%])')


def arguments(value):
    found, sequential = {}, 0
    for match in FORMAT.finditer(value):
        position, length, conversion = match.groups()
        if conversion == '%':
            continue
        sequential += 1
        found[int(position) if position else sequential] = (length or '') + conversion
    return found


def catalog(language):
    return json.loads(subprocess.check_output(
        ['plutil', '-convert', 'json', '-o', '-', str(root / f'Horos/Resources/{language}.lproj/Localizable.strings')]))


for language in LANGUAGES:
    sentences = catalog(language)
    for key in keys:
        value = sentences.get(key)
        words = FORMAT.sub('', value or '')
        if not value:
            failures.append(f'{language}: {key!r} is not in the catalog')
        elif value == key and (language, key) not in SAME:
            failures.append(f'{language}: {key!r} is left in English')
        elif arguments(value) != arguments(key):
            failures.append(f'{language}: {key!r} changed its arguments: {value!r}')
        elif language in OWN_SCRIPT and re.search(r'[^\W\d_]', words) and not re.search(OWN_SCRIPT[language], words):
            failures.append(f'{language}: {key!r} has no letter of the language')
        elif language in ('es', 'it-IT', 'pt-BR') and ENGLISH.search(words):
            failures.append(f'{language}: {key!r} keeps English words: {value!r}')

# --- the alert of a send titles what failed in the user's language -------------
store = read('Horos/Sources/DCMTKStoreSCU.swift')
title = body(store, 'var localizedTitle: String')
for category, text in (('store', 'DICOM Network Failure (STORE-SCU)'), ('secureStore', 'DICOM Network Failure (STORE-SCU TLS)'),
                       ('network', 'DICOM Network Failure')):
    if f'case .{category}:\n                return NSLocalizedString("{text}", comment:' not in title:
        failures.append(f'the alert of a send does not title {category} in the language of the user')
if 'NSException(name: NSExceptionName(failure.category.rawValue)' not in store:
    failures.append('the exception of a failed send no longer keeps the fixed name a plugin reads')
operation = body(read('Horos/Sources/DCMTKStoreSCUOperation.swift'), 'func showErrorMessage(_ exception: NSException!)')
if ('StoreSendFailure.Category(rawValue: $0)?.localizedTitle' not in operation
        or 'exception?.name.rawValue ??' in operation):
    failures.append('the alert of the operation of a send shows the exception\'s fixed name')
for path in ('Horos/Sources/ActivitySendTransport.swift', 'Horos/Sources/DatabaseRoutingDelivery.swift'):
    text = live(read(path))
    if 'failure.category.localizedTitle' not in text or 'failure.category.rawValue' in text:
        failures.append(f'{path}: the alert of a send shows the fixed name of what failed')

# --- the notices of a retrieve, and the log ------------------------------------
network = read('Horos/Sources/DCMTKQueryNode+Network.swift')
for title in ('Move Failed', 'Get Failed'):
    if f'NSLocalizedString("{title}", comment: ""), "\\(completion.localizedSummary)' not in network:
        failures.append(f'the notice {title!r} is not in the language of the user')
retrieve = read('Horos/Sources/DCMTKQueryNode+Retrieve.swift')
for needed in ('let summary = inventory.summary(localized: { NSLocalizedString($0, comment:',
               'NSLocalizedString("Manifest: %@", comment:',
               'NSLocalizedString("The node counts %ld instances and lists fewer; %ld are here.", comment:',
               'NSLocalizedString("Retrieve Incomplete", comment: ""), "\\(shortListing)\\(summary)\\n\\(manifest)")'):
    if needed not in re.sub(r'\s*\n\s*', ' ', retrieve):
        failures.append('the notice of an incomplete retrieve lost: ' + needed)
cancellation = body(read('Horos/Sources/DCMTKQueryNode+RetrieveInventory.swift'), 'func reportRetrieveCancellation(')
for needed in ('let summary = RetrieveCompletion.localizedCancellationSummary(',
               'let logged = RetrieveCompletion.cancellationSummary(', 'NSLog("---- %@", logged)'):
    if needed not in cancellation:
        failures.append('the cancellation of a retrieve lost: ' + needed)
for path, text in (('DCMTKQueryNode+Network.swift', network), ('DCMTKQueryNode+Retrieve.swift', retrieve),
                   ('DCMTKQueryNode+RetrieveInventory.swift', cancellation)):
    for line in live(text).splitlines():
        # `summary` alone is the notice's; the log's is `inventory.summary`, `completion.summary` or `logged`.
        if 'NSLog(' in line and re.search(r'localizedSummary|localizedCancellationSummary|summary\(localized:|[,(]\s*summary\)', line):
            failures.append(f'{path}: the log says the language of the user: {line.strip()}')

# --- what a send tells its alert, and the log ----------------------------------
if 'reason: report.localizedDetail(limit: 5), logReason: report.logDetail(limit: 5)' not in store:
    failures.append('the alert of a send with files missing does not say the report in the language of the user')
association = live(read('Horos/Sources/DCMTKStoreSCU+Association.swift'))
made = calls(association, 'StoreSendFailure(')
if len(made) < 9:
    failures.append('the failures of the association of a send were not read: %d' % len(made))
for call in made:
    if 'reason: "' in call:
        failures.append('a send shows its alert an English reason: ' + ' '.join(call.split())[:120])
    elif 'NSLocalizedString(' in call and 'logReason: "' not in call:
        failures.append('a reason of a send in the language of the user is the log\'s too: ' + ' '.join(call.split())[:120])

# --- the node of a failed autorouting send ---------------------------------------
delivery = live(read('Horos/Sources/DatabaseRoutingDelivery.swift'))
if 'NSLocalizedString("Server: %@ at %@, port %@"' not in delivery or 'Server:%@' in delivery:
    failures.append('the autorouting alert names the node in English')

# --- what a plug-in is told of a failed send or C-FIND ----------------------------
adapter = live(read('Horos/Sources/IsiXNetworkAdapter.swift'))
if re.search(r'networkFailure\("', adapter):
    failures.append('a plug-in is told a network failure in English')
for needed in ('NSLocalizedString("DICOM Sending is not activated.', 'NSLocalizedString("The association with %@ could not be prepared: %@"',
               'NSLocalizedString("%@ does not answer the modality worklist:', 'NSLocalizedString("%@ does not answer queries:',
               'NSLocalizedString("The C-FIND on %@ failed: %@"', 'NSLocalizedString("%@ answered the C-FIND with %@: %@"',
               'NSLocalizedString("%@ answered the C-FIND with %@."'):
    if needed not in adapter:
        failures.append('a plug-in is no longer told in the language of the user: ' + needed)

# --- the tooltip of a retrieved row ----------------------------------------------
results = re.sub(r'\s*\n\s*', ' ', live(read('Horos/Sources/QueryController+Results.swift')))
for needed in ('let summary = inventory.summary(localized: { NSLocalizedString($0, comment:',
               'NSLocalizedString("The remote count changed; retrieve again to refresh the inventory.", comment:',
               'NSLocalizedString("Inventory queried: %@", comment:', 'NSLocalizedString("Manifest: %@", comment:'):
    if needed not in results:
        failures.append('the tooltip of a retrieved row lost: ' + needed)
if 'DateFormatter.localizedString(from: inventory.queriedAt' not in results:
    failures.append('the tooltip of a retrieved row gives the date of its inventory in UTC, not as the user reads dates')
if 'inventory.summary, QueryController.text(' in results:
    failures.append('the tooltip of a retrieved row says how the retrieve stands in English')

# --- nothing the catalogs give goes to the log -----------------------------------
for path, text in (('DCMTKQueryNode+Retrieve.swift', live(retrieve)), ('IsiXNetworkAdapter.swift', adapter),
                   ('DCMTKStoreSCU+Association.swift', association), ('DatabaseRoutingDelivery.swift', delivery),
                   ('DCMTKStoreSCU.swift', live(store))):
    for call in calls(text, 'NSLog('):
        if re.search(r'NSLocalizedString|localizedSentence|localizedDescription|localizedDetail|localizedTitle', call):
            failures.append(f'{path}: the log says the language of the user: ' + ' '.join(call.split())[:120])

# --- the status line of the Worklist, and its tooltip ---------------------------
worklist = read('Horos/Sources/ModalityWorklistWindowController.swift')
for needed in ('failed($0, reason: ModalityWorklistStatus.firstSentence(of: $0.reason))',
               'failed($0, reason: $0.reason)', 'toolTip: whole.joined(separator: "\\n"))',
               'status.toolTip = toolTip ?? text'):
    if needed not in worklist:
        failures.append('the status line of the Modality Worklist lost: ' + needed)
if 'public static func firstSentence(of text: String) -> String' not in read('Modules/IsiXDICOMNetwork/Sources/ModalityWorklist.swift'):
    failures.append('the first sentence of a reason is no longer a rule of the module')

# --- a C-MOVE or C-GET that failed: the meaning, not DCMTK's English -------------
network = read('Horos/Sources/DCMTKQueryNode+Network.swift')
for title, variable in (('Move Failed', 'condition'), ('Get Failed', 'failure')):
    if f'NetworkDiagnosis.retrieveExplanation({variable}.conditionText, in: .main)' not in network:
        failures.append(f'the «{title}» notice shows the DCMTK condition instead of what it means')
    if f'NSLocalizedString("{title}", comment: ""), "\\(reason)\\r\\r' not in network:
        failures.append(f'the «{title}» notice does not carry the explained reason')

# --- one failure, one notice: a retrieve whose C-MOVE or C-GET told its failure
# is not told incomplete as well -----------------------------------------------
told = network.count('retrieveFailureTold = true')
for title in ('Move Failed', 'Get Failed'):
    for match in re.finditer(r'Self\.postNotice\(NSLocalizedString\("%s", comment: ""\)[^\n]*\n' % title, network):
        if not network[match.end():].lstrip().startswith('retrieveFailureTold = true'):
            failures.append(f'a «{title}» notice does not mark the retrieve\'s failure as told')
if told != 4:
    failures.append(f'{told} notices of a failed C-MOVE or C-GET mark the failure as told, not 4')
retrieve_flow = read('Horos/Sources/DCMTKQueryNode+Retrieve.swift')
if 'lastRetrieveMissing = -1\n        retrieveFailureTold = false' not in retrieve_flow:
    failures.append('a retrieve does not start with no failure told')
incomplete_notice = retrieve_flow[:retrieve_flow.index('NSLocalizedString("Retrieve Incomplete"')]
if '!retrieveFailureTold {' not in incomplete_notice[-900:]:
    failures.append('a retrieve whose failure was told is still told incomplete')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: %d sentences of a retrieve and a send in %d catalogs; the alerts, notices, tooltips, status line and '
      'plug-ins say the user\'s language and the log keeps English' % (len(keys), len(LANGUAGES)))
