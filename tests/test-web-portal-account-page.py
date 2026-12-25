#!/usr/bin/env python3
"""The page that edits an account of the web portal, sent again after a mistake.

A form refused for its password came back without the account's studies and
without its date. Sent again with the password corrected, it took every study
from the account and gave it a date two thousand years ago, and the portal
deletes an account within a minute of its date. An account made in the settings
has no date at all: its menus were empty, and ticking the box deleted it.

A new account was put in the context of the connection that answered "Create
New User", unsaved. That connection is closed after a minute without requests,
and the browser may send the form through another one: the account did not
exist there. Each connection here is a context of its own over the same store.

The real page is compiled whole (WebPortalConnection+Accounts.swift) with the
real WebPortalStudy.swift and WebPortalUserLookup.swift, the accounts' class
from WebPortalUser.swift, the lookups of WebPortalDatabase.swift and the
template engine with its proxies from WebPortalResponse.swift, over a
disposable SQLite store of the WebPortalDB model. A small browser reads the
fields of the HTML that admin/user.html makes, runs the script of the page over
them when Save is clicked, and sends what it leaves; every step is one more
request.

A study given to the account while its page is open, which no page showed, stays
in it: saving took away every study the page did not list.

An e-mail with a line break inside was stored, by the owner of an account too,
and written as it was in the commands to the mail server, which took what
followed the break as commands. Both pages refuse it and keep the one there is.

Each connection keeps its context from one request to the next, and Core Data
refuses to save an account over what another connection saved since it was read.
The portal did not look: it said that a password, the information of the owner,
a shared study, an edited or a deleted account was saved when it was not, and
what was refused made every later save of that connection fail. A change is
made on the account as the file has it now, once more after a conflict, and the
page says when it could not be saved.

The page of the owner sends the digest of the current password and the name.
Its script had the name escaped for HTML, which a browser does not undo inside
a script: an account named D'Avila or R&D, or with a backslash, was told that
its current password was wrong. account.html is run here for such names, with
the portal's sha1-min.js, and what it sends goes to the server. The question
before an account is deleted showed the same escapes.

What the fields say about studies and dates when they are missing or wrong is
also PortalAccountFormTests of the IsiXHTTPServer module.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import former_sdk_objects
import isix_modules
import process_graph_stand_in

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc, momc)', file=sys.stderr)
    sys.exit(2)

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at + len(start))]


response = (sources / 'WebPortalResponse.swift').read_text()
data = (sources / 'WebPortalConnection+Data.swift').read_text()
user = (sources / 'WebPortalUser.swift').read_text()
database = (sources / 'WebPortalDatabase.swift').read_text()
nitrogen = (root / 'Nitrogen/Sources/NSString+N2.swift').read_text()

SLICES = {
    'XML_ESCAPING': between(nitrogen, '    private static let xmlEscapes', '\n    ]\n') + '\n    ]\n'
                    + between(nitrogen, '    @objc(xmlEscapedString:)', '    @objc func ASCIIString()'),
    'TEMPLATE_HELPERS': between(response, '/// The former `@synchronized(WebPortalResponseLock)`', '// MARK: - WebPortalResponse'),
    'TEMPLATE_ENGINE': between(response, '    /// Not in the header; kept under its former selector.\n    @objc(object:valueForKeyPath:context:)',
                               '\n}\n\n// MARK: - WebPortalProxy'),
    'PROXIES': between(response, '@objc(WebPortalProxy)', '// MARK: - InfoTransformer')
               + between(response, '// MARK: - WebPortalUserTransformer', '// MARK: - DicomStudyTransformer')
               + between(response, 'private let MessagesArrayTokenKey', '// MARK: - Volume responses'),
    'USER_CLASS': between(user, 'fileprivate let TIMEOUT', '/// Core Data entity for a web user.')
                  + between(user, '@objc(WebPortalUser)', '    // MARK: Studies')
                  + '    @objc(removeStudiesObject:)\n    @NSManaged public func removeStudiesObject(_ value: WebPortalStudy!)\n}\n',
    'DATABASE': database[database.index('    @objc(userEntity)'):],
    'DATA_HELPERS': '\n'.join(between(data, start, '\n}\n') + '\n}\n' for start in (
        'private func objcArg(', 'func objcHTML(', 'func objcHTMLString(')),
}

MAIN = r'''
import AppKit
import CoreData
import CryptoKit
import IsiXHTTPServer
import IsiXPreferences
import JavaScriptCore
import Synchronization

// What the slices use of the application.
extension NSError {
    class func osirixError(withCode code: Int, localizedDescription: String) -> NSError {
        NSError(domain: "OsiriXDomain", code: code, userInfo: [NSLocalizedDescriptionKey: localizedDescription])
    }
}
extension NSData { func hex() -> String! { map { String(format: "%02x", $0) }.joined() } }
extension UserDefaults {
    class func dateTimeFormatter() -> DateFormatter { DateFormatter() }
    class func dateFormatter() -> DateFormatter { DateFormatter() }
}
extension NSManagedObject {
    @objc(XID) func xid() -> String! { String(objectID.uriRepresentation().absoluteString.dropFirst("x-coredata://".count)) }
}
final class PSGenerator: NSObject {
    init(sourceString: String, minLength: Int, maxLength: Int) {}
    func generate(_ count: Int) -> NSArray! { [UUID().uuidString] }
}
enum AppController { static func hasMacOSXSnowLeopard() -> Bool { true } }
@objc(DicomStudy) public class DicomStudy: NSObject {
    var studyInstanceUID: String!, patientUID: String!
    convenience init(_ uid: String) { self.init(); (studyInstanceUID, patientUID) = (uid, "patient") }
}
class DicomSeries: NSObject {}
final class DicomDatabase: NSObject {
    let managedObjectContext: NSManagedObjectContext? = nil
    static func predicate(forSmartAlbumFilter filter: String?) -> NSPredicate? { nil }
    func object(withID id: Any) -> Any? { nil }
    func studyEntity() -> NSEntityDescription? { nil }
    func objects(forEntity entity: NSEntityDescription?, predicate: NSPredicate?) -> [Any]? { nil }
}
final class DicomStudyTransformer: WebPortalProxyObjectTransformer {}
final class DicomSeriesTransformer: WebPortalProxyObjectTransformer {}
final class WebPortal: NSObject {
    class func `default`() -> WebPortal? { nil }
    func threadDicomDatabase() -> DicomDatabase? { nil }
    func string(forPath path: String) -> String? {
        try! String(contentsOfFile: CommandLine.arguments[2] + "/English/" + path, encoding: .utf8)
            .replacingOccurrences(of: "%INCLUDE:[^%]*%", with: "", options: .regularExpression)
    }
    func updateLogEntry(forStudy study: DicomStudy?, withMessage message: String, forUser name: String?, ip: String?) {}
}
final class WebPortalConnection: NSObject {
    let templateLock = NSRecursiveLock()
    let response: WebPortalResponse! = WebPortalResponse()
    let portal: WebPortal? = WebPortal()
    let peerAddress: String? = nil
    var user: WebPortalUser?
    @objc var parameters: NSDictionary! = [:]
    let independentWebDatabase: WebPortalDatabase?
    init(_ database: WebPortalDatabase) { independentWebDatabase = database }
    class func makeArray(_ object: Any?) -> NSArray { object.map { [$0] } ?? [] }
}

extension NSString {
XML_ESCAPING
    func components(withLength length: Int) -> NSArray { [self] }
}
extension NSMutableString {
    func n2ReplaceOccurrences(of target: NSString, with replacement: NSString) {
        replaceOccurrences(of: target as String, with: replacement as String, options: .literal, range: NSRange(location: 0, length: length))
    }
}
DATA_HELPERS
TEMPLATE_HELPERS
final class WebPortalResponse: NSObject {
    let tokens: NSMutableDictionary! = NSMutableDictionary()
    var templateString: String!
    var mimeType: String!
    var status: Int32 = 0
    func setStatusCode(_ code: Int32) { status = code }
TEMPLATE_ENGINE
}
PROXIES
USER_CLASS

/// A context whose saves another connection can come before, or that cannot save.
final class PortalContext: NSManagedObjectContext, @unchecked Sendable {
    var before: [() -> Void] = [], isFull = false
    override func save() throws {
        if !before.isEmpty { before.removeFirst()() }
        if isFull { throw CocoaError(.fileWriteOutOfSpace) }
        try super.save()
    }
}
public class N2ManagedDatabase: NSObject {
    let managedObjectContext: NSManagedObjectContext!
    init(_ coordinator: NSPersistentStoreCoordinator) {
        managedObjectContext = PortalContext(concurrencyType: .mainQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = coordinator
    }
    var portalContext: PortalContext { managedObjectContext as! PortalContext }
    func entity(forName name: String) -> NSEntityDescription! { NSEntityDescription.entity(forEntityName: name, in: managedObjectContext) }
    func objects(forEntity entity: NSEntityDescription!, predicate: NSPredicate!) -> [Any]! {
        let request = NSFetchRequest<NSFetchRequestResult>()
        (request.entity, request.predicate) = (entity, predicate)
        return try! managedObjectContext.fetch(request)
    }
    func save() -> Bool { (try? managedObjectContext.save()) != nil }
}
let WebPortalDatabaseUserEntityName = "User", WebPortalDatabaseStudyEntityName = "Study"
public final class WebPortalDatabase: N2ManagedDatabase {
DATABASE

UserDefaults.standard.register(defaults: ["temporaryUserDuration": "60"])
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))!)
_ = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: CommandLine.arguments[3]), options: nil)

var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}

/// The page a request gets, and its form as a browser holds it.
struct Page {
    var fields: [String: String] = [:]
    var studies: [String] = []
    /// The studies as the page came, its script and the one after the list, and the names of its hidden fields.
    private var listed: [String] = [], scripts: [String] = [], hidden: [String] = []
    /// What the button Delete User runs.
    private var deleteClick = ""
    var errors: [String], messages: [String]
    var hasForm = false

    init(_ database: WebPortalDatabase, _ parameters: [String: String]) {
        let connection = WebPortalConnection(database)
        connection.user = database.user(withName: "admin")
        connection.parameters = parameters as NSDictionary
        connection.processAdminUserHtml()
        let tokens = connection.response.tokens!
        errors = tokens["Errors"] as? [String] ?? []
        messages = tokens["Messages"] as? [String] ?? []
        let html = NSMutableString(string: connection.response.templateString)
        WebPortalResponse.mutableString(html, evaluateTokensWith: tokens, context: connection)
        scripts = (html as String).components(separatedBy: "<script language=\"JavaScript\">").dropFirst().prefix(2).map { $0.components(separatedBy: "</script>")[0] }
        let document = try! XMLDocument(xmlString: html as String, options: .documentTidyHTML)
        func elements(_ path: String, in node: XMLNode? = nil) -> [XMLElement] {
            try! (node ?? document).nodes(forXPath: path).compactMap { $0 as? XMLElement }
        }
        func value(_ element: XMLElement, _ name: String) -> String? { element.attribute(forName: name)?.stringValue }
        hasForm = !elements("//form").isEmpty
        deleteClick = elements("//form//button[@value='delete']").first.flatMap { value($0, "onclick") } ?? ""
        for input in elements("//form//input") {
            let checkbox = value(input, "type") == "checkbox"
            if value(input, "type") == "hidden" { hidden.append(value(input, "name")!) }
            if !checkbox || value(input, "checked") != nil { fields[value(input, "name")!] = checkbox ? "on" : value(input, "value") ?? "" }
        }
        for area in elements("//form//textarea") {
            fields[value(area, "name")!] = (area.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for select in elements("//form//select") {
            let options = elements(".//option", in: select)
            if value(select, "name") == "studies" { studies = options.compactMap { value($0, "value") }; listed = studies; continue }
            // A menu sends the option selected, or its first one.
            fields[value(select, "name")!] = (options.first { value($0, "selected") != nil } ?? options.first).flatMap { value($0, "value") }
        }
    }

    /// The fields the button Save sends, after the page's own scripts: they see
    /// the studies the page came with where the page runs them, and those left
    /// on Save. Nothing calls window.onload: a function of the page with that
    /// name hides it in some browsers.
    func sent(scriptRuns: Bool = true) -> [String: String] {
        var sent = fields
        sent["action"] = "save"
        if scriptRuns {
            let browser = browser()
            browser.evaluateScript("show(given.left); willSubmit(form); willSubmit(form)")
            for name in hidden { sent[name] = browser.evaluateScript("form")!.forProperty(name).forProperty("value").toString() }
        }
        if sent["autoDelete"] == nil { for part in ["year", "month", "day"] { sent["deletionDate_" + part] = nil } }
        return sent
    }
    /// What the page asks when Delete User is clicked.
    func deletionQuestion() -> String {
        browser().evaluateScript("var asked; function confirm(text) { asked = text; return true; }\n(function() { \(deleteClick) }).call({form: form}); asked")!.toString()
    }
    /// The page with its scripts run and its form as `form`.
    private func browser() -> JSContext {
        let browser = JSContext()!
        browser.exceptionHandler = { _, error in check(false, "the script of the page fails: \(error!)") }
        browser.setObject(["hidden": hidden.map { [$0, fields[$0]!] }, "listed": listed, "left": studies], forKeyedSubscript: "given" as NSString)
        browser.evaluateScript("""
        var form = {studies: {}, removeSelectedStudiesButton: {}}, window = {}, document = {getElementById: function() { return form; }};
        function show(ids) { form.studies.options = ids.map(function(id) { return {value: id, text: id}; }); }
        given.hidden.forEach(function(field) { form[field[0]] = {value: field[1]}; });
        show(given.listed);
        function setTimeout() {}
        """)
        for script in scripts { browser.evaluateScript(script) }
        return browser
    }
    func save(_ database: WebPortalDatabase) -> Page { Page(database, sent()) }
    var date: String { ["year", "month", "day"].map { fields["deletionDate_" + $0] ?? "?" }.joined(separator: "/") }
}

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = NSTimeZone.default
func day(_ date: Date?) -> String {
    guard let date else { return "?/?/?" }
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return "\(parts.year!)/\(parts.month! - 1)/\(parts.day!)"
}
func inDays(_ days: Double) -> Date { Date(timeIntervalSinceNow: days * 86400) }

let database = WebPortalDatabase(coordinator)
/// An account as the settings make it, without a date unless one is given.
func makeAccount(_ name: String, studies: Int = 0, term: Date? = nil) {
    let context = database.managedObjectContext!
    let account = NSEntityDescription.insertNewObject(forEntityName: "User", into: context) as! WebPortalUser
    account.password = "the first one"
    account.name = name
    account.convertPasswordToHashIfNeeded()
    if let term { account.autoDelete = true; account.deletionDate = term }
    for number in 0..<studies {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! WebPortalStudy
        (study.studyInstanceUID, study.patientUID, study.user) = ("1.\(number)", "patient", account)
    }
    precondition(database.save())
}
/// The account as the file has it, read by another connection.
func stored(_ name: String) -> (studies: Set<String>, expires: Bool, date: Date?, email: String?, albums: Bool)? {
    guard let account = WebPortalDatabase(coordinator).user(withName: name) else { return nil }
    return (Set(account.studies.compactMap { ($0 as? WebPortalStudy)?.studyInstanceUID }), account.autoDelete.boolValue,
            account.deletionDate, account.email, account.canSeeAlbums.boolValue)
}
func edit(_ name: String) -> Page { Page(database, ["name": name]) }
makeAccount("admin")
database.user(withName: "admin").isAdmin = true

// A refused form, corrected and sent again.
let term = inDays(30)
makeAccount("ann", studies: 3, term: term)
var page = edit("ann")
check(page.studies.count == 3 && page.date == day(term), "the page of an account does not show its studies and its date")
page.fields["canSeeAlbums"] = page.fields["canSeeAlbums"] == nil ? "on" : nil
let albums = page.fields["canSeeAlbums"] != nil
page.fields["email"] = "ann@example.test"
page.fields["newPassword"] = "a new one"
page.fields["newPassword2"] = "another one"
page = page.save(database)
check(page.errors == ["Passwords are not identical."] && page.messages.isEmpty, "two different passwords are not refused: \(page.errors)")
check(page.studies.count == 3, "a refused form comes back with \(page.studies.count) of the 3 studies")
check(page.date == day(term), "a refused form comes back with the date \(page.date), not \(day(term))")
check(page.fields["email"] == "ann@example.test" && (page.fields["canSeeAlbums"] != nil) == albums && page.fields["originalName"] == "ann",
      "a refused form comes back without what was typed")
check(stored("ann")!.email != "ann@example.test", "a refused form changed the account")
page.fields["newPassword"] = "a new one"
page.fields["newPassword2"] = "a new one"
page = page.save(database)
var ann = stored("ann")!
check(page.errors.isEmpty && page.messages.count == 1 && ann.email == "ann@example.test" && ann.albums == albums, "the corrected form is not saved")
check(ann.studies.count == 3, "the corrected form left \(ann.studies.count) of the 3 studies")
check(ann.expires && abs(ann.date!.timeIntervalSince(term)) < 1, "the corrected form changed the date to \(ann.date!)")

// A study removed and a date chosen before the mistake.
let removed = page.studies.removeFirst(), later = inDays(45)
let parts = day(later).components(separatedBy: "/")
(page.fields["deletionDate_year"], page.fields["deletionDate_month"], page.fields["deletionDate_day"]) = (parts[0], parts[1], parts[2])
page.fields["newPassword"] = "1234567"
page.fields["newPassword2"] = "1234567"
page = page.save(database)
check(page.errors.count == 1 && page.studies.count == 2 && !page.studies.contains(removed), "a study removed before the mistake is back")
check(page.date == day(later), "the date chosen before the mistake is lost")
check(stored("ann")!.studies.count == 3, "a refused form removed a study")
page = page.save(database)
ann = stored("ann")!
check(ann.studies.count == 2 && day(ann.date) == day(later), "the corrected form did not remove the one study and change the date")

// The script did not run, or the page is a customized one with the field of
// the former pages, which listed what is left.
_ = Page(database, page.sent(scriptRuns: false).merging(["remainingStudies": ""]) { $1 })
_ = Page(database, page.sent(scriptRuns: false))
check(stored("ann")!.studies.count == 2, "a page that did not say which studies to remove removed them")
page.studies = []
page = page.save(database)
check(stored("ann")!.studies.isEmpty && stored("ann")!.expires, "removing every study in the page does not remove them")

// Studies given to the account while its page is open. Each request reads the
// accounts through a connection of its own.
func share(_ uid: String, with name: String) {
    let other = WebPortalDatabase(coordinator)
    let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: other.managedObjectContext) as! WebPortalStudy
    (study.studyInstanceUID, study.patientUID, study.user) = (uid, "patient", other.user(withName: name))
    precondition(other.save())
}
makeAccount("dan", studies: 4)
page = edit("dan")
page.studies.removeFirst()
share("2.1", with: "dan")
page = page.save(WebPortalDatabase(coordinator))
var dan = stored("dan")!.studies
check(page.errors.isEmpty && dan.count == 4 && dan.contains("2.1"), "saving the page leaves \(dan.sorted()): 3 studies of the 4 it showed, and one given meanwhile")
check(page.studies.count == 4, "the page of the account saved shows \(page.studies.count) of its 4 studies")

// The same with a mistake in the form, and studies given before and after it.
page.studies.removeFirst()
(page.fields["newPassword"], page.fields["newPassword2"]) = ("a new one", "another one")
share("2.2", with: "dan")
page = page.save(WebPortalDatabase(coordinator))
check(page.errors.count == 1 && page.studies.count == 4 && stored("dan")!.studies.count == 5, "the refused form shows \(page.studies.count) studies, not the 3 left and the one given meanwhile")
page.studies.removeLast()
share("2.3", with: "dan")
let left = page.studies.count
page = page.save(WebPortalDatabase(coordinator))
dan = stored("dan")!.studies
check(page.errors.isEmpty && dan.count == left + 1 && dan.contains("2.3"), "the corrected form leaves \(dan.sorted()): not the \(left) studies it showed and the one given meanwhile")
page = edit("dan").save(WebPortalDatabase(coordinator))
check(stored("dan")!.studies == dan, "a study removed is not all that a page removes: \(stored("dan")!.studies.sorted())")

// An account of the settings, made temporary in the page.
makeAccount("bob", studies: 1)
check(stored("bob")!.date == nil, "an account of the settings is expected to have no date")
page = edit("bob")
check(page.fields["autoDelete"] == nil && page.date == day(inDays(60)), "the menus of an account without a date show \(page.date)")
page.fields["autoDelete"] = "on"
let ready = page
page = page.save(database)
var bob = stored("bob")!
check(bob.expires && day(bob.date) == day(inDays(60)), "making the account temporary gives it the date \(String(describing: bob.date))")

// Without the date's fields the account keeps the date it has, or gets that of the preferences.
func without(_ sent: [String: String]) -> [String: String] { sent.filter { !$0.key.hasPrefix("deletionDate_") } }
_ = Page(database, without(ready.sent()))
check(day(stored("bob")!.date) == day(inDays(60)), "a form without a date changed the date of the account")
makeAccount("eve")
var sent = without(edit("eve").sent())
sent["autoDelete"] = "on"
_ = Page(database, sent)
check(day(stored("eve")!.date) == day(inDays(60)), "a form without a date gives the date \(String(describing: stored("eve")!.date))")

// A date that is past, or none at all, is refused and changes nothing.
for (year, month, number) in [("2020", "0", "1"), ("0", "0", "0")] {
    var sent = ready.sent()
    (sent["deletionDate_year"], sent["deletionDate_month"], sent["deletionDate_day"], sent["email"]) = (year, month, number, "past@example.test")
    let page = Page(database, sent)
    check(page.errors == ["The date to delete this user after has to be in the future."], "the date \(year)/\(month)/\(number) is not refused: \(page.errors)")
    check(page.date == day(inDays(60)) && page.studies.count == 1, "the page of a refused date does not show the account's")
    bob = stored("bob")!
    check(bob.email != "past@example.test" && day(bob.date) == day(inDays(60)), "a refused date changed the account")
}

// A new account: the page from one connection, the form through others.
func names() -> [String] { (WebPortalDatabase(coordinator).objects(forEntity: database.userEntity(), predicate: nil) as! [WebPortalUser]).map(\.name).sorted() }
let before = names()
var first: WebPortalDatabase? = WebPortalDatabase(coordinator)
page = Page(first!, ["action": "new"])
check(page.hasForm && page.fields["originalName"] == "" && page.fields["name"]!.hasPrefix("user "), "the form of a new account does not come with a name proposed")
check(page.fields["studyPredicate"] == "(YES == NO)" && page.date == day(inDays(60)), "the form of a new account does not come with its default values")
_ = edit("bob").save(first!)
check(names() == before, "a new account nobody sent is in the database")
first = nil

page.fields["name"] = "ann"
page.fields["email"] = "zoe@example.test"
page.fields["autoDelete"] = "on"
let second = WebPortalDatabase(coordinator)
page = page.save(second)
check(page.errors.count == 1 && page.fields["originalName"] == "" && page.fields["email"] == "zoe@example.test" && page.fields["autoDelete"] == "on",
      "a new account with a name already taken does not come back as it was typed: \(page.errors)")
_ = edit("bob").save(second)
check(names() == before, "a new account that was refused is in the database")
page.fields["name"] = "zoe"
page.fields["newPassword"] = "a new one"
page.fields["newPassword2"] = "a new one"
page = page.save(WebPortalDatabase(coordinator))
check(page.errors.isEmpty && page.fields["originalName"] == "zoe" && names() == (before + ["zoe"]).sorted(), "a new account sent through another connection is not made: \(page.errors)")
let zoe = stored("zoe")!
check(zoe.email == "zoe@example.test" && zoe.expires && day(zoe.date) == day(inDays(60)), "a new account does not have what was typed")

// An account another administrator deleted meanwhile is not made again.
page.fields["originalName"] = "gone"
page = page.save(WebPortalDatabase(coordinator))
check(page.errors.count == 1 && names().count == before.count + 1, "a form of an account that is gone makes another")

// The owner of an account changes it, in a page of its own.
struct Owner {
    let errors: [String], messages: [String]
    init(_ database: WebPortalDatabase, _ name: String, _ parameters: [String: String]) {
        let connection = WebPortalConnection(database)
        connection.user = database.user(withName: name)
        connection.parameters = parameters as NSDictionary
        connection.processAccountHtml()
        errors = connection.response.tokens["Errors"] as? [String] ?? []
        messages = connection.response.tokens["Messages"] as? [String] ?? []
    }
}
let settings = ["action": "changeSettings", "phone": "1", "emailNotification": "on"]
var owner = Owner(database, "eve", settings.merging(["email": " eve@example.test "]) { $1 })
check(owner.errors.isEmpty && owner.messages.count == 1 && stored("eve")!.email == "eve@example.test", "the owner cannot change the e-mail: \(owner)")
let injected = "x <<a@b.test>\r\nRCPT TO:<victim@out.test>\r\nDATA\r\nSubject: s\r\n\r\ntext\r\n.\r\nVRFY <x>"
for email in [injected, "eve@example.test\nBcc: a@b.test", "eve\t@example.test", "eve\u{2028}@example.test"] {
    owner = Owner(database, "eve", settings.merging(["email": email, "phone": "2"]) { $1 })
    check(owner.errors.count == 1 && owner.messages.isEmpty, "an e-mail with a control character is taken from its owner: \(owner)")
    page = edit("eve")
    page.fields["email"] = email
    page = page.save(database)
    check(page.errors.count == 1 && page.messages.isEmpty, "an e-mail with a control character is taken from the administrator: \(page.errors)")
    check(stored("eve")!.email == "eve@example.test", "a refused e-mail is stored")
}
owner = Owner(database, "eve", settings.merging(["email": ""]) { $1 })
check(owner.errors.isEmpty && (stored("eve")!.email ?? "") == "", "an e-mail cannot be taken away: \(owner)")

// Names HTML or a script would read otherwise. The owner's page runs as in a
// browser: its form comes from the document, its scripts from the text as it is.
/// What account.html sends to change the password of `name`.
func typed(current: String, new: String, _ name: String) -> [String: String] {
    let connection = WebPortalConnection(database)
    connection.user = database.user(withName: name)
    connection.processAccountHtml()
    let tokens = connection.response.tokens!
    tokens["User"] = WebPortalProxy.create(with: connection.user, transformer: WebPortalUserTransformer.create())
    let html = NSMutableString(string: connection.response.templateString)
    WebPortalResponse.mutableString(html, evaluateTokensWith: tokens, context: connection)
    let browser = JSContext()!
    browser.exceptionHandler = { _, error in check(false, "the script of the page of \(name) fails: \(error!)") }
    browser.evaluateScript(try! String(contentsOfFile: CommandLine.arguments[2] + "/sha1-min.js", encoding: .utf8))
    for script in (html as String).components(separatedBy: "<script type=\"text/javascript\">").dropFirst() {
        browser.evaluateScript(script.components(separatedBy: "</script>")[0])
    }
    let document = try! XMLDocument(xmlString: html as String, options: .documentTidyHTML)
    let button = try! document.nodes(forXPath: "//button[@value='changePassword']").first as! XMLElement
    let inputs = try! button.nodes(forXPath: "ancestor::form//input").compactMap { $0 as? XMLElement }
    func value(_ element: XMLElement, _ name: String) -> String? { element.attribute(forName: name)?.stringValue }
    var fields: [String: String] = [:]
    for input in inputs { fields[(value(input, "name") ?? value(input, "id"))!] = value(input, "value") ?? "" }
    (fields["previouspassword"], fields["password"], fields["password2"]) = (current, new, new)
    browser.setObject(fields, forKeyedSubscript: "given" as NSString)
    browser.evaluateScript("var form = {}; for (var name in given) form[name] = {value: given[name]};\n(function() { \(value(button, "onclick")!) }).call({form: form})")
    var sent = ["action": "changePassword"]
    for name in inputs.compactMap({ value($0, "name") }) { sent[name] = browser.evaluateScript("form")!.forProperty(name).forProperty("value").toString() }
    check(sent["previouspassword"] == "", "the page sends the password itself")
    return sent
}
for name in ["D'Avila", "R&D", "A\\new", "<\"Zoé\"> &#39;"] {
    makeAccount(name)
    let former = hash(name)
    owner = Owner(database, name, typed(current: "the wrong one", new: "a new one", name))
    check(owner.errors == ["Wrong current password."] && hash(name) == former, "a wrong current password is taken from \(name): \(owner)")
    owner = Owner(database, name, typed(current: "the first one", new: "a new one", name))
    check(owner.errors.isEmpty && owner.messages.count == 1 && hash(name) != former, "\(name) cannot change the password: \(owner)")
    owner = Owner(database, name, typed(current: "a new one", new: "another one", name))
    check(owner.errors.isEmpty, "the new password of \(name) is not the one typed: \(owner)")
    page = edit(name)
    check(page.deletionQuestion() == "Do you really want to delete the user named \"\(name)\"?", "deleting \(name) asks: \(page.deletionQuestion())")
}
// A new name that was refused is not that of the account Delete User deletes.
page = edit("D'Avila")
page.fields["name"] = "x"
page = page.save(database)
check(page.errors.count == 1 && page.deletionQuestion().contains("\"D'Avila\""), "after a name that was refused, deleting asks: \(page.deletionQuestion())")

// Two connections of one browser. The second has read the account, for an
// image, before the first opens studies, which are kept as recent ones.
func hash(_ name: String) -> String { WebPortalDatabase(coordinator).user(withName: name).passwordHash }
func recent(_ name: String) -> [String] {
    WebPortalDatabase(coordinator).user(withName: name).recentStudies.compactMap { $0 as? WebPortalStudy }.sorted { $0.dateAdded > $1.dateAdded }.map(\.studyInstanceUID)
}
func view(_ uid: String, _ database: WebPortalDatabase, _ name: String) {
    WebPortalConnection(database).remember(DicomStudy(uid), for: database.user(withName: name))
}
/// What the script of the page sends: the digest of the current password and the name.
func password(_ new: String, _ name: String, current: String) -> [String: String] {
    let digest = Insecure.SHA1.hash(data: Data((current + name).utf8)).map { String(format: "%02x", $0) }.joined()
    return ["action": "changePassword", "sha1": digest, "password": new, "password2": new]
}
UserDefaults.standard.register(defaults: ["WebPortalMaximumNumberOfRecentStudies": 3])
makeAccount("kim")
let one = WebPortalDatabase(coordinator), two = WebPortalDatabase(coordinator)
let held = two.user(withName: "kim")!
check(held.recentStudies.isEmpty && held.passwordHash != nil, "a new account has recent studies")
for uid in ["1.1", "1.2", "1.1", "1.3", "1.4"] { view(uid, one, "kim") }
check(recent("kim") == ["1.4", "1.3", "1.1"], "the recent studies are \(recent("kim"))")
// The premise: what the pages did, a change and a save, is refused.
held.phone = "9"
do { try two.managedObjectContext.save(); check(false, "Core Data saved an account another connection changed") } catch {}
var former = hash("kim")
owner = Owner(two, "kim", password("a new one", "kim", current: "the first one").merging(["sha1": former]) { $1 })
check(owner.errors == ["Wrong current password."] && hash("kim") == former, "what the file keeps of the password passes for it: \(owner)")
owner = Owner(two, "kim", password("a new one", "kim", current: "the first one"))
check(owner.errors.isEmpty && owner.messages.count == 1 && hash("kim") != former, "the password of an account changed elsewhere is not saved: \(owner)")
view("1.5", two, "kim")
view("1.6", one, "kim")
check(recent("kim") == ["1.6", "1.5", "1.4"], "opening studies through two connections leaves \(recent("kim"))")

// Another connection saves the account between the reading and the saving.
two.portalContext.before = [{ view("1.7", one, "kim") }]
owner = Owner(two, "kim", settings.merging(["email": "kim@example.test"]) { $1 })
check(owner.errors.isEmpty && stored("kim")!.email == "kim@example.test" && recent("kim").first == "1.7", "a change is not made again after a conflict: \(owner)")
two.portalContext.before = [{ view("1.8", one, "kim") }, { view("1.9", one, "kim") }]
former = hash("kim")
let refusal = "The changes could not be saved. Try again."
owner = Owner(two, "kim", password("another one", "kim", current: "a new one"))
check(owner.errors == [refusal] && owner.messages.isEmpty && hash("kim") == former, "a password that was not saved is said to be: \(owner)")
check(!two.managedObjectContext.hasChanges, "a change that was refused stays pending")
owner = Owner(two, "kim", password("another one", "kim", current: "a new one"))
check(owner.errors.isEmpty && hash("kim") != former, "the connection cannot save after a refusal: \(owner)")

// A disk without space: every page says so, and nothing stays pending.
let sharing = WebPortalConnection(two)
func said(_ connection: WebPortalConnection, _ token: String) -> [String] { connection.response.tokens[token] as? [String] ?? [] }
_ = edit("bob")
two.portalContext.isFull = true
check(!sharing.share(DicomStudy("7.1"), with: two.user(withName: "kim")) && said(sharing, "Errors") == [refusal] && said(sharing, "Messages").isEmpty,
      "a study that was not shared is said to be: \(said(sharing, "Messages"))")
check(Owner(two, "kim", settings).errors == [refusal], "the information that was not saved is said to be")
page = Page(two, ["action": "delete", "originalName": "bob"])
check(page.errors == [refusal] && page.messages.isEmpty && stored("bob") != nil, "an account that was not deleted is said to be: \(page.messages)")
var form = edit("bob")
(form.fields["name"], form.fields["email"]) = ("bill", "bill@example.test")
page = form.save(two)
check(page.errors == [refusal] && page.messages.isEmpty && page.fields["email"] == "bill@example.test" && page.fields["originalName"] == "bob" && stored("bill") == nil,
      "an account that was not saved is said to be: \(page.errors) \(page.messages)")
form = Page(two, ["action": "new"])
form.fields["name"] = "max"
page = form.save(two)
check(page.errors == [refusal] && page.fields["originalName"] == "" && page.fields["name"] == "max", "a new account that was not saved does not come back: \(page.errors)")
check(!two.managedObjectContext.hasChanges, "what was not saved stays pending")
two.portalContext.isFull = false
check(page.save(two).errors.isEmpty && stored("max") != nil && stored("bob") != nil && stored("kim")!.studies.isEmpty, "the connection cannot save after the disk was full")

// Sharing, with an account another connection changes at the same time.
two.portalContext.before = [{ share("7.0", with: "kim") }]
check(sharing.share(DicomStudy("7.1"), with: two.user(withName: "kim")) && sharing.share(DicomStudy("7.1"), with: two.user(withName: "kim")) && stored("kim")!.studies == ["7.0", "7.1"],
      "sharing a study leaves \(stored("kim")!.studies.sorted())")
check(said(sharing, "Messages") == ["This study is now shared with <b>kim</b>.", "This study is shared with <b>kim</b>."], "sharing says \(said(sharing, "Messages"))")
page = Page(two, ["action": "delete", "originalName": "bob"])
check(page.errors.isEmpty && page.messages.count == 1 && stored("bob") == nil, "an account is not deleted: \(page.errors)")

// The next request of a connection has the account as it is in the file.
let late = two.user(withName: "kim")!
late.phone = "pending"
let administrator = WebPortalDatabase(coordinator)
administrator.user(withName: "kim").studyPredicate = "modality == 'CT'"
precondition(administrator.save())
two.managedObjectContext.beginPortalRequest()
check(late.studyPredicate == "modality == 'CT'" && late.phone != "pending", "a request keeps the account of the request before")
exit(failed ? 1 : 0)
'''
for marker, text in SLICES.items():
    MAIN = MAIN.replace(f'\n{marker}\n', f'\n{text}\n', 1)

with tempfile.TemporaryDirectory(prefix='portal-account-page-') as tmp:
    work = Path(tmp)
    models = root / 'Horos/Models/WebPortalDB.xcdatamodeld'
    current = re.search(r'<string>(.*)\.xcdatamodel</string>', (models / '.xccurrentversion').read_text()).group(1)
    subprocess.run(['xcrun', 'momc', str(models), str(work / 'WebPortalDB.momd')], check=True, capture_output=True)
    (work / 'bridging.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import <Foundation/Foundation.h>\n'
                                     '#import "HorosObjCException.h"\n#import "NSError+OsiriX.h"\n#define HASHPASSWORD @"**********"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(sources), str(sources / 'HorosObjCException.m'),
                    '-o', str(work / 'HorosObjCException.o')], check=True)
    (work / 'main.swift').write_text(MAIN)
    flags = process_graph_stand_in.swift_flags(work / 'modules') + isix_modules.module_flags('IsiXHTTPServer', work / 'modules') + isix_modules.module_flags('IsiXMail', work / 'modules')
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(work / 'bridging.h'),
                            '-Xcc', '-I' + str(sources), str(work / 'main.swift'), str(sources / 'WebPortalConnection+Accounts.swift'),
                            str(sources / 'WebPortalStudy.swift'), str(sources / 'WebPortalUserLookup.swift'), *flags,
                            str(work / 'HorosObjCException.o'), former_sdk_objects.app(work), '-o', str(work / 'page')],
                           capture_output=True, text=True)
    if build.returncode:
        print('\n'.join(line for line in build.stderr.splitlines() if 'error:' in line) or build.stderr[-4000:])
        print('FAIL: the page does not compile')
        sys.exit(1)
    run = subprocess.run([str(work / 'page'), str(work / 'WebPortalDB.momd' / f'{current}.mom'),
                          str(root / 'Horos/Resources/WebServicesHTML'), str(work / 'WebUsers.sql')],
                         capture_output=True, text=True, timeout=120)
print(run.stdout.strip())
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print("PASS: a form of an account sent again keeps its studies and its date, and those given to it meanwhile, no account gets a date that is past, and a new one is made by the form that was sent")
