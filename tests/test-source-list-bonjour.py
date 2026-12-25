#!/usr/bin/env python3
"""The Sources list follows what Bonjour announces: where it answers, one row each, and its going.

DNS-SD resolves the port of a service apart from its addresses, which carry
none. The list read it from the address: a DICOM node on port 4242 was listed at
11112, not equal to the same node entered in the preferences, and nothing found
it among the destinations of a send. A service that moved kept its first
address, and one whose refresh failed was forgotten, so that its row stayed
after it left.

A shared database entered by its name is known by its address to the one open
and to Bonjour. The comparison asked the resolver, on the main thread, each
time. The names are looked up on other threads now, and the rows and the
selection follow once they answer: the row of the database shown stays the one
selected, and the one Bonjour lists by its address joins the one entered.

The members of SourceList that follow Bonjour run here as they are, with the
nodes of DataNodeIdentifier.m and RemoteDataNodeIdentifier.swift and the rules
of SourceListRules, over services made here, an array controller, and doubles
of the browser and of the preferences.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
source = (SOURCES / 'SourceList.swift').read_text(encoding='utf-8')
rules = (ROOT / 'Modules/IsiXDatabase/Sources/SourceListRules.swift').read_text(encoding='utf-8')


def member(start, indent='    '):
    at = source.index(start)
    end = '\n' + indent + '}\n'
    return source[at:source.index(end, at) + len(end)]


functions = '\n'.join(member(start, '') for start in ('private func serviceAddresses(', 'private func literallyEqual('))
members = '\n'.join(member(start) for start in (
    '    private func listed(', '    func remove(_ source: DataNodeIdentifier)', '    private func kind(of source:',
    '    private func listsBonjour(', '    private func entryIndex(of service:',
    '    func horosBonjourBrowser(_ browser: HorosBonjourBrowser, didFind service:',
    '    func horosBonjourBrowser(_ browser: HorosBonjourBrowser, didRemove service:',
    '    private func resolved(_ service: NetService)', '    func row(of source:', '    private func listedSource<',
    '    private func storedSharedDatabases()', '    private func reloadSharedDatabases()', '    private func listSharedDatabase(',
    '    func sharedDatabase(enteredAs', '    private func lookUpEnteredNames()',
    '    func netService(_ service: NetService, didNotResolve'))
sources_rules = rules[rules.index('    // MARK: Entered and detected sources'):rules.index('    // MARK: Mounted volumes')]

# What DataNodeIdentifier.m and .h import, with only what they use.
STUBS = {
    'PrettyCell.h': '#import <Cocoa/Cocoa.h>\n@interface PrettyCell : NSTextFieldCell\n@end\n',
    'RemoteDicomDatabase.h': '#import <Cocoa/Cocoa.h>\n@interface DicomDatabase : NSObject\n+(NSString*)baseDirPathForPath:(NSString*)path;\n@end\n',
    'NSImage+N2.h': '#import <Cocoa/Cocoa.h>\n@interface NSImage (N2Stub)\n-(NSSize)sizeByScalingProportionallyToSize:(NSSize)size;\n@end\n',
    'NSHost+N2.h': '#import <Cocoa/Cocoa.h>\n',
    'N2Debug.h': '#define N2LogStackTrace(...) NSLog(__VA_ARGS__)\n',
    'Horos-Swift.h': '@interface RemoteDataNodeIdentifier : DataNodeIdentifier\n@end\n'
                     '@interface RemoteDatabaseNodeIdentifier : RemoteDataNodeIdentifier\n@end\n'
                     '@interface DicomNodeIdentifier : RemoteDataNodeIdentifier\n@end\n',
    'stubs.m': '#import "PrettyCell.h"\n#import "RemoteDicomDatabase.h"\n#import "NSImage+N2.h"\n@implementation PrettyCell\n@end\n'
               '@implementation DicomDatabase\n+(NSString*)baseDirPathForPath:(NSString*)path { return path; }\n@end\n'
               '@implementation NSImage (N2Stub)\n-(NSSize)sizeByScalingProportionallyToSize:(NSSize)size { return size; }\n@end\n',
    'bridge.h': '#define HOROS_BRIDGING_HEADER 1\n#import "PrettyCell.h"\n#import "RemoteDicomDatabase.h"\n#import "DataNodeIdentifier.h"\n',
}

DRIVER = r'''
import AppKit
import Synchronization

/// In place of the system's, which asks the network.
public final class Host: NSObject {
    /// What the resolver knows, and how long it takes to answer.
    static let resolver = Mutex<(names: [String: [String]], delay: TimeInterval)>(([:], 0))
    let name: String
    init(_ name: String) { self.name = name }
    class func host(withAddressOrName name: NSString) -> Host { Host(name as String) }
    var addresses: [String] {
        precondition(!Thread.isMainThread, "the resolver was asked on the main thread")
        Thread.sleep(forTimeInterval: Self.resolver.withLock { $0.delay })
        return Self.resolver.withLock { $0.names[name] } ?? []
    }
}
struct PropertyListValue { var isNumber = false, intValue = 0, text = ""; let object: Any; init?(_ value: Any) { object = value; intValue = Int("\(value)") ?? 0 } }
enum DefaultPreferences { static func currentHost() -> Host { Host("this computer") } }
enum ActivityThread {
    static func runUnlisted<T: Sendable>(name: String, _ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in Thread { continuation.resume(returning: body()) }.start() }
    }
}
struct Preferences { var servers: [PropertyListValue]? = []; subscript(_ key: NetworkPreferences) -> [PropertyListValue]? { servers } }
enum NetworkPreferences { case osirixServers }
enum SourceListRules {
RULES
}

final class MountedDatabaseNodeIdentifier: LocalDatabaseNodeIdentifier {}
struct Annotations { func ended(_ volume: MountedDatabaseNodeIdentifier) {} }
enum AppController { static func uid() -> String? { "this application" } }
func bonjourTXTRecordUID(_ data: Data?) -> String? { nil }
enum BonjourPublisher { static func dictionaryFromXTRecordData(_ data: Data?) -> NSDictionary? { ["AETitle": "TXT"] } }
enum DICOMNodeService { static func nodeInfo(fromTXTRecordData data: Data?) -> NSMutableDictionary { ["Send": true] } }
final class HorosBonjourBrowser {}
final class SharedDatabase: DicomDatabase { let address: String; init(_ address: String) { self.address = address; super.init() } }
final class BrowserController { var database: DicomDatabase? }
extension DicomDatabase { static func `default`() -> DicomDatabase? { nil } }

/// A service that answers at `hosts` on `answers`, as BonjourService keeps them: the addresses without the port.
final class BonjourService: NetService {
    var hosts: [String] = [], answers = -1
    override var addresses: [Data]? {
        hosts.map { host in
            var found: UnsafeMutablePointer<addrinfo>?, hints = addrinfo()
            hints.ai_flags = AI_NUMERICHOST
            precondition(getaddrinfo(host, nil, &hints, &found) == 0)
            defer { freeaddrinfo(found) }
            return Data(bytes: found!.pointee.ai_addr, count: Int(found!.pointee.ai_addrlen))
        }
    }
    override var port: Int { answers }
    override func txtRecordData() -> Data? { Data() }
    override func resolve(withTimeout timeout: TimeInterval) {}
    override func stop() {}
}

FUNCTIONS

@MainActor final class SourceList: NSObject, @MainActor NetServiceDelegate {
    var browser: BrowserController? = BrowserController()
    let discAnnotations = Annotations()
    let sharedDatabaseBrowser: HorosBonjourBrowser? = HorosBonjourBrowser(), dicomNodeBrowser: HorosBonjourBrowser? = HorosBonjourBrowser()
    let arrayController: NSArrayController? = NSArrayController(content: NSMutableArray())
    var arranged: [Any] { arrayController?.arrangedObjects as? [Any] ?? [] }
    var content: [Any] { arrayController?.content as? [Any] ?? [] }
    var bonjourEntries: [(service: NetService, source: DataNodeIdentifier)] = []
    let doesNotSearchSharedDatabases = false, searchesDICOMNodes = true
    func removeBoxesOfUnlistedDatabases() {}
    func keepForAMinute(_ source: DataNodeIdentifier) {}
    func showLater(_ database: DicomDatabase?) {}
    /// The database open knows its address, never the name it was entered by.
    func source(for database: DicomDatabase?) -> DataNodeIdentifier? {
        (database as? SharedDatabase).map { shared($0.address) }
    }
    var preferences = Preferences(), namesLookedUp: Set<String> = [], followsSelection = true, selections = 0
    func selectSource(for database: DicomDatabase?) { selections += 1 }
    nonisolated static func host(_ first: Host?, isEqualTo second: Host?) -> Bool { first?.name == second?.name }
    func forgetEntered<Kind: DataNodeIdentifier>(_ kind: Kind.Type, stillStored: (Kind) -> Bool) {}
    /// Until the names being looked up answered.
    func waitForNames(_ seconds: TimeInterval = 0.3) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
    var shownRow: String { let row = row(of: source(for: browser?.database)); return row < 0 ? "none" : (arranged[row] as! DataNodeIdentifier).location }

MEMBERS

    /// `service` answers at `hosts` on `port`, which its resolution ends with.
    func answers(_ service: BonjourService, _ hosts: [String], _ port: Int) {
        (service.hosts, service.answers) = (hosts, port)
        resolved(service)
    }
    /// The rows, as they are found: where each answers, its AE title, and whether the user entered it and Bonjour announces it.
    var rows: [String] {
        content.compactMap { $0 as? DataNodeIdentifier }.map {
            "\($0.location ?? "nil") \($0.port) \($0.aetitle ?? "")\($0.entered ? " entered" : "")\($0.detected ? " detected" : "")"
        }.sorted()
    }
}

func shared(_ address: String) -> RemoteDatabaseNodeIdentifier {
    RemoteDatabaseNodeIdentifier.remoteDatabaseNodeIdentifier(withLocation: address, port: 8780, description: "shared", dictionary: nil) as! RemoteDatabaseNodeIdentifier
}

@MainActor func run() {
    var failed = false
    func check(_ what: String, _ got: [String], _ expected: [String]) {
        if got != expected { print("FAIL: \(what): \(got), not \(expected)"); failed = true }
    }
    func service(_ name: String, type: String = "_dicom._tcp.") -> BonjourService { BonjourService(domain: "local.", type: type, name: name) }
    func entered(_ host: String, _ port: UInt, _ aet: String) -> DataNodeIdentifier {
        let node = DicomNodeIdentifier.dicomNodeIdentifier(withLocation: host, port: port, aetitle: aet, description: "entered", dictionary: nil) as! DataNodeIdentifier
        node.entered = true
        return node
    }

    for host in ["10.0.0.5", "2001:db8::5"] {
        let list = SourceList(), node = service("STORE")
        list.horosBonjourBrowser(list.dicomNodeBrowser!, didFind: node)
        check("a service not resolved", list.rows, [])
        list.answers(node, [host], 4242)
        check("a node on port 4242", list.rows, ["\(host) 4242 STORE detected"])
        // The refresh fails, and then the service goes.
        list.netService(node, didNotResolve: [:])
        check("a refresh that failed", list.rows, ["\(host) 4242 STORE detected"])
        list.horosBonjourBrowser(list.dicomNodeBrowser!, didRemove: node)
        check("the service gone", list.rows, [])
    }

    let list = SourceList(), node = service("STORE")
    list.arrayController!.addObject(entered("10.0.0.5", 4242, "STORE"))
    list.horosBonjourBrowser(list.dicomNodeBrowser!, didFind: node)
    list.answers(node, ["10.0.0.5"], 4242)
    check("a node entered and announced", list.rows, ["10.0.0.5 4242 STORE entered detected"])
    // The entered node keeps the address the user gave.
    list.answers(node, ["10.0.0.7"], 4243)
    check("an entered node announced elsewhere", list.rows, ["10.0.0.5 4242 STORE entered detected"])

    let moving = SourceList(), moved = service("STORE")
    moving.horosBonjourBrowser(moving.dicomNodeBrowser!, didFind: moved)
    moving.answers(moved, ["10.0.0.5"], 4242)
    moving.answers(moved, ["10.0.0.4", "10.0.0.5"], 4242)
    check("a service with one more address", moving.rows, ["10.0.0.5 4242 STORE detected"])
    moving.answers(moved, ["10.0.0.6"], 4243)
    check("a service that moved", moving.rows, ["10.0.0.6 4243 STORE detected"])
    moving.arrayController!.addObject(entered("10.0.0.8", 104, "STORE"))
    moving.answers(moved, ["10.0.0.8"], 104)
    check("a service that moved to an entered node", moving.rows, ["10.0.0.8 104 STORE entered detected"])
    moving.horosBonjourBrowser(moving.dicomNodeBrowser!, didRemove: moved)
    check("the service of an entered node gone", moving.rows, ["10.0.0.8 104 STORE entered"])

    // A service that never answered is forgotten.
    let silent = service("SILENT")
    moving.horosBonjourBrowser(moving.dicomNodeBrowser!, didFind: silent)
    moving.netService(silent, didNotResolve: [:])
    check("the services known", moving.bonjourEntries.map { $0.service.name }, [])

    // The destination of a send that the node of a drop is.
    let store: [AnyHashable: Any] = ["Address": "10.0.0.5", "Port": "4242", "AETitle": "STORE"]
    let other: [AnyHashable: Any] = ["Address": "10.0.0.5", "Port": "104", "AETitle": "STORE"]
    let named: [AnyHashable: Any] = ["Address": "10.0.0.5", "Port": 4242, "AETitle": "PACS"]
    let dropped = entered("10.0.0.5", 4242, "STORE") as! DicomNodeIdentifier
    check("the destination by its AE title", ["\(dropped.index(among: [other, store, named]) ?? -1)"], ["1"])
    check("the destination by its address and port", ["\(dropped.index(among: [named, other]) ?? -1)"], ["0"])
    check("a node that is no destination", ["\(dropped.index(among: [other]) ?? -1)"], ["-1"])
    // The send window has the service at another of its addresses, or the node the user entered by its name.
    let elsewhere: [AnyHashable: Any] = ["Address": "10.0.0.4", "Port": "4242", "AETitle": "STORE"]
    let byName: [AnyHashable: Any] = ["Address": "Store.local", "Port": 4242, "AETitle": "PACS"]
    let hosts = ["10.0.0.4", "fe80::4%5", "store.local."]
    check("the destination at another address of the service", ["\(dropped.index(among: [elsewhere, byName, other], alsoAt: hosts) ?? -1)"], ["0"])
    check("the destination by the name of the computer", ["\(dropped.index(among: [byName, other], alsoAt: hosts) ?? -1)"], ["0"])
    check("a node of the same AE title elsewhere", ["\(dropped.index(among: [elsewhere]) ?? -1)"], ["-1"])

    // A shared database entered as ward.local, which answers at 10.0.0.9.
    let entry = ["Address": "ward.local", "Description": "Ward"]
    func sharing(announcedFirst: Bool, resolves: Bool) -> (SourceList, BonjourService) {
        Host.resolver.withLock { $0 = (resolves ? ["ward.local": ["fe80::9", "10.0.0.9"]] : [:], 0) }
        let list = SourceList(), service = service("Ward", type: "_osirixdb._tcp.")
        list.preferences.servers = [PropertyListValue(entry)!]
        func announce() {
            list.horosBonjourBrowser(list.sharedDatabaseBrowser!, didFind: service)
            list.answers(service, ["10.0.0.9"], 8780)
        }
        if announcedFirst { announce() }
        list.reloadSharedDatabases()
        list.waitForNames()
        if !announcedFirst { announce(); list.waitForNames() }
        return (list, service)
    }
    for first in [true, false] {
        let (list, service) = sharing(announcedFirst: first, resolves: true)
        check("a shared database entered by name and announced\(first ? " before" : "")", list.rows, ["ward.local 0  entered detected"])
        list.browser!.database = SharedDatabase("10.0.0.9")
        check("the row of the shared database open", [list.shownRow], ["ward.local"])
        list.horosBonjourBrowser(list.sharedDatabaseBrowser!, didRemove: service)
        check("the service of an entered shared database gone", list.rows, ["ward.local 0  entered"])
    }

    // The name does not resolve at first: two rows, one once it does.
    let (late, service9) = sharing(announcedFirst: false, resolves: false)
    late.browser!.database = SharedDatabase("10.0.0.9")
    check("a name that does not resolve", late.rows, ["10.0.0.9 8780  detected", "ward.local 0  entered"])
    check("the row of the database open then", [late.shownRow], ["10.0.0.9"])
    late.sharedDatabase(enteredAs: "ward.local", answersAt: ["10.0.0.9"])
    check("the name resolved as it opened", late.rows, ["ward.local 0  entered detected"])
    check("the row of the database open after", [late.shownRow, "\(late.selections)", "\(late.followsSelection)"], ["ward.local", "1", "true"])
    late.horosBonjourBrowser(late.sharedDatabaseBrowser!, didRemove: service9)
    check("its service gone", late.rows, ["ward.local 0  entered"])

    // The other computer moved: Bonjour finds it there, and the name is asked again.
    Host.resolver.withLock { $0 = (["ward.local": ["10.0.0.10"]], 0.1) }
    let moved9 = service("Ward", type: "_osirixdb._tcp.")
    late.horosBonjourBrowser(late.sharedDatabaseBrowser!, didFind: moved9)
    late.answers(moved9, ["10.0.0.10"], 8780)
    late.waitForNames(0.6)
    check("a shared database at another address", late.rows, ["ward.local 0  entered detected"])
    exit(failed ? 1 : 0)
}
run()
'''

with tempfile.TemporaryDirectory(prefix='horos-source-bonjour-') as folder:
    folder = Path(folder)
    for name, text in STUBS.items():
        (folder / name).write_text(text, encoding='utf-8')
    for name in ('DataNodeIdentifier.h', 'DataNodeIdentifier.m', 'RemoteDataNodeIdentifier.swift'):
        (folder / name).write_text((SOURCES / name).read_text(encoding='utf-8'), encoding='utf-8')
    (folder / 'main.swift').write_text(DRIVER.replace('RULES', sources_rules).replace('FUNCTIONS', functions).replace('MEMBERS', members.replace('private func reload', 'func reload')), encoding='utf-8')
    steps = [['xcrun', 'clang', '-c', '-fno-objc-arc', '-w', '-I', str(folder), str(folder / name), '-o', str(folder / (name + '.o'))]
             for name in ('DataNodeIdentifier.m', 'stubs.m')]
    steps.append(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', '-import-objc-header', str(folder / 'bridge.h'), '-Xcc', '-I' + str(folder),
                  str(folder / 'RemoteDataNodeIdentifier.swift'), str(folder / 'main.swift'), str(folder / 'DataNodeIdentifier.m.o'),
                  str(folder / 'stubs.m.o'), '-o', str(folder / 'probe')])
    for step in steps:
        built = subprocess.run(step, capture_output=True, text=True, timeout=300)
        if built.returncode:
            sys.exit('the probe did not compile:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
if ran.returncode:
    print(ran.stdout + ran.stderr[-1500:])
    sys.exit(1)
print('ok: a service is listed where it answers, in one row, and leaves the list when it goes')
