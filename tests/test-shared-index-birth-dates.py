#!/usr/bin/env python3
"""The dates of birth of a shared database keep their day on a computer further west.

A study stores its patient's date of birth as an instant: midnight of that day
where the computer that imported it was. A shared database is opened from the
server's index, downloaded, and a computer further west of the server read each
instant as the evening before: the whole list, or, between two cities whose
clocks agree today, the patients born in a summer when only one of them had
daylight saving time.

The repair of the downloaded index is compiled as it stands, with the rules it
goes by, over a Core Data index written as a server in Sao Paulo would, and
read in Manaus and in Recife: the days are right, nothing else of the copy
changes, no file appears beside it, and an index that cannot be read stays as
it came.

Read: the update of a shared database repairs the index on the thread that
downloaded it, before the main thread opens it, which can make the patient
identifiers again from the dates; and the calcium score PDF
takes the day its study is filed under.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def body(text, signature):
    start = text.index(signature)
    depth = 0
    for end in range(text.index('{', start), len(text)):
        depth += {'{': 1, '}': -1}.get(text[end], 0)
        if depth == 0:
            return text[start:end + 1]
    raise ValueError(signature)


update = body(source_text('RemoteDicomDatabase'), 'private func updateIndex(ifChanged: Bool = false) throws')
downloaded = update.find('try self.downloadDatabaseIndex()')
repaired = update.find('DatabaseStartupRepairs.repairBirthDates(ofDownloadedIndex: path, model: self.managedObjectModel, current: NSTimeZone.default)')
opened = update.find('self.performSelector(onMainThread: #selector(RemoteDicomDatabase.updateOnMainThread(_:))')
check(0 <= downloaded < repaired < opened,
      'the dates of birth of a shared index are not looked at between its download and its opening')

score = body(source_text('CalciumScoringWindowController+Report'), 'func saveDocument(_ sender: Any!)')
check('PatientUIDRule.documentBirthDate(inFile: nil, studyUID: study?.value(forKey: "patientUID") as? String' in score,
      'the calcium score PDF does not take the day of birth its study is filed under')

repairs = source_text('DatabaseStartupRepairs')
rule = (root / 'Modules/IsiXDICOMFile/Sources/PatientUIDRule.swift').read_text(encoding='utf-8')
SOURCE = r'''
import CoreData
import Foundation
import IsiXDatabase

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var dateOfBirth: Date!
    @NSManaged var patientUID: String!
    @NSManaged var name: String!
}
func entityNamed(_ name: String, _ context: NSManagedObjectContext?) -> NSEntityDescription? {
    context.flatMap { NSEntityDescription.entity(forEntityName: name, in: $0) }
}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ block: () -> Void) {
    context?.performAndWait(block)
}
enum HorosObjCException {
    static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
}
enum PatientUIDRule {
KEPT
}
enum DatabaseStartupRepairs {
REPAIR

DOWNLOADED
}

func model() -> NSManagedObjectModel {
    let study = NSEntityDescription()
    study.name = "Study"
    study.managedObjectClassName = "DicomStudy"
    study.properties = [("dateOfBirth", NSAttributeType.dateAttributeType), ("patientUID", .stringAttributeType),
                        ("name", .stringAttributeType)].map { name, type in
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = type
        attribute.isOptional = true
        return attribute
    }
    let model = NSManagedObjectModel()
    model.entities = [study]
    return model
}

let shared = model()
func withIndex<T>(_ path: String, _ use: (NSManagedObjectContext) throws -> T) rethrows -> T {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: shared)
    let store = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: path),
                                                    options: [NSSQLitePragmasOption: ["journal_mode": "delete"]])
    defer { try! coordinator.remove(store) }
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    return try context.performAndWait { try use(context) }
}

func require(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL:", message); exit(1) }
}

/// As the server writes it: midnight of each day in its time zone. The last
/// patient's identifier has no date, as with the preference off.
let days = ["19700101", "19950115", "19950615"]
func write(_ path: String, in server: TimeZone) {
    withIndex(path) { context in
        for day in days + ["20101215"] {
            let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
            study.name = day
            study.dateOfBirth = StoredBirthDate.midnight(of: day, in: server)
            study.patientUID = day == "20101215" ? "NAME-1-" : "NAME-1-" + day
        }
        try! context.save()
    }
}
/// What a reader shows, in its time zone, and the identifier it stores.
func read(_ path: String, in client: TimeZone) -> [String: (day: String, uid: String)] {
    withIndex(path) { context in
        let studies = try! context.fetch(NSFetchRequest<DicomStudy>(entityName: "Study"))
        return Dictionary(uniqueKeysWithValues: studies.map { ($0.name, (StoredBirthDate.text(of: $0.dateOfBirth, in: client), $0.patientUID)) })
    }
}

let folder = CommandLine.arguments[1]
let server = TimeZone(identifier: "America/Sao_Paulo")!
for (city, wrong) in [("America/Manaus", ["19700101", "19950115", "19950615"]), ("America/Recife", ["19950115"])] {
    let client = TimeZone(identifier: city)!
    let path = folder + "/" + client.identifier.replacingOccurrences(of: "/", with: "-") + ".sql"
    // Twice: an update of the index brings the server's instants again.
    for _ in 1...2 {
        try? FileManager.default.removeItem(atPath: path)
        write(path, in: server)
        let before = read(path, in: client)
        require(days.filter { before[$0]!.day != $0 } == wrong, "\(city): the dates read wrong before the repair are \(before)")
        let files = try! FileManager.default.contentsOfDirectory(atPath: folder).sorted()
        require(DatabaseStartupRepairs.repairBirthDates(ofDownloadedIndex: path, model: shared, current: client), "\(city): not repaired")
        require(try! FileManager.default.contentsOfDirectory(atPath: folder).sorted() == files, "\(city): a file was left beside the index")
        let after = read(path, in: client)
        for day in days {
            require(after[day]!.day == day, "\(city): \(day) reads as \(after[day]!.day)")
            require(after[day]!.uid == before[day]!.uid, "\(city): an identifier changed")
        }
        require(after["20101215"]!.day == before["20101215"]!.day, "\(city): a day nothing tells was changed")
    }
}
let damaged = folder + "/damaged.sql"
try! Data("not an index".utf8).write(to: URL(fileURLWithPath: damaged))
require(!DatabaseStartupRepairs.repairBirthDates(ofDownloadedIndex: damaged, model: shared, current: server), "a damaged index was repaired")
require(try! Data(contentsOf: URL(fileURLWithPath: damaged)) == Data("not an index".utf8), "a damaged index was changed")
print("ok")
'''.replace('KEPT', body(rule, 'public static func birthDate(inUID') + '\n' + body(rule, 'private static func isCalendarDay(')).replace('REPAIR', body(repairs, 'static func repairBirthDates(in context: NSManagedObjectContext!')).replace(
    'DOWNLOADED', '@discardableResult ' + body(repairs, 'static func repairBirthDates(ofDownloadedIndex'))

with tempfile.TemporaryDirectory(prefix='isix-shared-birth-dates-') as folder:
    work = Path(folder)
    flags = isix_modules.module_flags('IsiXDatabase', work / 'modules')
    (work / 'main.swift').write_text(SOURCE)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(work / 'main.swift'), *flags,
                            '-o', str(work / 'probe')], capture_output=True, text=True)
    if built.returncode:
        print(built.stderr[-4000:])
        failures.append('the repair of a shared index does not compile in the stand-ins')
    else:
        (work / 'indexes').mkdir()
        ran = subprocess.run([str(work / 'probe'), str(work / 'indexes')], capture_output=True, text=True, timeout=120)
        if ran.returncode or ran.stdout.strip() != 'ok':
            failures.append(f'the probe: {ran.stdout[-2000:]}{ran.stderr[-2000:]}')

if failures:
    print('FAIL:')
    for failure in failures:
        print(' -', failure)
    sys.exit(1)
print('ok: a shared index written in Sao Paulo has the right days of birth in Manaus and Recife')
