#!/usr/bin/env python3
"""The web portal and FindObject with Delete keep the locked studies.

The database window refuses to delete a locked study, and automatic cleanup
keeps it. An administrator of the web portal could delete one, or a series of
it, and be told of a success; an XML-RPC request, a link or a script could
delete one after a question that did not say it was locked.

`processDeleteObject` of WebPortalConnection+Data.swift and the deletion of
XMLRPCInterface+Display.swift are compiled as they are, with the real
StudyDeletion rule, over a Core Data store in memory and doubles of the rest.
Checked with locked, free and mixed studies: what is left in the store, what
the page says and what is logged; what the question at this Mac says, that it
counts only the studies that go, and that there is none when every study is
locked; that free studies are still deleted by both; and that the database
window, which these deletions do not go through, is told to list its rows again
once after a deletion that was saved, and not after one that was refused.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

ROOT = Path(__file__).resolve().parents[1]


def text(name):
    return (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8')


def member(name, start):
    source = text(name)
    at = source.index(start)
    return source[at:source.index('\n    }\n', at) + 7]


find = re.sub(r'\s+', ' ', member('XMLRPCInterface+Display.swift', '    private func findObjects('))
if 'guard delete(found, in: database) else { return Self.answer(-1) }' not in find or '.delete(study)' in find:
    sys.exit('FAIL: FindObject with Delete does not go through the deletion that keeps the locked studies, or does not answer -1')
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

DOUBLES = r'''
import AppKit
import CoreData

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var name: String?
    @NSManaged var lockedStudy: NSNumber?
    @NSManaged var series: NSSet?
    func imageSeries() -> [Any]? { series?.filter { !($0 as! NSManagedObject).isDeleted } }
}
@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var study: DicomStudy?
}

final class DicomDatabase {
    let managedObjectContext: NSManagedObjectContext
    init() {
        func relation(_ name: String) -> NSRelationshipDescription {
            let made = NSRelationshipDescription()
            made.name = name; made.isOptional = true
            return made
        }
        let name = NSAttributeDescription(), locked = NSAttributeDescription()
        name.name = "name"; name.attributeType = .stringAttributeType; name.isOptional = true
        locked.name = "lockedStudy"; locked.attributeType = .booleanAttributeType; locked.isOptional = true
        let study = NSEntityDescription(), series = NSEntityDescription()
        study.name = "Study"; study.managedObjectClassName = "DicomStudy"
        series.name = "Series"; series.managedObjectClassName = "DicomSeries"
        let toSeries = relation("series"), toStudy = relation("study")
        toSeries.destinationEntity = series; toSeries.deleteRule = .cascadeDeleteRule; toSeries.inverseRelationship = toStudy
        toStudy.destinationEntity = study; toStudy.maxCount = 1; toStudy.deleteRule = .nullifyDeleteRule; toStudy.inverseRelationship = toSeries
        study.properties = [name, locked, toSeries]
        series.properties = [toStudy]
        let model = NSManagedObjectModel()
        model.entities = [study, series]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        managedObjectContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = coordinator
    }
    func save() -> Bool { (try? managedObjectContext.save()) != nil }
    /// The refreshes asked for, by the rows still to be saved when they were.
    var refreshes: [Bool] = []
    /// A study of two series.
    func study(_ name: String, locked: Bool?) -> DicomStudy {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: managedObjectContext) as! DicomStudy
        study.name = name
        study.lockedStudy = locked.map { NSNumber(value: $0) }
        for _ in 0..<2 { (NSEntityDescription.insertNewObject(forEntityName: "Series", into: managedObjectContext) as! DicomSeries).study = study }
        _ = save()
        return study
    }
    func count(_ entity: String) -> Int { try! managedObjectContext.count(for: NSFetchRequest<NSManagedObject>(entityName: entity)) }
}

enum DatabaseCleanupService {
    static func postRefreshNotifications(of database: DicomDatabase) { database.refreshes.append(database.managedObjectContext.hasChanges) }
}

func objcArg(_ object: Any?) -> CVarArg { "\(object ?? "")" as NSString }
@MainActor func onMainRunLoopSync<Value>(_ body: @MainActor () -> Value) -> Value { body() }

@MainActor enum HorosAlertPanel {
    static let alternateResponse = 0
    static var messages: [String] = []
    static func runCritical(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message ?? "")
        return alternateResponse
    }
}

final class Tokens {
    var errors: [String] = [], messages: [String] = []
    func addError(_ error: String!) { errors.append(error) }
    func addMessage(_ message: String!) { messages.append(message) }
}
final class Response { let tokens = Tokens() }
final class User { let name = "admin" }
final class Portal {
    var log: [String] = []
    func updateLogEntry(forStudy study: DicomStudy?, withMessage message: String, forUser user: String?, ip: String?) { log.append(message) }
}

@MainActor final class WebPortalConnection {
    var response: Response! = Response()
    let user: User? = User()
    let portal: Portal? = Portal()
    let peerAddress: String? = "127.0.0.1"
    let independentDicomDatabase: DicomDatabase?
    var asked: NSManagedObject?
    init(_ database: DicomDatabase) { independentDicomDatabase = database }
    func objectWithXID(_ XID: NSString?) -> Any? { asked }
PORTAL}

@MainActor final class XMLRPCInterface {
    func study(for object: NSManagedObject?) -> DicomStudy? { (object as? DicomStudy) ?? (object as? DicomSeries)?.study }
    func deleting(_ found: [Any], in database: DicomDatabase) -> Bool { delete(found, in: database) }
FIND}
'''

MAIN = r'''
import AppKit
import CoreData

@MainActor var failed = false
@MainActor func check(_ condition: Bool, _ message: String) {
    if !condition { failed = true; print("FAIL:", message) }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    for (what, locked, series) in [("a locked study", true, false), ("a series of a locked study", true, true),
                                   ("a study", false, false), ("a series", false, true), ("a study never locked", nil, false)] as [(String, Bool?, Bool)] {
        let database = DicomDatabase(), study = database.study("A", locked: locked), connection = WebPortalConnection(database)
        connection.asked = series ? study.series!.anyObject() as? DicomSeries : study
        let gone = connection.processDeleteObject("xid")
        let tokens = connection.response.tokens
        check(database.refreshes == (locked == true ? [] : [false]), "portal: \(what): the list is told \(database.refreshes)")
        if locked == true {
            check(!gone && database.count("Study") == 1 && database.count("Series") == 2, "portal: \(what) was deleted")
            check(tokens.messages.isEmpty && tokens.errors.count == 1 && tokens.errors[0].contains("locked"), "portal: \(what): the page says \(tokens.messages + tokens.errors)")
            check(connection.portal!.log.isEmpty, "portal: \(what): a deletion is logged")
        } else {
            check(gone == !series && database.count("Study") == (series ? 1 : 0) && database.count("Series") == (series ? 1 : 0), "portal: \(what) was not deleted")
            check(tokens.errors.isEmpty && tokens.messages.count == 1 && connection.portal!.log.count == 1, "portal: \(what): the page or the log misses the deletion")
        }
    }

    let interface = XMLRPCInterface()
    for (locks, question, kept) in [([true, true], nil, "none"), ([true, false, nil, true], (2, 2), "some"), ([false, nil], (2, 0), "free")] as [([Bool?], (Int, Int)?, String)] {
        let database = DicomDatabase()
        let studies = locks.enumerated().map { database.study("\($0)", locked: $1) }
        HorosAlertPanel.messages = []
        // A study found by itself and by one of its series counts once.
        let deleted = interface.deleting(studies + [studies[0].series!.anyObject()!], in: database)
        check(deleted == (question != nil), "FindObject, \(kept): answered \(deleted)")
        check(database.refreshes == (question == nil ? [] : [false]), "FindObject, \(kept): the list is told \(database.refreshes)")
        check(database.count("Study") == locks.filter { $0 == true }.count, "FindObject, \(kept): \(database.count("Study")) studies are left")
        check(HorosAlertPanel.messages.count == (question == nil ? 0 : 1), "FindObject, \(kept): \(HorosAlertPanel.messages.count) questions")
        if let (goes, stays) = question, let message = HorosAlertPanel.messages.first {
            check(message.contains("delete \(goes) studies") && message.contains("not be deleted: \(stays).") == (stays > 0) && message.contains("ocked") == (stays > 0),
                  "FindObject, \(kept): the question is \(message)")
        }
    }
    if failed { exit(1) }
    print("PASS: the web portal and FindObject with Delete keep the locked studies and say so, and delete the others")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-locked-deletion-') as tmp:
    work = Path(tmp)
    (work / 'Doubles.swift').write_text(
        DOUBLES.replace('PORTAL', member('WebPortalConnection+Data.swift', '    func processDeleteObject('))
        .replace('FIND', member('XMLRPCInterface+Display.swift', '    private func delete(')))
    (work / 'main.swift').write_text(MAIN)
    rules = [str(ROOT / 'Modules/IsiXDatabase/Sources' / name) for name in ('StudyListRowRules.swift', 'StudyListColumnTitles.swift', 'StoredBirthDate.swift')]
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(work / 'Doubles.swift'), str(work / 'main.swift'), *rules,
                    '-o', str(work / 'driver')], check=True)
    run = subprocess.run([str(work / 'driver')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(run.stdout)
    if run.returncode:
        sys.stderr.write(run.stderr[-3000:])
        sys.exit(1)
