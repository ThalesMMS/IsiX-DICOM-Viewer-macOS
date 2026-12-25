#!/usr/bin/env python3
"""Check the compressed Pixel Data repair gate and private publication.

These JPEG markers stand in for codestreams to test item boundaries. A codec
double exercises decoder errors, fallback and frame counts. Real compressed
pixels are checked separately in the isolated application.
"""
from pathlib import Path
import struct
import subprocess
import tempfile
import isix_modules

ROOT = Path(__file__).resolve().parents[1]
JPEG = '1.2.840.10008.1.2.4.70'
JLS = '1.2.840.10008.1.2.4.80'
END = struct.pack('<HHI', 0xfffe, 0xe0dd, 0)


def element(group, tag, vr, value, undefined=False):
    if isinstance(value, str):
        value = value.encode()
        value += b'\0' * (len(value) % 2)
    elif isinstance(value, int):
        value = struct.pack('<H', value)
    header = struct.pack('<HH', group, tag) + vr.encode()
    if vr in ('OB', 'SQ'):
        return header + b'\0\0' + struct.pack('<I', 0xffffffff if undefined else len(value)) + value
    return header + struct.pack('<H', len(value)) + value


def item(data):
    return struct.pack('<HHI', 0xfffe, 0xe000, len(data)) + data


def fixture(payload, syntax=JPEG, frames='1', extra=b'', sop='1.2.840.10008.5.1.4.1.1.2'):
    return (bytes(128) + b'DICM' + element(2, 16, 'UI', syntax)
            + element(8, 22, 'UI', sop) + element(8, 24, 'UI', '2.25.1')
            + element(32, 13, 'UI', '2.25.2') + element(32, 14, 'UI', '2.25.3')
            + element(40, 2, 'US', 1) + element(40, 8, 'IS', frames)
            + element(40, 16, 'US', 4) + element(40, 17, 'US', 4)
            + element(40, 256, 'US', 16) + extra
            + element(0x7fe0, 16, 'OB', payload, undefined=True))


sof = bytes.fromhex('ffc3000b100004000401011100')
sos = bytes.fromhex('ffda0008010100010000')


def stream(header=sof, scan=sos, data=b'\x12'):
    encoded = b'\xff\xd8' + header + scan + data + b'\xff\xd9'
    return encoded + bytes(len(encoded) % 2)


frame = item(stream())
valid = item(b'') + frame
jls = stream(header=sof.replace(b'\xc3', b'\xf7'), data=b'\xff\x21')
padded = stream(data=b'\x12\x34')
wrong_shape = stream(header=sof.replace(b'\0\x04\0\x04', b'\0\x02\0\x08'))
nested = element(0x88, 0x200, 'SQ', item(element(0x7fe0, 16, 'OB', valid + END, True)), True)
deep = b''
for _ in range(20):
    deep = element(8, 0x1111, 'SQ', item(deep))
positive = {
    'single': fixture(valid),
    'jpeg-ls': fixture(item(b'') + item(jls), JLS),
    'padded': fixture(item(b'') + item(padded)),
    'fragmented': fixture(item(b'') + item(stream()[:8]) + item(stream()[8:])),
    'split-eoi': fixture(item(b'') + item(padded[:-2]) + item(padded[-2:])),
    'thumbnail': fixture(item(b'') + item(stream(header=b'\xff\xe0\0\x06\xff\xd8\xff\xd9' + sof))),
    'stuffed': fixture(item(b'') + item(stream(data=b'\xff\x00\xff\xd0\x12'))),
    'two-frames': fixture(item(struct.pack('<II', 0, len(frame))) + frame * 2, frames='2'),
    'empty-table': fixture(valid + frame, frames='2'),
    'with-icon': fixture(valid, extra=nested + END),
}
negative = {
    'healthy': fixture(valid + END),
    'deep': fixture(valid + END, extra=deep),
    'concatenated': fixture(item(b'') + item(stream() * 2)),
    'missing-sof': fixture(item(b'') + item(stream(header=b''))),
    'missing-sos': fixture(item(b'') + item(stream(scan=b''))),
    'empty-scan': fixture(item(b'') + item(stream(data=b''))),
    'duplicate-sof': fixture(item(b'') + item(stream(header=sof * 2))),
    'malformed-sof': fixture(item(b'') + item(stream(header=sof.replace(b'\x0b', b'\x09')))),
    'wrong-shape': fixture(item(b'') + item(wrong_shape)),
    'wrong-second-shape': fixture(valid + item(wrong_shape), frames='2'),
    'wrong-precision': fixture(valid, extra=element(40, 257, 'US', 12)),
    'wrong-codec': fixture(valid, JLS),
    'wrong-samples': fixture(valid).replace(element(40, 2, 'US', 1), element(40, 2, 'US', 3)),
    'multiple-rows': fixture(valid).replace(element(40, 16, 'US', 4), element(40, 16, 'US', b'\x04\0\x05\0')),
    'wrong-vr': fixture(valid).replace(element(40, 16, 'US', 4), element(40, 16, 'IS', '4')),
    'bad-uid': fixture(valid).replace(b'2.25.1', b'2.Z5.1'),
    'reused-uid': fixture(valid).replace(b'2.25.1', b'2.25.3'),
    'mismatched-meta': fixture(valid).replace(element(2, 16, 'UI', JPEG),
                                                element(2, 3, 'UI', '2.25.9') + element(2, 16, 'UI', JPEG)),
    'wrong-syntax': fixture(valid, '1.2.840.10008.1.2.1'),
    'truncated-item': fixture(valid[:-1]),
    'truncated-frame': fixture(item(b'') + item(b'\xff\xd8\x12\x34')),
    'odd-item': fixture(item(b'') + item(b'\xff\xd8\x12\xff\xd9')),
    'invalid-tag': fixture(item(b'') + b'\xfd' + frame[1:]),
    'invalid-length': fixture(item(b'') + frame[:4] + b'\xff' * 4 + frame[8:]),
    'empty-item': fixture(item(b'') + item(b'') + frame),
    'bad-offset': fixture(item(struct.pack('<II', 0, len(frame) + 1)) + frame * 2, frames='2'),
    'bad-table': fixture(item(b'xx') + frame),
    'missing-frame': fixture(valid, frames='2'),
    'extra-frame': fixture(valid + frame),
    'bad-count': fixture(valid, frames='1\\2'),
    'duplicate-rows': fixture(valid, extra=element(40, 16, 'US', 8)),
    'broken-icon': fixture(valid, extra=nested),
    'trailing-item': fixture(valid + END + frame),
    'bytes-in-pixels': fixture(item(b'') + item(b'zz' + valid)),
    'DICOMDIR': fixture(valid, sop='1.2.840.10008.1.3.10'),
    'foreign': bytes(256) + valid,
}

driver = r'''
import Foundation
import CoreData
import IsiXDICOMFile

// Stand-ins for Core Data and the app's in-process codecs.
final class N2ManagedObjectContext: NSManagedObjectContext, @unchecked Sendable {
    private var deletions = 0
    override func delete(_ object: NSManagedObject) {
        // Like the debug context, access Swift state during Core Data undo.
        deletions += 1
        super.delete(object)
    }
    required init?(coder: NSCoder) { fatalError() }
    init(memoryStore: Bool) {
        super.init(concurrencyType: .mainQueueConcurrencyType)
        let schema = NSManagedObjectModel(), entity = NSEntityDescription(), attribute = NSAttributeDescription()
        entity.name = "Image"
        entity.managedObjectClassName = "NSManagedObject"
        attribute.name = "path"
        attribute.attributeType = .stringAttributeType
        let storedPath = NSAttributeDescription()
        storedPath.name = "pathString"
        storedPath.attributeType = .stringAttributeType
        storedPath.isOptional = true
        entity.properties = [attribute, storedPath]
        schema.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: schema)
        _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        persistentStoreCoordinator = coordinator
    }
    var defersSaves = true
    var commit = [() -> Void]()
    var discardActions = [() -> Void]()
    @objc(performAfterNextSuccessfulSave:)
    func perform(afterNextSuccessfulSave work: @escaping () -> Void) { commit.append(work) }
    func perform(afterDiscardingChanges work: @escaping () -> Void) { discardActions.append(work) }
}
final class DicomDatabase {
    let context = N2ManagedObjectContext(memoryStore: true)
    var summary = ""
    var managedObjectContext: Any? { context }
    var managedFolder = "/unused-database"
    func dataDirPath() -> String? { managedFolder }
    func uniquePathForNewDataFile(withExtension ext: String) -> String? { destination }
    func addImportRefusalSummary(_ line: String) { summary = line }
}
func DicomDatabaseRetireImportedFileAfterSave(_ c: N2ManagedObjectContext, _ a: String, _ b: String) {
    fatalError("An external or replaced original was scheduled for removal")
}
final class DicomFile {
    let attributes = NSMutableDictionary()
    init(_ path: String) {
        attributes["numberOfFrames"] = 2
        attributes[DICOMImportRecovery.jpegKey] = true
    }
    func dicomElements() -> NSMutableDictionary! { attributes }
}
enum HorosObjCException {
    static func caught(_ work: () -> Void) -> NSException? { work(); return nil }
}
class DCMObject {
    static var decoded: [Int32] = []
    static var failFrame: Int32?
    static func object(contentsOfFile path: String, decodingPixelData: Bool, lastGroup: UInt16) -> DCMObject? {
        DCMObject()
    }
    func attribute(withName name: String) -> Any? { DCMPixelDataAttribute() }
}
class DCMPixelDataAttribute {
    func decodeFrame(at index: Int32) -> NSData? {
        DCMObject.decoded.append(index)
        return index == DCMObject.failFrame ? nil : Data(count: 32) as NSData
    }
}
enum IsiXDCMTKTranscoding {
    case written, failed
    static func transcodeFile(atPath source: String, toTransferSyntax syntax: String, quality: Int,
                              destination: String, servesOriginal: (String, String) -> Bool,
                              error: NSErrorPointer) -> Self { .failed }
}

let folder = CommandLine.arguments[1]
let fm = FileManager.default
let destination = folder + "/output"
let url = URL(fileURLWithPath: destination)
for name in CommandLine.arguments.dropFirst(2) {
    let expected = name.hasPrefix("yes-")
    let path = folder + "/" + name
    let candidate = DICOMTriageFile(path: path)
    precondition(candidate.hasRepairableOpenJPEG == expected, name)
}
let source = folder + "/yes-two-frames"
let original = try Data(contentsOf: URL(fileURLWithPath: source))
let triage = DICOMTriageFile(path: source)
let reader = triage.reader!
let plan = try triage.parsed!.openJPEGFrames(in: reader)!
precondition(plan.frames == 2 && plan.decodedFrameBytes == 32)
let accept = { (_: String, _: EncapsulatedPixelRepair) in true }
let noCodec = { (_: String, _: String) in false }
func clean() throws {
    let entries = try fm.contentsOfDirectory(atPath: folder)
    precondition(!entries.contains { $0.hasSuffix(".part") } && !fm.fileExists(atPath: destination))
    let data = try Data(contentsOf: URL(fileURLWithPath: source))
    precondition(data == original)
}
do {
    try plan.writeCopy(from: reader, to: destination) { true }
    fatalError("cancelled copy survived")
} catch is CancellationError {}
try clean()
do {
    _ = try DICOMImportRecovery.publish(reader: reader, plan: plan, source: source, destination: destination,
        validate: accept, decompress: noCodec, write: { _, _, path in
            try Data([1]).write(to: URL(fileURLWithPath: path))
            throw POSIXError(.ENOSPC)
        })
    fatalError("a partial write was published")
} catch let error as POSIXError { precondition(error.code == .ENOSPC) }
try clean()
do {
    try Data([2]).write(to: url)
    _ = try DICOMImportRecovery.publish(reader: reader, plan: plan, source: source, destination: destination,
                                      validate: accept, decompress: noCodec)
    fatalError("publication overwrote its destination")
} catch DICOMImportRecovery.Failure.writing {}
let sentinel = try Data(contentsOf: url)
precondition(sentinel == Data([2]))
try fm.removeItem(at: url)
try clean()
let fallback = try DICOMImportRecovery.publish(reader: reader, plan: plan, source: source, destination: destination,
    validate: { path, _ in path.hasSuffix("/native.dcm") },
    decompress: { _, target in fm.createFile(atPath: target, contents: Data([3])) })
let native = try Data(contentsOf: url)
precondition(fallback.decompressed && native == Data([3]))
try Data([4]).write(to: url, options: .atomic)
fallback.discard()
let replaced = try Data(contentsOf: url)
precondition(replaced == Data([4]), "rollback removed someone else's file")
try fm.removeItem(at: url)
try clean()

for mode in ["stable", "replace-new", "replace-old", "modify-new", "modify-old", "referenced"] {
    let store = N2ManagedObjectContext(memoryStore: true)
    let old = URL(fileURLWithPath: folder + "/previous")
    try Data([1]).write(to: old)
    try Data([2]).write(to: url)
    ProbeRetire(store, old.path, destination)
    if mode == "referenced" {
        let object = NSEntityDescription.insertNewObject(forEntityName: "Image", into: store)
        object.setValue(old.path, forKey: "path")
        object.setValue(old.lastPathComponent, forKey: "pathString")
    }
    if mode.hasPrefix("replace") {
        try Data([3]).write(to: mode.hasSuffix("new") ? url : old, options: .atomic)
    } else if mode.hasPrefix("modify") {
        let handle = try FileHandle(forWritingTo: mode.hasSuffix("new") ? url : old)
        try handle.write(contentsOf: Data([4, 5]))
        try handle.close()
    }
    try store.save()
    precondition(store.commit.count == 1)
    store.commit.forEach { $0() }
    precondition(fm.fileExists(atPath: old.path) == (mode != "stable"), mode)
    if mode != "stable" { try fm.removeItem(at: old) }
    try fm.removeItem(at: url)
    try clean()
}

let healthy = folder + "/no-healthy"
let header = DicomFile(healthy)
let normal = try DICOMImportRecovery().read(healthy, parsed: header, database: DicomDatabase())
precondition(normal === header)
let deep = try DICOMImportRecovery().read(folder + "/no-deep", parsed: header, database: DicomDatabase())
precondition(deep === header)
try clean()
DCMObject.failFrame = 1
let refused = DICOMImportRecovery(), refusedDB = DicomDatabase()
do {
    _ = try refused.read(source, parsed: nil, database: refusedDB)
    fatalError("frame decoding failed with no fallback codec")
} catch DICOMImportRecovery.Failure.decoding {
    refused.refuse(DICOMImportRecovery.Failure.decoding, source: source)
}
refusedDB.context.defersSaves = false
refused.finish(in: refusedDB, stopped: false)
precondition(refusedDB.summary.contains("0 repaired, 0 decompressed, 0 skipped, 1 refused"))
try clean()
DCMObject.failFrame = nil
do {
    let managed = URL(fileURLWithPath: folder + "/managed-input")
    try original.write(to: managed)
    let recovery = DICOMImportRecovery(), db = DicomDatabase()
    db.managedFolder = folder
    let imported = try recovery.read(managed.path, parsed: nil, database: db)!
    let record = imported.attributes[DICOMImportRecovery.recordKey] as! DICOMImportRecovery.Record
    try Data([9]).write(to: managed, options: .atomic)
    let indexed = record.indexAtomically(in: db) {
        for _ in 0..<2 { record.indexedFrame(existing: nil) }
        return true
    }
    let contents = try Data(contentsOf: managed)
    precondition(indexed && contents == Data([9]))
    db.context.discardActions.forEach { $0() }
    try fm.removeItem(at: managed)
    try clean()
}
for mode in ["read-failed", "header-only", "unindexed", "duplicate", "rollback", "cancel", "partial",
             "exception", "unindexed-rollback", "replace-before", "replace-during"] {
    let recovery = DICOMImportRecovery(), db = DicomDatabase()
    DCMObject.decoded = []
    let imported = try recovery.read(source, parsed: mode == "read-failed" ? nil : header, database: db)!
    precondition(DCMObject.decoded == [0, 1])
    let data = try Data(contentsOf: url)
    precondition(data == original + EncapsulatedPixelRepair.delimiter)
    let record = imported.attributes[DICOMImportRecovery.recordKey] as! DICOMImportRecovery.Record
    if mode == "cancel" {
        precondition(recovery.cancel(imported.attributes) == source)
        recovery.finish(in: db, stopped: true)
        precondition(db.summary.contains("0 repaired") && db.summary.contains("1 refused"))
    } else {
        if mode.hasPrefix("replace-") {
            if mode == "replace-before" { try Data([7]).write(to: url, options: .atomic) }
            let succeeded = record.indexAtomically(in: db) {
                precondition(mode == "replace-during")
                for _ in 0..<2 { record.indexedFrame(existing: nil) }
                try! Data([7]).write(to: url, options: .atomic)
                return true
            }
            let replacement = try Data(contentsOf: url)
            precondition(!succeeded && replacement == Data([7]))
            try fm.removeItem(at: url)
        } else if mode == "partial" || mode == "exception" {
            let store = db.context
            func row(_ path: String) -> NSManagedObject {
                let object = NSEntityDescription.insertNewObject(forEntityName: "Image", into: store)
                object.setValue(path, forKey: "path")
                return object
            }
            let previous = row("original")
            try store.save()
            _ = row("earlier-unsaved")
            let succeeded = record.indexAtomically(in: db) {
                // Throw from Objective-C after the first frame, or finish
                // silently without the second frame.
                ProbeCatch {
                    previous.setValue(destination, forKey: "path")
                    record.indexedFrame(existing: nil)
                    _ = row(destination)
                    if mode == "exception" { ProbeRaise() }
                }
            }
            precondition(!succeeded && store.undoManager == nil)
            try store.save()
            let paths = try store.fetch(NSFetchRequest<NSManagedObject>(entityName: "Image"))
                .compactMap { $0.value(forKey: "path") as? String }.sorted()
            precondition(paths == ["earlier-unsaved", "original"], "per-file undo failed: \(paths)")
            try clean()
        } else if !mode.hasPrefix("unindexed") {
            let succeeded = record.indexAtomically(in: db) {
                for _ in 0..<2 { record.indexedFrame(existing: mode == "duplicate" ? healthy : nil) }
                return true
            }
            precondition(succeeded)
        }
        recovery.finish(in: db, stopped: false)
        precondition(db.summary.isEmpty)
        if mode.hasSuffix("rollback") {
            db.context.discardActions.forEach { $0() }
            precondition(db.summary.isEmpty)
        } else {
            db.context.commit.forEach { $0() }
            if mode == "duplicate" {
                precondition(db.summary.contains("0 repaired, 0 decompressed, 1 skipped, 0 refused"))
            } else if ["unindexed", "partial", "exception", "replace-before", "replace-during"].contains(mode) {
                precondition(db.summary.contains("0 repaired, 0 decompressed, 0 skipped, 1 refused"))
            } else {
                precondition(db.summary.contains("1 repaired, 0 decompressed, 0 skipped, 0 refused"))
                record.discard()
            }
        }
    }
    try clean()
}
print("PASS: structural rejection, codec fallback, publication failures, cancellation, rollback and durable counts")
'''
with tempfile.TemporaryDirectory(prefix='isix-terminal-item-') as scratch:
    work = Path(scratch)
    sources = ROOT / 'Horos/Sources'
    args = []
    for prefix, cases in (('yes-', positive), ('no-', negative)):
        for case, contents in cases.items():
            name = prefix + case
            (work / name).write_bytes(contents)
            (work / name).chmod(0o400)
            args.append(name)
    (work / 'main.swift').write_text(driver)
    recovery = (sources / 'DICOMImportRecovery.swift').read_text()
    (work / 'Recovery.swift').write_text(recovery.replace('import IsiXDICOMDataset', ''))
    adapter = (sources / 'DicomDatabase+CAPI.m').read_text()
    safety = (sources / 'HorosImportFileSafety.h').read_text()
    safety = safety[safety.index('static inline BOOL HorosSameImportedFileVersion('):]
    begin = adapter.index('BOOL DicomDatabaseWithImportUndoGroup(')
    body = adapter[begin:adapter.index('\n}', begin) + 2]
    (work / 'group.h').write_text('#import <CoreData/CoreData.h>\n' + body.split('{')[0] + ';\n'
                                  'BOOL ProbeCatch(void (NS_NOESCAPE ^work)(void));\nvoid ProbeRaise(void);\n'
                                  'void ProbeRetire(NSManagedObjectContext *, NSString *, NSString *);\n')
    (work / 'group.m').write_text('#import "group.h"\n' + body + '''
@interface N2ManagedObjectContext : NSManagedObjectContext
- (void)performAfterNextSuccessfulSave:(void (^)(void))work;
@end
''' + safety + '''
void ProbeRetire(NSManagedObjectContext *context, NSString *previous, NSString *next) {
    HorosRetireImportedFileAfterSave((N2ManagedObjectContext *)context, previous, next);
}
BOOL ProbeCatch(void (NS_NOESCAPE ^work)(void)) {
    @try { work(); return YES; }
    @catch (NSException *e) { return NO; }
}
void ProbeRaise(void) { [NSException raise:@"SyntheticFrame" format:@"second frame"]; }
''')
    subprocess.run(['xcrun', 'clang', '-fno-objc-arc', '-c', work / 'group.m', '-o', work / 'group.o'], check=True)
    flags = isix_modules.module_flags('IsiXDICOMFile', work / 'modules')
    flags += [flag for flag in isix_modules.module_flags('IsiXDatabase', work / 'modules') if flag not in flags]
    subprocess.run(['xcrun', 'swiftc', *flags,
                    '-import-objc-header', work / 'group.h', work / 'group.o',
                    sources / 'DICOMTriageMetadata.swift', work / 'Recovery.swift', work / 'main.swift',
                    '-o', work / 'check'], check=True)
    subprocess.run([work / 'check', work, *args], check=True)
