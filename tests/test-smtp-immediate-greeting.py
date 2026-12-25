#!/usr/bin/env python3
"""SMTPClient sends its first command to a server that greets at once.

A server that greets as soon as it accepts the connection, as a relay on the
same machine or the same network does, can have its greeting read before the
client's side of the connection is ready to write. The stream-based client
wrote its HELO anyway and blocked the thread that would have delivered the
event freeing it: in about half of the sessions the server never got a
command. Over Network.framework the client writes through the connection's
own queue; the case stays, against the same immediate greeting.

SMTPClient.swift and SMTPConnection.swift are compiled as they are, with the
IsiXMail module, and a driver that sends one message to a fake SMTP server
this script runs on 127.0.0.1; nothing leaves the machine and nothing reads
the user's Mail accounts or Keychain (the driver runs with CFFIXED_USER_HOME
in a temporary folder). Each session must reach QUIT:
- IMMEDIATE_RUNS sessions whose server greets the moment it accepts;
- DELAYED_RUNS sessions whose server waits 0.3 s first (control);
- one whose server waits LATE_GREETING seconds, with the waits of the
  application, without TLS and, on a port where the server speaks first (as on
  25 and 587), with TLS if possible.

A server that goes silent, before it greets, in the middle of the conversation
or once it has the whole message, ends the attempt in the time given to it,
here a short one: alone the delivery fails and says that it timed out; before
a port that works, the message goes to that one, with the same Message-ID.

A message the server took stays delivered when the QUIT after it is refused.

The comparison with the stream-based client of an earlier revision is
tests/test-smtp-network-framework.py.

The real NSData/NSString N2 categories also verify MD5/SHA-256 known vectors
and SDK selectors. Four authenticated local sessions check CRAM-MD5
wire compatibility, including the HMAC branch for secrets longer than 64 bytes,
and AUTH in the intermediate and final EHLO lines. No command may
arrive before the server finishes its multiline EHLO response.
"""
from pathlib import Path
import os
import base64
import hashlib
import hmac
import shutil
import select
import socket
import subprocess
import sys
import tempfile
import threading
import time

SKIPPED = 2
IMMEDIATE_RUNS = 20
DELAYED_RUNS = 3
LATE_GREETING = 3.0
SESSION_TIMEOUT = 4.0

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402
import former_sdk_objects

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc, clang)', file=sys.stderr)
    sys.exit(SKIPPED)


OBJC_SOURCES = ['Horos/Sources/HorosObjCException.m']
SMTP_SOURCES = ['SMTPClient.swift', 'SMTPConnection.swift']

SHIM_H = r'''
#import <Foundation/Foundation.h>
extern void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);
'''

# Compile real NSData/NSString N2 categories; only the logger needs a shim.
SHIM_M = r'''
#import "Shim.h"
void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf) { NSLog(@"%s: %@", pf, e); }
'''

BRIDGING = '''#define HOROS_BRIDGING_HEADER 1
#import <Cocoa/Cocoa.h>
#import "HorosObjCException.h"
#import "SMTPClient.h"
#import "Shim.h"
'''

DRIVER = r'''
import Foundation
import IsiXMail

let arguments = CommandLine.arguments
// "delivery", home, ports, TLS mode, "usual" or "short" waits: how it ended is printed.
if arguments[1] == "delivery" {
    guard NSHomeDirectory() == arguments[2] else {
        print("FAIL: the home folder is \(NSHomeDirectory()), not the temporary \(arguments[2])")
        exit(3)
    }
    let ports = arguments[3].split(separator: ",").map { Int($0)! }
    var timeouts = SMTPTimeouts()
    timeouts.plainTextPorts = Set(ports)
    if arguments[5] == "short" {
        timeouts.greeting = 0.5
        timeouts.reply = 0.5
        timeouts.acceptance = 2
    }
    let message = SMTPMessage(sender: SMTPAddress(email: "sender@example.test"), recipients: [SMTPAddress(email: "user@example.test")],
                              subject: "IsiX SMTP test", body: "<p>Synthetic message</p>")
    let session = SMTPSession(tlsMode: SMTPTLSMode(clientValue: Int(arguments[4])!), credentials: nil, hostname: "client.test", message: message)
    let start = Date()
    SMTPDelivery(host: "127.0.0.1", ports: ports.map { .success($0) }, session: session, timeouts: timeouts).start { result in
        switch result {
        case .delivered: print("delivered")
        case let .failed(error, streamError): print("failed:", error?.reason ?? streamError ?? "-")
        }
        print("seconds:", Date().timeIntervalSince(start))
        exit(0)
    }
    dispatchMain()
}
if arguments[1] == "digests" {
    let vectors = [
        ("", "D41D8CD98F00B204E9800998ECF8427E", "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855"),
        ("abc", "900150983CD24FB0D6963F7D28E17F72", "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD"),
        ("message digest", "F96B697D7CB7938D525A2F31AAF161D0", "F7846F55CF23E14EEBEAB5B4E1550CAD5B509E3348FBC4EFA3A1413D393CB650")
    ]
    for (text, md5, sha256) in vectors {
        let data = NSData(data: Data(text.utf8))
        // Use selectors too: these are the SDK and SMTP contracts.
        let legacy = data.perform(NSSelectorFromString("md5"))!.takeUnretainedValue() as! NSData
        let modern = data.perform(NSSelectorFromString("sha256"))!.takeUnretainedValue() as! NSData
        precondition(legacy.length == 16 && legacy.hex() == md5)
        precondition(modern.length == 32 && modern.hex() == sha256)
        precondition((text as NSString).md5() as String == md5)
    }
    precondition(("abc\0suffix" as NSString).md5() as String == vectors[1].1)
    let binary = NSData(data: Data([0, 255, 128, 0, 1]))
    precondition(binary.md5().hex() == "0716C7949889EA26BA235A63FBFDF78C")
    precondition(binary.sha256().hex() == "F44E17001248AB2D345368DDDF19DF566246BDA5C8822752D448A0C6BE59EC43")
    print("PASS: MD5/SHA-256 vectors, SDK selectors, binary data and NSString NUL compatibility")
    exit(0)
}
guard NSHomeDirectory() == arguments[1] else {
    print("FAIL: the home folder is \(NSHomeDirectory()), not the temporary \(arguments[1])")
    exit(3)
}
SMTPClient.client(withServerAddress: "127.0.0.1", ports: [NSNumber(value: Int(arguments[2])!)],
                  tlsMode: 0, username: arguments.count > 3 ? "tim" : nil,
                  password: arguments.count > 3 ? arguments[3] : nil)
    .sendMessage("<p>Synthetic message</p>", withSubject: "Horos SMTP test",
                 from: "Sender <sender@example.test>", to: "user@example.test")
// The session runs on SMTPClient's own thread: the test closes stdin once
// its server has seen it through, or has given up on it.
_ = readLine()
'''


class FakeSMTPServer:
    """One SMTP session on 127.0.0.1, recorded. Nothing is relayed."""

    def __init__(self, greeting_delay, secret=None, auth_on_final_line=False, silent_at=None, quit_reply='221 bye'):
        # The command, 'greeting' or '.' from which on nothing is answered.
        self.silent_at = silent_at
        self.quit_reply = quit_reply
        self.message = []
        self.secret = secret
        self.auth_on_final_line = auth_on_final_line
        self.early_command = False
        self.authenticated = False
        self.greeting_delay = greeting_delay
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.bind(('127.0.0.1', 0))
        self.listener.listen(1)
        self.listener.settimeout(SESSION_TIMEOUT)
        self.port = self.listener.getsockname()[1]
        self.commands = []
        self.delivered = False
        self.quit = False
        self.done = threading.Event()
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        try:
            connection, _ = self.listener.accept()
        except OSError:
            self.done.set()
            return
        connection.settimeout(SESSION_TIMEOUT)
        reader = connection.makefile('rb')

        silent = self.silent_at == 'greeting'

        def reply(line):
            if not silent:
                connection.sendall(line.encode() + b'\r\n')

        try:
            if self.greeting_delay:
                time.sleep(self.greeting_delay)
            reply('220 fake.localhost ESMTP test server')
            in_data = False
            awaiting_auth = False
            for raw in reader:
                line = raw.decode('utf-8', 'replace').rstrip('\r\n')
                if in_data:
                    if line == '.':
                        in_data = False
                        self.delivered = True
                        silent = silent or self.silent_at == '.'
                        reply('250 queued nowhere')
                    else:
                        self.message.append(line)
                    continue
                self.commands.append(line)
                if awaiting_auth:
                    challenge = b'<1896.697170952@postoffice.reston.mci.net>'
                    # RFC 2195 writes the digest in lower-case hexadecimal.
                    digest = hmac.new(self.secret.encode(), challenge, hashlib.md5).hexdigest()
                    self.authenticated = base64.b64decode(line).decode() == 'tim ' + digest
                    reply('235 authenticated' if self.authenticated else '535 invalid response')
                    awaiting_auth = False
                    continue
                verb = line.split(' ', 1)[0].upper()
                silent = silent or verb == self.silent_at
                if verb == 'EHLO' and self.secret is not None:
                    reply('250-fake.localhost')
                    if not self.auth_on_final_line:
                        reply('250-AUTH CRAM-MD5')
                    # Leave the response incomplete briefly: the client must
                    # collect capabilities without advancing to AUTH yet.
                    self.early_command = bool(select.select([connection], [], [], 0.05)[0])
                    reply('250 AUTH CRAM-MD5' if self.auth_on_final_line else '250 ok')
                elif line == 'AUTH CRAM-MD5':
                    awaiting_auth = True
                    reply('334 ' + base64.b64encode(b'<1896.697170952@postoffice.reston.mci.net>').decode())
                elif verb in ('HELO', 'EHLO', 'MAIL', 'RCPT'):
                    reply('250 ok')
                elif verb == 'DATA':
                    in_data = True
                    reply('354 go on')
                elif verb == 'QUIT':
                    self.quit = True
                    reply(self.quit_reply)
                    break
                else:
                    reply('502 not here')
        except OSError:
            pass
        finally:
            connection.close()
            self.listener.close()
            self.done.set()


def run(command):
    return subprocess.run(command, check=True, capture_output=True)


with tempfile.TemporaryDirectory(prefix='horos-smtp-809-') as tmp:
    tmp = Path(tmp)
    for name in SMTP_SOURCES:
        (tmp / name).write_bytes((root / 'Nitrogen/Sources' / name).read_bytes())
    for name in ('NSData+N2.swift', 'NSString+N2.swift', 'NSMutableString+N2.swift'):
        (tmp / name).write_bytes((root / 'Nitrogen/Sources' / name).read_bytes())
    for path in OBJC_SOURCES:
        (tmp / Path(path).name).write_bytes((root / path).read_bytes())
    (tmp / 'Shim.h').write_text(SHIM_H)
    (tmp / 'Shim.m').write_text(SHIM_M)
    (tmp / 'Bridging.h').write_text(BRIDGING)
    (tmp / 'main.swift').write_text(DRIVER)
    harness = tmp / 'horos-smtp-809-harness'
    includes = ['-I', str(tmp), '-I', str(root / 'Horos/Sources'), '-I', str(root / 'Nitrogen/Sources')]
    try:
        objects = []
        for name in [Path(path).name for path in OBJC_SOURCES] + ['Shim.m']:
            obj = tmp / (Path(name).stem.replace('+', '_') + '.o')
            run(['xcrun', 'clang', '-c', '-w', '-fno-objc-arc', '-DHOROS_BRIDGING_HEADER=1',
                 '-iquote', str(tmp), *includes, str(tmp / name), '-o', str(obj)])
            objects.append(str(obj))
        # The SMTP keys SMTPClient.h declares extern, beside callbacks that call the N3 geometry, which is not here.
        objects += [former_sdk_objects.nitrogen(tmp), former_sdk_objects.bezier_stubs(tmp)]
        target = ['-target', 'arm64-apple-macos15.0']
        run(['xcrun', 'swiftc', '-module-name', 'Horos', *target, '-import-objc-header', str(tmp / 'Bridging.h'),
             *includes, *isix_modules.module_flags('IsiXMail', tmp / 'modules', target),
             *[str(tmp / name) for name in SMTP_SOURCES], str(tmp / 'NSData+N2.swift'),
             str(tmp / 'NSString+N2.swift'), str(tmp / 'NSMutableString+N2.swift'), str(tmp / 'main.swift'), *objects,
             '-framework', 'Cocoa', '-o', str(harness)])
    except subprocess.CalledProcessError as e:
        print('FAIL: the harness did not build:', (e.stderr or b'').decode(errors='replace')[-3000:])
        sys.exit(1)

    print(run([str(harness), 'digests']).stdout.decode().strip())

    home = tmp / 'home'
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home))

    def session(greeting_delay, secret=None, auth_on_final_line=False):
        """None when the message went through to QUIT, else what went wrong."""
        server = FakeSMTPServer(greeting_delay, secret, auth_on_final_line)
        driver = subprocess.Popen([str(harness), str(home), str(server.port)] + ([secret] if secret is not None else []), stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
        server.done.wait(timeout=SESSION_TIMEOUT * 2)
        try:
            out, err = driver.communicate(input='\n', timeout=5)
        except subprocess.TimeoutExpired:
            driver.kill()
            out, err = driver.communicate()
        if 'FAIL:' in out:
            return out.strip()
        if secret is not None:
            if server.early_command:
                return "client sent a command before the final EHLO line"
            if server.authenticated and server.delivered and server.quit:
                return None
            return f'CRAM-MD5 failed (authenticated: {server.authenticated}, delivered: {server.delivered}, commands: {server.commands}, driver: {err[-1000:]})'
        expected = ['HELO', 'MAIL FROM: <sender@example.test>', 'RCPT TO: <user@example.test>', 'DATA', 'QUIT']
        got = [c.split(' ', 1)[0] if c.startswith('HELO ') else c for c in server.commands]
        if got == expected and server.delivered and server.quit:
            return None
        if not server.commands:
            return 'the server got no command after its greeting'
        return f'the server got {server.commands} (delivered: {server.delivered})'

    failures = []
    for final in (False, True):
        position = 'final' if final else 'intermediate'
        for secret in ('tanstaaf', 'x' * 100):
            problem = session(0.0, secret, final)
            if problem:
                failures.append(f'AUTH on {position} EHLO line: {problem}')
            else:
                print(f'ok: CRAM-MD5 compatibility, {len(secret)}-byte secret, AUTH on {position} EHLO line, no early command')
    for claim, delay, runs in (('greeting at once', 0.0, IMMEDIATE_RUNS),
                               ('greeting after 0.3 s (control)', 0.3, DELAYED_RUNS),
                               (f'greeting after {LATE_GREETING:g} s', LATE_GREETING, 1)):
        problems = [p for p in (session(delay) for _ in range(runs)) if p is not None]
        if problems:
            first = max(set(problems), key=problems.count)
            failures.append(f'{claim}: {len(problems)} of {runs} sessions did not reach QUIT; {first}')
        else:
            print(f'ok: {claim} - {runs} of {runs} sessions sent HELO, MAIL, RCPT, DATA and QUIT')

    def deliver(servers, tls_mode, waits):
        """What the driver printed first, and the seconds the delivery took."""
        ports = ','.join(str(server.port) for server in servers)
        driver = subprocess.run([str(harness), 'delivery', str(home), ports, str(tls_mode), waits],
                                capture_output=True, text=True, env=env, timeout=30)
        for server in servers:
            server.done.wait(timeout=SESSION_TIMEOUT * 2)
        printed = driver.stdout.splitlines()
        if len(printed) != 2:
            return f'exit {driver.returncode}: {driver.stdout}{driver.stderr[-1000:]}', 0
        return printed[0], float(printed[1].split()[1])

    def message_ids(server):
        return [line for line in server.message if line.startswith('Message-ID: ')]

    late = FakeSMTPServer(LATE_GREETING)
    outcome, _ = deliver([late], 1, 'usual')
    if outcome == 'delivered' and late.delivered:
        print(f'ok: greeting after {LATE_GREETING:g} s, TLS if possible, on a port where the server speaks first: delivered')
    else:
        failures.append(f'greeting after {LATE_GREETING:g} s, TLS if possible: {outcome}, commands {late.commands}')

    refusing = FakeSMTPServer(0, quit_reply='502 not here')
    outcome, _ = deliver([refusing], 0, 'short')
    if outcome == 'delivered' and refusing.delivered and refusing.quit:
        print('ok: message taken, QUIT refused: delivered')
    else:
        failures.append(f'message taken, QUIT refused: {outcome}, commands {refusing.commands}')

    for silent_at, wait in (('greeting', 0.5), ('MAIL', 0.5), ('.', 2.0)):
        claim = f'server silent from {silent_at!r} on'
        for tls_mode in (0, 1):
            outcome, seconds = deliver([FakeSMTPServer(0, silent_at=silent_at)], tls_mode, 'short')
            if outcome.startswith('failed: ') and outcome.endswith('Operation timed out') and wait <= seconds < wait + 1.4:
                print(f'ok: {claim}, TLS mode {tls_mode}: {outcome} ({seconds:.1f} s)')
            else:
                failures.append(f'{claim}, TLS mode {tls_mode}: {outcome} after {seconds} s')
        first, second = FakeSMTPServer(0, silent_at=silent_at), FakeSMTPServer(0)
        outcome, _ = deliver([first, second], 0, 'short')
        same = silent_at != '.' or message_ids(first) == message_ids(second)
        if outcome == 'delivered' and second.delivered and len(message_ids(second)) == 1 and same:
            print(f'ok: {claim}, then a port that works: delivered there')
        else:
            failures.append(f'{claim}, then a port that works: {outcome}, {message_ids(first)}, {message_ids(second)}')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: SMTPClient answers a server that greets at once and one that waits, and gives up one that goes silent')
