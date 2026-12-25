#!/usr/bin/env python3
"""A plugin that awaits the import of its files holds nothing up, and can cancel it.

PluginFileImport.swift and ActivityThread.swift are compiled as they are, in
Swift 6 as the app is, over stand-ins of the database and of DatabaseIngest: a
Core Data store with a row for each file indexed, in the context of the main
queue or in one of its own, as the two forms of the import use them. Checked:

- 300 files imported with `await`: a timer of the main run loop goes on firing,
  and the copies are indexed off the main thread;
- the result is that of the synchronous form for the same files: those
  imported, in order, and the reason of each one that is missing, that is not
  DICOM or that has no room;
- cancelled while it copies or while it indexes, or refused because the
  application is quitting: CancellationError, and no copy in the data folder;
- cancelled when part of the files is indexed: those stay, the others go;
- an indexing that raises: its error, with the copies left for a later search,
  since a row may name them.
"""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402

SOURCES = [root / 'Horos/Sources' / name for name in ('PluginFileImport.swift', 'ActivityThread.swift', 'HorosObjCException+Guards.swift')]

STANDINS = r"""
import CoreData
import Foundation
import IsiXContracts
import Synchronization

func _N2LogExceptionImpl(_ exception: NSException?, _ stack: Bool, _ function: UnsafePointer<CChar>?) {}

final class ThreadsManager: NSObject {
    static func `default`() -> ThreadsManager? { nil }
    func addThreadAndStart(_ thread: Thread) {}
}
extension Thread {
    var supportsCancel: Bool { get { false } set {} }
}

@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var path: String
    func completePath() -> String? { path }
}

/// What the test asks of the stand-ins, and what they saw.
struct Script {
    var copiesBeforeCancel = Int.max, indexedBeforeCancel = Int.max
    var room = Int.max
    var raises = false, quits = false
    /// Files indexed and saved together: a cancelled pass keeps the chunks before.
    var chunk = Int.max
    var copies = 0, indexed = 0, indexedOnMain = 0
    var cancel: (@Sendable () -> Void)?
}
let script = Mutex(Script())

final class DicomDatabase: @unchecked Sendable {
    let folder: String, context: NSManagedObjectContext

    init(folder: String, context: NSManagedObjectContext) { (self.folder, self.context) = (folder, context) }

    static func open(in folder: String) -> DicomDatabase {
        let path = NSAttributeDescription()
        path.name = "path"
        path.attributeType = .stringAttributeType
        let entity = NSEntityDescription()
        entity.name = "Image"
        entity.managedObjectClassName = "DicomImage"
        entity.properties = [path]
        let model = NSManagedObjectModel()
        model.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return DicomDatabase(folder: folder, context: context)
    }

    func uniquePathForNewDataFile(withExtension ext: String!) -> String! {
        let (number, cancel, room) = script.withLock { script -> (Int, (@Sendable () -> Void)?, Int) in
            script.copies += 1
            return (script.copies, script.copies == script.copiesBeforeCancel ? script.cancel : nil, script.room)
        }
        cancel?()
        return number > room ? nil : folder + "/\(number)." + ext
    }

    func object(withID id: Any!) -> Any! { (id as? NSManagedObjectID).map(context.object(with:)) }
}

struct DatabaseIngest {
    func whileAdmitted<Result>(_ body: () -> Result) -> Result? { script.withLock(\.quits) ? nil : body() }

    /// As the indexer: a cancelled pass indexes nothing of the chunk it was in.
    func index(_ paths: [Any]?, preset: IngestPreset, in database: DicomDatabase) -> [Any]? {
        precondition(preset.name == "plugin")
        if script.withLock(\.raises) { NSException(name: .genericException, reason: "the index raised", userInfo: nil).raise() }
        var rows: [DicomImage] = []
        let paths = paths?.compactMap { $0 as? String } ?? []
        for start in stride(from: 0, to: paths.count, by: min(script.withLock(\.chunk), max(paths.count, 1))) {
            var read: [String] = []
            for path in paths[start..<min(start + min(script.withLock(\.chunk), paths.count), paths.count)] {
                if FileManager.default.contents(atPath: path)?.starts(with: Data("DICM".utf8)) == true { read.append(path) }
                Thread.sleep(forTimeInterval: 0.002)
                let cancel = script.withLock { script -> (@Sendable () -> Void)? in
                    script.indexed += 1
                    if Thread.isMainThread { script.indexedOnMain += 1 }
                    return script.indexed == script.indexedBeforeCancel ? script.cancel : nil
                }
                cancel?()
                if Thread.current.isCancelled { return rows.map(\.objectID) }
            }
            let added = read.map { path in
                let row = NSEntityDescription.insertNewObject(forEntityName: "Image", into: database.context) as! DicomImage
                row.path = path
                return row
            }
            try! database.context.obtainPermanentIDs(for: added)
            try! database.context.save()
            rows += added
        }
        return rows.map(\.objectID)
    }

    func indexOnOwnContext(_ paths: [String], preset: IngestPreset, of database: DicomDatabase, finish: (DicomDatabase, [Any]?) -> Void) -> [Any]? {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = database.context.persistentStoreCoordinator
        let worker = DicomDatabase(folder: database.folder, context: context)
        // An exception does not cross the queue: it is raised again on this side, as the database's own call does.
        let (ids, exception) = context.performAndWait { () -> ([Any]?, NSException?) in
            var ids: [Any]?
            let exception = HorosObjCException.caught {
                ids = index(paths, preset: preset, in: worker)
                if ids != nil { finish(worker, ids) }
            }
            return (ids, exception)
        }
        exception?.raise()
        return ids
    }
}
"""

DRIVER = r"""
import CoreData
import Foundation

@MainActor final class Ticks: NSObject {
    var count = 0, longest = 0.0, last = Date()
    @objc func tick(_ timer: Timer) {
        longest = max(longest, Date().timeIntervalSince(last))
        last = Date()
        count += 1
    }
}

@MainActor enum Checks { static var failures = 0 }
@MainActor func check(_ good: Bool, _ what: @autoclosure () -> String) {
    if !good { Checks.failures += 1; print("FAIL: " + what()) }
}
@MainActor func timer(of ticks: Ticks) -> Timer {
    .scheduledTimer(timeInterval: 0.01, target: ticks, selector: #selector(Ticks.tick(_:)), userInfo: nil, repeats: true)
}

@MainActor func main(_ base: URL) async throws {
    let files = FileManager.default
    let input = base.appendingPathComponent("input")
    try files.createDirectory(at: input, withIntermediateDirectories: true)
    let many = try (0..<300).map { number in
        let url = input.appendingPathComponent("image \(number)")
        try Data("DICM\(number)".utf8).write(to: url)
        return url
    }
    let text = input.appendingPathComponent("notes.txt")
    try Data("notes".utf8).write(to: text)
    var made = 0
    func importer() throws -> (PluginFileImport, URL) {
        made += 1
        let data = base.appendingPathComponent("data \(made)")
        try files.createDirectory(at: data, withIntermediateDirectories: true)
        return (PluginFileImport(database: .open(in: data.path), ingest: DatabaseIngest()), data)
    }
    func kept(_ folder: URL) -> Int { (try? files.contentsOfDirectory(atPath: folder.path))?.count ?? -1 }

    // The main run loop while 300 files come in.
    script.withLock { $0 = Script() }
    let (awaited, data) = try importer()
    let ticks = Ticks()
    let ticking = timer(of: ticks)
    let all = try await awaited.run(many)
    ticking.invalidate()
    check(ticks.count >= 20 && ticks.longest < 0.5, "a timer fired \(ticks.count) times, \(ticks.longest) s apart at most, while the files came in")
    check(all.imported == many && all.failures.isEmpty && all.images.count == 300 && kept(data) == 300,
          "\(all.imported.count) imported, \(all.failures.count) failed, \(kept(data)) in the data folder")
    check(script.withLock(\.indexedOnMain) == 0, "\(script.withLock(\.indexedOnMain)) files were indexed on the main thread")
    let images = all.images.compactMap { awaited.database.object(withID: $0) as? DicomImage }.compactMap { $0.completePath() }
    check(images.count == 300 && images.allSatisfy(files.fileExists), "the images named by their identifiers are not those of the copies")

    // The same answer as the synchronous form.
    let mixed = [many[4], input.appendingPathComponent("absent"), text, many[2], many[4], many[9]]
    for room in [Int.max, 4] {
        script.withLock { $0 = Script(); $0.room = room }
        let (now, nowData) = try importer()
        let first = now.runNow(mixed)
        script.withLock { $0 = Script(); $0.room = room }
        let (later, laterData) = try importer()
        let second = try await later.run(mixed)
        func told(_ outcome: PluginFileImport.Outcome) -> [String] { outcome.failures.map { $0.file.lastPathComponent + ": " + $0.reason } }
        check(first.imported == second.imported && told(first) == told(second) && first.images.count == second.images.count
              && kept(nowData) == kept(laterData), "synchronous: \(first.imported) \(told(first)); awaited: \(second.imported) \(told(second))")
        check(second.imported == (room == 4 ? [many[4], many[2]] : [many[4], many[2], many[4], many[9]]) && kept(laterData) == second.imported.count,
              "with room for \(room): \(second.imported), \(kept(laterData)) copies")
        check(told(second).count == (room == 4 ? 4 : 2), "with room for \(room): \(told(second))")
    }

    // Cancelled, and refused by quitting.
    for (what, change, left) in [
        ("copying", { @Sendable (script: inout Script) in script.copiesBeforeCancel = 40 }, 0),
        ("indexing", { @Sendable (script: inout Script) in script.indexedBeforeCancel = 40 }, 0),
        ("indexing the third part", { @Sendable (script: inout Script) in script.indexedBeforeCancel = 40; script.chunk = 15 }, 30),
        ("quitting", { @Sendable (script: inout Script) in script.quits = true }, 0),
    ] as [(String, @Sendable (inout Script) -> Void, Int)] {
        let (cancelled, folder) = try importer()
        script.withLock { $0 = Script(); change(&$0) }
        let task = Task { try await cancelled.run(many) }
        script.withLock { $0.cancel = { task.cancel() } }
        do {
            let outcome = try await task.value
            check(false, "cancelled while \(what), it gives \(outcome.imported.count) files")
        } catch {
            check(error is CancellationError, "cancelled while \(what), it throws \(error)")
        }
        check(kept(folder) == left, "cancelled while \(what), \(kept(folder)) copies stay, not \(left)")
    }

    script.withLock { $0 = Script(); $0.raises = true }
    let (raising, folder) = try importer()
    do {
        _ = try await raising.run(Array(many.prefix(3)))
        check(false, "an indexing that raises gives a result")
    } catch {
        check(error.localizedDescription == "the index raised" && kept(folder) == 3, "an indexing that raises: \(error), \(kept(folder)) copies")
    }
}

Task { @MainActor in
    do { try await main(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)) } catch { check(false, "\(error)") }
    if Checks.failures == 0 { print("PASS: an awaited import of a plugin's files leaves the main thread free, answers as the other and cancels clean") }
    exit(Checks.failures == 0 ? 0 : 1)
}
RunLoop.main.run()
"""

with tempfile.TemporaryDirectory(prefix='plugin-file-import-') as folder:
    work = Path(folder)
    (work / 'Bridge.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n')
    (work / 'standins.swift').write_text(STANDINS)
    (work / 'main.swift').write_text(DRIVER)
    subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', '-I', str(root / 'Horos/Sources'), str(root / 'Horos/Sources/HorosObjCException.m'),
                    '-o', str(work / 'exception.o')], check=True, timeout=300)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Probe', '-import-objc-header', str(work / 'Bridge.h'),
                            '-I', str(root / 'Horos/Sources'), *isix_modules.module_flags('IsiXContracts', work / 'modules'),
                            *map(str, SOURCES), str(work / 'standins.swift'), str(work / 'main.swift'), str(work / 'exception.o'),
                            '-o', str(work / 'probe')], capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit('FAIL: the import does not compile with its stand-ins\n' + '\n'.join(
            line for line in built.stderr.splitlines() if 'error:' in line)[-4000:])
    ran = subprocess.run([str(work / 'probe'), str(work)], capture_output=True, text=True, timeout=120, env=dict(os.environ, TMPDIR=str(work)))
    print(ran.stdout.strip()[-3000:])
    if ran.returncode:
        sys.exit(ran.stderr[:1500] or 1)
