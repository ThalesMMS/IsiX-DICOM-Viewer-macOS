#!/usr/bin/env python3
"""Whether an account may see one study is asked of the store for that study.

Every thumbnail, image and frame the portal sends asks it. For an account with
a filter, the answer came from the list of every study the account sees: made
again from its cache for each image, inside the one lock of that cache, it took
longer than drawing the image when the database had thousands of studies.

+[WebPortalUser lists:for:] is compiled as it is from WebPortalUser.swift, with
the listings of the same file, over the app's two Core Data models in
disposable SQLite stores:
- its answer is that of studiesForUser:predicate:, for each study and each of
  these accounts: with a filter, with studies given to it (of the same study
  UID and another patient too), with the other studies of its patients, with
  the three, without a filter, without any study, deleted, and none;
- a filter the store refuses sees nothing, and a study deleted by another
  context is seen by nobody;
- with 20,000 studies in view, one answer takes less than 10 ms. The time of
  100 answers is printed next to that of the list the connections asked for.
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


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at)]


SLICES = {
    'LISTING_HELPERS': between(user, 'fileprivate let TIMEOUT', '/// Core Data entity for a web user.'),
    'LISTINGS': '\n'.join((between(user, '    @objc(cachedArrayForArray:)', '    @objc(generatePassword)'),
                           between(user, '    private func addingSpecificStudies(', '    @objc(studiesForPredicate:)'),
                           between(user, '    @objc(studiesForUser:predicate:)', '    @objc(studiesForAlbum:)'),
                           between(user, '    /// Whether studiesForUser:predicate: has', '    @objc(managedObjectChangedNotificationReceived:)'))),
}

MAIN = r'''
import CoreData
import Foundation
import IsiXPreferences
import Synchronization

let WebPortalDatabaseUserEntityName = "User"
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) {
    if let context { context.performAndWait(body) } else { body() }
}
@objc(DicomStudy) public final class DicomStudy: NSManagedObject {
    @NSManaged var name: String?, studyInstanceUID: String?, patientUID: String?, patientID: String?, studyName: String?, modality: String?, date: Date?
}
final class DicomDatabase {
    let managedObjectContext: NSManagedObjectContext!
    init(_ context: NSManagedObjectContext) { managedObjectContext = context }
    func object(withID id: Any) -> Any? { try? managedObjectContext.existingObject(with: id as! NSManagedObjectID) }
    static func predicate(forSmartAlbumFilter filter: String?) -> NSPredicate? { NSPredicate(format: filter ?? "") }
}
final class WebPortal {
    nonisolated(unsafe) static var portal: WebPortal?
    static func `default`() -> WebPortal? { portal }
    let dicom: DicomDatabase
    init(_ dicom: DicomDatabase) { self.dicom = dicom }
    func threadDicomDatabase() -> DicomDatabase? { dicom }
}
LISTING_HELPERS
@objc(WebPortalStudy) final class WebPortalStudy: NSManagedObject {
    @NSManaged var patientUID: String!
    @NSManaged var studyInstanceUID: String!
}
@objc(WebPortalUser) public final class WebPortalUser: NSManagedObject {
    @NSManaged var name: String!
    @NSManaged var studyPredicate: String!
    @NSManaged var canAccessPatientsOtherStudies: NSNumber!
    @NSManaged var studies: Set<AnyHashable>!
    private struct Statics { var studiesForUserCache: NSMutableDictionary? }
    private static let statics = Mutex(Statics())
    private static var studiesForUserCache: NSMutableDictionary? { statics.withLock { $0.studiesForUserCache } }
    @objc class func managedObjectChangedNotificationReceived(_ n: Notification) { studiesForUserCache?.removeAllObjects() }
LISTINGS
}

func coordinator(_ model: String, _ store: String) -> NSPersistentStoreCoordinator {
    let made = NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel(contentsOf: URL(fileURLWithPath: model))!)
    _ = try! made.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: store), options: nil)
    return made
}
func context(_ coordinator: NSPersistentStoreCoordinator) -> NSManagedObjectContext {
    let made = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    made.persistentStoreCoordinator = coordinator
    return made
}
let arguments = CommandLine.arguments
let studyStore = coordinator(arguments[1], arguments[3] + "/Database.sql"), accountStore = coordinator(arguments[2], arguments[3] + "/WebUsers.sql")
let dicom = context(studyStore), accounts = context(accountStore)
WebPortal.portal = WebPortal(DicomDatabase(dicom))
var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}

@discardableResult func study(_ uid: String?, _ patient: String?, _ modality: String) -> DicomStudy {
    let made = NSEntityDescription.insertNewObject(forEntityName: "Study", into: dicom) as! DicomStudy
    (made.studyInstanceUID, made.patientUID, made.modality, made.name, made.date) = (uid, patient, modality, patient, Date())
    return made
}
let ct = study("1.1", "SILVA JOAO-1-19700101", "CT"), mr = study("1.2", "SILVA JOAO-1-19700101", "MR")
let another = study("1.3", "LIMA ANA-2-19800202", "CT"), accented = study("1.4", "José-3-", "US"), plain = study("1.5", "JOSE-3-", "US")
let twin = study("1.1", "SOUZA RUI-4-", "MR"), longer = study("1.6", "SILVA JOAO-1-19700101X", "US")
try! dicom.save()
let all = [ct, mr, another, accented, plain, twin, longer]

func account(_ name: String, _ filter: String?, given: [(study: String, patient: String?)] = [], others: Bool = false) -> WebPortalUser {
    let made = NSEntityDescription.insertNewObject(forEntityName: "User", into: accounts) as! WebPortalUser
    (made.name, made.studyPredicate, made.canAccessPatientsOtherStudies) = (name, filter, NSNumber(value: others))
    for (uid, patient) in given {
        let link = NSEntityDescription.insertNewObject(forEntityName: "Study", into: accounts)
        link.setValuesForKeys(["studyInstanceUID": uid, "patientUID": patient as Any, "user": made])
    }
    try! accounts.save()
    return made
}
let none = "(YES == NO)", patient = "SILVA JOAO-1-19700101"
let people: [(WebPortalUser?, seen: [DicomStudy])] = [
    (nil, all),
    (account("everything", ""), all),
    (account("every study by a filter", "(YES == YES)"), all),
    (account("filter", "modality == 'CT'"), [ct, another]),
    (account("filter and the others of the patients", "modality == 'CT'", others: true), [ct, mr, another]),
    (account("nothing", none), []),
    (account("nothing, and the others of the patients", none, others: true), []),
    (account("given", none, given: [("1.1", patient), ("1.4", "jose-3-")]), [ct, accented]),
    (account("given for another patient", none, given: [("1.3", patient)]), []),
    (account("given and the others of the patient", none, given: [("1.2", patient)], others: true), [ct, mr, longer]),
    (account("filter, given and the others", "modality == 'CT' AND patientUID BEGINSWITH 'LIMA'", given: [("1.4", "JOSE-3-")], others: true), [another, accented, plain]),
    (account("a filter the store refuses", "modality == 'CT' AND noSuchKey == 1"), []),
]
func listed(_ study: DicomStudy, _ user: WebPortalUser?) -> Bool {
    let studies = WebPortalUser.studies(for: user, predicate: NSPredicate(format: "patientUID BEGINSWITH[cd] %@", study.patientUID ?? "")) as NSArray?
    return studies?.filtered(using: NSPredicate(format: "studyInstanceUID == %@", study.studyInstanceUID ?? "")).isEmpty == false
}
for (user, seen) in people {
    for study in all {
        let name = "\(user?.name ?? "no account"), study \(study.studyInstanceUID!) of \(study.patientUID!)"
        let answer = WebPortalUser.lists(study, for: user)
        check(answer == listed(study, user), "\(name): the answer is \(answer), the list says otherwise")
        check(answer == seen.contains(study), "\(name): the answer is \(answer)")
    }
}

// An account and a study deleted by others.
let gone = account("gone", "")
let elsewhere = context(accountStore), other = context(studyStore)
elsewhere.delete(try! elsewhere.existingObject(with: gone.objectID))
try! elsewhere.save()
accounts.refresh(gone, mergeChanges: false)
check(!WebPortalUser.lists(ct, for: gone), "a deleted account sees a study")
check(another.patientUID != nil, "the study is not held")
other.delete(try! other.existingObject(with: another.objectID))
try! other.save()
let holder = account("holder", none, given: [("1.3", "LIMA ANA-2-19800202")])
for user in people.map(\.0) + [holder] {
    check(!WebPortalUser.lists(another, for: user), "\(user?.name ?? "no account") sees a study deleted by another connection")
}

// 20,000 studies in view of the account.
for index in 0..<20_000 { autoreleasepool { _ = study("2.\(index)", "PATIENT \(index / 2)-\(index / 2)-19700101", index % 2 == 0 ? "CT" : "MR") } }
try! dicom.save()
let clock = ContinuousClock()
let sees = account("sees 20,000", "(YES == YES)"), sameOthers = account("sees the others", "modality == 'CT'", given: [("9.9", "NOBODY")], others: true)
let asked = (try! dicom.fetch(NSFetchRequest<DicomStudy>(entityName: "Study"))).filter { $0.studyInstanceUID == "2.19999" }[0]
check(listed(asked, sees), "the study is not in the list")
let before = clock.measure { for _ in 0..<5 { check(listed(asked, sees), "the study is not in the list") } } / 5
for user in [sees, sameOthers] {
    let after = clock.measure { for _ in 0..<100 { check(WebPortalUser.lists(asked, for: user), "\(user.name!): the study is not seen") } } / 100
    print("one answer with 20,000 studies, \(user.name!): \(after); 100 answers: \(after * 100)")
    check(after < .milliseconds(10), "an answer takes \(after)")
}
print("one answer from the list, as before: \(before); 100 answers: \(before * 100)")
exit(failed ? 1 : 0)
'''
for marker, text in SLICES.items():
    MAIN = MAIN.replace(f'\n{marker}\n', f'\n{text}\n', 1)


def model(work, name):
    """The current version of a model of the app, compiled."""
    models = root / f'Horos/Models/{name}.xcdatamodeld'
    current = re.search(r'<string>(.*)\.xcdatamodel</string>', (models / '.xccurrentversion').read_text()).group(1)
    subprocess.run(['xcrun', 'momc', str(models), str(work / f'{name}.momd')], check=True, capture_output=True)
    return str(work / f'{name}.momd' / f'{current}.mom')


with tempfile.TemporaryDirectory(prefix='portal-permission-') as tmp:
    work = Path(tmp)
    (work / 'stores').mkdir()
    (work / 'bridging.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(sources), str(sources / 'HorosObjCException.m'),
                    '-o', str(work / 'HorosObjCException.o')], check=True)
    (work / 'main.swift').write_text(MAIN)
    flags = process_graph_stand_in.swift_flags(work / 'modules')
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(work / 'bridging.h'), '-Xcc', '-I' + str(sources),
                            str(work / 'main.swift'), str(sources / 'HorosObjCException+Guards.swift'), *flags,
                            str(work / 'HorosObjCException.o'), '-o', str(work / 'permission')], capture_output=True, text=True)
    if build.returncode:
        print('\n'.join(line for line in build.stderr.splitlines() if 'error:' in line) or build.stderr[-4000:])
        print('FAIL: the listings do not compile')
        sys.exit(1)
    run = subprocess.run([str(work / 'permission'), model(work, 'OsiriXDB_DataModel'), model(work, 'WebPortalDB'), str(work / 'stores')],
                         capture_output=True, text=True, timeout=300)
print(run.stdout.strip())
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print('PASS: an account sees a study when its list has it, at a cost that does not grow with the list')
