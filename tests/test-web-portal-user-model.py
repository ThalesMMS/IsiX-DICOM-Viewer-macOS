#!/usr/bin/env python3
"""A portal user is made with the attributes it has and named only when that is safe.

- -awakeFromInsert set `dateAdded`, which the User entity does not have (its
  studies do). Core Data resolves an unknown key to the slot of another
  attribute: the read found the default of `address`, so the write was
  skipped, and without that default it wrote a date into `address`, which
  raised. The key is gone.
- -validateName:error: made an exception of a failed fetch but never raised
  it, so a name it could not check was accepted. The failure is now the
  "Internal database error." the method already answers for an exception.

-awakeFromInsert and -validateName:error: are taken as they are from
WebPortalUser.swift, with the helpers they use and the real
WebPortalUserLookup.swift, and compiled into a WebPortalUser whose primitive
accessors note the keys they are asked for. The User entity comes from the
WebPortalDB model, compiled with momc. A store that fails every fetch stands
for an unreadable WebUsers database; nothing touches the real one.

A second probe compiles WebPortalUser.swift whole, over a WebUsers file and an
index of its own:

- The lists of studies of the accounts share one cache. They were kept under
  names joined with a space, so the list of an album could be taken for the
  studies another account may see. Every list is kept under what it is.
- The settings save the accounts together, and one that is refused keeps back
  the others. A name typed after the password it begins is refused as it is
  typed. A save that fails says which account and why; the same save, once the
  account is corrected, has every change; giving up brings back the file's
  accounts, a deleted one with the name and the password it has there.
- A rename is told on the main thread, and at once when it is made there.
- What the file keeps of a password is not what the browser sends to sign in:
  a copy of the accounts signs in with none of them. The accounts of former
  versions, which kept just that, are converted once and keep their password.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control (the model is read from the working tree).
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import former_sdk_objects
import isix_modules
import process_graph_stand_in

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
    return (root / path).read_text()


def between(text, start, end, name):
    at = text.find(start)
    stop = text.find(end, at + len(start)) if at >= 0 else -1
    if at < 0 or stop < 0:
        print(f'FAIL: {name} is not where the test expects it')
        sys.exit(1)
    return text[at:stop + len(end)]


user = read('Horos/Sources/WebPortalUser.swift')
helpers = '\n'.join(between(user, signature, '\n}\n', signature) for signature in (
    'fileprivate func webPortalUserEntity(', 'fileprivate func webPortalUserCaught('))
awake = between(user, '    public override func awakeFromInsert() {', '\n    }\n', 'awakeFromInsert')
validate = between(user, '    @objc(validateName:error:)', '    @objc(validateStudyPredicate:error:)', 'validateName').removesuffix('    @objc(validateStudyPredicate:error:)')
if 'WebPortalUser.isPassword(' in validate:
    validate += between(user, '    private static func isPassword(', '\n    }\n', 'isPassword')

MAIN = r'''
import CoreData
import Foundation

extension NSError {
    class func osirixError(withCode code: Int, localizedDescription: String) -> NSError {
        NSError(domain: "OsiriXDomain", code: code, userInfo: [NSLocalizedDescriptionKey: localizedDescription])
    }
}
HELPERS

/// Notes every key its primitive accessors are asked for.
class NotingUser: NSManagedObject {
    static var keys = Set<String>()
    override func primitiveValue(forKey key: String) -> Any? {
        NotingUser.keys.insert(key)
        return super.primitiveValue(forKey: key)
    }
    override func setPrimitiveValue(_ value: Any?, forKey key: String) {
        NotingUser.keys.insert(key)
        super.setPrimitiveValue(value, forKey: key)
    }
}

@objc(WebPortalUser)
final class WebPortalUser: NotingUser {
    @NSManaged var password: String!
    func generatePassword() {}
AWAKE
VALIDATE
}

/// A store every fetch of which fails, as an unreadable WebUsers database does.
final class FailingStore: NSIncrementalStore {
    override func loadMetadata() throws {
        metadata = [NSStoreTypeKey: NSStringFromClass(FailingStore.self), NSStoreUUIDKey: UUID().uuidString]
    }
    override func execute(_ request: NSPersistentStoreRequest, with context: NSManagedObjectContext?) throws -> Any {
        throw NSError(domain: "FailingStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "the store cannot be read"])
    }
}

let model = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))!
let userEntity = model.entitiesByName["User"]!
print("User has dateAdded: \(userEntity.propertiesByName["dateAdded"] != nil)")

func context(_ model: NSManagedObjectModel, failing: Bool) -> NSManagedObjectContext {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    if failing {
        NSPersistentStoreCoordinator.registerStoreClass(FailingStore.self, forStoreType: NSStringFromClass(FailingStore.self))
        try! coordinator.addPersistentStore(ofType: NSStringFromClass(FailingStore.self), configurationName: nil,
                                            at: URL(fileURLWithPath: "/nonexistent/WebUsers.sql"), options: nil)
    } else {
        try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
    }
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    return context
}

func insert(into context: NSManagedObjectContext) -> (WebPortalUser?, String?) {
    var made: WebPortalUser? = nil
    do {
        try HorosObjCException.perform {
            made = NSEntityDescription.insertNewObject(forEntityName: "User", into: context) as? WebPortalUser
        }
    } catch {
        return (nil, ((error as NSError).userInfo[HorosObjCExceptionKey] as? NSException)?.reason)
    }
    return (made, nil)
}

// The keys a new user's -awakeFromInsert touches, against the entity.
// The contexts are kept: a managed object does not keep its own.
let plain = context(model, failing: false)
let (inserted, insertRaised) = insert(into: plain)
print("insert raised: \(insertRaised ?? "nothing")")
let unknown = NotingUser.keys.subtracting(userEntity.propertiesByName.keys).sorted()
print("unknown keys: \(unknown.isEmpty ? "none" : unknown.joined(separator: ","))")
print("address of a new user: \(inserted?.value(forKey: "address") ?? "nil")")

// The same entity with no default for address, which the unknown key reads.
let bare = model.copy() as! NSManagedObjectModel
(bare.entitiesByName["User"]!.propertiesByName["address"] as! NSAttributeDescription).defaultValue = nil
let bareContext = context(bare, failing: false)
let (bareUser, raised) = insert(into: bareContext)
print("without a default address: \(raised.map { "raised \($0)" } ?? "address \(bareUser?.value(forKey: "address") ?? "nil")")")

func validate(_ user: WebPortalUser, _ name: String) -> String {
    var value: NSString? = name as NSString
    do {
        try user.validateName(&value)
        return "accepted"
    } catch {
        return "refused: \(error.localizedDescription)"
    }
}

// A name that cannot be checked is refused.
let failing = context(model, failing: true)
let (unreadable, _) = insert(into: failing)
print("name with an unreadable database: \(validate(unreadable!, "alice"))")

// A readable database still decides by the names it holds.
let readable = context(model, failing: false)
let alice = insert(into: readable).0!
alice.setPrimitiveValue("alice", forKey: "name")
let other = insert(into: readable).0!
print("own name: \(validate(alice, "alice"))")
print("taken name: \(validate(other, "alice"))")
print("free name: \(validate(other, "bob"))")
'''.replace('HELPERS', helpers).replace('AWAKE', awake).replace('VALIDATE', validate)

with tempfile.TemporaryDirectory(prefix='horos-portal-user-') as tmp:
    p = Path(tmp)
    subprocess.run(['xcrun', 'momc', str(root / 'Horos/Models/WebPortalDB.xcdatamodeld'), str(p / 'WebPortalDB.momd')],
                   check=True, capture_output=True)
    current = re.search(r'<string>(.*)\.xcdatamodel</string>',
                        (root / 'Horos/Models/WebPortalDB.xcdatamodeld/.xccurrentversion').read_text()).group(1)
    # NSError+OsiriX.h declares the error domain the validation uses; FormerPluginSDK+CAPI.m defines it.
    (p / 'bridging.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import <Foundation/Foundation.h>\n'
                                  '#import "HorosObjCException.h"\n#import "NSError+OsiriX.h"\n#define HASHPASSWORD @"**********"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(root / 'Horos/Sources'),
                    str(root / 'Horos/Sources/HorosObjCException.m'), '-o', str(p / 'HorosObjCException.o')], check=True)
    (p / 'main.swift').write_text(MAIN)
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(p / 'bridging.h'),
                            '-Xcc', '-I' + str(root / 'Horos/Sources'), str(p / 'main.swift'),
                            str(root / 'Horos/Sources/WebPortalUserLookup.swift'),
                            str(p / 'HorosObjCException.o'), former_sdk_objects.app(p), '-o', str(p / 'user')],
                           capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-4000:])
        print('FAIL: the user harness did not compile')
        sys.exit(1)
    run = subprocess.run([str(p / 'user'), str(p / 'WebPortalDB.momd' / f'{current}.mom')],
                         capture_output=True, text=True, timeout=120)
print(run.stdout.strip())
print(run.stderr.strip())


def value(key):
    found = re.search(rf'^{re.escape(key)}: (.*)$', run.stdout, re.M)
    return found.group(1) if found else None


failures = []
if run.returncode != 0:
    failures.append(f'the harness ended with {run.returncode}: {run.stderr[-500:]}')
checks = [
    ('User has dateAdded', 'false', 'the User entity is expected to have no dateAdded'),
    ('insert raised', 'nothing', 'inserting a user raised'),
    ('unknown keys', 'none', '-awakeFromInsert touches keys the User entity does not have'),
    ('without a default address', 'address nil', 'the unknown key writes into another attribute'),
    ('name with an unreadable database', 'refused: Internal database error.',
     'a name the database could not check was accepted'),
    ('own name', 'accepted', 'a user\'s own name is refused'),
    ('taken name', 'refused: A user with that name already exists. Two users cannot have the same name.',
     'a taken name is accepted'),
    ('free name', 'accepted', 'a free name is refused'),
]
for key, expected, message in checks:
    found = value(key)
    if found != expected:
        failures.append(f'{message} ({key}: {found})')


# ---------------------------------------------------------------- the accounts
DOUBLES = r'''
import AppKit
import CoreData
import IsiXPreferences

extension NSError {
    class func osirixError(withCode code: Int, localizedDescription: String) -> NSError {
        NSError(domain: "OsiriXDomain", code: code, userInfo: [NSLocalizedDescriptionKey: localizedDescription])
    }
}
extension NSData { func hex() -> String! { map { String(format: "%02x", $0) }.joined() } }
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) {
    if let context { context.performAndWait(body) } else { body() }
}
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
final class PSGenerator: NSObject {
    init(sourceString: String, minLength: Int, maxLength: Int) {}
    func generate(_ count: Int) -> NSArray! { [UUID().uuidString] }
}
enum AppController { static func hasMacOSXSnowLeopard() -> Bool { true } }
@objc(DicomStudy) public final class DicomStudy: NSManagedObject {
    @NSManaged public var studyInstanceUID: String!, patientUID: String!, date: Date!
}
public final class DicomDatabase: NSObject {
    let managedObjectContext: NSManagedObjectContext!
    init(_ context: NSManagedObjectContext) { managedObjectContext = context }
    static func predicate(forSmartAlbumFilter filter: String?) -> NSPredicate! { NSPredicate(format: filter ?? "") }
    func object(withID id: Any?) -> Any? { (id as? NSManagedObjectID).flatMap { try? managedObjectContext.existingObject(with: $0) } }
    func studyEntity() -> NSEntityDescription? { nil }
    func objects(forEntity entity: Any?, predicate: NSPredicate?) -> [Any]? { nil }
}
public final class WebPortal: NSObject {
    static var index: DicomDatabase?
    static func `default`() -> WebPortal! { WebPortal() }
    func threadDicomDatabase() -> DicomDatabase? { WebPortal.index }
}
struct Nodes { func comparativeServers() -> [Any]? { nil } }
struct OnDemand { let nodes = Nodes() }
extension ProcessGraph { var pacsOnDemand: OnDemand { OnDemand() } }
enum QueryController {
    static func queryStudies(forFilters: [AnyHashable: Any]?, servers: [Any]?, showErrors: Bool) -> [Any]? { nil }
}
enum StudyListItem { static func hasMoreFiles(_ distant: Any?, than item: Any) -> Bool { false } }
/// Told when the cache of the lists is emptied.
enum DicomStudyTransformer {
    static var emptied = 0
    static func clearOtherStudiesForThisPatientCache() { emptied += 1 }
}
let WebPortalDatabaseUserEntityName = "User"
/// The database of the settings window, over a disk that may be full.
public final class WebPortalDatabase {
    let managedObjectContext: NSManagedObjectContext!
    var isFull = false
    var refusal: NSError?
    init(_ context: NSManagedObjectContext?) { managedObjectContext = context }
    func save(_ error: NSErrorPointer) -> Bool {
        do {
            if isFull { throw CocoaError(.fileWriteOutOfSpace) }
            if let refusal { throw refusal }
            try managedObjectContext.save()
            return true
        } catch let thrown {
            error?.pointee = thrown as NSError
            return false
        }
    }
}
'''

ACCOUNTS = r'''
import AppKit
import CoreData
import CryptoKit
import IsiXPreferences

let arguments = CommandLine.arguments
var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}
func store(_ model: NSManagedObjectModel, _ name: String) -> NSPersistentStoreCoordinator {
    let made = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! made.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: arguments[2] + "/" + name), options: nil)
    return made
}
func context(_ coordinator: NSPersistentStoreCoordinator) -> NSManagedObjectContext {
    let made = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    made.persistentStoreCoordinator = coordinator
    return made
}
let accountStore = store(NSManagedObjectModel(contentsOf: URL(fileURLWithPath: arguments[1]))!, "WebUsers.sql")
let accounts = context(accountStore)
func account(_ name: String, in context: NSManagedObjectContext = accounts) -> WebPortalUser {
    let made = NSEntityDescription.insertNewObject(forEntityName: "User", into: context) as! WebPortalUser
    made.name = name
    return made
}
func stored(_ name: String) -> WebPortalUser? {
    let request = NSFetchRequest<WebPortalUser>(entityName: "User")
    request.predicate = WebPortalUserLookup.predicate(forName: name)
    return try! reading.fetch(request).first
}
/// Reads the file as another connection does.
var reading: NSManagedObjectContext { readers.append(context(accountStore)); return readers.last! }
var readers: [NSManagedObjectContext] = []

// ------------------------------------------------------- the lists of studies
func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
    let made = NSAttributeDescription()
    (made.name, made.attributeType, made.isOptional) = (name, type, true)
    return made
}
let studyEntity = NSEntityDescription(), albumEntity = NSEntityDescription()
(studyEntity.name, albumEntity.name, studyEntity.managedObjectClassName) = ("Study", "Album", "DicomStudy")
let toStudies = NSRelationshipDescription(), toAlbums = NSRelationshipDescription()
(toStudies.name, toStudies.destinationEntity, toStudies.inverseRelationship) = ("studies", studyEntity, toAlbums)
(toAlbums.name, toAlbums.destinationEntity, toAlbums.inverseRelationship) = ("albums", albumEntity, toStudies)
studyEntity.properties = [attribute("patientUID", .stringAttributeType), attribute("studyInstanceUID", .stringAttributeType), attribute("date", .dateAttributeType), toAlbums]
albumEntity.properties = [attribute("name", .stringAttributeType), attribute("smartAlbum", .booleanAttributeType), attribute("predicateString", .stringAttributeType), toStudies]
let studyModel = NSManagedObjectModel()
studyModel.entities = [studyEntity, albumEntity]
let index = context(store(studyModel, "Database.sql"))
WebPortal.index = DicomDatabase(index)
let studies = ["1", "2", "3"].map { uid in
    let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: index) as! DicomStudy
    (study.studyInstanceUID, study.patientUID, study.date) = (uid, "patient " + uid, Date())
    return study
}
func album(_ name: String, _ held: [DicomStudy]) {
    let made = NSEntityDescription.insertNewObject(forEntityName: "Album", into: index)
    made.setValuesForKeys(["name": name, "smartAlbum": false, "studies": Set(held)])
}
album("CT", [studies[0], studies[1]])
album("specificStudies", [studies[0]])
try! index.save()

func sees(_ user: WebPortalUser, _ album: String? = nil) -> String {
    let found = album == nil ? WebPortalUser.studies(for: user, predicate: nil) : user.studies(forAlbum: album)
    return (found as! [DicomStudy]).map(\.studyInstanceUID).sorted().joined(separator: ",")
}
/// A list of each kind, by account: the names are those that were once joined.
let hospital = account("hospital"), ct = account("hospital CT"), every = account("all DB studies"), specific = account("hospital specificStudies")
hospital.studyPredicate = "studyInstanceUID != '3'"
for (user, uid) in [(ct, "3"), (every, "2"), (specific, "1")] { user.studyPredicate = "studyInstanceUID == '\(uid)'" }
let given = NSEntityDescription.insertNewObject(forEntityName: "Study", into: accounts) as! WebPortalStudy
(given.patientUID, given.studyInstanceUID, given.user) = ("patient 3", "3", hospital)
try! accounts.save()
let lists: [(what: String, sees: () -> String, expected: String)] = [
    ("the album of hospital", { sees(hospital, "CT") }, "1,2"), ("hospital", { sees(hospital) }, "1,2,3"),
    ("an album named specificStudies", { sees(hospital, "specificStudies") }, "1"),
    ("hospital CT", { sees(ct) }, "3"), ("its album", { sees(ct, "CT") }, ""),
    ("all DB studies", { sees(every) }, "2"), ("hospital specificStudies", { sees(specific) }, "1")]
for order in [lists, lists.reversed()] {
    NotificationCenter.default.post(name: .NSManagedObjectContextObjectsDidChange, object: nil, userInfo: [NSInsertedObjectsKey: NSSet(object: hospital)])
    for list in order + order { check(list.sees() == list.expected, "\(list.what): \(list.sees()), not \(list.expected)") }
}
// The cache answers without the index, for any connection, until an account changes.
let renamed = studies[2]
renamed.studyInstanceUID = "4"
index.processPendingChanges()
let elsewhere = reading.object(with: ct.objectID) as! WebPortalUser
check(sees(ct) == "4" && sees(elsewhere) == "4", "a list is not taken from the cache")
let before = DicomStudyTransformer.emptied
ct.phone = "1"
accounts.processPendingChanges()
check(DicomStudyTransformer.emptied == before + 1 && sees(ct) == "", "a changed account does not empty the cache")

// ------------------------------------------------------ the settings window
let settings = WebPortalDatabase(accounts)
let tooClose = "Password needs to be different from the user name."
func refusal(of name: String, for user: WebPortalUser) -> String? {
    var value: NSString? = name as NSString
    do { try user.validateName(&value); return nil } catch { return error.localizedDescription }
}
let administrator = account("admin2"), gone = account("gone")
administrator.isAdmin = true
check(WebPortalAccountsRefusal(saving: settings) == nil && stored("gone") != nil && stored("admin2")!.isAdmin.boolValue, "accounts that are all valid are not saved")
let john = account("user 7")
john.password = "johnsmith1"
check(refusal(of: "johnsmith", for: john) == tooClose, "a name the password begins with is taken as it is typed")
check(refusal(of: "john", for: john) == nil, "a name the password leaves enough of is refused")

// The account all the same, a right removed and another account deleted.
john.name = "johnsmith"
administrator.isAdmin = false
accounts.delete(gone)
let refused = WebPortalAccountsRefusal(saving: settings)
check(refused?.accounts.map(\.account) == [john] && refused?.explanation == "johnsmith: " + tooClose, "the account refused is told as \(refused?.explanation ?? "nothing")")
check(stored("gone") != nil && stored("admin2")!.isAdmin.boolValue && stored("johnsmith") == nil, "the accounts were saved by halves")
john.password = "another one"
check(WebPortalAccountsRefusal(saving: settings) == nil, "the corrected account is refused")
check(stored("gone") == nil && !stored("admin2")!.isAdmin.boolValue && stored("johnsmith")?.password == "another one", "the changes made before the refusal are not in the file")

// A connection changes the account the window shows.
let connection = reading, theirs = connection.object(with: administrator.objectID) as! WebPortalUser
theirs.phone = "555"
try! connection.save()
administrator.email = "a@example.test"
check(WebPortalAccountsRefusal(saving: settings) == nil && stored("admin2")!.phone == "555" && stored("admin2")!.email == "a@example.test",
      "a valid account is not saved after a connection changed it")

// A disk without space, and giving up. The deleted account that comes back has
// a password that is a hash, as one that signed in.
administrator.password = "a word"
administrator.convertPasswordToHashIfNeeded()
try! accounts.save()
let address = john.email
john.email = "j@example.test"
accounts.delete(administrator)
let extra = account("extra")
settings.isFull = true
let unwritten = WebPortalAccountsRefusal(saving: settings)
check(unwritten?.accounts.isEmpty == true && unwritten?.explanation.isEmpty == false, "a full disk is told as \(unwritten?.explanation ?? "nothing")")
accounts.rollback()
check(john.email == address && !administrator.isDeleted && extra.managedObjectContext == nil && WebPortalAccountsRefusal(saving: WebPortalDatabase(accounts)) == nil,
      "giving up leaves changes behind")
func kept(_ user: WebPortalUser?) -> [String?] { [user?.name, user?.password, user?.passwordHash, user?.studyPredicate, user?.phone] }
check(administrator.name == "admin2" && kept(administrator) == kept(stored("admin2")), "a deleted account that is back is \(kept(administrator))")
administrator.phone = "777"
check(WebPortalAccountsRefusal(saving: WebPortalDatabase(accounts)) == nil && stored("admin2")?.phone == "777" && signsIn("admin2", digest("a word", "admin2")),
      "an account that is back is saved without its name or its password")

// What the window does to give up: its table shows the accounts of the file.
let table = NSArrayController(content: nil)
(table.managedObjectContext, table.entityName) = (accounts, "User")
try! table.fetch(with: nil, merge: false)
let names = (table.arrangedObjects as! [WebPortalUser]).map(\.name!).sorted()
let meanwhile = reading
(meanwhile.object(with: administrator.objectID) as! WebPortalUser).phone = "888"
try! meanwhile.save()
administrator.isAdmin = true
accounts.delete(administrator)
_ = account("extra")
accounts.beginPortalRequest()
try! table.fetch(with: nil, merge: false)
check((table.arrangedObjects as! [WebPortalUser]).map(\.name!).sorted() == names && kept(administrator) == kept(stored("admin2")) && administrator.phone == "888" && !administrator.isAdmin.boolValue,
      "giving up does not show the accounts of the file: \(kept(administrator))")

// Several reasons come in an error whose own words name none of them.
func several(_ errors: [NSError]) -> NSError { NSError(domain: NSCocoaErrorDomain, code: NSValidationMultipleErrorsError, userInfo: ["NSDetailedErrors": errors]) }
let (first, second) = (NSError.osirixError(withCode: -31, localizedDescription: "One."), NSError.osirixError(withCode: -31, localizedDescription: "Two."))
let unnamed = WebPortalDatabase(accounts)
unnamed.refusal = several([first, several([second, first])])
let reasons = WebPortalAccountsRefusal(saving: unnamed)?.explanation
check(reasons == "One. Two.", "several reasons are told as \(reasons ?? "nothing")")

// A password that is a hash is made again with the name.
john.convertPasswordToHashIfNeeded()
check(refusal(of: "another", for: john) == nil, "a password already a hash keeps the account from a name")
var told: [Bool] = []
let observer = NotificationCenter.default.addObserver(forName: .init("WebPortalUsernameChanged"), object: nil, queue: nil) { _ in told.append(Thread.isMainThread) }
john.name = "smith"
check(told == [true], "a rename made on the main thread is not told at once")
try! accounts.save()
let page = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
page.persistentStoreCoordinator = accountStore
let johnID = john.objectID, renamedElsewhere = DispatchSemaphore(value: 0)
Thread.detachNewThread {
    page.performAndWait {
        let john = page.object(with: johnID) as! WebPortalUser
        john.convertPasswordToHashIfNeeded()
        john.name = "smithson"
        try! page.save()
    }
    renamedElsewhere.signal()
}
renamedElsewhere.wait()
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
check(told == [true, true] && stored("smithson") != nil, "a rename made by a connection is told off the main thread: \(told)")

// ------------------------------------------------------------ signing in
/// What the script of the login page sends.
func digest(_ password: String, _ name: String) -> String {
    Insecure.SHA1.hash(data: Data((password + name).utf8)).map { String(format: "%02x", $0) }.joined()
}
func signsIn(_ name: String, _ sent: String) -> Bool { stored(name)?.hasPassword(withDigest: sent) ?? false }
// Two accounts of a former version, one of the settings that never signed in, and one without a password.
for name in ["old", "older", "never"] {
    let made = account(name)
    made.password = "a word"
    if name != "never" {
        made.setPrimitiveValue(HASHPASSWORD, forKey: "password")
        made.passwordHash = digest("a word", name).uppercased()
    }
}
try! accounts.save()
WebPortalUser.convertFormerPasswords(in: reading)
let converted = ["old", "older"].map { stored($0)!.passwordHash! }
check(converted.allSatisfy { $0.hasPrefix("pbkdf2-sha256$") && !$0.lowercased().contains(digest("a word", "old")) } && converted[0] != converted[1], "former accounts keep \(converted)")
check(stored("never")!.password == "a word", "the password the settings show is gone before the account signs in")
WebPortalUser.convertFormerPasswords(in: reading)
check(stored("old")!.passwordHash == converted[0], "an account is converted twice")
for name in ["old", "older", "never"] {
    check(signsIn(name, digest("a word", name)) && signsIn(name, digest("a word", name).uppercased()), "\(name) no longer signs in with its password")
    check(!signsIn(name, digest("a wort", name)) && !signsIn(name, ""), "\(name) signs in with another password")
}
check(stored("never")!.password == HASHPASSWORD && stored("never")!.passwordHash.hasPrefix("pbkdf2-sha256$"), "a password typed in the settings stays in the file after a sign-in")
check(!signsIn("old", converted[0]) && !signsIn("old", converted[1]), "what the file keeps signs in")

// An account the conversion did not reach is converted by its sign-in.
let late = account("late")
late.setPrimitiveValue(HASHPASSWORD, forKey: "password")
late.passwordHash = digest("a word", "late")
check(late.hasPassword(withDigest: digest("a word", "late")) && late.passwordHash.hasPrefix("pbkdf2-sha256$"), "a former account does not sign in before it is converted")
late.password = "a new word"
check(late.hasPassword(withDigest: digest("a new word", "late")) && !late.hasPassword(withDigest: digest("a word", "late")), "a changed password does not take the place of the former one")
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='horos-portal-accounts-') as tmp:
    p = Path(tmp)
    (p / 'stores').mkdir()
    (p / 'app').mkdir()
    subprocess.run(['xcrun', 'momc', str(root / 'Horos/Models/WebPortalDB.xcdatamodeld'), str(p / 'WebPortalDB.momd')],
                   check=True, capture_output=True)
    (p / 'bridging.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import <Foundation/Foundation.h>\n'
                                  '#import "HorosObjCException.h"\n#import "NSError+OsiriX.h"\n#define HASHPASSWORD @"**********"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(root / 'Horos/Sources'),
                    str(root / 'Horos/Sources/HorosObjCException.m'), '-o', str(p / 'HorosObjCException.o')], check=True)
    (p / 'main.swift').write_text(ACCOUNTS)
    (p / 'Doubles.swift').write_text(DOUBLES)
    whole = []
    for name in ('WebPortalUser', 'WebPortalStudy', 'WebPortalUserLookup', 'HorosObjCException+Guards'):
        whole.append(str(p / 'app' / f'{name}.swift'))
        Path(whole[-1]).write_text(read(f'Horos/Sources/{name}.swift'))
    database = read('Horos/Sources/WebPortalDatabase.swift')
    whole.append(str(p / 'app/Changes.swift'))
    Path(whole[-1]).write_text('import CoreData\n' + database[database.index('extension NSManagedObjectContext {'):])
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(p / 'bridging.h'),
                            '-Xcc', '-I' + str(root / 'Horos/Sources'), str(p / 'main.swift'), str(p / 'Doubles.swift'), *whole,
                            *process_graph_stand_in.swift_flags(p / 'modules'), *isix_modules.module_flags('IsiXHTTPServer', p / 'modules'),
                            *isix_modules.module_flags('IsiXDatabase', p / 'modules'),
                            # Before Core Data, as the application is linked: Foundation has constants of the same names.
                            '-framework', 'Foundation',
                            str(p / 'HorosObjCException.o'), former_sdk_objects.app(p), '-o', str(p / 'accounts')],
                           capture_output=True, text=True)
    if build.returncode != 0:
        print('\n'.join(line for line in build.stderr.splitlines() if 'error:' in line) or build.stderr[-4000:])
        print('FAIL: the accounts do not compile')
        sys.exit(1)
    run = subprocess.run([str(p / 'accounts'), str(p / 'WebPortalDB.momd' / f'{current}.mom'), str(p / 'stores')],
                         capture_output=True, text=True, timeout=120)
print(run.stdout.strip())
if run.returncode != 0:
    failures.append(f'the accounts ended with {run.returncode}: {run.stderr[-800:]}')

# Where a password is compared or an account is made for somebody else.
connection = read('Horos/Sources/WebPortalConnection.swift')
if 'self.user?.hasPassword(withDigest: sha1) ?? PortalPasswordDigest.matches(sha1, stored: nil)' not in connection or 'passwordHash as' in connection:
    failures.append('the sign-in does not compare the password by what the account keeps')
temporary = between(read('Horos/Sources/WebPortal+Email+Log.swift'), '    public func newUser(withEmail email: String!)', '\n    }\n', 'newUser')
if not 0 < temporary.find('evaluateTokensWith: tokens') < temporary.find('user?.convertPasswordToHashIfNeeded()') < temporary.find('webDatabase?.save() == true'):
    failures.append('a temporary account is saved with its password, or its message is written without it')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: a new user touches only its own attributes; a name is refused when the database cannot check it; '
      'each account sees the studies of its own lists; the settings save every change or say which account is refused; '
      'what the file keeps of a password signs in no one')
