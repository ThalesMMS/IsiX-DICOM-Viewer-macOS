#!/usr/bin/env python3
"""A study given to an account of the portal stays in it when its identity changes.

An account has a study by a copy of its Study Instance UID and of the identifier
of its patient, in the portal's own database. Unifying or correcting the patient,
merging the study into another, or choosing other fields for the identifier in
the preferences changed the index alone: the account no longer found the study,
and nobody was told.

PortalLinkFollowing.swift is compiled as it is, with the rule of IsiXDatabase,
the listings of WebPortalUser.swift, the save of WebPortalDatabase.swift and the
new identifiers of DatabaseStartupRepairs.swift, over the app's two Core Data
models in disposable SQLite stores, one of studies and one of accounts:
- a study whose patient changed is seen by who saw it, in the list and by the
  question each image asks, and by nobody else;
- a study merged into another leaves the account with that one, by one link;
- with other fields in the identifier every account keeps its studies, and a
  link of another patient with the same Study Instance UID stays with its own;
- a change in another database leaves the link to a study the portal still has;
- accounts that cannot be saved are told of, and nothing is changed by halves.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import isix_modules
import process_graph_stand_in

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc, momc)', file=sys.stderr)
    sys.exit(2)

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
user = (sources / 'WebPortalUser.swift').read_text()
accounts = (sources / 'WebPortalDatabase.swift').read_text()
repairs = (sources / 'DatabaseStartupRepairs.swift').read_text()


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at)]


SLICES = {
    'LISTING_HELPERS': between(user, 'fileprivate let TIMEOUT', '/// Core Data entity for a web user.'),
    'LISTINGS': '\n'.join((between(user, '    @objc(cachedArrayForArray:)', '    @objc(generatePassword)'),
                           between(user, '    private func addingSpecificStudies(', '    @objc(studiesForPredicate:)'),
                           between(user, '    @objc(studiesForUser:predicate:)', '    @objc(studiesForAlbum:)'),
                           between(user, '    /// Whether studiesForUser:predicate: has', '    @objc(managedObjectChangedNotificationReceived:)'))),
    'PORTAL_CHANGES': accounts[accounts.index('extension NSManagedObjectContext {'):],
    'RECOMPUTE': between(repairs, '    static func recomputePatientUIDs(', '\n    }\n') + '\n    }\n',
}

DOUBLES = r'''
import AppKit
import CoreData
import IsiXDatabase
import IsiXPreferences
import Synchronization

let WebPortalDatabaseUserEntityName = "User"
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) {
    if let context { context.performAndWait(body) } else { body() }
}
let told = Mutex<[String]>([])
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { MainActor.assumeIsolated(body) }
enum HorosAlertPanel {
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { told.withLock { $0.append(message) }; return 1 }
}

@objc(DicomStudy) public final class DicomStudy: NSManagedObject {
    @NSManaged public var name: String!, patientID: String!, studyInstanceUID: String!, patientUID: String!, date: Date!, dateOfBirth: Date!
}
public class Database: NSObject {
    let managedObjectContext: NSManagedObjectContext!
    init(_ coordinator: NSPersistentStoreCoordinator, _ type: NSManagedObjectContextConcurrencyType = .mainQueueConcurrencyType) {
        managedObjectContext = NSManagedObjectContext(concurrencyType: type)
        managedObjectContext.persistentStoreCoordinator = coordinator
    }
    func object(withID id: Any?) -> Any? { (id as? NSManagedObjectID).flatMap { try? managedObjectContext.existingObject(with: $0) } }
}
public final class DicomDatabase: Database {
    func privateQueueIndependentDatabase() -> Any? { DicomDatabase(managedObjectContext.persistentStoreCoordinator!, .privateQueueConcurrencyType) }
    static func predicate(forSmartAlbumFilter filter: String?) -> NSPredicate! { NSPredicate(format: filter ?? "") }
}
public final class WebPortalDatabase: Database {}
/// The portal of the test: its accounts are read and changed in a context of their own each time.
public final class WebPortal {
    nonisolated(unsafe) static var portal: WebPortal!
    static func `default`() -> WebPortal! { portal }
    let accounts: NSPersistentStoreCoordinator, dicomDatabase: DicomDatabase
    init(_ accounts: NSPersistentStoreCoordinator, _ studies: DicomDatabase) { (self.accounts, dicomDatabase) = (accounts, studies) }
    func threadDicomDatabase() -> DicomDatabase? { dicomDatabase }
    static func accountsInUse() -> (accounts: WebPortalDatabase, served: DicomDatabase?)? { (WebPortalDatabase(portal.accounts, .privateQueueConcurrencyType), portal.dicomDatabase) }
}
LISTING_HELPERS
@objc(WebPortalStudy) final class WebPortalStudy: NSManagedObject {
    @NSManaged var patientUID: String!, studyInstanceUID: String!, user: WebPortalUser!
}
@objc(WebPortalUser) public final class WebPortalUser: NSManagedObject {
    @NSManaged var name: String!, studyPredicate: String!, canAccessPatientsOtherStudies: NSNumber!
    @NSManaged var studies: Set<AnyHashable>!
    private struct Statics { var studiesForUserCache: NSMutableDictionary? }
    private static let statics = Mutex(Statics())
    private static var studiesForUserCache: NSMutableDictionary? { statics.withLock { $0.studiesForUserCache } }
    @objc class func managedObjectChangedNotificationReceived(_ n: Notification) {
        guard n.userInfo?[NSInsertedObjectsKey] != nil || n.userInfo?[NSDeletedObjectsKey] != nil else { return }
        HorosObjCException.synchronized(studiesForUserCache) { studiesForUserCache?.removeAllObjects() }
    }
LISTINGS
}
PORTAL_CHANGES

// What makes the identifiers again, with the fields of `fields`.
final class Wait {
    init?(string: String) { return nil }
    func showWindow(_ sender: Any?) {}
    func progress() -> NSProgressIndicator? { nil }
    func increment(by: Double) {}
    func close() {}
}
enum DicomDatabaseObjC {
    static func dictionary(_ pairs: [(Any?, String)]) -> [String: Any] { Dictionary(uniqueKeysWithValues: pairs.compactMap { pair in pair.0.map { (pair.1, $0) } }) }
    static func log(_ exception: NSException, stack: Bool, _ function: String) { print("FAIL: \(function): \(exception)") }
}
enum DicomFile {
    nonisolated(unsafe) static var fields: Set<String> = ["name", "id"]
    static func patientUID(_ record: [String: Any]) -> String? {
        ((fields.contains("name") ? record["patientName"] as? String ?? "" : "") + "-" + (fields.contains("id") ? record["patientID"] as? String ?? "" : "") + "-").uppercased()
    }
}
func entityNamed(_ name: String, _ context: NSManagedObjectContext) -> NSEntityDescription { NSEntityDescription.entity(forEntityName: name, in: context)! }
enum DatabaseStartupRepairs {
RECOMPUTE
}
'''

MAIN = r'''
import CoreData
import Foundation
import IsiXDatabase

let arguments = CommandLine.arguments
func coordinator(_ model: String, _ store: String) -> NSPersistentStoreCoordinator {
    let made = NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel(contentsOf: URL(fileURLWithPath: model))!)
    _ = try! made.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: arguments[3] + "/" + store), options: nil)
    return made
}
let database = DicomDatabase(coordinator(arguments[1], "Database.sql")), copies = DicomDatabase(coordinator(arguments[1], "Copies.sql"))
let accountStore = coordinator(arguments[2], "WebUsers.sql")
WebPortal.portal = WebPortal(accountStore, database)
let index = database.managedObjectContext!
var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}
@discardableResult func study(_ uid: String, _ name: String, _ id: String, in context: NSManagedObjectContext = index) -> DicomStudy {
    let made = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
    (made.studyInstanceUID, made.name, made.patientID, made.date) = (uid, name, id, Date())
    made.patientUID = DicomFile.patientUID(["patientName": name, "patientID": id])
    try! context.save()
    return made
}
func account(_ name: String, _ given: [DicomStudy]) {
    let context = WebPortalDatabase(accountStore).managedObjectContext!
    let made = NSEntityDescription.insertNewObject(forEntityName: "User", into: context) as! WebPortalUser
    (made.name, made.studyPredicate, made.canAccessPatientsOtherStudies) = (name, "(YES == NO)", false)
    for study in given {
        let link = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! WebPortalStudy
        (link.studyInstanceUID, link.patientUID, link.user) = (study.studyInstanceUID, study.patientUID, made)
    }
    try! context.save()
}
/// What an account sees on its next request, as the list has it and as each image asks, and its links.
func sees(_ name: String) -> (studies: Set<DicomStudy>, links: [String]) {
    let context = WebPortalDatabase(accountStore).managedObjectContext!
    let request = NSFetchRequest<WebPortalUser>(entityName: "User")
    request.predicate = NSPredicate(format: "name == %@", name)
    let user = try! context.fetch(request)[0]
    let listed = Set(WebPortalUser.studies(for: user, predicate: nil) as! [DicomStudy])
    let asked = Set(try! index.fetch(NSFetchRequest<DicomStudy>(entityName: "Study")).filter { WebPortalUser.lists($0, for: user) })
    check(listed == asked, "\(name): the list has \(listed.count) studies, and the images of \(asked.count) are answered")
    return (asked, user.studies.map { ($0 as! WebPortalStudy).studyInstanceUID + " " + ($0 as! WebPortalStudy).patientUID }.sorted())
}
/// Changes the index, saves it and has the links follow.
func change(_ studies: [DicomStudy], into merged: DicomStudy? = nil, in context: NSManagedObjectContext = index, _ body: () -> Void) {
    let former = studies.map(StudyIdentity.init(of:))
    body()
    try! context.save()
    PortalLinkFollowing.follow(zip(studies, former).compactMap { StudyIdentityChange(from: $1, to: StudyIdentity(of: merged ?? $0)) }, savedIn: context)
}

// The patient of a study given to two accounts is corrected; another patient has a study of the same UID.
let given = study("1.1", "Silva Joao", "1"), twin = study("1.1", "Souza Rui", "4"), never = study("1.2", "Silva Joao", "1")
account("ana", [given]); account("eva", [given, never]); account("rui", [twin]); account("none", [])
check(sees("ana").studies == [given] && sees("rui").studies == [twin], "the accounts do not see what they were given")
change([given]) { (given.name, given.patientUID) = ("Silva Joao Carlos", "SILVA JOAO CARLOS-1-") }
check(sees("ana").studies == [given] && sees("eva").studies == [given, never], "a study whose patient changed is gone from the accounts")
check(sees("rui") == ([twin], ["1.1 SOUZA RUI-4-"]) && sees("none").studies.isEmpty, "the change gave a study to who did not have it")

// Other fields in the identifier, there and back.
for fields in [["id"], ["name", "id"], ["name"], ["name", "id"]] as [Set<String>] {
    DicomFile.fields = fields
    DatabaseStartupRepairs.recomputePatientUIDs(in: index)
    check(sees("ana").studies == [given] && sees("eva").studies == [given, never] && sees("rui").studies == [twin],
          "with \(fields.sorted()) in the identifier: ana \(sees("ana").links), eva \(sees("eva").links), rui \(sees("rui").links)")
}

// The studies of ana and of eva are merged into another, which eva has already.
let kept = study("2.1", "Silva Joao Carlos", "1"), absorbed = study("2.2", "Lima Ana", "2")
account("lia", [absorbed, given]); account("leo", [absorbed, kept, twin])
change([given, absorbed], into: kept) { index.delete(given); index.delete(absorbed) }
check(sees("ana") == ([kept], ["2.1 SILVA JOAO CARLOS-1-"]), "who had a merged study has \(sees("ana").links)")
check(sees("lia").links == ["2.1 SILVA JOAO CARLOS-1-"] && sees("leo").links == ["1.1 SOUZA RUI-4-", "2.1 SILVA JOAO CARLOS-1-"],
      "a merge leaves two links: \(sees("lia").links) and \(sees("leo").links)")
check(sees("eva").studies == [kept, never], "eva sees \(sees("eva").links)")

// The same study in a database the portal does not show takes another patient there.
let copy = study("2.1", "Silva Joao Carlos", "1", in: copies.managedObjectContext)
change([copy], in: copies.managedObjectContext) { copy.patientUID = "OTHER-9-" }
check(sees("ana").studies == [kept], "a change in another database takes the study from the account")

// The accounts cannot be written.
check(told.withLock { $0.isEmpty }, "a change that was kept is told as a failure")
let store = accountStore.persistentStores[0].url!
sqlite("CREATE TRIGGER refuse BEFORE UPDATE ON ZSTUDY BEGIN SELECT RAISE(ABORT, 'refused'); END")
change([kept, never]) { (kept.patientUID, never.patientUID) = ("NEW-1-", "NEW-1-") }
check(told.withLock { $0.count } == 1, "nobody is told that the accounts were not saved")
check(sees("eva").links == ["1.2 SILVA JOAO-1-", "2.1 SILVA JOAO CARLOS-1-"], "the accounts were changed by halves: \(sees("eva").links)")
func sqlite(_ statement: String) {
    let tool = Process()
    (tool.executableURL, tool.arguments) = (URL(fileURLWithPath: "/usr/bin/sqlite3"), [store.path, statement])
    try! tool.run()
    tool.waitUntilExit()
    check(tool.terminationStatus == 0, "sqlite3 refused the statement")
}
exit(failed ? 1 : 0)
'''
for marker, text in SLICES.items():
    DOUBLES = DOUBLES.replace(f'\n{marker}\n', f'\n{text}\n', 1)


def model(work, name):
    """The current version of a model of the app, compiled."""
    models = root / f'Horos/Models/{name}.xcdatamodeld'
    current = re.search(r'<string>(.*)\.xcdatamodel</string>', (models / '.xccurrentversion').read_text()).group(1)
    subprocess.run(['xcrun', 'momc', str(models), str(work / f'{name}.momd')], check=True, capture_output=True)
    return str(work / f'{name}.momd' / f'{current}.mom')


with tempfile.TemporaryDirectory(prefix='portal-links-') as tmp:
    work = Path(tmp)
    (work / 'stores').mkdir()
    (work / 'bridging.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(sources), str(sources / 'HorosObjCException.m'),
                    '-o', str(work / 'HorosObjCException.o')], check=True)
    (work / 'main.swift').write_text(MAIN)
    (work / 'Doubles.swift').write_text(DOUBLES)
    flags = process_graph_stand_in.swift_flags(work / 'modules')
    flags += [flag for flag in isix_modules.module_flags('IsiXDatabase', work / 'modules') if flag not in flags]
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(work / 'bridging.h'), '-Xcc', '-I' + str(sources),
                            str(work / 'main.swift'), str(work / 'Doubles.swift'), str(sources / 'PortalLinkFollowing.swift'),
                            str(sources / 'HorosObjCException+Guards.swift'), *flags,
                            str(work / 'HorosObjCException.o'), '-o', str(work / 'links')], capture_output=True, text=True)
    if build.returncode:
        print('\n'.join(line for line in build.stderr.splitlines() if 'error:' in line) or build.stderr[-4000:])
        print('FAIL: the links do not compile')
        sys.exit(1)
    run = subprocess.run([str(work / 'links'), model(work, 'OsiriXDB_DataModel'), model(work, 'WebPortalDB'), str(work / 'stores')],
                         capture_output=True, text=True, timeout=300)
print(run.stdout.strip())
if run.returncode:
    print(run.stderr[-2500:])
    sys.exit(1)
print('PASS: the studies given to the accounts of the portal follow their identity')
