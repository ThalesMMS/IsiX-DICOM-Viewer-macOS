#!/usr/bin/env python3
"""The web portal starts one server, opens its own database and ends cleanly.

- -initWithDatabaseAtPath:dicomDatabase: opened the default WebUsers database
  whatever path it was given. It opens the one at the path.
- -startAcceptingConnections waited for isAcceptingConnections, which the
  connection threads set only once they run: a second start before that made
  a second server, which replaced the arrays of the first and could not bind
  its port. A start is now pending until a thread marks the portal.
- -stopAcceptingConnections only marked the portal as stopped: the port, the
  connections and the threads went on until the application quit, a start after
  it could not open the port the application itself still had, and the timer
  that deletes the expired accounts never came back. A stop now closes the port
  and ends the threads, once the last connection has ended, without making the
  caller wait; a start waits for the port on its own thread; and a change of the
  port or of HTTPS closes the server and opens another with the new values.
- Each connection thread kept its run loop running with a timer that targets
  -ignore:, which nothing implements. The timer has no target now, and the run
  loop still waits instead of spinning.
- +finalizeWebPortalClass released the default portal once more than anything
  retained it: once its timers stopped, the portal was deallocated while the
  class still referenced it. It now stops the portal's timers and keeps it.
- +initialize (WebPortal+CAPI.m) ran again for the subclass KVO makes when a
  portal is first observed, observing the defaults a second time. It runs for
  WebPortal only.

The instance section, the notifications section, +defaultWebPortal and
+finalizeWebPortalClass are taken as they are from WebPortal.swift and compiled
with stubs for the server and the application around them; the portal's lock
helper is replaced by one that holds the connection threads until the test lets
them go, so the window between a start and the threads is deterministic.
Timer scheduling is intercepted to check each timer's selector against its
target. The server never binds a socket: a stand-in keeps the ports in use, and
gives one up a moment after it is closed, as the system does. No mail code is
compiled in.
WebPortal+CAPI.m is compiled as it is against a stand-in WebPortal class.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
    return (root / path).read_text()


def between(text, start, end, name, keep_end=False):
    at = text.find(start)
    stop = text.find(end, at + len(start)) if at >= 0 else -1
    if at < 0 or stop < 0:
        print(f'FAIL: {name} is not where the test expects it')
        sys.exit(1)
    return text[at:stop + (len(end) if keep_end else 0)]


portal = read('Horos/Sources/WebPortal.swift')
capi = read('Horos/Sources/WebPortal+CAPI.m')
caught = between(portal, 'fileprivate func webPortalCaught(', '\n}\n', 'webPortalCaught', True)
# The statics are behind a lock; an earlier revision starts at the first one.
statics_start = next(start for start in ("    /// The path of the portals' accounts", '    /// Guards the three statics below',
                                         '    private static var defaultWebPortalDatabasePath') if start in portal)
# The statics are one Mutex now; the test reaches them through these.
held = "    private static let instances = Mutex(Instances())" in portal
statics = between(portal, statics_start,
                  '\n\n', 'the class properties')
finalize = between(portal, '    @objc(finalizeWebPortalClass)', '\n    }\n', 'finalizeWebPortalClass', True)
default = between(portal, '    @objc(defaultWebPortal)', '\n    }\n', 'defaultWebPortal', True)
worker = between(read('Horos/Sources/HTTPServerListener.swift'), 'final class HTTPServerWorker', '\n}\n', 'HTTPServerWorker', True)
instance = between(portal, '    // MARK: Instance', '    // MARK: Sessions', 'the instance section')
notifications = between(portal, '    // MARK: Notifications', '\n}\n', 'the notifications section')

MAIN = r'''
import CoreData
import Foundation
import ObjectiveC
import Synchronization

let THREAD_POOL_SIZE: Int32 = 4

/// The connection threads wait here until the test opens the gate.
let gate = NSCondition()
var gateOpen = false
fileprivate func webPortalSynchronized(_ object: AnyObject?, _ body: () -> Void) {
    gate.lock()
    while !gateOpen { gate.wait() }
    gate.unlock()
    if let object { objc_sync_enter(object) }
    body()
    if let object { objc_sync_exit(object) }
}
// The portal's @synchronized, HorosObjCException.synchronized, behind the same gate.
extension HorosObjCException {
    static func synchronized(_ object: AnyObject?, _ body: () -> Void) { webPortalSynchronized(object, body) }
}
CAUGHT

func _N2LogExceptionImpl(_ e: NSException, _ log: Bool, _ where_: String) {}
final class AppController: NSObject {
    static let instance = AppController()
    class func shared() -> AppController? { instance }
    func reportListenBindFailure(forService service: String, port: Int, errnoCode: Int32) {}
}
/// What the server thread reports through: the graph, the notices and the
/// threads of its own it starts.
final class ProcessGraph: Sendable { static let process = ProcessGraph() }
struct ApplicationNetworkNotices {
    let processGraph: ProcessGraph
    static let process = ApplicationNetworkNotices(processGraph: ProcessGraph.process)
    func listenBindFailed(service: String, port: Int, errno: Int32) { ports.withLock { $0.failures += 1 } }
}
enum ListenBindFailure { static let webPortalService = "web portal" }
enum ActivityThread {
    @discardableResult
    static func startUnlisted(name: String, _ body: @escaping @Sendable (_ listInActivity: @Sendable () -> Void) -> Void) -> Thread {
        let thread = Thread { body {} }
        thread.name = name
        thread.start()
        return thread
    }
}
struct SharedPortal: @unchecked Sendable { let portal: WebPortal }
extension NSString {
    func resolvingSymlinksAndAliases() -> String? { self as String }
    func stringByComposingPath(with rel: NSString) -> String { rel as String }
    func n2Contains(_ s: String) -> Bool { range(of: s).location != NSNotFound }
}
final class WebPortalDatabase: NSObject {
    let path: String?
    init(path: String?) { self.path = path }
    var mainDatabase: Any? { nil }
    func privateQueueIndependentDatabase() -> Any? { nil }
    var managedObjectContext: NSManagedObjectContext? { nil }
}
/// The default portal converts the passwords former versions kept; there are none here.
enum WebPortalUser { static func convertFormerPasswords(in context: NSManagedObjectContext) {} }
final class DicomDatabase: NSObject {
    class func `default`() -> DicomDatabase! { DicomDatabase() }
    var mainDatabase: Any? { nil }
    func privateQueueIndependentDatabase() -> Any? { nil }
    let databaseWriterGate = DatabaseWriterGate()
    var managedObjectContext: NSManagedObjectContext? { nil }
}
/// No rebuild replaces an index here.
final class DatabaseWriterGate {
    func isRetired(_ coordinator: NSPersistentStoreCoordinator?) -> Bool { false }
}
/// The images drawn for WADO; no request asks for one here.
final class WADOImageCache {}
/// The keys of the request databases; no connection runs here.
final class WebPortalConnection: NSObject {
    static let threadDicomDatabaseKey = "WebPortalConnectionDicomDatabase"
    static let threadWebDatabaseKey = "WebPortalConnectionWebPortalDatabase"
}

/// The ports in use, for a server that binds none.
struct Ports {
    var open: [UInt16: String] = [:]
    /// The servers open, the most there were at once, and the starts that failed for good.
    var serving = 0, most = 0, failures = 0
}
let ports = Mutex(Ports())
/// A connection that takes its time to end holds the threads of its server.
let connectionsOpen = Mutex(UInt32(0))
var servers = 0
WORKER
enum HTTPServerListener {
    struct BindFailure: Error { let errnoCode: Int32 }
}
struct HTTPServerTLSIdentity { let identity: AnyObject; let chain: [AnyObject] }
enum WebServerIdentity {
    static func identityAndChain() -> (identity: AnyObject, chain: [AnyObject])? { nil }
}
final class WebPortalServer: NSObject {
    weak var portal: WebPortal!
    var type: String?
    var txtRecord: [String: String] = [:]
    var number: UInt16 = 0
    var isOpen = false
    let runLoops = NSMutableArray()
    let runLoopsLoad = NSMutableArray()
    func withRunLoops(_ body: () -> Void) { webPortalSynchronized(runLoops, body) }
    func port() -> UInt16 { number }
    func setType(_ value: String!) { type = value }
    func setTXTRecord(_ dict: [AnyHashable: Any]!) { txtRecord = dict as? [String: String] ?? [:] }
    func setPort(_ value: UInt16) { number = value }
    var tlsIdentity: HTTPServerTLSIdentity?
    func refreshCertificate() -> Bool { true }
    override init() { servers += 1 }
    func start() throws {
        let (number, type) = (number, type ?? "")
        let isFree = ports.withLock { ports -> Bool in
            guard ports.open[number] == nil else { return false }
            ports.open[number] = type
            ports.serving += 1
            ports.most = max(ports.most, ports.serving)
            return true
        }
        guard isFree else { throw HTTPServerListener.BindFailure(errnoCode: EADDRINUSE) }
        isOpen = true
    }
    func stop() -> Bool {
        guard isOpen else { return true }
        isOpen = false
        ports.withLock { $0.serving -= 1 }
        let number = number
        // The port outlives its listener for a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { ports.withLock { $0.open[number] = nil } }
        return true
    }
    func numberOfHTTPConnections() -> UInt32 { connectionsOpen.withLock { $0 } }
}

final class WebPortal: NSObject {
STATICS
FINALIZE
DEFAULT
INSTANCE
NOTIFICATIONS
}

/// What WebPortal+Email+Log gives the class; the mail is not compiled in.
extension WebPortal {
    @objc(deleteTemporaryUsers:) func deleteTemporaryUsers(_ timer: Timer!) {}
    // With the sessions, which are not compiled in.
    @objc func accountsDidSave(_ notification: Notification) {}
    @objc func emailNotifications() {}
SETTERS
    var timers: [Timer] { [temporaryUsersTimer, notificationsTimer].compactMap { $0 } }
    /// The threads of the pool of the last server started.
    var poolForTest: [Thread] { (httpThreads ?? []).compactMap { $0 as? Thread } }
    /// Stops the timers, as a deallocation would.
    func stopTimersForTest() {
        temporaryUsersTimer?.invalidate(); temporaryUsersTimer = nil
        notificationsTimer?.invalidate(); notificationsTimer = nil
    }
}

/// The selectors of the timers scheduled for a target that does not implement
/// them (the targets themselves are not kept: that would retain them).
var unimplemented: [String] = []
typealias Scheduler = @convention(c) (AnyClass, Selector, TimeInterval, AnyObject, Selector, AnyObject?, Bool) -> Timer
let scheduleSelector = NSSelectorFromString("scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:")
let scheduleMethod = class_getClassMethod(Timer.self, scheduleSelector)!
let originalSchedule = unsafeBitCast(method_getImplementation(scheduleMethod), to: Scheduler.self)
let recordingSchedule: @convention(block) (AnyClass, TimeInterval, AnyObject, Selector, AnyObject?, Bool) -> Timer = {
    cls, interval, target, selector, info, repeats in
    if !target.responds(to: selector) {
        objc_sync_enter(gate); unimplemented.append(NSStringFromSelector(selector)); objc_sync_exit(gate)
    }
    return originalSchedule(cls, scheduleSelector, interval, target, selector, info, repeats)
}
method_setImplementation(scheduleMethod, imp_implementationWithBlock(recordingSchedule))

func waitUntil(_ condition: () -> Bool) -> Bool {
    for _ in 0..<500 { if condition() { return true }; RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return condition()
}
/// The ports open, with the Bonjour type each server is published with.
func openPorts() -> String {
    ports.withLock { $0.open }.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
}

// The database at the path given.
WebPortal.setDefaultPath("/nonexistent/default/WebUsers.sql")
let portal = WebPortal(databaseAtPath: "/nonexistent/other/WebUsers.sql", dicomDatabase: nil)
portal.portNumber = 3333
portal.notificationsInterval = 60
portal.notificationsEnabled = true
print("database: \(portal.database.path ?? "nil")")

// Two starts before a connection thread runs, then the threads.
portal.startAcceptingConnections()
portal.startAcceptingConnections()
print("servers made by two starts before the threads: \(servers)")
gate.lock(); gateOpen = true; gate.broadcast(); gate.unlock()
print("accepting: \(waitUntil { portal.isAcceptingConnections })")
var made = servers
portal.startAcceptingConnections()
print("servers made by a start while accepting: \(servers - made)")
print("port open: \(waitUntil { openPorts() == "3333 _http._tcp." })")
_ = waitUntil { portal.poolForTest.count == 4 }

// A stop, with a connection that ends only later.
connectionsOpen.withLock { $0 = 1 }
var pool = portal.poolForTest
let asked = Date()
portal.stopAcceptingConnections()
print("the stop makes the caller wait: \(Date().timeIntervalSince(asked) > 0.2)")
print("accepting after a stop: \(portal.isAcceptingConnections)")
print("timers after a stop: \(portal.timers.count)")
print("port closed by a stop: \(waitUntil { openPorts().isEmpty })")
print("threads ended under a connection: \(pool.filter { $0.isFinished }.count)")
connectionsOpen.withLock { $0 = 0 }
print("threads ended by a stop: \(waitUntil { pool.count == 4 && pool.allSatisfy { $0.isFinished } })")
portal.stopAcceptingConnections()

// Another start in the same session, right after a stop too.
made = servers
portal.startAcceptingConnections()
print("servers made by a start after a stop: \(servers - made)")
print("port open again: \(waitUntil { portal.isAcceptingConnections && openPorts() == "3333 _http._tcp." })")
print("timers after a start: \(portal.timers.filter { $0.isValid }.count)")
_ = waitUntil { portal.poolForTest.count == 4 }
pool = portal.poolForTest
for _ in 0..<3 {
    portal.stopAcceptingConnections()
    portal.startAcceptingConnections()
}
print("former threads ended: \(waitUntil { pool.allSatisfy { $0.isFinished } })")
print("port open after three more: \(waitUntil { portal.isAcceptingConnections && openPorts() == "3333 _http._tcp." })")

// The port and HTTPS changed while the portal runs.
portal.portNumber = 3334
print("another port: \(waitUntil { portal.isAcceptingConnections && openPorts() == "3334 _http._tcp." })")
portal.usesSSL = true
print("https: \(waitUntil { portal.isAcceptingConnections && openPorts() == "3334 _https._tcp." })")
print("ports that could not be opened: \(ports.withLock { $0.failures })")
print("most servers open at once: \(ports.withLock { $0.most })")

// The connection threads wait on their run loops; they do not spin.
let cpu = clock()
Thread.sleep(forTimeInterval: 0.5)
print("connection threads cpu: \(Double(clock() - cpu) / Double(CLOCKS_PER_SEC))")

// The default portal outlives its finalization, and its timers stop.
final class Sentinel: NSObject {
    static var deallocated = false
    deinit { Sentinel.deallocated = true }
}
var sentinelKey = 0
var timers: [Timer] = []
autoreleasepool {
    let p = WebPortal.default()!
    objc_setAssociatedObject(p, &sentinelKey, Sentinel(), .OBJC_ASSOCIATION_RETAIN)
    timers = p.timers
}
WebPortal.finalizeWebPortalClass()
print("timers running after finalize: \(timers.filter { $0.isValid }.count)")
timers = []
autoreleasepool { WebPortal.defaultInstance?.stopTimersForTest() }
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
print("default portal deallocated while referenced: \(Sentinel.deallocated)")

objc_sync_enter(gate)
for selector in unimplemented {
    print("timer selector not implemented: \(selector)")
}
objc_sync_exit(gate)
print("done")
exit(0)
'''
SETTERS_HELD = """    static func setDefaultPath(_ path: String) { instances.withLock { $0.databasePath = path } }
    static var defaultInstance: WebPortal? { instances.withLock { $0.defaultPortal }?.portal }"""
SETTERS_LOCKED = """    static func setDefaultPath(_ path: String) { defaultWebPortalDatabasePath = path }
    static var defaultInstance: WebPortal? { defaultWebPortalInstance }"""
MAIN = MAIN.replace('SETTERS', SETTERS_HELD if held else SETTERS_LOCKED)
MAIN = (MAIN.replace('CAUGHT', caught).replace('WORKER', worker).replace('STATICS', statics).replace('FINALIZE', finalize)
        .replace('DEFAULT', default).replace('INSTANCE', instance).replace('NOTIFICATIONS', notifications))

HEADER = '''#import <Foundation/Foundation.h>
// A stand-in for the Swift class, whose +horosInitializeWebPortalClass counts.
@interface WebPortal : NSObject
+ (void)horosInitializeWebPortalClass;
@property (nonatomic) int port;
@end
'''
OBJC_MAIN = r'''#import "WebPortal.h"
#import <objc/runtime.h>
#include <stdio.h>

static int initialized = 0;

@implementation WebPortal
+ (void)horosInitializeWebPortalClass { initialized++; }
@end

@interface Observer : NSObject
@end
@implementation Observer
- (void)observeValueForKeyPath:(NSString*)k ofObject:(id)o change:(NSDictionary*)c context:(void*)x {}
@end

int main(void) {
    @autoreleasepool {
        WebPortal* portal = [WebPortal new];
        Observer* observer = [Observer new];
        [portal addObserver:observer forKeyPath:@"port" options:0 context:NULL];
        portal.port = 8080;
        printf("observed class: %s\n", object_getClassName(portal));
        [portal removeObserver:observer forKeyPath:@"port"];
        printf("initialized: %d\n", initialized);
    }
    return 0;
}
'''

with tempfile.TemporaryDirectory(prefix='horos-portal-lifecycle-') as tmp:
    p = Path(tmp)
    (p / 'bridging.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n'
                                  '#import "HorosWebPathSafety.h"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(root / 'Horos/Sources'),
                    str(root / 'Horos/Sources/HorosObjCException.m'), '-o', str(p / 'HorosObjCException.o')], check=True)
    (p / 'main.swift').write_text(MAIN)
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(p / 'bridging.h'),
                            '-Xcc', '-I' + str(root / 'Horos/Sources'), str(p / 'main.swift'),
                            # The token a template's forms are given, which the portal's section names.
                            str(root / 'Modules/IsiXHTTPServer/Sources/PortalFormFields.swift'),
                            str(p / 'HorosObjCException.o'), '-o', str(p / 'lifecycle')], capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-4000:])
        print('FAIL: the portal harness did not compile')
        sys.exit(1)
    run = subprocess.run([str(p / 'lifecycle')], capture_output=True, text=True, timeout=120)
    print(run.stdout.strip())

    (p / 'objc').mkdir()
    (p / 'objc' / 'WebPortal.h').write_text(HEADER)
    (p / 'objc' / 'WebPortal+CAPI.m').write_text(capi)
    (p / 'objc' / 'main.m').write_text(OBJC_MAIN)
    subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-framework', 'Foundation', str(p / 'objc' / 'WebPortal+CAPI.m'),
                    str(p / 'objc' / 'main.m'), '-o', str(p / 'initialize')], check=True)
    objc_run = subprocess.run([str(p / 'initialize')], capture_output=True, text=True, timeout=60)
    print(objc_run.stdout.strip())

failures = []
if run.returncode != 0 or 'done' not in run.stdout:
    failures.append(f'the portal harness ended with {run.returncode}: {run.stderr[-500:]}')


def value(output, key):
    found = re.search(rf'^{re.escape(key)}: (.*)$', output, re.M)
    return found.group(1) if found else None


checks = [
    ('database', '/nonexistent/other/WebUsers.sql', 'the portal opened another database than the one at its path'),
    ('servers made by two starts before the threads', '1',
     'a second start before the connection threads ran made another server'),
    ('accepting', 'true', 'the connection threads never marked the portal as accepting'),
    ('servers made by a start while accepting', '0', 'a start while accepting made another server'),
    ('port open', 'true', 'the server did not open its port'),
    ('the stop makes the caller wait', 'false', 'a stop blocks the thread that asks for it'),
    ('accepting after a stop', 'false', 'the portal still says it accepts connections after a stop'),
    ('timers after a stop', '0', 'a stop left the timers of the portal running'),
    ('port closed by a stop', 'true', 'a stop left the port open'),
    ('threads ended under a connection', '0', 'a stop ended the threads of a connection still open'),
    ('threads ended by a stop', 'true', 'a stop left the connection threads running'),
    ('servers made by a start after a stop', '1', 'a start after a stop no longer makes a server'),
    ('port open again', 'true', 'a start after a stop did not open the port'),
    ('timers after a start', '2', 'a start after a stop did not bring the timers back'),
    ('former threads ended', 'true', 'the threads of a former server are still running'),
    ('port open after three more', 'true', 'the port is not open after several stops and starts'),
    ('another port', 'true', 'a change of the port did not move the server to it'),
    ('https', 'true', 'a change to HTTPS did not reopen the server in HTTPS'),
    ('ports that could not be opened', '0', 'a server could not open the port of the one before it'),
    ('most servers open at once', '1', 'two servers of the portal were open at once'),
    ('timers running after finalize', '0', '+finalizeWebPortalClass left the portal\'s timers running'),
    ('default portal deallocated while referenced', 'false',
     '+finalizeWebPortalClass over-released the default portal: it was deallocated while the class referenced it'),
]
for key, expected, message in checks:
    found = value(run.stdout, key)
    if found != expected:
        failures.append(f'{message} ({key}: {found})')
cpu = value(run.stdout, 'connection threads cpu')
if cpu is None or float(cpu) > 0.2:
    failures.append(f'the connection threads spin instead of waiting on their run loops (cpu: {cpu} s in 0.5 s)')
for selector in sorted(set(re.findall(r'^timer selector not implemented: (.*)$', run.stdout, re.M))):
    failures.append(f'a timer targets -{selector}, which nothing implements')
if value(objc_run.stdout, 'observed class') != 'NSKVONotifying_WebPortal':
    failures.append(f'observing a portal did not make the KVO subclass ({value(objc_run.stdout, "observed class")})')
if value(objc_run.stdout, 'initialized') != '1':
    failures.append(f'+initialize ran the class initialization {value(objc_run.stdout, "initialized")} times, '
                    'once more for the KVO subclass')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: one server per start, a stop that closes it and ends its threads, a restart with the new port and '
      'protocol, the database at its path, no timer without a method, a finalization that keeps the portal, and '
      '+initialize once')
