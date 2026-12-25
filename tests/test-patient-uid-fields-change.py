#!/usr/bin/env python3
"""The studies follow the fields the identifier of a patient is made of.

The preferences say whether the name, the Patient ID and the date of birth make
that identifier. The settings of the import are kept from the last file read, and
the Database pane made the identifiers again with them half a second before they
were read anew: nothing changed in the studies, and the next file took the new
rule and found no study of its patient. Preferences that were loaded, reset or
synchronized made nothing again until the application was reopened.

DatabaseStartupRepairs.followPatientUIDFields, which the pane and the answer to
a change of the preferences call, is compiled with the settings of the import, the
identifier of DicomFile and the new identifiers over the app's Core Data model in
SQLite stores:
- a file is read, the fields change, and every study gets the identifier that
  a file read next has, so that its series enter the study;
- it is done once: asked again, and once the database is opened again, nothing is;
- of two open databases only the one made with other fields is changed;
- with the same fields no study is touched.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import harness_defaults
import isix_modules
import process_graph_stand_in

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc, momc)', file=sys.stderr)
    sys.exit(2)

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'


def between(name, start, end):
    text = (sources / name).read_text()
    at = text.index(start)
    return text[at:text.index(end, at)] + end


REPAIRS = between('DatabaseStartupRepairs.swift', '    @MainActor @discardableResult\n    static func followPatientUIDFields(', '\n    }\n') \
    + between('DatabaseStartupRepairs.swift', '    static func recomputePatientUIDs(', '\n    }\n')
SETTINGS = between('DicomFile+ImportSettings.swift', '    static let importSettings = ', '\n') \
    + between('DicomFile+ImportSettings.swift', '    class func setDefaults() {', '\n    }\n') \
    + between('DicomFile+ImportSettings.swift', '    class func resetDefaults() {', '\n    }\n') \
    + between('DicomFile+Text.swift', '    class func patientUID(_ src: Any!)', '\n    }\n')

DOUBLES = r'''
import AppKit
import CoreData
import IsiXDatabase
import IsiXDICOMFile
import IsiXPreferences

func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) {
    if let context { context.performAndWait(body) } else { body() }
}
func N2LogStackTraceMessage(_ message: String) { print("FAIL: " + message) }
enum DICOMCalendarDate {
    static func string(from date: Date, calendarFormat: String) -> String? {
        let format = DateFormatter()
        (format.dateFormat, format.timeZone) = ("yyyyMMdd", TimeZone(identifier: "UTC"))
        return format.string(from: date)
    }
}
@objc(DicomStudy) public final class DicomStudy: NSManagedObject {
    @NSManaged public var name: String!, patientID: String!, studyInstanceUID: String!, patientUID: String!, dateOfBirth: Date!
}
final class DicomDatabase {
    nonisolated(unsafe) static var open: [DicomDatabase] = []
    static func allDatabases() -> [Any]! { open }
    let managedObjectContext: NSManagedObjectContext!
    init(_ model: String, _ path: String) {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel(contentsOf: URL(fileURLWithPath: model))!)
        _ = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: path), options: nil)
        managedObjectContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = coordinator
    }
}
struct ImportSettingsSource {
    static let process = ImportSettingsSource()
    func read() -> ImportSettings { ImportSettings(preferences: PreferencesSource.process.preferences) }
}
class DicomFile {
SETTINGS
}
struct StudyIdentity { init(of study: DicomStudy) {} }
struct StudyIdentityChange { init?(from: StudyIdentity, to: StudyIdentity) { return nil } }
enum PortalLinkFollowing { static func follow(_ changes: [StudyIdentityChange], savedIn context: NSManagedObjectContext) {} }
@MainActor final class Wait {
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
func entityNamed(_ name: String, _ context: NSManagedObjectContext) -> NSEntityDescription { NSEntityDescription.entity(forEntityName: name, in: context)! }
enum DatabaseStartupRepairs {
REPAIRS
}
'''.replace('\nSETTINGS\n', '\n' + SETTINGS + '\n').replace('\nREPAIRS\n', '\n' + REPAIRS + '\n')

MAIN = harness_defaults.SWIFT + r'''
import AppKit
import CoreData
import IsiXPreferences

let arguments = CommandLine.arguments
var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}
/// The identifier a file of a patient is read with, as the import does.
func read(_ name: String, _ id: String) -> String { DicomFile.patientUID(["patientName": name, "patientID": id] as NSDictionary) }
func choose(name: Bool, id: Bool) {
    for (key, value) in [("UsePatientNameForUID", name), ("UsePatientIDForUID", id), ("UsePatientBirthDateForUID", false)] {
        UserDefaults.standard.set(value, forKey: key)
    }
}
func studies(_ database: DicomDatabase) -> [DicomStudy] {
    let request = NSFetchRequest<DicomStudy>(entityName: "Study")
    request.sortDescriptors = [NSSortDescriptor(key: "studyInstanceUID", ascending: true)]
    return try! database.managedObjectContext.fetch(request)
}
func version(_ database: DicomDatabase) -> String? {
    let coordinator = database.managedObjectContext.persistentStoreCoordinator!
    return coordinator.metadata(for: coordinator.persistentStores[0])["patientUIDVersion"] as? String
}
let patients = [("Silva Joao", "1"), ("Souza Rui", "2")]
func made(_ file: String) -> DicomDatabase {
    let database = DicomDatabase(arguments[1], arguments[2] + "/" + file)
    let coordinator = database.managedObjectContext.persistentStoreCoordinator!
    // As the opening of a database leaves it.
    coordinator.setMetadata(["patientUIDVersion": DatabasePreferences.patientUIDVersion(in: UserDefaults.standard)], for: coordinator.persistentStores[0])
    for (n, (name, id)) in patients.enumerated() {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: database.managedObjectContext) as! DicomStudy
        (study.studyInstanceUID, study.name, study.patientID, study.patientUID) = ("1.\(n)", name, id, read(name, id))
    }
    try! database.managedObjectContext.save()
    return database
}
nonisolated(unsafe) var saves = 0
let counting = NotificationCenter.default.addObserver(forName: .NSManagedObjectContextDidSave, object: nil, queue: nil) { _ in saves += 1 }

MainActor.assumeIsolated {
    choose(name: true, id: true)
    let first = made("First.sql")
    DicomDatabase.open = [first]
    let former = studies(first).map(\.patientUID!)

    saves = 0
    check(!DatabaseStartupRepairs.followPatientUIDFields() && saves == 0, "the same fields made the identifiers again")

    // A file is read, the fields change.
    _ = read("Silva Joao", "1")
    choose(name: false, id: true)
    // What the pane did: the settings of the last file stay.
    DicomFile.setDefaults()
    DatabaseStartupRepairs.recomputePatientUIDs(in: first.managedObjectContext)
    check(studies(first).map(\.patientUID!) == former, "the harness does not keep the settings of the last file read")
    check(DatabaseStartupRepairs.followPatientUIDFields(), "other fields did not make the identifiers again")
    let current = patients.map { read($0.0, $0.1) }
    check(current != former && studies(first).map(\.patientUID!) == current, "the studies have \(studies(first).map(\.patientUID!)), and the files read next \(current)")

    saves = 0
    check(!DatabaseStartupRepairs.followPatientUIDFields() && saves == 0, "the identifiers were made again twice")
    // Opened again, the database says with which fields they were made.
    let reopened = DicomDatabase(arguments[1], arguments[2] + "/First.sql")
    check(version(reopened) == DatabasePreferences.patientUIDVersion(in: UserDefaults.standard) && studies(reopened).map(\.patientUID!) == current,
          "the next opening finds \(version(reopened) ?? "nothing") and \(studies(reopened).map(\.patientUID!))")

    // Another database, made with the present fields before they are changed there and back in the first.
    choose(name: true, id: false)
    DicomFile.resetDefaults()
    let second = made("Second.sql")
    DicomDatabase.open = [second, first]
    saves = 0
    check(DatabaseStartupRepairs.followPatientUIDFields() && saves == 1, "of two databases, \(saves) were changed instead of the one made with other fields")
    check(studies(first).map(\.patientUID!) == studies(second).map(\.patientUID!), "the two databases disagree")
}
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='patient-uid-fields-') as tmp:
    work = Path(tmp)
    (work / 'stores').mkdir()
    models = root / 'Horos/Models/OsiriXDB_DataModel.xcdatamodeld'
    current = re.search(r'<string>(.*)\.xcdatamodel</string>', (models / '.xccurrentversion').read_text()).group(1)
    subprocess.run(['xcrun', 'momc', str(models), str(work / 'model.momd')], check=True, capture_output=True)
    (work / 'bridging.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\nvoid _N2LogExceptionImpl(NSException *e, BOOL stack, const char *function);\n')
    (work / 'log.m').write_text('#import <Foundation/Foundation.h>\nvoid _N2LogExceptionImpl(NSException *e, BOOL stack, const char *function) {}\n')
    objects = []
    for source in (sources / 'HorosObjCException.m', work / 'log.m'):
        objects.append(str(work / (source.stem + '.o')))
        subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(sources), str(source), '-o', objects[-1]], check=True)
    (work / 'main.swift').write_text(MAIN)
    (work / 'Doubles.swift').write_text(DOUBLES)
    flags = process_graph_stand_in.swift_flags(work / 'modules')
    for module in ('IsiXDatabase', 'IsiXDICOMFile'):
        flags += [flag for flag in isix_modules.module_flags(module, work / 'modules') if flag not in flags]
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-module-name', 'Horos', '-import-objc-header', str(work / 'bridging.h'),
                            '-Xcc', '-I' + str(sources), str(work / 'main.swift'), str(work / 'Doubles.swift'),
                            str(sources / 'HorosObjCException+Guards.swift'), *flags, *objects, '-o', str(work / 'fields')],
                           capture_output=True, text=True)
    if build.returncode:
        print('\n'.join(line for line in build.stderr.splitlines() if 'error:' in line) or build.stderr[-4000:])
        sys.exit('FAIL: the identifiers do not compile')
    run = subprocess.run([str(work / 'fields'), str(work / 'model.momd' / f'{current}.mom'), str(work / 'stores')],
                         capture_output=True, text=True, timeout=300)
print(run.stdout.strip())
if run.returncode:
    print(run.stderr[-2500:])
    sys.exit(1)
print('PASS: the studies follow the fields of the identifier, once, and the files read next are of their patients')
