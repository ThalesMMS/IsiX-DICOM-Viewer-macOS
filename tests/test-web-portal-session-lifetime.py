#!/usr/bin/env python3
"""The app's session registry and form rules with in-memory visitors only.

Keep the SDK mutable array and the cookie index consistent. Exercise expiry,
retirement, concurrent one-use links, form dispatch, cookies, thumbnail order,
shared studies, a targeted instance fetch and a timed-out movie job. No server
is opened and no credentials or mail stores are used.

An account deleted while its session is open: Core Data still answers an object
for it, without a name and without the filter that limited it, which reads as an
account that sees every study. The end of -fillSessionAndUserVariables,
-isAuthenticated, -deleteTemporaryUsers: and the listings of WebPortalUser are
taken as they are and run over disposable SQLite stores, the accounts of the
WebPortalDB model in one and two studies in the other: the next request with
the old cookie has no user, on the connection that signed in and on a new one,
and a listing for a deleted or nameless account is empty.

A connection keeps its context between requests. A filter or a permission the
administrator changed was not seen by the connections that had read the account,
and the first of them to open a study put the list of the former filter back in
the cache all connections share. Each request reads the account again, and a
list is kept with what the account saw when it was made.
"""
from pathlib import Path
import re
import subprocess
import tempfile

import harness_defaults  # the harness's preferences stay in its own process
import isix_modules
import process_graph_stand_in

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
portal = (sources / 'WebPortal.swift').read_text()
connection = (sources / 'WebPortalConnection.swift').read_text()
data = (sources / 'WebPortalConnection+Data.swift').read_text()
user = (sources / 'WebPortalUser.swift').read_text()
database = (sources / 'WebPortalDatabase.swift').read_text()
mail = (sources / 'WebPortal+Email+Log.swift').read_text()


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at)]


request_user = between(connection, '        if let session = sessionValue,\n           session.object(forKey: SessionUsernameKey) != nil,',
                       '\n    }\n\n    /// -sessionForUsername:token:(doConsume:)')
authenticated = between(connection, '    public override func isAuthenticated()', '    public override func handleAuthenticationFailed()')
expiry = between(mail, '    @objc(deleteTemporaryUsers:)', '\n    }\n') + '\n    }\n'
listing_helpers = between(user, 'fileprivate let TIMEOUT', '/// Core Data entity for a web user.')
name_getter = between(user, '    @objc public var name: String! {', '        set {')
listings = '\n'.join((between(user, '    @objc(cachedArrayForArray:)', '    @objc(generatePassword)'),
                      between(user, '    private func addingSpecificStudies(', '    @objc(studiesForPredicate:)'),
                      between(user, '    @objc(studiesForUser:predicate:)', '    @objc(studiesForAlbum:)'),
                      between(user, "    /// The albums' studies, sorted by sortValue", '    /// Not in the header; read by')))
assert 'selector: #selector(accountsDidSave(_:)), name: .NSManagedObjectContextDidSave, object: nil)' in portal
sessions = portal[portal.index('    private func expired('):portal.index('    // MARK: Notifications')]
admission = portal[portal.index('    @objc(onSocket:wantsRunLoopForNewSocket:)'):portal.index('    /// A connection closed:')]
frame_job = data[data.index('private final class PortalMovieFrames'):data.index('// +tmpDirPath')]
login = connection[connection.index('    private func beginAuthenticatedSession'):connection.index('    @objc public func fillSessionAndUserVariables')]
assert login.index('retireSession(') < login.index('sessionValue = nil') < login.index('session.setObject(account.objectID')
assert connection.count('beginAuthenticatedSession(for: ') == 2
portal_requests = database[database.index('extension NSManagedObjectContext {'):]
fill = connection[connection.index('    @objc public func fillSessionAndUserVariables() {'):]
assert 0 < fill.index('independentWebDatabase?.managedObjectContext?.beginPortalRequest()') < fill.index('let method =')
assert 'sessionForParameter(' not in connection
assert 'sessionForParameters(username: username, token: token, doConsume: false)' in connection
thumbnail = data[data.index('    func thumbnailPage()'):data.index('    @objc(processSeriesPdf)')]
assert thumbnail.index('objectWithXID(') < thumbnail.index('response.mimeType = "image/png"') < thumbnail.index('thumbnailsCache()')
assert '.delete(study)' not in user[user.index('for study in userStudies {'):user.index('addSpecificStudiesToArray :')]
wado = data[data.index('    func wadoPage()'):data.index('    @objc(processWeasisJnlp)')]
assert 'self.wadoReader()' in wado and 'session(forWADOToken:' in data and 'self.portal?.sessions' not in wado
assert 'compressedSopInstanceUID == %@' in wado and 'objects(forEntity: DicomDatabaseImageEntityName' in wado
assert 'allImages.addingObjects' not in wado.split('let cacheKey =', 1)[-1] and 'predicate: predicate1' not in wado
assert 'frames.wait(seconds:' in data and 'while DCMPixLoadingThreads' not in data

main = r"""
import Foundation
import CoreData
import Synchronization
import IsiXPreferences
import IsiXHTTPServer

let SessionTokensDictKey = "tokens"
let SessionChallengeKey = "challenge"
let SessionLastActivityDateKey = "last"
let SessionUsernameKey = "name"
let SessionUserIDKey = "id"

let THREAD_POOL_SIZE = 4
final class AsyncSocket: NSObject {}
enum HorosObjCException {
    static func synchronized(_ object: AnyObject?, _ body: () -> Void) {
        if let object { objc_sync_enter(object) }
        defer { if let object { objc_sync_exit(object) } }
        body()
    }
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func perform(_ body: () -> Void) throws { body() }
}
let HorosObjCExceptionKey = "exception"
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
final class Server: NSObject {
    let runLoops = NSMutableArray(array: Array(repeating: RunLoop.current, count: THREAD_POOL_SIZE))
    let runLoopsLoad = NSMutableArray(array: Array(repeating: NSNumber(value: 0), count: THREAD_POOL_SIZE))
ADMISSION
}
let server = Server()
for _ in 0..<HTTPServerLimits.portalConnectionLimit {
    precondition(server.onSocket(nil, wantsRunLoopForNewSocket: nil) != nil)
}
precondition(server.onSocket(nil, wantsRunLoopForNewSocket: nil) == nil)
server.runLoopsLoad[0] = NSNumber(value: 0)
precondition(server.onSocket(nil, wantsRunLoopForNewSocket: nil) != nil)

final class Registry: NSObject, @unchecked Sendable {
    var sessions: NSMutableArray! = NSMutableArray()
    private var sessionsByID: [String: WebPortalSession] = [:]
    private var nextSessionSweep = Date.distantPast
    var sessionsArrayLock: NSLock? = NSLock()
    var sessionCreateLock: NSLock? = NSLock()
    let database: WebDatabase? = accounts
    var logged: [String] = []
    func updateLogEntry(forStudy study: Any?, withMessage message: String, forUser name: String?, ip: String?) {
        logged.append("\(message): \(name ?? "(null)")")
    }
SESSIONS
EXPIRY
}
func emailLogCaught(_ error: Error) -> NSObject { error as NSError }

// The accounts and the studies, each in a store of its own.
let WebPortalDatabaseUserEntityName = "User"
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) {
    if let context { context.performAndWait(body) } else { body() }
}
final class WebDatabase: NSObject, @unchecked Sendable {
    let managedObjectContext: NSManagedObjectContext!
    init(_ coordinator: NSPersistentStoreCoordinator) {
        managedObjectContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = coordinator
    }
    func userEntity() -> String { "User" }
    func objects(forEntity name: String?) -> [Any]? {
        try? managedObjectContext.fetch(NSFetchRequest<NSFetchRequestResult>(entityName: name!))
    }
    func save() -> Bool { (try? managedObjectContext.save()) != nil }
}
func store(_ model: NSManagedObjectModel, _ path: String) -> NSPersistentStoreCoordinator {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: path), options: nil)
    return coordinator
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
struct Nodes { func comparativeServers() -> [Any]? { nil } }
struct OnDemand { let nodes = Nodes() }
extension ProcessGraph { var pacsOnDemand: OnDemand { OnDemand() } }
enum QueryController {
    static func queryStudies(forFilters: [AnyHashable: Any]?, servers: [Any]?, showErrors: Bool) -> [Any]? { nil }
}
/// The node of a study with more files than there are here: no node answers here.
enum StudyListItem { static func hasMoreFiles(_ distant: Any?, than item: Any) -> Bool { false } }
LISTING_HELPERS
@objc(WebPortalStudy) final class WebPortalStudy: NSManagedObject {
    @NSManaged var patientUID: String!
    @NSManaged var studyInstanceUID: String!
}
@objc(WebPortalUser) final class WebPortalUser: NSManagedObject {
    @NSManaged var studyPredicate: String!
    @NSManaged var autoDelete: NSNumber!
    @NSManaged var deletionDate: Date!
    @NSManaged var canAccessPatientsOtherStudies: NSNumber!
    @NSManaged var studies: Set<AnyHashable>!
    private struct Statics { var studiesForUserCache: NSMutableDictionary? }
    private static let statics = Mutex(Statics())
    private static var studiesForUserCache: NSMutableDictionary? { statics.withLock { $0.studiesForUserCache } }
    @objc class func managedObjectChangedNotificationReceived(_ n: Notification) { studiesForUserCache?.removeAllObjects() }
NAME_GETTER
        set { willChangeValue(forKey: "name"); setPrimitiveValue(newValue, forKey: "name"); didChangeValue(forKey: "name") }
    }
LISTINGS
}

// A connection of the portal, from the session its cookie found on.
enum PortalSecondFactor { struct Grant {} }
struct SecondFactor { func isCurrent(_ grant: PortalSecondFactor.Grant, account: String) -> Bool { true } }
enum WebPortalServer { static let secondFactor = SecondFactor() }
func raiseInvalidArgument(_ reason: String) -> Never { fatalError(reason) }
PORTAL_REQUESTS
final class Connection {
    let independentWebDatabase: WebDatabase?
    var requiresSecondFactor = false
    var sessionValue: WebPortalSession?
    var session: WebPortalSession? { get { sessionValue } set { sessionValue = newValue } }
    var user: WebPortalUser!
    init(_ database: WebDatabase) { independentWebDatabase = database }
    func request(_ found: WebPortalSession?) -> Bool {
        sessionValue = found
        independentWebDatabase?.managedObjectContext.beginPortalRequest()
        findUser()
        return isAuthenticated()
    }
    func findUser() {
REQUEST_USER
    }
AUTHENTICATED
}
let userModel = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))!
let accountStore = store(userModel, CommandLine.arguments[3] + "/users.sql")
let accounts = WebDatabase(accountStore)
struct PortalMovieGap: Hashable {} // what a movie lacks: no movie is made here
FRAME_JOB
UserDefaults.standard.register(defaults: ["WebServerTimeOut": 1800, "webPortalRequiresSecondFactor": false])
let portal = Registry()
let anonymous = portal.newSession()!
let separate = portal.newSession()!
let viewLink = anonymous.createToken()!
precondition(portal.session(forWADOToken: viewLink) === anonymous)
portal.retireSession(anonymous)
let active = portal.newSession()!
precondition(active.sid != anonymous.sid && active.formToken != anonymous.formToken)
precondition(portal.session(forId: anonymous.sid) == nil && portal.session(forWADOToken: viewLink) == nil)
precondition(portal.session(forId: active.sid) === active)
precondition(portal.session(forId: separate.sid) === separate)
let concurrentID = separate.sid!
let visits = Atomic<Int>(0)
DispatchQueue.concurrentPerform(iterations: 256) { _ in
    if portal.session(forId: concurrentID) != nil { visits.add(1, ordering: .relaxed) }
}
precondition(visits.load(ordering: .relaxed) == 256)
active.setObject("synthetic", forKey: SessionUsernameKey)
let link = active.createToken()!
precondition(portal.session(forUsername: "synthetic", token: link, doConsume: false) as? WebPortalSession === active)
let accepted = Atomic<Int>(0)
DispatchQueue.concurrentPerform(iterations: 8) { _ in
    if portal.session(forUsername: "synthetic", token: link) != nil { accepted.add(1, ordering: .relaxed) }
}
precondition(accepted.load(ordering: .relaxed) == 1)
// The token of the addresses of images: longer than a link's half hour, as
// long as the session is used, and no way to sign in.
let images = separate.wadoToken!
separate.setObject("visitor", forKey: SessionUsernameKey)
precondition(portal.session(forUsername: "visitor", token: images, doConsume: false) == nil && portal.session(forUsername: "visitor", token: images) == nil)
separate.setObject(Date(timeIntervalSinceNow: -1700), forKey: SessionLastActivityDateKey)
precondition(portal.session(forWADOToken: images) === separate && portal.session(forWADOToken: "") == nil && portal.session(forWADOToken: nil) == nil)
precondition((separate.object(forKey: SessionLastActivityDateKey) as! Date).timeIntervalSinceNow > -60, "asking for images does not keep the session")
UserDefaults.standard.set(true, forKey: "webPortalRequiresSecondFactor")
precondition(separate.wadoToken == nil && portal.session(forWADOToken: images) == nil, "a second factor is passed by the address of an image")
UserDefaults.standard.removeObject(forKey: "webPortalRequiresSecondFactor")
let unused = active.createToken()!
active.setObject(Date(timeIntervalSinceNow: -3600), forKey: SessionLastActivityDateKey)
let addressed = active.wadoToken!
precondition(portal.session(forWADOToken: unused) == nil && portal.session(forWADOToken: addressed) == nil)
precondition(portal.session(forId: active.sid) == nil && portal.sessions.count == 1)
precondition(PortalFormRules.cookieAttributes(tls: false) == "; HttpOnly; SameSite=Strict")
precondition(PortalFormRules.cookieAttributes(tls: true) == "; Secure; HttpOnly; SameSite=Strict")
for (path, fields) in [("/study", ["dicomSend", "shareStudy", "seriesToDelete", "WADOURLsRetrieve"]),
                       ("/studyList", ["delete"]), ("/account", ["action"]), ("/admin/user", ["action"]),
                       ("/password_forgotten", ["action"]), ("/quitOsiriX", ["submit"])] {
    for field in fields {
        for method in ["GET", "HEAD"] {
            precondition(PortalFormRules.refusal(path: path, method: method, query: [field], form: [], submitted: nil, expected: "a") == 405)
        }
        for value in [nil, "different", "a"] {
            let status = PortalFormRules.refusal(path: path, method: "POST", query: ["xid"], form: [field], submitted: value, expected: "a")
            precondition(status == (value == "a" ? nil : 403))
        }
    }
}
precondition(PortalFormRules.refusal(path: "/study", method: "GET", query: ["xid"], form: [], submitted: nil, expected: nil) == nil)

func movie(_ directory: String) {
    let slow = PortalMovieFrames(under: directory)!
    let other = PortalMovieFrames(under: directory)!
    precondition(slow.directory != other.directory)
    slow.workers.enter()
    precondition(!slow.wait(seconds: 0.01))
    precondition(other.wait(seconds: 0.01))
    slow.workers.leave()
    precondition(slow.cancelled.load(ordering: .relaxed))
}
movie(CommandLine.arguments[1])
let remaining = try FileManager.default.contentsOfDirectory(atPath: CommandLine.arguments[1])
precondition(remaining.isEmpty)

// Two studies, one album with both, and one smart album of every study.
func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
    let made = NSAttributeDescription(); made.name = name; made.attributeType = type; made.isOptional = true; return made
}
let studyEntity = NSEntityDescription(), albumEntity = NSEntityDescription()
(studyEntity.name, albumEntity.name) = ("Study", "Album")
studyEntity.properties = [attribute("patientUID", .stringAttributeType), attribute("studyInstanceUID", .stringAttributeType), attribute("date", .dateAttributeType)]
let toStudies = NSRelationshipDescription(), toAlbums = NSRelationshipDescription()
(toStudies.name, toStudies.destinationEntity, toStudies.inverseRelationship) = ("studies", studyEntity, toAlbums)
(toAlbums.name, toAlbums.destinationEntity, toAlbums.inverseRelationship) = ("albums", albumEntity, toStudies)
albumEntity.properties = [attribute("name", .stringAttributeType), attribute("smartAlbum", .booleanAttributeType), attribute("predicateString", .stringAttributeType), toStudies]
studyEntity.properties.append(toAlbums)
let studyModel = NSManagedObjectModel()
studyModel.entities = [studyEntity, albumEntity]
let dicom = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
dicom.persistentStoreCoordinator = store(studyModel, CommandLine.arguments[3] + "/studies.sql")
let studies = ["1.1", "1.2"].map { uid in
    let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: dicom)
    study.setValuesForKeys(["patientUID": "patient " + uid, "studyInstanceUID": uid, "date": Date()])
    return study
}
for (name, smart) in [("plain", false), ("smart", true)] {
    let album = NSEntityDescription.insertNewObject(forEntityName: "Album", into: dicom)
    album.setValuesForKeys(["name": name, "smartAlbum": smart, "predicateString": "TRUEPREDICATE"])
    if !smart { album.setValue(Set(studies), forKey: "studies") }
}
try dicom.save()
WebPortal.portal = WebPortal(DicomDatabase(dicom))

func makeAccount(_ name: String?, expired: Bool = false) -> WebPortalUser {
    let account = NSEntityDescription.insertNewObject(forEntityName: "User", into: accounts.managedObjectContext) as! WebPortalUser
    account.name = name
    account.studyPredicate = "studyInstanceUID == '1.1'"
    account.autoDelete = NSNumber(value: expired)
    account.deletionDate = Date(timeIntervalSinceNow: -1)
    return account
}
func signIn(_ account: WebPortalUser) -> WebPortalSession {
    let session = portal.newSession()!
    session.setObject(account.objectID, forKey: SessionUserIDKey)
    session.setObject(account.name, forKey: SessionUsernameKey)
    session.setObject(PortalSecondFactor.Grant(), forKey: "SecondFactorGrant")
    return session
}
/// The studies a page lists for `user`: all, those of each album, and the number it says there are.
func listed(_ user: WebPortalUser?) -> [Int] {
    var numbers: [Int] = []
    for album in [nil, "plain", "smart"] {
        var number: Int32 = -1
        let found = album == nil
            ? WebPortalUser.studies(for: user, predicate: nil, sortBy: nil, fetchLimit: 0, fetchOffset: 0, numberOfStudies: &number)
            : WebPortalUser.studies(for: user, album: album, sortBy: nil, fetchLimit: 0, fetchOffset: 0, numberOfStudies: &number)
        precondition(found?.count == Int(number), "the number of studies is not that of the list")
        numbers.append(Int(number))
    }
    return numbers
}
/// Deletes the account of `id` as another connection does: in a context of its own.
func deleteElsewhere(_ id: NSManagedObjectID) {
    let other = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    other.persistentStoreCoordinator = accountStore
    other.performAndWait {
        other.delete(try! other.existingObject(with: id))
        try! other.save()
    }
}

// The administrator changes the filter while a connection has the account.
func openStudy(_ uid: String, _ connection: Connection) -> Bool {
    connection.independentWebDatabase!.managedObjectContext.savePortalChange(to: [connection.user]) {
        let link = NSEntityDescription.insertNewObject(forEntityName: "RecentStudy", into: connection.independentWebDatabase!.managedObjectContext)
        link.setValuesForKeys(["studyInstanceUID": uid, "user": connection.user!])
    }
}
let filtered = makeAccount("filtered")
precondition(accounts.save())
let browsing = signIn(filtered)
let pages = Connection(WebDatabase(accountStore)), pictures = Connection(WebDatabase(accountStore))
for connection in [pages, pictures] { precondition(connection.request(browsing) && listed(connection.user) == [1, 1, 1]) }
precondition(openStudy("1.1", pages) && openStudy("1.2", pages))
accounts.managedObjectContext.beginPortalRequest()
filtered.studyPredicate = "studyInstanceUID BEGINSWITH '1.'"
filtered.canAccessPatientsOtherStudies = true
precondition(accounts.save())
for connection in [pages, pictures, pages] {
    precondition(connection.request(browsing) && listed(connection.user) == [2, 2, 2], "a connection keeps the former filter of the account")
    precondition(connection.user.canAccessPatientsOtherStudies.boolValue, "a connection keeps the former permissions of the account")
    precondition(openStudy("1.3", connection) && listed(connection.user) == [2, 2, 2], "opening a study brings the former filter back")
}
// A request under way when the filter changes ends with the list of the former
// one, after the cache was emptied: the next requests do not take it.
accounts.managedObjectContext.beginPortalRequest()
filtered.studyPredicate = "studyInstanceUID == '1.2'"
filtered.canAccessPatientsOtherStudies = false
precondition(accounts.save())
precondition(listed(pictures.user) == [2, 2, 2], "a request under way is expected to list by the filter it began with")
precondition(pages.request(browsing) && listed(pages.user) == [1, 1, 1], "a request under way brings the former filter back")
precondition(pages.request(browsing) && (pages.user.value(forKey: "recentStudies") as! NSSet).count == 5, "studies opened are not kept as recent")

let visitor = makeAccount("visitor"), guest = makeAccount("guest"), temporary = makeAccount("temporary", expired: true), kept = makeAccount("kept")
precondition(accounts.save())

// Without sign-in there is no user, and the portal shows every study.
precondition(listed(nil) == [2, 2, 2])

// Nothing revokes the sessions yet: the request alone must refuse the account.
let visitorID = visitor.objectID
let old = signIn(visitor)
let signedIn = Connection(WebDatabase(accountStore)), withFactor = Connection(WebDatabase(accountStore))
withFactor.requiresSecondFactor = true
for connection in [signedIn, withFactor] {
    precondition(connection.request(old) && connection.user.name == "visitor")
    precondition(listed(connection.user) == [1, 1, 1])
}
let held = signedIn.user!
let unverified = signIn(visitor)
unverified.setObject(nil, forKey: "SecondFactorGrant")
precondition(!withFactor.request(unverified) && withFactor.sessionValue == nil && signedIn.request(unverified))
deleteElsewhere(visitorID)
precondition(portal.session(forId: old.sid) === old)
for connection in [signedIn, withFactor, Connection(WebDatabase(accountStore))] {
    precondition(!connection.request(old), "the session of a deleted account is still signed in")
    precondition(connection.user == nil && connection.sessionValue == nil)
}
precondition(held.name == nil, "the context that signed in keeps the account as it was before it was deleted")

// What Core Data answers for the deleted row, and the listings for it.
let ghosts = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
ghosts.persistentStoreCoordinator = accountStore
let ghost = ghosts.object(with: visitorID) as! WebPortalUser
precondition(listed(ghost) == [0, 0, 0], "a deleted account lists studies")
precondition(ghost.name == nil && ghost.studyPredicate == nil)
let nameless = makeAccount(nil)
nameless.studyPredicate = nil
precondition(listed(nameless) == [0, 0, 0], "an account without a name lists studies")
accounts.managedObjectContext.delete(nameless)

// A saved deletion ends the sessions of that account only, and their links.
NotificationCenter.default.addObserver(portal, selector: #selector(Registry.accountsDidSave(_:)), name: .NSManagedObjectContextDidSave, object: nil)
let guestSession = signIn(guest), keptSession = signIn(kept), temporarySession = signIn(temporary)
let guestLink = guestSession.createToken()!, temporaryLink = temporarySession.createToken()!, keptLink = keptSession.createToken()!
let reader = Connection(WebDatabase(accountStore))
precondition(reader.request(temporarySession) && listed(reader.user) == [1, 1, 1])
deleteElsewhere(guest.objectID)
precondition(portal.session(forId: guestSession.sid) == nil && portal.session(forWADOToken: guestLink) == nil)
precondition(portal.session(forId: temporarySession.sid) === temporarySession)

// A temporary account at the end of its term, deleted by the portal's timer.
portal.deleteTemporaryUsers(nil)
precondition(portal.logged == ["temporary user deleted: temporary"])
precondition(portal.session(forId: temporarySession.sid) == nil && portal.session(forWADOToken: temporaryLink) == nil)
precondition(!reader.request(temporarySession) && reader.user == nil)
precondition(portal.session(forId: keptSession.sid) === keptSession && portal.session(forWADOToken: keptLink) === keptSession)
precondition(reader.request(keptSession) && listed(reader.user) == [1, 1, 1])
""".replace('SESSIONS', sessions).replace('FRAME_JOB', frame_job).replace('ADMISSION', admission)
for marker, source in (('EXPIRY', expiry), ('LISTING_HELPERS', listing_helpers), ('NAME_GETTER', name_getter), ('LISTINGS', listings),
                       ('REQUEST_USER', request_user), ('PORTAL_REQUESTS', portal_requests), ('AUTHENTICATED', authenticated.replace('public override ', ''))):
    main = main.replace(f'\n{marker}\n', f'\n{source}\n', 1)

with tempfile.TemporaryDirectory(prefix='portal-session-') as tmp:
    work = Path(tmp)
    (work / 'frames').mkdir()
    (work / 'stores').mkdir()
    models = root / 'Horos/Models/WebPortalDB.xcdatamodeld'
    current = re.search(r'<string>(.*)\.xcdatamodel</string>', (models / '.xccurrentversion').read_text()).group(1)
    subprocess.run(['xcrun', 'momc', str(models), str(work / 'WebPortalDB.momd')], check=True, capture_output=True)
    (work / 'main.swift').write_text(harness_defaults.SWIFT + main)
    flags = process_graph_stand_in.swift_flags(work / 'modules') + isix_modules.module_flags('IsiXHTTPServer', work / 'modules')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(work / 'main.swift'), str(sources / 'WebPortalSession.swift'),
                    str(sources / 'WebPortalIdentifier.swift'), *flags, '-o', str(work / 'test')], check=True)
    subprocess.run([str(work / 'test'), str(work / 'frames'), str(work / 'WebPortalDB.momd' / f'{current}.mom'), str(work / 'stores')],
                   check=True, timeout=120)
print('PASS: connection cap, session retirement, expiry, concurrent token consumption, protected forms, cookie attributes, movie job timeout and deleted accounts')
