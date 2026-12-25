#!/usr/bin/env python3
"""The portal's emails about new studies: who gets one, about what, and again
when it did not leave.

WebPortal+Email+Log.swift is compiled as it is, with the IsiXMail module, the
listings of WebPortalUser.swift and doubles of the portal and of the delivery,
over the app's two Core Data models in disposable SQLite stores. Nothing is
sent: the delivery answers what the test tells it for each address.

- A notice the server could not take was lost: the next pass looked for newer
  studies only, and the portal's log said "notification email" all the same.
  The log says how each one ended, on the study it is about, and one that
  failed by the connection or by a busy server is sent again by the next pass,
  to that account alone, by another launch too, with the studies the account
  still sees; not one refused for good, nor one 48 hours old.
- The pass read every study of the database and tried the filter of each account
  on all of them, on the main thread, to keep the new ones at the end. The store
  finds the new ones, so a pass without any reads no study. The emails are those
  of that former pass, kept here as it was: for a filter, for studies given to
  the account, with the others of their patients, and without a filter; an
  account whose filter cannot be read is told of nothing. The time of both, with
  20,000 studies and 15 accounts, is printed.
- A study shared or sent by a person is told of again too, with their words.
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
                           between(user, '    @objc(arrayByAddingSpecificStudiesToArray:)', '    @objc(studiesForPredicate:)'),
                           between(user, '    @objc(studiesForUser:predicate:)', '    @objc(studiesForAlbum:)'),
                           between(user, '    /// Whether studiesForUser:predicate: has', '    @objc(managedObjectChangedNotificationReceived:)'))),
}

DOUBLES = r'''
import CoreData
import Foundation
import IsiXMail
import IsiXPreferences
import Synchronization

let WebPortalDatabaseUserEntityName = "User"
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) {
    if let context { context.performAndWait(body) } else { body() }
}
nonisolated(unsafe) private let address = strdup("127.0.0.1")!
func GetPrivateIP() -> UnsafePointer<CChar> { UnsafePointer(address) }
extension NSString { @objc func isEmail() -> Bool { contains("@") } }

@objc(DicomStudy) public final class DicomStudy: NSManagedObject {
    @NSManaged public var name: String!, studyName: String!, studyInstanceUID: String!, patientUID: String!, modality: String!, date: Date!, dateAdded: Date!
    nonisolated(unsafe) static var read = 0
    public override func awakeFromFetch() { super.awakeFromFetch(); DicomStudy.read += 1 }
}
@objc(DicomSeries) public final class DicomSeries: NSManagedObject { @NSManaged public var study: DicomStudy! }

/// What the portal asks of a database.
public class Database: NSObject {
    let managedObjectContext: NSManagedObjectContext!
    let sqlFilePath: String!
    init(_ coordinator: NSPersistentStoreCoordinator) {
        managedObjectContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = coordinator
        sqlFilePath = coordinator.persistentStores[0].url!.path
    }
    func entity(_ name: Any?) -> NSEntityDescription {
        name as? NSEntityDescription ?? NSEntityDescription.entity(forEntityName: name as! String, in: managedObjectContext)!
    }
    func objects(forEntity name: Any?, predicate: NSPredicate? = nil) -> [Any]! {
        let request = NSFetchRequest<NSManagedObject>()
        request.entity = entity(name)
        request.predicate = predicate
        return try! managedObjectContext.fetch(request)
    }
    func object(withID id: Any?) -> Any? {
        let found = id as? NSManagedObjectID ?? (id as? String).flatMap(URL.init(string:))
            .flatMap { managedObjectContext.persistentStoreCoordinator!.managedObjectID(forURIRepresentation: $0) }
        return found.flatMap { try? managedObjectContext.existingObject(with: $0) }
    }
    func objects(withIDs ids: [Any]?) -> [Any]? { ids?.compactMap { object(withID: ($0 as? NSManagedObject)?.objectID ?? $0) } }
    func newObject(forEntity name: Any?) -> Any? { NSManagedObject(entity: entity(name), insertInto: managedObjectContext) }
    func save() -> Bool { (try? managedObjectContext.save()) != nil }
}
public final class DicomDatabase: Database {
    func logEntryEntity() -> NSEntityDescription? { entity("LogEntry") }
    static func predicate(forSmartAlbumFilter filter: String?) -> NSPredicate! { NSPredicate(format: (filter ?? "").isEmpty ? "TRUEPREDICATE" : filter!) }
}
public final class WebPortalDatabase: Database {
    func userEntity() -> NSEntityDescription? { entity("User") }
    func users(with predicate: NSPredicate) -> [Any]? { objects(forEntity: "User", predicate: predicate) }
    func newUser() -> WebPortalUser? { nil }
}
public final class WebPortal: NSObject {
    nonisolated(unsafe) static var portal: WebPortal!
    static func `default`() -> WebPortal! { portal }
    let database: WebPortalDatabase!, dicomDatabase: DicomDatabase!
    let notificationsEnabled = true
    init(_ accounts: WebPortalDatabase, _ studies: DicomDatabase) { (database, dicomDatabase) = (accounts, studies) }
    func threadDicomDatabase() -> DicomDatabase? { dicomDatabase }
    func threadWebDatabase() -> WebPortalDatabase? { database }
    func url() -> String! { "http://portal.test" }
    func string(forPath path: String) -> String! { path }
}
/// The email in one line: the studies, the address of the list, the message and who sent it.
enum WebPortalResponse {
    static func mutableString(_ text: NSMutableString?, evaluateTokensWith tokens: NSMutableDictionary, context: Any?) {
        let studies = (tokens["Studies"] as? [DicomStudy] ?? []).map(\.studyInstanceUID!).joined(separator: ",")
        text?.setString([studies, tokens["predicate"] as? String == nil ? "-" : "list", tokens["customText"] as? String ?? "-",
                         (tokens["FromUser"] as? WebPortalUser)?.name ?? "-"].joined(separator: " | "))
    }
}
/// Answers each email, on a thread of its own, with the next failure told for its address.
final class WebPortalMailDelivery: Sendable {
    static let process = WebPortalMailDelivery()
    let failures = Mutex<[String: [PortalMailFailure]]>([:]), accepted = Mutex<[String]>([]), attempts = Mutex(0)
    func send(_ mail: PortalMail, completion: (@Sendable (PortalMailReport) -> Void)? = nil) {
        let failure = failures.withLock { all -> PortalMailFailure? in
            guard let next = all[mail.recipients]?.first else { return nil }
            all[mail.recipients]!.removeFirst()
            return next
        }
        attempts.withLock { $0 += 1 }
        if failure == nil { accepted.withLock { $0.append(mail.recipients + " | " + mail.body) } }
        Thread.detachNewThread {
            completion?(PortalMailReport(date: Date(), recipients: mail.recipients, route: .server(PortalMailServer(host: "smtp.test")), failure: failure))
        }
    }
}
LISTING_HELPERS
@objc(WebPortalStudy) final class WebPortalStudy: NSManagedObject {
    @NSManaged var patientUID: String!
    @NSManaged var studyInstanceUID: String!
}
@objc(WebPortalUser) public final class WebPortalUser: NSManagedObject {
    @NSManaged var name: String!, email: String!, studyPredicate: String!
    @NSManaged var canAccessPatientsOtherStudies: NSNumber!, emailNotification: NSNumber!, autoDelete: NSNumber!
    @NSManaged var deletionDate: Date!
    @NSManaged var studies: Set<AnyHashable>!
    func convertPasswordToHashIfNeeded() {} // no account is made here
    private struct Statics { var studiesForUserCache: NSMutableDictionary? }
    private static let statics = Mutex(Statics())
    private static var studiesForUserCache: NSMutableDictionary? { statics.withLock { $0.studiesForUserCache } }
    @objc class func managedObjectChangedNotificationReceived(_ n: Notification) { studiesForUserCache?.removeAllObjects() }
LISTINGS
}
'''

MAIN = r'''
import CoreData
import Foundation
import IsiXMail
import IsiXPreferences

func coordinator(_ model: String, _ store: String) -> NSPersistentStoreCoordinator {
    let made = NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel(contentsOf: URL(fileURLWithPath: model))!)
    _ = try! made.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: store), options: nil)
    return made
}
let folder = CommandLine.arguments[3]
let accounts = WebPortalDatabase(coordinator(CommandLine.arguments[2], folder + "/WebUsers.sql"))
let database = DicomDatabase(coordinator(CommandLine.arguments[1], folder + "/Database.sql"))
let portal = WebPortal(accounts, database), delivery = WebPortalMailDelivery.process
WebPortal.portal = portal
UserDefaults.standard.removePersistentDomain(forName: "study-notices")
let preferences = PreferencesSource.process.preferences, lastCheck = WebPortalPreferences.lastNotificationsDate
preferences.set(true, for: WebPortalPreferences.requiresAuthentication)
preferences.set(true, for: WebPortalPreferences.logsActivity)
var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}

@discardableResult func study(_ uid: String, _ patient: String, _ modality: String = "CT", added: Date = Date()) -> DicomStudy {
    let made = NSEntityDescription.insertNewObject(forEntityName: "Study", into: database.managedObjectContext) as! DicomStudy
    (made.studyInstanceUID, made.patientUID, made.name, made.studyName, made.modality) = (uid, patient, patient, "study " + uid, modality)
    (made.date, made.dateAdded) = (Date(timeIntervalSinceReferenceDate: Double(uid.filter(\.isNumber)) ?? 0), added)
    return made
}
func account(_ name: String, _ filter: String?, given: [(study: String, patient: String)] = [], others: Bool = false, notified: Bool = true) -> WebPortalUser {
    let made = NSEntityDescription.insertNewObject(forEntityName: "User", into: accounts.managedObjectContext) as! WebPortalUser
    (made.name, made.email, made.studyPredicate) = (name, name + "@test", filter)
    (made.canAccessPatientsOtherStudies, made.emailNotification) = (NSNumber(value: others), NSNumber(value: notified))
    for (uid, patient) in given {
        let link = NSEntityDescription.insertNewObject(forEntityName: "Study", into: accounts.managedObjectContext)
        link.setValuesForKeys(["studyInstanceUID": uid, "patientUID": patient, "user": made])
    }
    return made
}
/// Waits for the answers of the delivery and what the portal logs of them.
func settle() {
    let until = Date(timeIntervalSinceNow: 0.3)
    while Date() < until { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
}
/// One pass of the portal's timer: the emails accepted, sorted, and how many were tried.
func pass() -> (accepted: [String], attempts: Int) {
    delivery.accepted.withLock { $0 = [] }
    delivery.attempts.withLock { $0 = 0 }
    portal.emailNotifications()
    settle()
    return (delivery.accepted.withLock { $0.sorted() }, delivery.attempts.withLock { $0 })
}
func fails(_ name: String, _ failures: PortalMailFailure...) { delivery.failures.withLock { $0[name + "@test"] = failures } }
/// The lines of the portal's log about a study.
func log(_ uid: String) -> [String] {
    (database.objects(forEntity: "LogEntry", predicate: NSPredicate(format: "studyName == %@", "study " + uid)) as! [NSManagedObject])
        .compactMap { $0.value(forKey: "message") as? String }.sorted()
}
let refused = PortalMailFailure.connection("Connection refused"), busy = PortalMailFailure.smtp(.unexpectedReply(status: .rcpt, code: 451))
let list = "list | - | -"

// The first check only notes the date.
study("1", "OLD")
check(pass().attempts == 0 && preferences[lastCheck] > 0, "the first check tells of studies")

// The server is down for one account, and refuses another for good.
let ana = account("ana", "modality == 'CT'"), rui = account("rui", "modality == 'CT'"), eva = account("eva", "modality == 'CT'")
_ = accounts.save()
study("2", "NEW")
_ = database.save()
fails("ana", refused, busy)
fails("eva", .smtp(.serverError(code: 550, message: "no such user")))
check(pass() == (["rui@test | 2 | " + list], 3), "the first pass is not told to each account")
check(log("2") == ["ana: notification email not sent: Connection refused; it will be sent again",
                   "eva: notification email not sent: Error 550: no such user", "rui: notification email sent"], "the log says \(log("2"))")
check(pass() == ([], 1), "a notice that failed is not tried again, or one accepted or refused for good is")
study("3", "NEXT")
_ = database.save()
var next = pass()
check(next == (["ana@test | 2 | " + list, "ana@test | 3 | " + list, "eva@test | 3 | " + list, "rui@test | 3 | " + list], 4), "the notice is not sent when the server is back: \(next)")
check(log("2").contains("ana: notification email sent"), "the log does not say that the notice left")
check(pass() == ([], 0), "a notice is sent twice")

// By another launch: the file alone has it. Not once it is too old, nor to who may not see the study any more.
let file = URL(fileURLWithPath: folder + "/WebUsers.notices.json")
study("4", "LATER")
_ = database.save()
fails("ana", refused); fails("rui", refused); fails("eva", refused)
check(pass() == ([], 3), "the notices are not tried")
let kept = try! JSONDecoder().decode([PortalNotice].self, from: Data(contentsOf: file))
check(kept.count == 3, "\(kept.count) notices are kept of 3")
let copy = folder + "/again/WebUsers.sql"
try! FileManager.default.createDirectory(atPath: folder + "/again", withIntermediateDirectories: false)
_ = accounts.save()
try! accounts.managedObjectContext.persistentStoreCoordinator!.replacePersistentStore(at: URL(fileURLWithPath: copy), destinationOptions: nil,
    withPersistentStoreFrom: URL(fileURLWithPath: accounts.sqlFilePath), sourceOptions: nil, ofType: NSSQLiteStoreType)
let old = kept.map { notice in
    notice.account == rui.objectID.uriRepresentation().absoluteString
        ? PortalNotice(account: notice.account, studies: notice.studies, firstAttempt: Date(timeIntervalSinceNow: -48 * 3600 - 1), listing: notice.listing) : notice
}
try! JSONEncoder().encode(old).write(to: URL(fileURLWithPath: folder + "/again/WebUsers.notices.json"))
let relaunched = WebPortalDatabase(coordinator(CommandLine.arguments[2], copy))
(relaunched.object(withID: eva.objectID.uriRepresentation().absoluteString) as! WebPortalUser).studyPredicate = "modality == 'MR'"
_ = relaunched.save()
let launch = WebPortal(relaunched, database)
delivery.accepted.withLock { $0 = [] }
launch.emailNotifications()
settle()
check(delivery.accepted.withLock { $0 } == ["ana@test | 4 | " + list], "another launch sends \(delivery.accepted.withLock { $0 })")
_ = pass()

// A study a person shares, with their words: the first attempt is told as a failure, and it is sent again.
let lia = account("lia", "(YES == NO)", given: [("4", "LATER")], notified: false)
_ = accounts.save()
fails("lia", refused)
_ = portal.sendNotificationsEmails(to: [lia], aboutStudies: database.objects(forEntity: "Study", predicate: NSPredicate(format: "studyInstanceUID == '4'")),
                                   predicate: nil, customText: "Please look", from: ana)
settle()
check(log("4").contains("lia: notification email not sent: Connection refused; it will be sent again"), "the log of a shared study says \(log("4"))")
next = pass()
check(next == (["lia@test | 4 | - | Please look | ana"], 1), "a shared study is not told of again: \(next)")
check(pass() == ([], 0) && !FileManager.default.fileExists(atPath: file.path), "a notice stays when none waits")

// Who is told of what, against the pass as it was, over every study of the database.
func formerPass(since date: Date) -> [String] {
    let studies = database.objects(forEntity: "Study") as NSArray
    var emails: [String] = []
    for user in accounts.objects(forEntity: "User") as! [WebPortalUser] where user.emailNotification.boolValue && user.email.count > 2 {
        var told = studies.filtered(using: DicomDatabase.predicate(forSmartAlbumFilter: user.studyPredicate)) as NSArray?
        if !(user.studyPredicate ?? "").isEmpty { told = user.arrayByAddingSpecificStudies(to: told as? [Any]) as NSArray? }
        told = told?.filtered(using: NSPredicate(format: "dateAdded > CAST(%lf, \"NSDate\")", date.timeIntervalSinceReferenceDate)) as NSArray?
        told = told?.sortedArray(using: [NSSortDescriptor(key: "date", ascending: false)]) as NSArray?
        if let told = told as? [DicomStudy], !told.isEmpty { emails.append("\(user.email!) | \(told.map(\.studyInstanceUID!).joined(separator: ",")) | " + list) }
    }
    return emails.sorted()
}
study("50", "SILVA JOAO-1", added: Date(timeIntervalSinceNow: -86400))
_ = account("nothing", "(YES == NO)")
_ = account("everything", "")
_ = account("given", "(YES == NO)", given: [("51", "silva joao-1"), ("53", "SOUZA RUI-3"), ("50", "SILVA JOAO-1")])
_ = account("given and the others", "(YES == NO)", given: [("50", "SILVA JOAO-1")], others: true)
_ = account("filter and given", "modality == 'US'", given: [("52", "SILVA JOAO-1")])
_ = account("not notified", "", notified: false)
_ = accounts.save()
for (uid, patient, modality) in [("51", "SILVA JOAO-1", "CT"), ("52", "SILVA JOAO-1", "MR"), ("53", "LIMA ANA-2", "US")] { study(uid, patient, modality) }
_ = database.save()
let former = formerPass(since: Date(timeIntervalSinceReferenceDate: preferences[lastCheck]))
next = pass()
check(next.accepted == former, "the emails are \(next.accepted), and were \(former)")
check(former == ["ana@test | 51 | ", "eva@test | 51 | ", "everything@test | 53,52,51 | ", "filter and given@test | 53,52 | ", "given and the others@test | 52,51 | ",
                 "given@test | 51 | ", "rui@test | 51 | "].map { $0 + list }.sorted(), "the former pass told \(former)")

// A filter that cannot be read, which was told of every study of the database.
let broken = account("broken", "noSuchKey == 1")
_ = accounts.save()
study("54", "NOVA-9", "MR")
_ = database.save()
next = pass()
check(next.accepted == ["everything@test | 54 | " + list], "an account whose filter cannot be read: \(next.accepted)")
accounts.managedObjectContext.delete(broken)

// 20,000 studies and 15 accounts, none of the studies new.
for index in 0..<20_000 { autoreleasepool { _ = study("9.\(index)", "PATIENT \(index)", added: Date(timeIntervalSinceNow: -86400)) } }
for index in 0..<8 { _ = account("reader \(index)", "modality == 'CT' AND name CONTAINS[cd] '\(index)'") }
_ = accounts.save()
_ = database.save()
let clock = ContinuousClock()
database.managedObjectContext.reset()
let before = clock.measure { check(formerPass(since: Date()) == [], "there is something new") }
database.managedObjectContext.reset()
DicomStudy.read = 0
preferences.set(String(format: "%lf", Date.timeIntervalSinceReferenceDate - 60), for: lastCheck.reading(as: String?.self))
for new in database.objects(forEntity: "Study", predicate: NSPredicate(format: "dateAdded > %@", Date(timeIntervalSinceNow: -3600) as NSDate)) as! [DicomStudy] {
    new.dateAdded = Date(timeIntervalSinceNow: -86400)
}
_ = database.save()
database.managedObjectContext.reset()
DicomStudy.read = 0
let since = preferences[lastCheck]
let after = clock.measure { portal.emailNotifications() }
check(DicomStudy.read == 0, "\(DicomStudy.read) studies are read by a pass without a new one")
check(preferences[lastCheck] > since, "a pass without a new study does not keep its date")
print("a pass without a new study, 20,000 studies and \((accounts.objects(forEntity: "User") as! [WebPortalUser]).filter(\.emailNotification.boolValue).count) accounts: \(before) as it was, \(after) now")
UserDefaults.standard.removePersistentDomain(forName: "study-notices")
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


with tempfile.TemporaryDirectory(prefix='portal-notices-') as tmp:
    work = Path(tmp)
    (work / 'stores').mkdir()
    (work / 'bridging.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(sources), str(sources / 'HorosObjCException.m'),
                    '-o', str(work / 'HorosObjCException.o')], check=True)
    (work / 'main.swift').write_text(MAIN)
    (work / 'Doubles.swift').write_text(DOUBLES)
    flags = process_graph_stand_in.swift_flags(work / 'modules')
    flags += [flag for flag in isix_modules.module_flags('IsiXMail', work / 'modules') if flag not in flags]
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(work / 'bridging.h'), '-Xcc', '-I' + str(sources),
                            str(work / 'main.swift'), str(work / 'Doubles.swift'), str(sources / 'WebPortal+Email+Log.swift'),
                            str(sources / 'HorosObjCException+Guards.swift'), *flags,
                            str(work / 'HorosObjCException.o'), '-o', str(work / 'study-notices')], capture_output=True, text=True)
    if build.returncode:
        print('\n'.join(line for line in build.stderr.splitlines() if 'error:' in line) or build.stderr[-4000:])
        print('FAIL: the notices do not compile')
        sys.exit(1)
    run = subprocess.run([str(work / 'study-notices'), model(work, 'OsiriXDB_DataModel'), model(work, 'WebPortalDB'), str(work / 'stores')],
                         capture_output=True, text=True, timeout=300)
print(run.stdout.strip())
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print('PASS: each account is told once of its new studies, and again when the email did not leave')
