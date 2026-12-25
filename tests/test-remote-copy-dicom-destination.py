#!/usr/bin/env python3
"""Images of a shared database reach a DICOM node, or another shared database.

Dropped on a DICOM node in Sources, they were sent by the computer that shares
the database, which answers nothing about how the sending went: a node that
refused it, or that only this computer can reach, got nothing and nobody was
told. The send window now opens on that node, as for the images of a local
database (SourceListRules.copyRoute, in SourceListRulesTests.swift). The server
is asked to send them on only to another shared database.

1. The whole forwardFromSharedDatabase of SourceCopyJob runs against a server
   that answers, does not answer or raises, and a destination that is not known:
   Activity says that a sending was handed over to the server, or the person is
   told that nothing was sent, once and by the name of the destination, and
   nothing is said after a cancellation.
2. forwardTarget reads the address, the port and the AE title of the entry of a
   shared database, and an entry without them is not complete.
3. DataNodeIdentifier.m and RemoteDataNodeIdentifier.swift, against stubs for
   what they import: a node entered in the preferences, one resolved through
   Bonjour and one with an "AET@host" location are the node of the preferences
   with their host, port and AE title, on which the send window opens; another
   AE title or a node Bonjour has not resolved is not. Equal nodes, DICOM, local
   and remote databases, have the same -hash, and a set holds a DICOM node once
   however it was listed.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []


def read(path):
    return (root / path).read_text(encoding='utf-8')


sys.path.insert(0, str(Path(__file__).resolve().parent))

import isix_modules  # noqa: E402

FORWARD = r'''
import Foundation

final class NSManagedObjectContext {}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) { body() }
enum BrowserObjC { static func log(_ exception: NSException, stack: Bool, _ place: String) {} }
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
nonisolated(unsafe) var statuses: [String] = []
extension Thread { var status: String? { get { statuses.last } set { statuses.append(newValue ?? "") } } }
struct DicomImage { let path: String }
class DicomDatabase {
    var managedObjectContext: NSManagedObjectContext?
    func privateQueueIndependentDatabase() -> Any? { self }
}
final class RemoteDicomDatabase: DicomDatabase {
    enum Server { case answers, isSilent, raises }
    nonisolated(unsafe) static var server = Server.answers, info: NSDictionary?, asked: [String] = []
    static func database(forLocation location: String?, port: UInt, name: String?, update: Bool) -> RemoteDicomDatabase? { RemoteDicomDatabase() }
    func fetchDicomDestinationInfo() -> NSDictionary? { Self.info }
    func requestStoreSCU(_ images: [Any]?, toDestinationAETitle aet: String?, address: String?, port: Int, transferSyntax: Int32) -> Bool? {
        Self.asked.append("\(images?.count ?? 0) to \(aet ?? "nil")@\(address ?? "nil"):\(port)")
        if Self.server == .raises { NSException(name: .genericException, reason: "not connected", userInfo: nil).raise() }
        return Self.server == .answers
    }
}
@TARGET@
struct SourceCopyJob {
    struct Destination { var location: String?, port: UInt = 8780, name: String?, target = ForwardTarget() }
    struct Databases { let source: DicomDatabase? }
    let destination: Destination
    let databases = Databases(source: RemoteDicomDatabase())
    nonisolated(unsafe) static var told: [String] = []
    func images(in database: DicomDatabase?) -> [DicomImage] { [DicomImage(path: "1.dcm"), DicomImage(path: "2.dcm")] }
    func distinctFiles(of images: [DicomImage]) -> [(image: DicomImage, path: String?)] { images.map { ($0, $0.path) } }
    func tell(_ message: String) { Self.told.append(message) }
@TELL@
@FORWARD@
}

nonisolated(unsafe) var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: " + what); failed = true } }
/// One forwarding on a thread of its own, as the application runs it.
func forward(_ server: RemoteDicomDatabase.Server, info: NSDictionary?, cancelled: Bool = false) -> (told: [String], asked: [String]) {
    (RemoteDicomDatabase.server, RemoteDicomDatabase.info, RemoteDicomDatabase.asked, SourceCopyJob.told, statuses) = (server, info, [], [], [])
    let thread = Thread {
        if cancelled { Thread.current.cancel() }
        SourceCopyJob(destination: .init(location: "10.0.0.2", name: "Ward 7", target: ForwardTarget(address: "10.0.0.2"))).forwardFromSharedDatabase()
    }
    thread.start()
    while !thread.isFinished { Thread.sleep(forTimeInterval: 0.01) }
    return (SourceCopyJob.told, RemoteDicomDatabase.asked)
}
let known: NSDictionary = ["AETitle": "WARD7", "Port": "11112", "TransferSyntax": 0]
var result = forward(.answers, info: known)
check(result.told.isEmpty && result.asked == ["2 to WARD7@10.0.0.2:11112"] && statuses.last?.hasPrefix("Handed over: the computer that shares") == true, "a server that answered: \(result)")
for server in [RemoteDicomDatabase.Server.isSilent, .raises] {
    result = forward(server, info: known)
    check(result.told.count == 1 && result.told[0].hasPrefix("Nothing was sent to Ward 7: the computer that shares the database did not answer."),
          "a server that \(server): \(result)")
    check(forward(server, info: known, cancelled: true).told.isEmpty, "a sending the person cancelled is told, of a server that \(server)")
}
result = forward(.answers, info: ["Port": "11112"])
check(result.told.count == 1 && result.told[0].hasPrefix("Nothing was sent to Ward 7: its address, port or AE title is not known.") && result.asked.isEmpty,
      "a destination without an AE title: \(result)")
check(forward(.answers, info: nil, cancelled: true).told.isEmpty, "a sending the person cancelled is told, to a destination that is not known")
exit(failed ? 1 : 0)
'''


def member(text, signature):
    at = text.index(signature)
    return text[at:braces(text, at)]


def braces(text, at):
    depth = 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return index + 1
    raise ValueError(at)


def forward_failures():
    """What the forwarding tells, run without a network."""
    text = read('Horos/Sources/SourceCopyJob.swift')
    program = (FORWARD.replace('@TARGET@', member(text, 'struct ForwardTarget: Sendable, Equatable {') + '\n'
                               + member(text, 'private func integerValue(_ value: Any?) -> Int {'))
               .replace('@TELL@', member(text, 'private func tellNotSent(').replace('private func', 'func', 1))
               .replace('@FORWARD@', member(text, 'private func forwardFromSharedDatabase() {').replace('private func', 'func', 1)))
    sources = root / 'Horos/Sources'
    with tempfile.TemporaryDirectory(prefix='horos-remote-forward-') as folder:
        folder = Path(folder)
        (folder / 'main.swift').write_text(program, encoding='utf-8')
        for step in (['xcrun', 'clang', '-fno-objc-arc', '-fobjc-exceptions', '-c', str(sources / 'HorosObjCException.m'), '-o', str(folder / 'exception.o')],
                     ['xcrun', 'swiftc', '-suppress-warnings', '-import-objc-header', str(sources / 'HorosObjCException.h'), str(folder / 'main.swift'),
                      str(sources / 'HorosObjCException+Guards.swift'), *isix_modules.log_text_sources(), str(folder / 'exception.o'), '-o', str(folder / 'probe')]):
            built = subprocess.run(step, capture_output=True, text=True)
            if built.returncode:
                return ['the forwarding does not build:\n' + built.stderr[-3000:]]
        ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
        return [] if ran.returncode == 0 else [ran.stdout.strip() or f'the forwarding ended with {ran.returncode}: {ran.stderr[-800:]}']


failures += forward_failures()

nodes = read('Horos/Sources/RemoteDataNodeIdentifier.swift')
base = read('Horos/Sources/DataNodeIdentifier.m')
header = read('Horos/Sources/DataNodeIdentifier.h')


job = read('Horos/Sources/SourceCopyJob.swift')
forward = (member(job, 'struct ForwardTarget: Sendable, Equatable {') + '\n' + member(job, 'private func integerValue(_ value: Any?) -> Int {') + '\n'
           + member(job, 'static func forwardTarget(of destination: DataNodeIdentifier?) -> ForwardTarget {').replace('static func', 'func', 1))

# What DataNodeIdentifier.m and .h import, with only what they use.
STUBS = {
    'PrettyCell.h': '#import <Cocoa/Cocoa.h>\n@interface PrettyCell : NSTextFieldCell\n@end\n',
    'RemoteDicomDatabase.h': '#import <Cocoa/Cocoa.h>\n@interface DicomDatabase : NSObject\n'
                             '+(NSString*)baseDirPathForPath:(NSString*)path;\n@end\n',
    'NSImage+N2.h': '#import <Cocoa/Cocoa.h>\n@interface NSImage (N2Stub)\n'
                    '-(NSSize)sizeByScalingProportionallyToSize:(NSSize)size;\n@end\n',
    'NSHost+N2.h': '#import <Cocoa/Cocoa.h>\n',
    'N2Debug.h': '#define N2LogStackTrace(...) NSLog(__VA_ARGS__)\n',
    'Horos-Swift.h': '@interface RemoteDataNodeIdentifier : DataNodeIdentifier\n@end\n'
                     '@interface RemoteDatabaseNodeIdentifier : RemoteDataNodeIdentifier\n@end\n'
                     '@interface DicomNodeIdentifier : RemoteDataNodeIdentifier\n@end\n',
    'stubs.m': '#import "PrettyCell.h"\n#import "RemoteDicomDatabase.h"\n#import "NSImage+N2.h"\n'
               '@implementation PrettyCell\n@end\n'
               '@implementation DicomDatabase\n+(NSString*)baseDirPathForPath:(NSString*)path { return path; }\n@end\n'
               '@implementation NSImage (N2Stub)\n-(NSSize)sizeByScalingProportionallyToSize:(NSSize)size { return size; }\n@end\n',
    'bridge.h': '#define HOROS_BRIDGING_HEADER 1\n#import "PrettyCell.h"\n#import "DataNodeIdentifier.h"\n',
}

# -[NSHost hostWithAddressOrName:] of NSHost+N2, without DNS.
HOST = r'''
import Foundation
extension Host {
    class func host(withAddressOrName name: NSString) -> Host {
        return Host(address: name as String)
    }
}
'''

MAIN = r'''
import Foundation

''' + forward + r'''
func dicom(_ location: String?, _ port: UInt, _ aet: String?, _ dictionary: NSDictionary? = nil) -> DataNodeIdentifier {
    return DicomNodeIdentifier.dicomNodeIdentifier(withLocation: location, port: port, aetitle: aet, description: "node", dictionary: dictionary) as! DataNodeIdentifier
}
func shared(_ location: String, _ port: UInt, _ dictionary: NSDictionary?) -> DataNodeIdentifier {
    return RemoteDatabaseNodeIdentifier.remoteDatabaseNodeIdentifier(withLocation: location, port: port, description: "db", dictionary: dictionary) as! DataNodeIdentifier
}

let port: UInt = 11112, aet = "STORE811", folder = CommandLine.arguments[1]

let server: NSDictionary = ["Address": "127.0.0.1", "Port": String(port), "AETitle": aet, "Description": "store", "TransferSyntax": 0]
let entered = dicom("127.0.0.1", port, aet, server)
let bonjour = dicom("127.0.0.1", port, aet)
let legacy = dicom("\(aet)@127.0.0.1", port, nil)
var failed = false
func expect(_ condition: Bool, _ what: String) {
    if !condition { print("FAIL\t" + what); failed = true }
}

// 2
let entry = forwardTarget(of: shared("127.0.0.1", 8780, ["port": "104", "AETitle": "WARD7"]))
expect(entry == ForwardTarget(address: "127.0.0.1", port: 104, aeTitle: "WARD7") && entry.isComplete, "the entry of a shared database gives \(entry)")
expect(!forwardTarget(of: shared("127.0.0.1", 8780, nil)).isComplete, "an entry without an AE title is complete")

// 3
for (name, node) in [("entered", entered), ("bonjour", bonjour), ("legacy", legacy)] {
    expect(node.isEqual(to: server as? [AnyHashable: Any]), "the send window does not open on the \(name) node")
}
expect(!dicom("127.0.0.1", port, "OTHER").isEqual(to: server as? [AnyHashable: Any]), "the send window opens on a node with another AE title")
expect(!dicom(nil, 0, "").isEqual(to: server as? [AnyHashable: Any]), "the send window opens on a node for one Bonjour has not resolved")
let path = folder + "/Horos Data"
try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
try? FileManager.default.createSymbolicLink(atPath: folder + "/link", withDestinationPath: path)
let all: [(String, DataNodeIdentifier)] = [
    ("entered", entered), ("bonjour", bonjour), ("legacy", legacy),
    ("upper-case host", dicom("PACS.example.org", 104, "A")), ("lower-case host", dicom("pacs.example.org.", 104, "A")),
    ("IPv6", dicom("::1", 104, "A")), ("IPv6 long", dicom("0:0:0:0:0:0:0:1", 104, "A")),
    ("other AE title", dicom("127.0.0.1", port, "OTHER")), ("unresolved", dicom(nil, 0, "")),
    ("local", LocalDatabaseNodeIdentifier.localDatabaseNodeIdentifier(withPath: path) as! DataNodeIdentifier),
    ("local again", LocalDatabaseNodeIdentifier.localDatabaseNodeIdentifier(withPath: path) as! DataNodeIdentifier),
    ("local through a link", LocalDatabaseNodeIdentifier.localDatabaseNodeIdentifier(withPath: folder + "/link") as! DataNodeIdentifier),
    ("remote database", RemoteDatabaseNodeIdentifier.remoteDatabaseNodeIdentifier(withLocation: "127.0.0.1", port: 8780, description: "db", dictionary: nil) as! DataNodeIdentifier),
    ("remote database again", RemoteDatabaseNodeIdentifier.remoteDatabaseNodeIdentifier(withLocation: "127.0.0.1", port: 8780, description: "db", dictionary: nil) as! DataNodeIdentifier),
]
var pairs = 0
for (a, x) in all {
    for (b, y) in all where x !== y && x.isEqual(y) {
        pairs += 1
        expect(x.hash == y.hash, "\(a) equals \(b) but their hashes differ")
    }
}
expect(pairs >= 12, "only \(pairs) equal pairs: the list no longer exercises the hash")
let set = NSMutableSet(array: [entered, bonjour, legacy])
expect(set.count == 1, "a set holds \(set.count) copies of one DICOM node")
expect(NSSet(object: entered).contains(dicom("127.0.0.1", port, aet)), "a set does not find a DICOM node listed again")
expect(NSSet(object: entered).member(bonjour) as AnyObject? === entered, "a set does not find a DICOM node by the same node from Bonjour")
expect(Set([entered, bonjour, legacy]).count == 1, "a Swift set holds one DICOM node more than once")
print(failed ? "failed" : "ok")
'''

with tempfile.TemporaryDirectory(prefix='horos-remote-copy-dicom-') as folder:
    folder = Path(folder)
    for name, text in STUBS.items():
        (folder / name).write_text(text, encoding='utf-8')
    (folder / 'DataNodeIdentifier.h').write_text(header, encoding='utf-8')
    (folder / 'DataNodeIdentifier.m').write_text(base, encoding='utf-8')
    (folder / 'nodes.swift').write_text(nodes, encoding='utf-8')
    (folder / 'host.swift').write_text(HOST, encoding='utf-8')
    (folder / 'main.swift').write_text(MAIN, encoding='utf-8')
    binary = str(folder / 'harness')
    built = None
    for source in ('DataNodeIdentifier.m', 'stubs.m'):
        built = subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-w', '-I', str(folder), str(folder / source),
                                '-o', str(folder / (source + '.o'))], capture_output=True, text=True)
        if built.returncode != 0:
            break
    if built.returncode == 0:
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-import-objc-header', str(folder / 'bridge.h'),
                                '-Xcc', '-I' + str(folder), str(folder / 'nodes.swift'), str(folder / 'host.swift'),
                                str(folder / 'main.swift'), str(folder / 'DataNodeIdentifier.m.o'), str(folder / 'stubs.m.o'),
                                '-o', binary], capture_output=True, text=True)
    if built.returncode != 0:
        print('FAIL: the harness does not compile:\n' + built.stderr[-3000:])
        sys.exit(1)

    (folder / 'nodes').mkdir()
    result = subprocess.run([binary, str(folder / 'nodes')], capture_output=True, text=True, timeout=120)
    lines = result.stdout.strip().splitlines()
    if result.returncode != 0:
        failures.append('the harness died (%d): %s' % (result.returncode, result.stderr[-500:]))
    if not lines or lines[-1] not in ('ok', 'failed'):
        failures.append('the harness did not finish: %r' % result.stdout[-500:])
    failures += [line.split('\t', 1)[1] for line in lines if line.startswith('FAIL\t')]


if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('PASS: a sending that a shared database does not take is told, the send window opens on the node of a drop, and equal nodes hash alike')
