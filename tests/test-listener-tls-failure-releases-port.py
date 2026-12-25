#!/usr/bin/env python3
"""Every way the TLS listener's set-up fails closes its port and frees its TLS layer.

The listener opens the network - the listening socket - before it builds the
TLS layer. Most of the TLS set-up's error exits once returned without dropping
the network or deleting the layer: with "Activate DICOM TLS Listener" on and
no private key, the Listener preferences said the TLS settings could not be
applied, and the TLS port stayed in LISTEN, accepting connections nothing
answered, until the app quit. Turning TLS on again after fixing the settings
could then run into the app's own port.

The listener is Swift (DCMTKQueryRetrieveSCP.swift) and reaches DCMTK through
its adapter's IsiXDCMTKListener, in steps that each fail with an NSError. In
the sources: every way out of the Swift TLS set-up is a failure the listener
answers by showing the error, closing the adapter's listener and reporting it
not listening because of its TLS settings; the adapter's close drops the
network before it deletes the layer.

The key, the certificate and the folder of trusted certificates that the listener
exports from the Keychain have the same paths at every start, and the export keeps
what it finds there. Left by a set-up that failed, they went with the identity
chosen next: its key was checked against the former certificate, and refused,
until the app was opened again. The listener's own code runs here over files, with
stand-ins for DCMTK, the Keychain and the preferences: after each failure, and
after a normal end, none of the three is left, and the next start loads the
identity chosen meanwhile, also when files of another origin were there.

The adapter itself runs here against the real DCMTK and OpenSSL archives,
after the network has been opened on a port, once for each way the set-up can
fail and once for success:

- a trusted certificate that does not load (named in the error), a missing
  private key, a missing certificate, a key and a certificate that do not
  match, a cipher suite that is refused, and a layer attached before it was
  made: each step fails with an NSError naming it, and closing the listener
  closes the port, which another listener then opens;
- with a matching key and certificate, the set-up goes through with the port
  still listening, until the listener is closed.
"""
import re
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from dcmtk_build import ROOT  # noqa: E402
import dcmtk_scp_adapter  # noqa: E402

failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


# --- the sources ----------------------------------------------------------------
listener = (ROOT / 'Horos/Sources/DCMTKQueryRetrieveSCP.swift').read_text()
run = listener[listener.index('    @objc func run() {'):listener.index('    private func setUpTLS(')]
opened, tls = run.find('try listener.openNetwork()'), run.find('if secure, let message = setUpTLS(listener) {')
check(-1 < opened < tls, 'the network is no longer opened before the TLS set-up')
branch = run[tls:run.index('\n        }\n', tls)]
for step in ('Self.displayListenerError(message)', '_ = listener.close()',
             'ListenerStatus.setNotListening(reason: ListenerStatus.tlsSettingsReason, tls: true)', 'return'):
    check(step in branch, f'a TLS set-up that fails no longer does {step}')
setup = listener[listener.index('    private func setUpTLS('):]
setup = setup[:setup.index('\n    }\n')]
# The closure that picks the cipher suites returns its own values.
suites = setup.find('.compactMap { suite -> String? in')
if suites > -1:
    setup = setup[:suites] + setup[setup.index('\n        }\n', suites):]
exits = re.findall(r'\breturn (\S+)', setup)
check(len(exits) == 8 and exits[-1] == 'nil' and all(value.startswith('"') for value in exits[:-1]),
      f'the TLS set-up has {len(exits)} exits; expected 7 failures, each a message, and nil at its end: {exits}')
adapter = (ROOT / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKQueryRetrieveSCP.mm').read_text()
close = adapter[adapter.index('- (NSError *)close'):]
close = close[:close.index('\n}\n')]
check(-1 < close.find('ASC_dropNetwork(&_network)') < close.find('delete _layer;') < close.find('_layer = NULL;'),
      'the adapter\'s close no longer drops the network, then frees the layer that it may still point at')

# --- the exported files ------------------------------------------------------------
LISTENER_STAND_INS = r'''
import Foundation

/// The Keychain: the identity chosen, whether its key can be exported, and the trusted certificate.
nonisolated(unsafe) var identity = "A", keyIsExportable = true, authority = "CA1"
/// The step that fails, and what the listener loaded when it last served.
nonisolated(unsafe) var failing = "", loaded = [String](), served = 0, messages = [String]()
let folder = CommandLine.arguments[1] + "/"

struct Failure: Error {}
let IsiXDCMTKListenerFileKey = "file", IsiXDCMTKOperationKey = "operation", IsiXDCMTKConditionTextKey = "text"
enum IsiXDCMTKError { static func conditionDescription(ofError error: Error) -> String { "" } }
final class IsiXDCMTKListener {
    func step(_ name: String) throws { if failing == name { throw Failure() } }
    func contents(_ path: String) throws -> String { try String(contentsOfFile: path, encoding: .utf8) }
    func createTLSLayer() throws { loaded = []; try step("createTLSLayer") }
    func addTrustedCertificateFiles(_ files: [String]) throws { try step("trusted"); loaded += try files.map(contents) }
    func setPrivateKeyFile(_ key: String, certificateFile: String, password: String) throws {
        let pair = [try contents(key), try contents(certificateFile)]
        guard pair[0] == pair[1] else { throw Failure() }
        loaded += pair
    }
    func setCipherSuites(_ suites: [String], verification: Int32) throws { try step("suites") }
    func attachTLSLayer() throws { try step("attach") }
    func configure() throws { try step("configure") }
    func openNetwork() throws { try step("openNetwork") }
    func serve(until: () -> Bool) { served += 1 }
    func close() -> Error? { nil }
}
enum TLSVerificationPolicy { static let verify = 0, require = 1; static func normalise(_ value: Int) -> Int { value } }
struct Suite { var stringValue: String?; var boolValue: Bool }
enum Value { case dictionary([String: Suite]), number(Int); var intValue: Int? { 0 } }
struct Preferences {
    subscript(key: Int) -> Value? { nil }
    subscript(key: String) -> [Value]? { nil }
}
enum NetworkPreferences { static let tlsListenerCertificateVerification = 0, tlsListenerCipherSuites = "" }
struct PreferencesSource { let preferences = Preferences(); static let process = PreferencesSource() }
let TLS_KEYCHAIN_IDENTITY_NAME_SERVER = "server"
func export(_ text: String, _ path: String) {
    if !FileManager.default.fileExists(atPath: path) { try! text.write(toFile: path, atomically: true, encoding: .utf8) }
}
enum DICOMTLS {
    static func keyPath(forLabel label: String, withStringID id: String) -> String { folder + label + id + ".key" }
    static func certificatePath(forLabel label: String, withStringID id: String) -> String { folder + label + id + ".pem" }
    static func trustedCertificatesFolder(withStringID id: String) -> String { folder + "trusted" + id }
    static func privateKeyPassword() -> String { "" }
    static func generateCertificateAndKey(forLabel label: String, withStringID id: String) {
        export(identity, certificatePath(forLabel: label, withStringID: id))
        if keyIsExportable { export(identity, keyPath(forLabel: label, withStringID: id)) }
    }
}
enum KeychainExport {
    static func exportTrustedCertificates(toDirectory directory: String) {
        if FileManager.default.fileExists(atPath: directory) { return }
        try! FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
        export(authority, directory + "/0_0.pem")
    }
}
enum ListenerAETitleRules { static let turnOffAdvice = ""; static func problem(with title: String) -> String? { nil } }
enum ListenerStatus {
    static let tlsSettingsReason = "", settingsReason = ""
    static func setNotListening(reason: String, tls: Bool) {}
    static func setListening(port: Int, tls: Bool) {}
    static func setEnded(tls: Bool) {}
}
final class Serving { func withLock(_ body: (inout (plain: Bool, tls: Bool)) -> Void) { var state = (plain: false, tls: false); body(&state) } }

final class SCP {
    static let serving = Serving(), tlsStringID = "StoreSCPTLS"
    static func displayListenerError(_ message: String) { messages.append(message) }
    let secure = true, listenerPort: Int32 = 0, stateLock = NSLock()
    var isRunning = false
    var isAborted: Bool { true }
    func run(_ listener: IsiXDCMTKListener) {
        let settings = (aeTitle: "ISIX", port: 0)
'''

LISTENER_MAIN = r'''
}

var problems = 0
func check(_ condition: Bool, _ what: String) { if !condition { problems += 1; print("FAIL: \(what)") } }
func left() -> [String] { try! FileManager.default.contentsOfDirectory(atPath: folder).sorted() }
func start(failing step: String = "") -> [String]? {
    failing = step
    let before = served
    SCP().run(IsiXDCMTKListener())
    return served > before ? loaded : nil
}
check(start() == ["CA1", "A", "A"] && left().isEmpty, "a normal end leaves \(left())")
for step in ["createTLSLayer", "trusted", "suites", "attach", "configure"] {
    (identity, authority) = ("A", "CA1")
    check(start(failing: step) == nil, "\(step) does not fail")
    check(left().isEmpty, "a failure of \(step) leaves \(left())")
    (identity, authority) = ("B", "CA2")
    let next = start()
    check(next == ["CA2", "B", "B"], "after a failure of \(step) the next start loads \(next ?? messages.suffix(1))")
}
(identity, keyIsExportable) = ("C", false)
check(start() == nil && left().isEmpty, "a key that cannot be exported leaves \(left())")
(identity, keyIsExportable) = ("D", true)
check(start() == ["CA2", "D", "D"], "the identity chosen after one whose key cannot be exported is not loaded: \(messages)")
export("old", DICOMTLS.certificatePath(forLabel: TLS_KEYCHAIN_IDENTITY_NAME_SERVER, withStringID: SCP.tlsStringID))
KeychainExport.exportTrustedCertificates(toDirectory: DICOMTLS.trustedCertificatesFolder(withStringID: SCP.tlsStringID))
authority = "CA3"
check(start() == ["CA3", "D", "D"], "files that were there before the start are loaded: \(loaded)")
exit(problems == 0 ? 0 : 1)
'''

if not failures:
    # From the comment before the first way out of the set-up to the end of the class's set-up methods.
    after_open = listener.index('        // Every way out of the set-up closes')
    methods = listener[after_open:listener.index('    /// Shown in the notices panel')]
    with tempfile.TemporaryDirectory(prefix='isix-tls-files-') as directory:
        p = Path(directory)
        (p / 'main.swift').write_text(LISTENER_STAND_INS + methods + LISTENER_MAIN)
        (p / 'files').mkdir()
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(p / 'main.swift'), '-o', str(p / 'listener')], check=True)
        ran = subprocess.run([str(p / 'listener'), str(p / 'files')], capture_output=True, text=True, timeout=60)
        if ran.returncode:
            failures.append('the exported TLS files:\n' + ran.stdout + ran.stderr[-2000:])

DRIVER = r'''
#import <Foundation/Foundation.h>
#import "IsiXDCMTKQueryRetrieveSCP.h"
#import "IsiXDCMTKError.h"
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>

@interface Host : NSObject <IsiXDCMTKListenerHost>
@end
@implementation Host
- (id<IsiXDCMTKSCPDatabase>)databaseForCallingAETitle:(NSString *)callingAETitle { return nil; }
- (IsiXDCMTKMoveDestination *)moveDestinationForAETitle:(NSString *)aeTitle peerAddress:(NSString *)peerAddress { return nil; }
- (BOOL)answersCommand:(IsiXDCMTKListenerCommand)command fromAddress:(NSString *)peerAddress { return YES; }
- (NSUInteger)maximumConcurrentAssociations { return 1; }
- (BOOL)isListenerAETitle:(NSData *)calledAETitle { return YES; }
- (uint16_t)finalStatusOfGet:(uint16_t)proposed completed:(NSUInteger)completed failed:(NSUInteger)failed
                    warnings:(NSUInteger)warnings { return proposed; }
- (void)associationEndedWithError:(NSError *)error message:(NSString *)message {}
- (void)startAssociationThread:(NSThread *)thread peer:(NSString *)peer { [thread start]; }
- (void)association:(NSString *)peer willServe:(IsiXDCMTKListenerCommand)command secure:(BOOL)secure {}
- (void)associationDidEnd {}
@end

static IsiXDCMTKListener *makeListener(int port)
{
    IsiXDCMTKListenerSettings *settings = [IsiXDCMTKListenerSettings new];
    settings.port = port;
    settings.aeTitle = @"TLSSCP";
    settings.timeout = 10;
    settings.connectionTimeout = 5;
    settings.maxAssociations = 1;
    settings.secureConnection = YES;
    return [[IsiXDCMTKListener alloc] initWithSettings:settings host:[Host new]];
}

static bool listening(int port)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address = {};
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    bool connected = connect(s, (struct sockaddr *)&address, sizeof address) == 0;
    close(s);
    return connected;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSString *kase = @(argv[1]);
        int port = atoi(argv[2]);
        NSString *folder = @(argv[3]);
        NSString *pair = [kase isEqualToString:@"mismatch"] ? @"other" : @"server";
        NSString *key = [folder stringByAppendingPathComponent:[kase isEqualToString:@"no-key"] ? @"missing.key" : @"server.key"];
        NSString *certificate = [folder stringByAppendingPathComponent:
            [kase isEqualToString:@"no-certificate"] ? @"missing.pem" : [pair stringByAppendingString:@".pem"]];
        NSString *bad = [folder stringByAppendingPathComponent:@"bad.pem"];
        [@"not a certificate" writeToFile:bad atomically:NO encoding:NSUTF8StringEncoding error:NULL];

        IsiXDCMTKListener *listener = makeListener(port);
        NSError *error = nil;
        if (![listener openNetwork:&error]) { printf("BIND %s\n", error.localizedDescription.UTF8String); return 3; }
        const bool before = listening(port);
        NSString *failed = nil, *file = nil;
        BOOL ok = YES;
        if (![kase isEqualToString:@"transport-layer"]) ok = [listener createTLSLayer:&error];
        if (ok && [kase isEqualToString:@"trusted-certificate"]) ok = [listener addTrustedCertificateFiles:@[bad] error:&error];
        if (ok && ![kase isEqualToString:@"transport-layer"])
            ok = [listener setPrivateKeyFile:key certificateFile:certificate password:@"" error:&error];
        if (ok && ![kase isEqualToString:@"transport-layer"])
            ok = [listener setCipherSuites:[kase isEqualToString:@"cipher-suites"] ? @[@"NOT-A-CIPHER-SUITE"] : @[]
                              verification:2 error:&error];
        if (ok) ok = [listener attachTLSLayer:&error];
        if (!ok) {
            failed = error.userInfo[IsiXDCMTKOperationKey];
            file = error.userInfo[IsiXDCMTKListenerFileKey];
        }
        const bool during = listening(port);
        NSError *closed = [listener close];
        const bool after = listening(port);
        IsiXDCMTKListener *again = makeListener(port);
        const bool reopened = [again openNetwork:NULL] && listening(port);
        [again close];
        printf("%s\tok=%d step=%s file=%s domain=%d listeningBefore=%d listeningDuring=%d closed=%d listeningAfter=%d reopened=%d\n",
               kase.UTF8String, ok, failed.UTF8String ?: "-", file.lastPathComponent.UTF8String ?: "-",
               [error.domain isEqualToString:IsiXDCMTKErrorDomain], before, during, closed == nil, after, reopened);
    }
    return 0;
}
'''

EXPECTED = {
    'trusted-certificate': ('addTrustedCertificateFile', 'bad.pem'),
    'no-key': ('setPrivateKeyFile', 'missing.key'),
    'no-certificate': ('setCertificateFile', 'missing.pem'),
    'mismatch': ('checkPrivateKeyMatchesCertificate', 'other.pem'),
    'cipher-suites': ('HorosConfigureTLSCipherSuites', '-'),
    'transport-layer': ('ASC_setTransportLayer', '-'),
}

if not failures:
    with tempfile.TemporaryDirectory(prefix='horos-tls-port-') as directory:
        p = Path(directory)
        executable = dcmtk_scp_adapter.build(p, DRIVER)
        (p / 'openssl.cnf').write_text('[req]\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\n[ext]\nbasicConstraints=critical,CA:TRUE\n')
        for name in ('server', 'other'):
            subprocess.run([dcmtk_scp_adapter.openssl(), 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-sha256', '-days', '1',
                            '-subj', '/CN=Horos synthetic TLS ' + name, '-config', str(p / 'openssl.cnf'),
                            '-keyout', str(p / (name + '.key')), '-out', str(p / (name + '.pem'))], check=True, capture_output=True)
        for kase in (*EXPECTED, 'success'):
            for attempt in range(5):
                with socket.socket() as probe:
                    probe.bind(('127.0.0.1', 0))
                    port = probe.getsockname()[1]
                run = subprocess.run([str(executable), kase, str(port), str(p)], capture_output=True, text=True, timeout=60)
                if run.returncode != 3:
                    break
            line = next((l for l in run.stdout.splitlines() if l.startswith(kase + '\t')), None)
            if run.returncode != 0 or line is None:
                failures.append(f'{kase}: the driver stopped (exit {run.returncode}): {run.stdout[-500:]} {run.stderr[-1500:]}')
                continue
            result = dict(item.split('=', 1) for item in line.split('\t', 1)[1].split(' '))
            check(result['listeningBefore'] == '1', f'{kase}: the port was not listening before the TLS set-up')
            check(result['closed'] == '1' and result['listeningAfter'] == '0', f'{kase}: closing the listener did not close its port: {line}')
            check(result['reopened'] == '1', f'{kase}: another listener could not open the port again: {line}')
            if kase == 'success':
                check(result['ok'] == '1' and result['listeningDuring'] == '1', f'success: the TLS set-up did not go through: {line}')
            else:
                step, file = EXPECTED[kase]
                check(result['ok'] == '0' and result['domain'] == '1', f'{kase}: the TLS set-up went through: {line}')
                check(result['step'] == step and result['file'] == file, f'{kase}: the error names {result["step"]}, {result["file"]}; '
                      f'expected {step}, {file}')
            print(line)

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('PASS: each failure of the TLS set-up is an NSError naming its step, closing the listener frees the port, and no exported file is left; success keeps the port')
