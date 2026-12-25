#!/usr/bin/env python3
"""A DICOM node that cannot be reached says why, and names the permission.

Every failure to reach a node reported the same sentence. It was
`0000:0001 Illegal parameter`, because -queryWithValues:dataset: read the real
condition from the association thread and then overwrote it one line later:

    cond = globalCondition;
    if( [dict objectForKey: @"assoc"]) assoc = …;
    else cond = EC_IllegalParameter;

With that corrected the condition is `0006:031b Failed to establish association`,
which is still the same for a closed port, an unknown host name, a firewall
dropping the packets, and macOS refusing the application access to the local
network. Since Sequoia that last one is a permission a user has to grant, and
nothing said so.

The reason is now established by making the connection ourselves and looking at
why it failed. That is Swift, and it is compiled and run here against real
sockets.
"""
from pathlib import Path
import plistlib
import re
import socket
import subprocess
import sys
import tempfile
import threading

root = Path(__file__).resolve().parents[1]
failures = []
diagnosis = root / 'Horos/Sources/NetworkDiagnosis.swift'
# The query node is Swift; its association is asked for in DCMTKQueryNode+Network.swift.
node = (root / 'Horos/Sources/DCMTKQueryNode+Network.swift').read_text()
# The send is Swift; its association is asked for in DCMTKStoreSCU+Association.swift.
scu = (root / 'Horos/Sources/DCMTKStoreSCU+Association.swift').read_text()

# A listening port proves TCP reachability, without implying DICOM rejection.
listener = socket.socket()
listener.bind(('127.0.0.1', 0))
listener.listen(4)
open_port = listener.getsockname()[1]
# Two connections in each of the two runs of the driver.
threading.Thread(target=lambda: [listener.accept() for _ in range(4)], daemon=True).start()

# And one that is not.
closed = socket.socket()
closed.bind(('127.0.0.1', 0))
closed_port = closed.getsockname()[1]
closed.close()

DRIVER = '''
import Foundation

func emit(_ key: String, _ value: String) { print(key + "\\t" + value) }

emit("private10", NetworkDiagnosis.isLocalNetworkAddress("10.1.2.3") ? "yes" : "no")
emit("private172", NetworkDiagnosis.isLocalNetworkAddress("172.20.0.1") ? "yes" : "no")
emit("private172low", NetworkDiagnosis.isLocalNetworkAddress("172.15.0.1") ? "yes" : "no")
emit("private192", NetworkDiagnosis.isLocalNetworkAddress("192.168.0.9") ? "yes" : "no")
emit("linkLocal", NetworkDiagnosis.isLocalNetworkAddress("169.254.1.1") ? "yes" : "no")
emit("bonjour", NetworkDiagnosis.isLocalNetworkAddress("pacs.local") ? "yes" : "no")
emit("public", NetworkDiagnosis.isLocalNetworkAddress("8.8.8.8") ? "yes" : "no")
for address in ["fe80::1%%en0", "FE80::1", "febf::1", "fd12:3456::1", "fc00::1", "::ffff:192.168.0.5", "192.168.1.5",
                "fec0::1", "2001:4860:4860::8888", "2606:4700::1111", "::ffff:8.8.8.8", "::1", "pacs.example.org"] {
    emit("local " + address, NetworkDiagnosis.isLocalNetworkAddress(address) ? "yes" : "no")
}
// A name of the LAN stays one whatever address it resolves to; any other goes by its address.
emit("bonjourIPv6", NetworkDiagnosis.isLocalNetwork(host: "pacs.local", resolvedAddress: "2001:db8::7") ? "yes" : "no")
emit("nameToPrivate", NetworkDiagnosis.isLocalNetwork(host: "pacs.example.org", resolvedAddress: "fd12:3456::1") ? "yes" : "no")
emit("nameToPublic", NetworkDiagnosis.isLocalNetwork(host: "pacs.example.org", resolvedAddress: "2001:db8::7") ? "yes" : "no")
emit("nameToNothing", NetworkDiagnosis.isLocalNetwork(host: "pacs.example.org", resolvedAddress: nil) ? "yes" : "no")
emit("bonjourName", NetworkDiagnosis.explainFailure(toHost: "no-such-node-of-this-test.local", port: 104, condition: nil))

emit("openProbe", String(NetworkDiagnosis.probe(host: "127.0.0.1", port: %(open)d, timeout: 2)))
emit("closedProbe", String(NetworkDiagnosis.probe(host: "127.0.0.1", port: %(closed)d, timeout: 2)))
emit("unresolvable", String(NetworkDiagnosis.probe(host: "no-such-host.invalid", port: 104, timeout: 2)))

emit("unrelatedFSM", NetworkDiagnosis.protocolExplanation("0006:0303 No action defined, state 6 event 17") ?? "unknown")
emit("tlsTransport", NetworkDiagnosis.protocolExplanation("DUL secure transport layer: wrong version number") ?? "unknown")
emit("tls", NetworkDiagnosis.explainFailure(toHost: "127.0.0.1", port: %(closed)d, condition: "0006:031e DUL secure transport layer: certificate verify failed"))
emit("associationTimeout", NetworkDiagnosis.explainFailure(toHost: "127.0.0.1", port: %(closed)d, condition: "0006:0303 DUL Finite State Machine Error: No action defined, state 5 event 17"))
emit("rejected", NetworkDiagnosis.explainFailure(toHost: "127.0.0.1", port: %(closed)d, condition: "Association Rejected : 0006:0301"))
emit("open", NetworkDiagnosis.explainFailure(toHost: "127.0.0.1", port: %(open)d, condition: "0006:031b"))
emit("closed", NetworkDiagnosis.explainFailure(toHost: "127.0.0.1", port: %(closed)d, condition: nil))
emit("name", NetworkDiagnosis.explainFailure(toHost: "no-such-host.invalid", port: 104, condition: nil))
// The error of a connection that does not block, read where it failed, is not said under the sentence.
emit("closedInProgress", NetworkDiagnosis.explainFailure(toHost: "127.0.0.1", port: %(closed)d, condition: "0006:031b Association Request Failed\\n0006:031c TCP Initialization Error: Operation now in progress"))
emit("closedOnlyInProgress", NetworkDiagnosis.explainFailure(toHost: "127.0.0.1", port: %(closed)d, condition: "Association Request Failed : 0006:031c TCP Initialization Error: Operation now in progress"))
// What the probe found goes with the sentence, and is nil when the condition said the cause and no probe was made.
let refused = NetworkDiagnosis.diagnoseFailure(toHost: "127.0.0.1", port: %(closed)d, condition: "0006:031b")
emit("closedCode", refused.connectError.map { String($0) } ?? "nil")
emit("closedSentence", refused.sentence == NetworkDiagnosis.explainFailure(toHost: "127.0.0.1", port: %(closed)d, condition: "0006:031b") ? "same" : "other")
let rejection = NetworkDiagnosis.diagnoseFailure(toHost: "127.0.0.1", port: %(closed)d, condition: "Association Rejected : 0006:0301")
emit("protocolCode", rejection.connectError.map { String($0) } ?? "nil")
// The notice's sentence, from the catalogs of the user's language, and the log's, in English.
emit("refusedNotice", refused.localizedSentence)
emit("refusedLog", refused.sentence)
emit("rejectedNotice", rejection.localizedSentence)
emit("rejectedLog", rejection.sentence)
emit("unreachableLocal", NetworkDiagnosis.explanation(forErrno: EHOSTUNREACH, host: "192.168.1.9",
                                                      port: 104, isLocalNetwork: true))
emit("unreachablePublic", NetworkDiagnosis.explanation(forErrno: EHOSTUNREACH, host: "8.8.8.8",
                                                       port: 104, isLocalNetwork: false))
emit("timeoutLocal", NetworkDiagnosis.explanation(forErrno: -1, host: "192.168.1.9", port: 104,
                                                  isLocalNetwork: true))
// A failed retrieve: the association was made, so the condition alone says why.
emit("retrieveAbort", NetworkDiagnosis.retrieveExplanation("0006:0317 Peer aborted Association (or never connected)"))
emit("retrieveTimeout", NetworkDiagnosis.retrieveExplanation("0006:0207 DIMSE No data available (timeout in non-blocking mode)"))
emit("retrieveOther", NetworkDiagnosis.retrieveExplanation("0006:020e DIMSE Failed to send message"))
emit("retrieveAbortNotice", NetworkDiagnosis.retrieveExplanation("0006:0317 Peer aborted Association (or never connected)", in: .main))
emit("retrieveOtherNotice", NetworkDiagnosis.retrieveExplanation("0006:020e DIMSE Failed to send message", in: .main))
''' % {'open': open_port, 'closed': closed_port}


def write_catalogs(directory):
    """The catalogs next to a tool, as the app's are in its bundle: an empty
    English one and a Brazilian Portuguese one with two of the sentences."""
    (Path(directory) / 'en.lproj').mkdir()
    (Path(directory) / 'en.lproj/Localizable.strings').write_text('\n', encoding='utf-8')
    (Path(directory) / 'pt-BR.lproj').mkdir()
    (Path(directory) / 'pt-BR.lproj/Localizable.strings').write_text('\n'.join('"%s" = "%s";' % pair for pair in (
        ('Nothing is listening on port %ld at %@. The host answered - it refused the connection - so this is the '
         'port or the node being down, not a network permission.',
         'Nada está escutando na porta %ld de %@. O host respondeu - recusou a conexão -, então o problema é a '
         'porta ou o nó fora do ar, não uma permissão de rede.'),
        ("The peer rejected the DICOM association. Check the called and calling AE titles and the peer's "
         'association policy.',
         'O par rejeitou a associação DICOM. Verifique os títulos AE chamado e chamador e a política de '
         'associação do par.'),
        ('The peer aborted the DICOM association or closed the connection. Check the peer service and its log.',
         'O par abortou a associação DICOM ou fechou a conexão. Verifique o serviço do par e o log dele.'),
        ('The DICOM exchange with the node failed: %@', 'A troca DICOM com o nó falhou: %@'))) + '\n',
        encoding='utf-8')


results = {}
swiftc = subprocess.run(['xcrun', '--sdk', 'macosx', '-f', 'swiftc'], capture_output=True, text=True)
if swiftc.returncode != 0:
    failures.append('no swiftc here: %s' % (swiftc.stderr or '').strip())
else:
    with tempfile.TemporaryDirectory(prefix='horos-network-') as directory:
        # Top-level statements are only allowed in a file called main.swift.
        (Path(directory) / 'main.swift').write_text(DRIVER)
        binary = Path(directory) / 'network'
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary),
                                str(diagnosis), str(Path(directory) / 'main.swift')],
                               capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the diagnosis does not compile:\n%s' % built.stderr[-1500:])
        else:
            run = subprocess.run([str(binary)], capture_output=True, text=True)
            if run.returncode != 0:
                failures.append('the diagnosis driver failed: %s' % run.stderr[-800:])
            for line in run.stdout.splitlines():
                key, _, value = line.partition('\t')
                results[key] = value
            # The same failures read in another language, with the catalogs
            # next to the tool as the app's are in its bundle: the notice's
            # sentence comes from the user's catalog, the log's from the
            # English one, and the toolkit's condition is not translated.
            write_catalogs(directory)
            translated = subprocess.run([str(binary), '-AppleLanguages', '(pt-BR)'], capture_output=True, text=True)
            if translated.returncode != 0:
                failures.append('the diagnosis driver failed in another language: %s' % translated.stderr[-800:])
            for line in translated.stdout.splitlines():
                key, _, value = line.partition('\t')
                results['pt-BR ' + key] = value
listener.close()

if results:
    expected = {
        'unrelatedFSM': 'unknown', 'private10': 'yes', 'private172': 'yes', 'private172low': 'no', 'private192': 'yes',
        'linkLocal': 'yes', 'bonjour': 'yes', 'public': 'no',
        'local fe80::1%en0': 'yes', 'local FE80::1': 'yes', 'local febf::1': 'yes', 'local fd12:3456::1': 'yes',
        'local fc00::1': 'yes', 'local ::ffff:192.168.0.5': 'yes', 'local 192.168.1.5': 'yes', 'local fec0::1': 'no',
        'local 2001:4860:4860::8888': 'no', 'local 2606:4700::1111': 'no', 'local ::ffff:8.8.8.8': 'no',
        'local ::1': 'no', 'local pacs.example.org': 'no',
        'bonjourIPv6': 'yes', 'nameToPrivate': 'yes', 'nameToPublic': 'no', 'nameToNothing': 'no',
        # A real socket: one listening, one not, one name that does not resolve.
        'openProbe': '0', 'closedProbe': '61', 'unresolvable': '-2',
        'closedCode': '61', 'closedSentence': 'same', 'protocolCode': 'nil',
    }
    for key, value in expected.items():
        if results.get(key) != value:
            failures.append('%s is %r, expected %r' % (key, results.get(key), value))
    checks = (
        ('open', ('accepted a diagnostic TCP connection', 'TCP reachability only', '0006:031b')),
        ('tlsTransport', ('TLS connection failed', 'cipher suites')),
        ('tls', ('TLS certificate verification failed', 'trust policy', 'certificate verify failed')),
        ('associationTimeout', ('before the timeout', 'no association rejection was confirmed', 'state 5 event 17')),
        ('rejected', ('peer rejected', 'calling AE titles', '0006:0301')),
        ('closed', ('Nothing is listening', 'not a network permission')),
        ('name', ('could not be resolved',)),
        ('bonjourName', ('could not be resolved', 'Local Network')),
        ('unreachableLocal', ('no route', 'Local Network', 'Sequoia')),
        ('timeoutLocal', ('No answer', 'Local Network')),
        ('retrieveAbort', ('peer aborted the DICOM association', 'its log')),
        ('retrieveTimeout', ('before the timeout', 'no association rejection was confirmed')),
        ('retrieveOther', ('The DICOM exchange with the node failed: 0006:020e DIMSE Failed to send message',)),
    )
    for key, fragments in checks:
        for fragment in fragments:
            if fragment not in results.get(key, ''):
                failures.append('%s does not say %r: %r' % (key, fragment, results.get(key)))
    for key in ('closedInProgress', 'closedOnlyInProgress'):
        if 'now in progress' in results.get(key, '') or 'Nothing is listening' not in results.get(key, ''):
            failures.append('%s tells a connection in progress under a refused one: %r' % (key, results.get(key)))
    if '0006:031b Association Request Failed' not in results.get('closedInProgress', ''):
        failures.append('the other lines of the condition are no longer said: %r' % results.get('closedInProgress'))
    if results.get('closedOnlyInProgress', '').rstrip().endswith('()'):
        failures.append('a condition with nothing left to say leaves empty brackets')
    # The advice is only given where it applies.
    if 'Local Network' in results.get('unreachablePublic', ''):
        failures.append('the local network advice is given for a public address')
    if 'Local Network' in results.get('name', ''):
        failures.append('the local network advice is given for a name that is not of the local network')
    if 'Local Network' in results.get('closed', ''):
        failures.append('a refused connection is blamed on the local network permission')
    # Read in another language: the notice in it, the log in English, and
    # the toolkit's condition as the toolkit gave it in both.
    for key, translated, english in (('refused', 'Nada está escutando na porta', 'Nothing is listening on port'),
                                     ('rejected', 'O par rejeitou a associação DICOM', 'The peer rejected the DICOM association')):
        notice, log = results.get('pt-BR %sNotice' % key, ''), results.get('pt-BR %sLog' % key, '')
        if translated not in notice or english in notice:
            failures.append('the %s notice is not in the language of the user: %r' % (key, notice))
        if english not in log or translated in log:
            failures.append('the %s log line is not in English: %r' % (key, log))
        if results.get('%sNotice' % key) != results.get('%sLog' % key):
            failures.append('without a catalog of the language the %s notice and log differ' % key)
    if '(0006:031b)' not in results.get('pt-BR refusedNotice', '') or '0006:0301' not in results.get('pt-BR rejectedNotice', ''):
        failures.append('the notice in another language drops the condition of the toolkit')
    # The notice of a failed retrieve never shows the toolkit's English alone.
    if 'O par abortou a associação DICOM' not in results.get('pt-BR retrieveAbortNotice', '') \
            or 'Peer aborted' in results.get('pt-BR retrieveAbortNotice', ''):
        failures.append('the notice of an aborted retrieve is not in the language of the user: %r'
                        % results.get('pt-BR retrieveAbortNotice'))
    if not results.get('pt-BR retrieveOtherNotice', '').startswith('A troca DICOM com o nó falhou: 0006:020e'):
        failures.append('another retrieve failure is not said in a sentence of the user\'s language: %r'
                        % results.get('pt-BR retrieveOtherNotice'))
    if results.get('pt-BR retrieveAbort') != results.get('retrieveAbort'):
        failures.append('the English reason of a retrieve depends on the language of the user')
    if results.get('pt-BR closed') != results.get('closed'):
        failures.append('explainFailure, the sentence of the log, is said in the language of the user: %r'
                        % results.get('pt-BR closed'))

# --- the condition is no longer thrown away ----------------------------------
association = node[node.index('var condition = waitFor(association: association, wait: wait)'):]
association = association[:association.index('if association.acceptedPresentationContextCount == 0')]
if re.search(r'\n\s*condition = IsiXDCMTKError\.error\(for: \.illegalParameter\)\n\s*}\n\s*//', association) is None:
    failures.append('the association condition is overwritten again')
if 'if !association.hasAssociation && condition == nil {' not in association:
    failures.append('the fallback no longer keeps the reason the thread reported')

# --- and both association failures explain themselves ------------------------
# The query says a rejected and a failed association in one statement.
# It asks for the diagnosis with what the TCP probe found, which the row of a
# node that is being verified says; the sentence is the one explainFailure gives.
if (association.count('NetworkDiagnosis.diagnoseFailure(') != 1 or '"Association Rejected : "' not in association
        or '"Association Request Failed : "' not in association):
    failures.append('the query does not explain both a rejected and a failed association')
if (scu.count('NetworkDiagnosis.diagnoseFailure(') != 1 or '"Association Rejected ' not in scu
        or '"Association Request Failed ' not in scu):
    failures.append('the send does not explain both a rejected and a failed association')
# The send's alert and the plugin's C-FIND (a plugin, the Modality Worklist
# window) give the sentence in the user's language; their logs keep the English.
if 'reason: diagnosis.localizedSentence, logReason: diagnosis.sentence)' not in scu:
    failures.append('the send does not tell the diagnosis in the language of the user, and log it in English')
adapter = (root / 'Horos/Sources/IsiXNetworkAdapter.swift').read_text()
find = adapter[adapter.index('enum PluginCFind {'):]
if (find.count('NetworkDiagnosis.diagnoseFailure(') != 1 or 'explainFailure' in find
        or 'IsiXPluginError.networkFailure(diagnosis.localizedSentence)' not in find
        or 'failed: %@", called, diagnosis.sentence)' not in find):
    failures.append('the C-FIND of a plugin does not tell the diagnosis in the language of the user, and log it in English')
# A plugin's send: the plugin is given the send's reason, in the user's
# language; the application logs the English one, and the legacy bridge, which
# has only what the plugin is given, logs no reason.
send = adapter[adapter.index('nonisolated func send(_ request: IsiXSendRequest'):adapter.index('private func databaseFilePaths(')]
if ('reason = failure.reason' not in send or 'logReason = failure.logReason' not in send
        or 'files were not sent: %@", id, paths.count - sent, paths.count, logReason)' not in send):
    failures.append('the send of a plugin does not log its reason in English')
bridge = (root / 'IsiXLegacyBridge/Sources/IsiXLegacyNetworkBridge.swift').read_text()
if 'failureReason' in bridge:
    failures.append('the legacy bridge logs the reason a plugin is given, in the language of the user')

# --- what a plugin reads, run ------------------------------------------------
# The adapter's own lines - the send from the store's failure to the result,
# the C-FIND from its failed association to the error - run with the plugin
# kit and the catalogs of another language: the plugin reads the reason in the
# user's language, by the error's localizedDescription and by the result's
# failureReason, and the log line under it stays in English.
PLUGIN_DRIVER = '''
import Foundation

func emit(_ key: String, _ value: String) { print(key + "\\t" + value) }

// Only what the adapter's lines use of the application.
struct StoreSendFailure: Error {
    enum Category { case store, secureStore, network, generic }
    let category: Category
    let reason: String
    let logReason: String
}
enum LogText { static func error(_ error: any Error) -> String { String(describing: error) } }
struct SendReport {
    let sentCount: Int
    let lastFailureIsFileLevel = false
}
struct Store {
    let report: SendReport
    let openedAssociation = false
    // The store's failed association, as the send raises it.
    func sendFiles() throws {
        let diagnosis = NetworkDiagnosis.diagnoseFailure(toHost: "127.0.0.1", port: @CLOSED@, condition: "Association Request Failed 0006:031b")
        throw @FAILURE@
    }
}

func send(_ store: Store, id: String, paths: [String]) throws -> IsiXSendResult {
@SEND@
}

func find(host: String, port: Int32, called: String, condition: String) throws {
    let what = "Association Request Failed : "
    let failure = (conditionDescription: condition, step: 0)
@FIND@
}

func told(_ body: () throws -> Void) -> String {
    do { try body(); return "no error" } catch { return error.localizedDescription }
}

emit("sendNothing", told { _ = try send(Store(report: SendReport(sentCount: 0)), id: "NODE", paths: ["a", "b"]) })
emit("sendPartial", told { emit("partialReason", try send(Store(report: SendReport(sentCount: 1)), id: "NODE", paths: ["a", "b"]).failureReason ?? "none") })
emit("find", told { try find(host: "127.0.0.1", port: @CLOSED@, called: "WORKLIST", condition: "0006:031b") })
'''


def lines_between(source, start, end):
    at = source.find(start)
    stop = source.find(end, at)
    return source[at:stop + len(end)] if at >= 0 and stop >= 0 else None


send_lines = lines_between(send, 'var reason: String?, logReason: String?',
                           'return IsiXSendResult(sent: sent, failed: paths.count - sent, failureReason: reason)')
find_lines = lines_between(find, 'let diagnosis = NetworkDiagnosis.diagnoseFailure(toHost: host',
                           'throw IsiXPluginError.networkFailure(diagnosis.localizedSentence)')
raised = re.search(r'throw (StoreSendFailure\(category: \.\w+, reason: diagnosis\.localizedSentence, '
                   r'logReason: diagnosis\.sentence\))', scu)
told = {}
if not (send_lines and find_lines and raised):
    failures.append('the lines that hand a plugin its reason are no longer where this reads them')
elif swiftc.returncode == 0:
    with tempfile.TemporaryDirectory(prefix='horos-plugin-network-') as directory:
        (Path(directory) / 'main.swift').write_text(
            PLUGIN_DRIVER.replace('@SEND@', send_lines).replace('@FIND@', find_lines)
            .replace('@FAILURE@', raised.group(1)).replace('@CLOSED@', str(closed_port)))
        binary = Path(directory) / 'plugin'
        kit = sorted(str(path) for path in (root / 'IsiXPluginKit/Sources').glob('*.swift'))
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary), str(diagnosis), *kit,
                                str(Path(directory) / 'main.swift')], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the adapter lines a plugin is told by do not compile:\n%s' % built.stderr[-1500:])
        else:
            write_catalogs(directory)
            run = subprocess.run([str(binary), '-AppleLanguages', '(pt-BR)'], capture_output=True, text=True)
            if run.returncode != 0:
                failures.append('the plugin driver failed: %s' % run.stderr[-800:])
            for line in run.stdout.splitlines():
                key, _, value = line.partition('\t')
                told[key] = value
            told['log'] = run.stderr
if told:
    for key in ('sendNothing', 'partialReason', 'find'):
        if 'Nada está escutando na porta %d' % closed_port not in told.get(key, '') or 'Nothing is listening' in told.get(key, ''):
            failures.append('a plugin is not told the %s failure in the language of the user: %r' % (key, told.get(key)))
    if told.get('sendPartial') != 'no error':
        failures.append('a send that sent some files throws instead of returning its reason: %r' % told.get('sendPartial'))
    log = told['log']
    for line in ('files were not sent: Nothing is listening on port %d' % closed_port,
                 'C-FIND association with WORKLIST failed: Nothing is listening on port %d' % closed_port):
        if line not in log:
            failures.append('the log does not keep the English under what the plugin is told: %r' % line)
    if 'Nada está escutando' in log:
        failures.append('the log line under a plugin\'s failure is in the language of the user')

# --- the permission is declared ----------------------------------------------
info = plistlib.loads((root / 'Horos/Info.plist').read_bytes())
description = info.get('NSLocalNetworkUsageDescription')
if not description:
    failures.append('Info.plist does not declare why the application needs the local network')
elif 'DICOM' not in description:
    failures.append('the local network description does not say what it is for: %r' % description)

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: a node that cannot be reached is told apart from one that refuses the association, '
      'and a local address that will not route names the Local Network permission')
