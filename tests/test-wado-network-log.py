#!/usr/bin/env python3
"""Exercise the production WADO downloader and Core Data network logger.

Reuse the Objective-C/Core Data doubles from the activity-log regression test;
only app integration dependencies are doubled. HTTP and TLS failures travel
through the real URLSession callbacks, and final rows are read from Core Data.
The entries the logger keeps in memory are counted too: one whose last line came
from a network thread, which runs no run loop and ends, leaves it all the same.
"""
import ast
import http.server
import json
import re
from pathlib import Path
import shutil
import ssl
import subprocess
import tempfile
import threading
import time
import sys
import harness_defaults  # the harness's preferences stay in its own process
import isix_modules  # the downloader's rules are in IsiXDICOMNetwork
import ingest_standin  # what the downloader asks of the single entry
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
from local_http import ThreadingLocalHTTPServer  # a fixture binds without the DNS

measure = '--measure' in sys.argv

if shutil.which("xcrun") is None:
    print("skipped: needs macOS and xcrun (Swift and Objective-C compilers)", file=sys.stderr)
    raise SystemExit(2)

ROOT = Path(__file__).resolve().parents[1]
values = {}
for node in ast.parse((ROOT / 'tests/test-activity-progress-window.py').read_text()).body:
    if isinstance(node, ast.Assign) and isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
        for target in node.targets:
            if isinstance(target, ast.Name):
                values[target.id] = node.value.value
    elif isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == 'LOG_HEADER' for t in node.targets):
        values['LOG_HEADER'] = values['EXCEPTION_HEADER'] + ast.literal_eval(node.value.right)

HEADER = values['LOG_HEADER'] + r'''
int HorosDICOMGlobalAbortRequested(void);
void WADODownloadLogStackTrace(NSString *message);
void N2LogStackTraceMessage(NSString *message);
@interface DicomDatabase (WADOTest)
+ (DicomDatabase *)activeLocal;
/// Another local database becomes the active one, as opening it does.
+ (void)openAnother;
- (NSString *)incomingDirPath;
- (void)initiateImportFilesFromIncomingDirUnlessAlreadyImporting;
@end
@interface DicomFile : NSObject
+ (BOOL)isDICOMFile:(NSString *)file;
- (instancetype)init:(NSString *)file;
- (id)elementForKey:(NSString *)key;
@end
@interface NSString (WADOTest)
+ (NSString *)sizeString:(unsigned long long)size;
@end
@interface NSThread (WADOTest)
@property CGFloat progress;
@property (copy) NSString *status;
@property (copy) NSString *progressDetails;
@end
'''
DOUBLES = values['LOG_DOUBLES'] + r'''
int HorosDICOMGlobalAbortRequested(void) { return 0; }
void WADODownloadLogStackTrace(NSString *message) { NSLog(@"%@", message); }
void N2LogStackTraceMessage(NSString *message) { NSLog(@"%@", message); }
static DicomDatabase *anotherDatabase = nil;
@implementation DicomDatabase (WADOTest)
+ (DicomDatabase *)activeLocal { return anotherDatabase ?: BrowserController.currentBrowser.database; }
+ (void)openAnother { if (!anotherDatabase) anotherDatabase = [[DicomDatabase alloc] init]; }
- (NSString *)incomingDirPath { return [NSProcessInfo.processInfo.arguments[2] stringByAppendingPathComponent:self == anotherDatabase ? @"another" : @"incoming"]; }
- (void)initiateImportFilesFromIncomingDirUnlessAlreadyImporting {}
@end
@implementation DicomFile
+ (BOOL)isDICOMFile:(NSString *)file { return YES; }
- (instancetype)init:(NSString *)file { return [super init]; }
- (id)elementForKey:(NSString *)key { return @"Synthetic"; }
@end
@implementation NSString (WADOTest)
+ (NSString *)sizeString:(unsigned long long)size { return @"bytes"; }
@end
@implementation NSThread (WADOTest)
- (CGFloat)progress { return 0; }
- (void)setProgress:(CGFloat)value {}
- (NSString *)status { return @"WADO test"; }
- (void)setStatus:(NSString *)value {}
- (NSString *)progressDetails { return nil; }
- (void)setProgressDetails:(NSString *)value {}
@end
'''
DRIVER = r'''
import Cocoa
// The process graph the downloader reads its preferences from.
final class ProcessGraph: Sendable {
    static let process = ProcessGraph()
    var databaseIngest: DatabaseIngest { DatabaseIngest() }
    var preferences: UserDefaults { UserDefaults.standard }
    // The browser's network-log switch and database, which LogManager reads.
    var networkLogsActive: Bool { BrowserController.currentBrowser()?.isNetworkLogsActive() ?? false }
    var browserDatabase: DicomDatabase? { BrowserController.currentBrowser()?.database }
}
final class HorosAlertPanel {
    static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) {
        print("ALERT: " + message.replacingOccurrences(of: "\n", with: " "))
    }
}
/// The entries LogManager keeps, with lines sent as the network threads send
/// them: from a thread that runs no run loop and ends at once.
func checkKeptEntries() {
    let db = BrowserController.currentBrowser()!.database!
    let manager = LogManager.currentLogManager() as! LogManager
    func line(_ uid: String, _ message: String, received: Int = 1) {
        let sent = DispatchSemaphore(value: 0)
        let thread = Thread {
            manager.addLogLine(["logUID": uid, "logPatientName": uid, "logMessage": message, "logType": "Receive",
                                "logStartTime": Date(), "logNumberTotal": 3, "logNumberReceived": received] as NSDictionary)
            sent.signal()
        }
        thread.start()
        sent.wait()
    }
    func rows(_ uid: String) -> [NSManagedObject] {
        db.objects(forEntity: db.logEntryEntity(), predicate: NSPredicate(format: "patientName == %@", uid)) as! [NSManagedObject]
    }
    func expect(_ condition: Bool, _ what: String) {
        print((condition ? "ok: " : "WRONG: ") + what)
    }

    line("ended", "In Progress")
    line("ended", "Complete", received: 2)
    line("ended", "Complete", received: 3)
    // A transfer that goes on after a final line is in progress again.
    line("resumed", "Complete")
    line("resumed", "In Progress")
    expect(rows("ended").count == 1 && rows("ended")[0].value(forKey: "numberSent") as? Int == 3, "two final lines, one row with the last of them")
    expect(manager.keptEntries == ["ended", "resumed"], "an entry stays for a while after its final line")
    let limit = Date(timeIntervalSinceNow: 7)
    while manager.keptEntries.contains("ended") && Date() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    expect(manager.keptEntries == ["resumed"], "the ended entry left, the one in progress stays")

    line("saved", "Complete")
    line("going", "In Progress")
    // What is not written again keeps what is put in its row by hand.
    rows("saved")[0].setValue("By hand", forKey: "message")
    manager.resetLogs()
    expect(rows("saved")[0].value(forKey: "message") as? String == "By hand", "a reset does not write an ended entry again")
    expect(rows("going")[0].value(forKey: "message") as? String == "Incomplete", "a reset marks the entry in progress as Incomplete")
    expect(manager.keptEntries.isEmpty, "a reset leaves no entry")
}
@main struct Driver {
    static func main() throws {
        let args = CommandLine.arguments
        if args[3] == "entries" { return checkKeptEntries() }
        try FileManager.default.createDirectory(atPath: args[2] + "/incoming", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: args[2] + "/another", withIntermediateDirectories: true)
        UserDefaults.standard.set(1, forKey: "WADORetryAttempts")
        UserDefaults.standard.set(1, forKey: "WADOMaximumConcurrentDownloads")
        if args[3] == "readonly" {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: args[2] + "/incoming")
        }
        let downloader = WADODownload(inactivityTimeout: ["slow", "stalled", "queued"].contains(args[3]) ? 0.65 : nil, processGraph: .process)
        if args[3] == "large" { downloader.maximumConcurrentDownloads = 2 }
        downloader.showErrorMessage = ["unauthorized", "denied"].contains(args[3])
        // A node's retrieve: two requests at once, with the node's credential.
        func ofNode(_ downloader: WADODownload) {
            downloader.limiterNode = "node"
            downloader.maximumConcurrentDownloads = 2
            downloader.authorization = "Basic dTpw"
        }
        if ["unauthorized", "denied"].contains(args[3]) { ofNode(downloader) }
        if args[3] == "cancel" { downloader._abortAssociation = true }
        if args[3] == "mixed" { ofNode(downloader); downloader.adaptiveRequests = true }
        // A node's transfer that stops still ends at the time limit.
        if args[3] == "stalled" { downloader.limiterNode = "node" }
        let instances = ["unauthorized": 40, "denied": 4, "mixed": 12][args[3]] ?? 2
        let urls = (1...instances).map(String.init).map { URL(string: args[1] + "/" + args[3] + "?objectUID=" + $0 + "&transferSyntax=*&useOrig=true&secret=must-not-appear")! }
        let ended = DispatchSemaphore(value: 0)
        let first = WADODownload(inactivityTimeout: 0.65, processGraph: .process)
        if args[3] == "queued" {
            // The stand-in of the database is made on the main thread, before the other threads look for it.
            _ = DicomDatabase.activeLocal()
            // Another retrieve holds the node's only slot, for longer than the
            // time limit: each of its instances takes 1.6 s.
            func other(_ downloader: WADODownload, _ instances: Int) -> Thread {
                downloader.showErrorMessage = false
                downloader.limiterNode = "node"
                let urls = (1...instances).map { URL(string: args[1] + "/slow?objectUID=other" + String($0))! }
                let thread = Thread { downloader.WADODownload(urls); ended.signal() }
                thread.start()
                Thread.sleep(forTimeInterval: 0.3)
                return thread
            }
            _ = other(first, 3)
            // One cancelled while it waits ends at once, and holds nobody.
            let cancelled = WADODownload(inactivityTimeout: 0.65, processGraph: .process)
            let waiting = other(cancelled, 4)
            waiting.cancel()
            precondition(ended.wait(timeout: .now() + 0.6) == .success && cancelled.countOfSuccesses == 0 && first.countOfSuccesses == 0)
            downloader.limiterNode = "node"
        }
        downloader.WADODownload(urls)
        // The six images take far longer than the six objects before them, but
        // the server begins every answer in the same time: it is not slow.
        if args[3] == "mixed" { precondition(NodeRequestLimiter.shared.window(node: "node") == 2) }
        if args[3] == "queued" {
            precondition(ended.wait(timeout: .now() + 20) == .success && first.countOfSuccesses == 3)
            precondition(NodeRequestLimiter.shared.active(node: "node") == 0)
        }
        if args[3] == "unauthorized" {
            precondition(downloader.manifest?.missingObjectUIDs.count == instances)
            // Another list of the same retrieve, and the next study of the
            // operation, are not asked for, nor told again.
            downloader.WADODownload(urls)
            precondition(downloader.countOfSuccesses == 0 && downloader.manifest?.missingObjectUIDs.count == instances)
            let next = WADODownload(processGraph: .process)
            ofNode(next)
            next.refusedCredentials = downloader.refusedCredentials
            next.WADODownload(urls)
            precondition(next.countOfSuccesses == 0 && next.manifest?.missingObjectUIDs.count == instances)
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        if ["readonly", "publish", "full"].contains(args[3]) {
            precondition(downloader.countOfSuccesses == 0)
            precondition(downloader.manifest?.reason(forObjectUID: "1")?.contains("Local") == true)
        }
        let db = BrowserController.currentBrowser()!.database!
        let entries = db.objects(forEntity: db.logEntryEntity(), predicate: NSPredicate(value: true)) as! [NSManagedObject]
        let result = entries.map { entry in
            ["message": entry.value(forKey: "message") ?? "", "sent": entry.value(forKey: "numberSent") ?? -1,
             "total": entry.value(forKey: "numberImages") ?? -1, "errors": entry.value(forKey: "numberError") ?? -1,
             "ended": entry.value(forKey: "endTime") != nil] as [String: Any]
        }
        print(String(data: try JSONSerialization.data(withJSONObject: result), encoding: .utf8)!)
    }
}
'''

class Handler(http.server.BaseHTTPRequestHandler):
    calls = {}
    def log_message(self, *args):
        pass
    def do_GET(self):
        self.calls[self.path] = self.calls.get(self.path, 0) + 1
        mode = self.path.split('?')[0][1:]
        status, body = 200, b'\0' * 128 + b'DICM' + b'fixture'
        if mode == 'refuse':
            status, body = 400, b'Unsupported syntax'
        elif mode == 'retry' and self.calls[self.path] == 1:
            status, body = 503, b'Try again'
        elif mode == 'partial' and 'objectUID=2' in self.path:
            status, body = 404, b'Absent'
        elif mode == 'unauthorized':
            status, body = 401, b'Unauthorized'
        elif mode == 'denied' and 'objectUID=1&' in self.path:
            status, body = 403, b'Restricted'
        elif mode == 'denied' and 'objectUID=2&' in self.path:
            status, body = 404, b'Absent'
        elif mode == 'mixed':
            time.sleep(0.05)
            if int(re.search(r'objectUID=(\d+)', self.path).group(1)) > 6:
                body += bytes(256 * 1024)
        elif mode == 'invalid':
            body = b'<html>login page</html>'
        elif mode == 'empty':
            body = b''
        elif mode in ('slow', 'stalled'):
            body += bytes(512 * 1024)
        self.send_response(status)
        if mode in ('slow', 'stalled'):
            self.send_header("Content-Type", "application/dicom")
        if status == 401:
            self.send_header('WWW-Authenticate', 'Basic realm="fixture"')
        chunks = 64 if mode == 'large' else 0
        self.send_header('Content-Length', str(len(body) + chunks * 1048576))
        self.end_headers()
        if mode == 'slow':
            for offset in range(0, len(body), 65536):
                self.wfile.write(body[offset:offset+65536])
                time.sleep(0.18)
            return
        if mode == 'mixed':
            for offset in range(0, len(body), 65536):
                self.wfile.write(body[offset:offset+65536])
                time.sleep(0.1)
            return
        if mode == 'stalled':
            self.wfile.write(body[:65536])
            time.sleep(2)
            return
        self.wfile.write(body)
        for _ in range(chunks):
            self.wfile.write(bytes(1048576))

with tempfile.TemporaryDirectory(prefix='wado-network-log-') as directory:
    work = Path(directory)
    for name in ('HorosObjCException.h', 'HorosObjCException.m'):
        shutil.copy(ROOT / 'Horos/Sources' / name, work / name)
    (work / 'harness.h').write_text(HEADER)
    (work / 'doubles.m').write_text(DOUBLES + harness_defaults.OBJC)
    (work / 'driver.swift').write_text(DRIVER)
    # The production file, with a way to read what it keeps.
    (work / 'LogManager.swift').write_text((ROOT / 'Horos/Sources/LogManager.swift').read_text() + '''
extension LogManager {
    var keptEntries: Set<String> {
        objc_sync_enter(self)
        defer { objc_sync_exit(self) }
        return Set(_currentLogs.allKeys as! [String])
    }
}
''')
    (work / 'ingest.swift').write_text(ingest_standin.SWIFT.replace(
        'let failed = rename', '''if CommandLine.arguments[3] == "publish" { return IngestPublication(errorNumber: EACCES, folder: folder) }
        if CommandLine.arguments[3] == "full" { return IngestPublication(errorNumber: ENOSPC, folder: folder) }
        // One request at a time: the second begins with the other database open.
        if CommandLine.arguments[3] == "switched" { DicomDatabase.openAnother() }
        let failed = rename'''))
    def run(command):
        result = subprocess.run(command, capture_output=True, text=True)
        assert result.returncode == 0, result.stdout + result.stderr
        return result
    for name, flags in [('HorosObjCException', []), ('doubles', ['-fobjc-arc'])]:
        run(['xcrun', 'clang', '-x', 'objective-c', '-fobjc-exceptions', *flags, '-c',
             str(work / (name + '.m')), '-o', str(work / (name + '.o'))])
    executable = work / 'test'
    run(['xcrun', 'swiftc', '-O' if '--release' in sys.argv else '-Onone',
         '-swift-version', '5', '-parse-as-library', '-module-name', 'Horos',
         '-import-objc-header', str(work / 'harness.h'), *isix_modules.module_flags('IsiXDICOMNetwork', work / 'modules'),
         *isix_modules.log_text_sources(),
         *[str(ROOT / 'Horos/Sources' / name) for name in ('WADODownload.swift', 'ActivityProgressCount.swift', 'IdentityToken.swift', 'WADOCredentials.swift', 'DICOMwebCredentials.swift', 'NonInteractiveKeychainRead.swift', 'RetrieveManifest.swift', 'HorosObjCException+Guards.swift', 'NodeRequestLimiter.swift', 'RetrievePlan.swift')],
         str(work / 'LogManager.swift'), str(work / 'ingest.swift'), str(work / 'driver.swift'), str(work / 'HorosObjCException.o'), str(work / 'doubles.o'),
         '-framework', 'Cocoa', '-framework', 'CoreData', '-o', str(executable)])
    server = ThreadingLocalHTTPServer(('127.0.0.1', 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    def check(mode, base=None, sent=0, errors=2, state='Incomplete', details=(), total=2, others=0):
        folder = work / mode
        start = time.monotonic()
        result = run([*(['/usr/bin/time', '-l'] if measure else []), str(executable),
                      base or f'http://127.0.0.1:{server.server_port}', str(folder), mode])
        if measure:
            rss = int(re.search(r'(\d+)\s+maximum resident set size', result.stderr).group(1))
            print(f'Peak RSS {rss} bytes, elapsed {time.monotonic() - start:.3f}s')
            assert sorted(p.stat().st_size for p in (folder / 'incoming').iterdir()) == [67109003] * 2
            shutil.rmtree(folder / 'incoming')
        rows = json.loads(result.stdout.splitlines()[-1])
        if not measure:
            assert len(list((folder / 'incoming').iterdir())) == sent + others, (mode, rows, result.stderr)
        if others:
            rows = [row for row in rows if row['total'] == total]
        assert len(rows) == 1, rows
        row = rows[0]
        assert (row['sent'], row['total'], row['errors'], row['ended']) == (sent, total, errors, True), row
        assert row['message'].startswith(state + ' — WADO;'), row
        for detail in details:
            assert detail in row['message'], row
        assert 'must-not-appear' not in row['message'] and 'objectUID' not in row['message'], row
        assert not any(c in row['message'] for c in '\r\n,\"'), row
        print('PASS:', mode, row['message'])
        return [line for line in result.stdout.splitlines() if line.startswith('ALERT: ')]
    try:
        if measure:
            for _ in range(2):
                check('large', sent=2, errors=0, state='Complete')
            raise SystemExit(0)
        entries = run([str(executable), '-', str(work / 'entries'), 'entries']).stdout.splitlines()
        assert len(entries) == 6 and all(line.startswith('ok: ') for line in entries), '\n'.join(entries)
        print('PASS: entries')
        check('complete', sent=2, errors=0, state='Complete', details=('requests=2', 'retries=0'))
        # Another database opened after the first instance: the second goes with it.
        check('switched', sent=2, errors=0, state='Complete')
        check('readonly', details=('Local write failed', 'retries=1'))
        check('publish', details=('Local publication failed', 'retries=1'))
        check('full', details=('Local publication failed', 'requests=1', 'retries=0'))
        check('slow', sent=2, errors=0, state='Complete')
        check('stalled')
        check('mixed', sent=12, errors=0, state='Complete', total=12, details=('requests=12', 'retries=0'))
        # Waiting for a slot that another retrieve of the node holds is no
        # inactivity, and the slot comes before that retrieve has ended.
        check('queued', sent=2, errors=0, state='Complete', details=('requests=2', 'retries=0'), others=3)
        order = [path for path in Handler.calls if path.startswith('/queued?') or 'objectUID=other' in path]
        assert len(order) == 5 and max(map(order.index, (p for p in order if p.startswith('/queued?')))) < 4, order
        # The URLs ask for Original Syntax: a 400 or 404 to the wildcard is asked
        # once more with useOrig=true alone. One request at a time, the second
        # instance already goes without it, and its refusal clears the mark.
        check('refuse', details=('HTTP 400 x3', 'requests=3', 'retries=1', 'transferSyntax=* refused: asked with useOrig=true x1'))
        check('partial', sent=1, errors=1, details=('HTTP 404 x2', 'received=1/2'))
        check('retry', sent=2, errors=0, state='Complete', details=('HTTP 503 x2', 'requests=4', 'retries=1'))
        # A refused credential ends the retrieve: no more requests than the node
        # is sent at once, no retry, one notice, which says so and where to look.
        alerts = check('unauthorized', errors=40, total=40, details=('HTTP 401 x', 'retries=0'))
        asked = sum(count for path, count in Handler.calls.items() if path.startswith('/unauthorized?'))
        assert 1 <= asked <= 2, f'{asked} requests with a refused credential'
        assert len(alerts) == 1 and 'HTTP 401' in alerts[0] and 'Settings > Locations' in alerts[0], alerts
        # One object restricted or absent does not: the others are asked for.
        alerts = check('denied', sent=2, errors=2, total=4, details=('HTTP 403 x1', 'HTTP 404 x2'))
        assert len(alerts) == 1 and 'Locations' not in alerts[0], alerts
        check('invalid', details=('Invalid DICOM response x4',))
        check('empty', details=('Empty or short response x4',))
        check('cancel', state='Cancelled', details=('Cancelled x1', 'requests=0'))
        # A closed loopback listener proves a transport failure before any HTTP response.
        closed = ThreadingLocalHTTPServer(('127.0.0.1', 0), Handler)
        port = closed.server_port
        closed.server_close()
        check('transport', base=f'http://127.0.0.1:{port}', details=('Transport NSURLErrorDomain -1004',))
        cert, key = work / 'cert.pem', work / 'key.pem'
        run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
             '-subj', '/CN=localhost', '-keyout', str(key), '-out', str(cert)])
        tls = ThreadingLocalHTTPServer(('127.0.0.1', 0), Handler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        tls.socket = context.wrap_socket(tls.socket, server_side=True)
        threading.Thread(target=tls.serve_forever, daemon=True).start()
        try:
            check('tls', base=f'https://127.0.0.1:{tls.server_port}', details=('TLS NSURLErrorDomain -1202', 'retries=0'))
        finally:
            tls.shutdown()
            tls.server_close()
    finally:
        server.shutdown()
        server.server_close()
