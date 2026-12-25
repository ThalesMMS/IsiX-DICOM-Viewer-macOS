#!/usr/bin/env python3
"""The query window's local reads run on a private-queue context.

QueryController and the retrieve paths of DCMTKQueryNode chose the UI context
on the main thread and a new confined context elsewhere, then used the objects
from whichever they got. They now ask HorosLocalQueryReader, which reads on a
context of its own private queue, created by -[N2ManagedDatabase
privateQueueContext], and hands back values and object IDs.

This compiles the real N2ManagedDatabase, HorosObjCException.m and
HorosLocalQueryReader.swift against small stand-ins for the entities and for
what else N2ManagedDatabase uses, fills a SQLite store and reads it
back from the main thread and from a background thread, with Core Data's
multithreading assertions on: an access outside the context's queue ends the
process. A background read while the main thread waits for it shows that the
read never needs the main thread. A database without a store, and a Core Data
exception inside a read, come back as errors.

The study list and the web portal hold the same count against a node: their
merges of the studies of the nodes are compiled as they are, over that store.
"""
from pathlib import Path
import shutil
import sys

root = Path(__file__).resolve().parents[1]
failures = []

sources = {
    'managed': root / 'Nitrogen/Sources/N2ManagedDatabase.swift',
    'managed_h': root / 'Nitrogen/Sources/N2ManagedDatabase.h',
    'exception': root / 'Horos/Sources/HorosObjCException.m',
    'exception_h': root / 'Horos/Sources/HorosObjCException.h',
    'reader': root / 'Horos/Sources/HorosLocalQueryReader.swift',
}


def read(path):
    return path.read_bytes().decode('latin1')


# --- the consumers read through the reader -----------------------------------
# The query node and the Query window are Swift, split by responsibility into
# DCMTKQueryNode+*.swift and QueryController+*.swift.
sys.path.insert(0, str(root / 'tests'))
from sources import class_text  # noqa: E402
query = class_text('QueryController')
node = class_text('DCMTKQueryNode')


def method(text, signature):
    at = text.find(signature)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening:index + 1]
    return ''


compute = method(query, 'nonisolated func computeStudyArrayInstanceUID(')
if 'HorosLocalQueryReader.studyIndex(of: database)' not in compute:
    failures.append('the study index is not read through the private-queue reader')
if 'independentContext' in compute or 'managedObjectContext' in compute:
    failures.append('the study index still picks a context by thread')
count = method(query, 'nonisolated func localFileCount(forItem item: Any?) -> Int')
series_adapter = (root / 'Horos/Sources/LocalDatabaseStudyReader+Series.swift').read_text(encoding='utf-8')
if 'localSeries.fileCount(ofStudy:' not in count or 'HorosLocalQueryReader.fileCount(ofStudyAt:' not in series_adapter:
    failures.append('the local file count is not read through LocalSeriesReading and the private-queue reader')
for signature in ('func retrieve(_ sender: Any?, onlyIfNotAvailable: Bool, forViewing: Bool, items: [Any]!, showGUI: Bool)',):
    body = method(query, signature)
    if not body:
        failures.append('%s is gone' % signature)
    elif 'independentContext' in body or 'rawNoFiles' in body:
        failures.append('%s still reads objects of a thread-chosen context' % signature)
    elif 'localFileCount(forItem:' not in body:
        failures.append('%s does not decide on the private-queue count' % signature)
# The automatic retrieve decides in IsiXDICOMNetwork on what LocalStudyReading
# reports, which the app reads through the reader.
adapter = (root / 'Horos/Sources/LocalDatabaseStudyReader.swift').read_text(encoding='utf-8')
ports = (root / 'Horos/Sources/QueryWindowAutoQueryPorts.swift').read_text(encoding='utf-8')
if 'HorosLocalQueryReader.studySnapshots(ofStudyInstanceUIDs:' not in adapter:
    failures.append('the automatic retrieve does not count the local files through the private-queue reader')
# The process graph makes the reader, over the active local database.
graph_source = (root / 'Horos/Sources/ProcessGraph.swift').read_text(encoding='utf-8')
if 'localStudyReader(reading: .activeLocal)' not in query or 'LocalDatabaseStudyReader {' not in graph_source:
    failures.append('the automatic query does not read what is here through LocalDatabaseStudyReader')
if 'independentContext' in ports + adapter or 'rawNoFiles' in ports + adapter:
    failures.append('the automatic retrieve still reads objects of a thread-chosen context')
snapshots = method(read(sources['reader']), 'static func studySnapshots(')
if 'database.performPrivateRead' not in snapshots:
    failures.append('the study snapshots are not read on the private-queue context')
if 'independentContext' in query:
    failures.append('QueryController still creates independent contexts')
for signature in ('func wadoRetrieve(study: DCMTKQueryNode?, listing:', 'func refreshRetrieveInventory() -> Bool',
                  'func move(_ dictionary: [AnyHashable: Any]!, retrieveMode: Int32)', 'func localSOPInstanceUIDs(ofStudy'):
    body = method(node, signature)
    if not body:
        failures.append('DCMTKQueryNode %s is gone' % signature)
    elif 'independentContext' in body or 'executeFetchRequest' in body or '.fetch(' in body:
        failures.append('DCMTKQueryNode %s still fetches on a thread-chosen context' % signature)
# The node reads what is here through LocalSeriesReading: the inventory's
# refresh, and the instances an IMAGE level retrieve leaves out.
# Without a copy under another patient, which a corrected study leaves here.
if 'inventory.refreshImported(from: localSeriesOfPatient)' not in method(node, 'func refreshRetrieveInventory() -> Bool') \
        or 'localSeriesOfPatient.sopInstanceUIDs(ofStudyInstanceUID:' not in method(node, 'func localSOPInstanceUIDs(ofStudy') \
        or 'PatientSeriesReader(reader: localSeries, patient: patient)' not in method(node, 'var localSeriesOfPatient: PatientSeriesReader') \
        or 'HorosLocalQueryReader.seriesSnapshots(ofStudyInstanceUID:' not in series_adapter:
    failures.append('DCMTKQueryNode does not read the local instances through LocalSeriesReading and the reader')
if 'database.performPrivateRead' not in method(read(sources['reader']), 'static func seriesSnapshots('):
    failures.append('the series snapshots are not read on the private-queue context')

# The Query window, the history and a link that asks only if needed count what came here alike.
history = (root / 'Horos/Sources/PatientHistoryList.swift').read_text(encoding='utf-8')
switching = (root / 'Horos/Sources/BrowserController+DatabaseSwitching.swift').read_text(encoding='utf-8')
for name, body, counts in (
        ('the completeness of a row', method(query, 'nonisolated func localCompleteness(forItem item: Any?) -> LocalCompleteness?'), 'study.localFileCount.received'),
        ('the history', method(history, 'private static func filesHere(of compared: [Int: DistantStudySummary]'), '?.localFileCount'),
        ('the history on the calling thread', method(history, 'nonisolated static func historyNow(of subject: Any?'), 'filesHere(local[i].localFileCount, of:'),
        ('the study of the history that arrived', method(switching, 'func checkIfLocalStudyHasMoreOrSameNumberOfImages('), 'local.localFileCount.here(reported:')):
    if counts not in body:
        failures.append('%s does not leave out the files made on this computer' % name)
if 'rawNoFiles' in history:
    failures.append('the history still counts the files made on this computer as images that came')

# So do the study list and the pages of the web portal.
study_list = (root / 'Horos/Sources/StudyListContent.swift').read_text(encoding='utf-8')
portal = {name: (root / 'Horos/Sources' / name).read_text(encoding='utf-8')
          for name in ('WebPortalConnection+Data.swift', 'WebPortalUser.swift', 'WebPortalResponse.swift')}
for name, sites in (('WebPortalConnection+Data.swift', 2), ('WebPortalUser.swift', 1), ('WebPortalResponse.swift', 1)):
    if portal[name].count('StudyListItem.hasMoreFiles(') != sites or 'rawNoFiles' in portal[name]:
        failures.append('%s takes the files made on this computer for images that came' % name)


def between(text, start, end):
    """From `start` to the end of the first `end` after it."""
    at = text.find(start)
    stop = text.find(end, at)
    if at < 0 or stop < 0:
        failures.append('%r is not where the test expects it' % start)
        return ''
    return text[at:stop + len(end)]


def declaration(text, signature):
    return signature + method(text, signature + ' {')


list_rules = '\n'.join(declaration(study_list, 'static func ' + signature) for signature in (
    'studyInstanceUID(_ item: Any) -> String?', 'rawFiles(_ item: Any) -> Int32', 'files(_ item: Any) -> Int32',
    'filesHere(_ item: Any, of distant: Any?, count: LocalFileCount? = nil) -> Int32',
    'hasMoreFiles(_ distant: Any?, than item: Any) -> Bool'))
list_merge = between(study_list, '        // Counted together, and only if one is compared.', 'distantFiles: { StudyListItem.files(distant[$0]) })')
album_merge = between(portal['WebPortalUser.swift'], 'for distantStudy in distantStudies! {', 'studiesArray = mutableStudiesArray')
search_merge = between(portal['WebPortalConnection+Data.swift'], 'for distantStudy in distantStudies! {', 'result = mutableStudiesArray')

factory = method(read(sources['managed']), 'func privateQueueContext() -> N2ManagedObjectContext!')
if 'queue: .privateQueue' not in factory:
    failures.append('the private-queue factory does not create a private-queue context')

# --- the real code, run --------------------------------------------------------
sys.path.insert(0, str(Path(__file__).resolve().parent))
import n2_database_harness as harness  # noqa: E402

DRIVER = r'''
import IsiXContracts
import IsiXDatabase
import IsiXPreferences

/// A study as a node lists it: `stands` is whether its last retrieve left nothing to ask for.
@objc(DCMTKStudyQueryNode) final class DCMTKStudyQueryNode: DCMTKQueryNode {
    let uid: String, reported: Int, stands: Bool
    init(_ uid: String, _ reported: Int, stands: Bool = false) { (self.uid, self.reported, self.stands) = (uid, reported, stands) }
    @objc func studyInstanceUID() -> String! { uid }
    @objc func noFiles() -> NSNumber! { NSNumber(value: reported) }
    @objc func rawNoFiles() -> NSNumber! { noFiles() }
    func lastRetrieveStands(reported: Int) -> Bool { stands }
}
extension DicomStudy { func noFiles() -> NSNumber! { rawNoFiles() } }
enum StudyListItem {
LIST_RULES
}
struct Retrieves { func isRetrieving(studyInstanceUID: String?) -> Bool { false } }
struct PreferencesSource {
    static let process = PreferencesSource()
    let preferences = MemoryPreferences([WebPortalPreferences.prefersStudyWithMoreImages.name: true])
}
func webPortalUserSend(_ object: Any, _ selector: Selector) -> AnyObject? { (object as AnyObject).perform(selector)?.takeUnretainedValue() }
func objcSend(_ object: AnyObject?, _ selector: String) -> AnyObject? { object?.perform(NSSelectorFromString(selector))?.takeUnretainedValue() }

func listMerge(_ local: [Any], _ distant: [DCMTKStudyQueryNode], autoretrieve: Bool) -> DistantStudyMerge.ListMerge {
    let preferences = PreferencesSource.process.preferences, retrieves = Retrieves()
LIST_MERGE
    return merge
}
func albumPage(_ local: [Any], _ distant: [DCMTKStudyQueryNode]) -> NSArray {
    let preferences = PreferencesSource.process.preferences, distantStudies: NSArray? = distant as NSArray
    let mutableStudiesArray = NSMutableArray(array: local), studiesArray: NSArray
    ALBUM_MERGE
    return studiesArray
}
func searchPage(_ local: [Any], _ distant: [DCMTKStudyQueryNode]) -> NSArray {
    let distantStudies: NSArray? = distant as NSArray, mutableStudiesArray = NSMutableArray(array: local), result: NSArray
    SEARCH_MERGE
    return result
}
let path = CommandLine.arguments[1]
let database = TestDatabase(path: path)!
let main = database.managedObjectContext!
func insert(_ entity: String) -> NSManagedObject { NSEntityDescription.insertNewObject(forEntityName: entity, into: main) }
let first = insert("Study"); first.setValue("1.2.3", forKey: "studyInstanceUID")
for s in 0..<2 {
    let series = insert("Series"); series.setValue("1.2.3.\(s)", forKey: "seriesDICOMUID"); series.setValue(first, forKey: "study")
    for i in 0..<3 { let image = insert("Image"); image.setValue("1.2.3.\(s).\(i)", forKey: "sopInstanceUID"); image.setValue(series, forKey: "series") }
}
let second = insert("Study")
let gone = insert("Study"); gone.setValue("9.9", forKey: "studyInstanceUID")
emit("saved", database.save() ? "yes" : "no")
let firstID = first.objectID, goneID = gone.objectID
main.delete(gone); _ = database.save()

func run(_ label: String) {
    do {
        let index = try HorosLocalQueryReader.studyIndex(of: database)
        emit(label + ".index.count", "\(index.objectIDs.count)")
        emit(label + ".index.uids", index.studyInstanceUIDs.map { ($0 as? String) ?? "<null>" }.sorted().joined(separator: ","))
        emit(label + ".index.first", index.objectIDs.contains(firstID) ? "yes" : "no")
        emit(label + ".count.study", "\(try HorosLocalQueryReader.fileCount(ofStudy: firstID, seriesInstanceUID: nil, in: database))")
        emit(label + ".count.series", "\(try HorosLocalQueryReader.fileCount(ofStudy: firstID, seriesInstanceUID: "1.2.3.1", in: database))")
        emit(label + ".count.noseries", "\(try HorosLocalQueryReader.fileCount(ofStudy: firstID, seriesInstanceUID: "7", in: database))")
        emit(label + ".count.gone", "\(try HorosLocalQueryReader.fileCount(ofStudy: goneID, seriesInstanceUID: nil, in: database))")
        // What LocalSeriesReading answers, through the app's adapter.
        let series = LocalDatabaseStudyReader { database }
        emit(label + ".sop.study", "\(try series.sopInstanceUIDs(ofStudyInstanceUID: "1.2.3", seriesInstanceUID: nil).sorted())")
        emit(label + ".sop.series", "\(try series.sopInstanceUIDs(ofStudyInstanceUID: "1.2.3", seriesInstanceUID: "1.2.3.0").sorted())")
        emit(label + ".sop.emptyseries", "\(try series.sopInstanceUIDs(ofStudyInstanceUID: "1.2.3", seriesInstanceUID: "").count)")
        emit(label + ".sop.none", "\(try series.sopInstanceUIDs(ofStudyInstanceUID: "4.5", seriesInstanceUID: nil).count)")
        emit(label + ".port.count.study", "\(try series.fileCount(ofStudy: LocalRecordIdentifier(uri: firstID.uriRepresentation()), seriesInstanceUID: nil))")
        emit(label + ".port.count.series", "\(try series.fileCount(ofStudy: LocalRecordIdentifier(uri: firstID.uriRepresentation()), seriesInstanceUID: "1.2.3.1"))")
        emit(label + ".port.count.gone", "\(try series.fileCount(ofStudy: LocalRecordIdentifier(uri: goneID.uriRepresentation()), seriesInstanceUID: nil))")
        // What LocalStudyReading answers: the studies here among those UIDs,
        // with their files and the URI of their object ID.
        let snapshots = try HorosLocalQueryReader.studySnapshots(ofStudyInstanceUIDs: ["1.2.3", "9.9", "4.5", ""], in: database)
        emit(label + ".snapshots", snapshots.map { "\($0.studyInstanceUID)=\($0.fileCount)" }.joined(separator: ","))
        emit(label + ".snapshot.record", snapshots.first?.identifier.uri == firstID.uriRepresentation() ? "yes" : "no")
    } catch {
        emit(label + ".error", "\(error)")
    }
}

run("main")
// The main thread waits here without running its run loop: a read that needed
// the main thread would never finish.
let done = DispatchSemaphore(value: 0)
Thread { run("background"); done.signal() }.start()
emit("background.finished", done.wait(timeout: .now() + 20) == .success ? "yes" : "no")

// The read context is kept, but each read sees what is committed at that time.
let third = insert("Study"); third.setValue("7.7", forKey: "studyInstanceUID"); _ = database.save()
emit("later.index.count", "\((try? HorosLocalQueryReader.studyIndex(of: database).objectIDs.count) ?? -1)")
// Two copies of one study: the one of the patient asked for, whichever came first.
let ids = [("ID1", "JOAO"), ("ID2", "JOANA")].map { id, name -> NSManagedObjectID in
    let copy = insert("Study"); copy.setValue("5.5", forKey: "studyInstanceUID"); copy.setValue(id, forKey: "patientID"); copy.setValue(name, forKey: "name")
    let series = insert("Series"); series.setValue("5.5.1", forKey: "seriesDICOMUID"); series.setValue(copy, forKey: "study")
    let image = insert("Image"); image.setValue("5.5.1." + id, forKey: "sopInstanceUID"); image.setValue(series, forKey: "series")
    _ = database.save()
    return copy.objectID
}
let joana = StudyPatientIdentity(patientID: "ID2", name: "Joana", databaseKey: nil), joao = StudyPatientIdentity(patientID: "ID1", name: "JO\u{C3}O", databaseKey: nil)
do {
    let chosen = try [joana, joao].map { try HorosLocalQueryReader.study(among: ids, of: $0, in: database) }
    emit("copies.chosen", chosen == [ids[1], ids[0]] ? "yes" : "no")
    emit("copies.other", try HorosLocalQueryReader.study(among: [ids[0]], of: joana, in: database) == nil ? "none" : "taken")
    let reader = PatientSeriesReader(reader: LocalDatabaseStudyReader { database }, patient: joana)
    emit("copies.snapshots", try HorosLocalQueryReader.studySnapshots(ofStudyInstanceUIDs: ["5.5"], in: database)
        .map { "\($0.fileCount) \(joana.isAnother(than: $0.patient) ? "another's" : "own")" }.sorted().joined(separator: ","))
    emit("copies.sop", "\(try reader.sopInstanceUIDs(ofStudyInstanceUID: "5.5", seriesInstanceUID: nil))")
} catch { emit("copies.error", "\(error)") }

// Files made on this computer: a ROI does not stand for an image that did not come.
func files(_ uid: String, _ series: [(name: String, made: Bool, paths: [Int32])]) -> NSManagedObject {
    let study = insert("Study"); study.setValue(uid, forKey: "studyInstanceUID")
    for (name, made, paths) in series {
        let one = insert("Series"); one.setValue(uid + "." + name, forKey: "seriesDICOMUID"); one.setValue(study, forKey: "study")
        for path in paths {
            let image = insert("Image"); image.setValue(one, forKey: "series"); image.setValue(NSNumber(value: path), forKey: "pathNumber")
            if made { image.setValue(true, forKey: "generatedByOsiriX") }
        }
    }
    _ = database.save()
    return study
}
let measured = files("8.1", [("1", false, [1, 2]), ("roi", true, [3])]), imported = files("8.2", [("1", true, [4, 5])])
let segmented = files("8.3", [("1", false, [6, 7]), ("seg", true, [8, 8, 8])])
do {
    let reader = LocalDatabaseStudyReader { database }
    func count(_ study: NSManagedObject, _ series: String? = nil) throws -> Int {
        try reader.fileCount(ofStudy: LocalRecordIdentifier(uri: study.objectID.uriRepresentation()), seriesInstanceUID: series)
    }
    emit("made.count", "\(try count(measured)) \(try count(measured, "8.1.roi")) \(try count(imported))")
    emit("made.snapshots", try HorosLocalQueryReader.studySnapshots(ofStudyInstanceUIDs: ["8.1", "8.2"], in: database)
        .map { "\($0.studyInstanceUID)=\($0.fileCount)" }.sorted().joined(separator: ","))
    // On the main context, as the history and the window count; a multi-frame file is one.
    let shown = [measured, imported, segmented].map { ($0 as! DicomStudy).localFileCount }
    emit("made.shown", shown.map { "\($0.files)-\($0.madeHere)" }.joined(separator: ","))
    // Many at once: each has the count it has alone.
    let together = HorosLocalQueryReader.localFileCounts(of: [measured, imported, segmented].map { $0 as! DicomStudy })
    emit("made.together", [measured, imported, segmented].map { together[$0.objectID] } == shown.map(Optional.some) ? "yes" : "no")
    // Against a node: 8.1 has two images and a ROI made here, 8.2 is of pictures imported here.
    let local: [Any] = [imported, measured]
    for (name, node) in [("missing", DCMTKStudyQueryNode("8.1", 3)), ("whole", DCMTKStudyQueryNode("8.1", 2)),
                         ("sent", DCMTKStudyQueryNode("8.1", 3, stands: true)), ("pictures", DCMTKStudyQueryNode("8.2", 2))] {
        let shown = listMerge(local, [node], autoretrieve: false), album = listMerge(local, [node], autoretrieve: true)
        emit("node." + name, "list \(shown.replaced.map(\.row)) album \(album.retrieved) portal "
             + [albumPage(local, [node]), searchPage(local, [node])].map { $0.contains(node) ? "node's" : "own" }.joined(separator: ","))
    }
    // The count of every file, which the list and the portal compared: a ROI for the image that did not come.
    emit("node.missing.everyfile", (measured as! DicomStudy).rawNoFiles().intValue < 3 ? "more" : "whole")
} catch { emit("made.error", "\(error)") }

// A database given a new coordinator (a rebuild does that) reads the new store.
database.managedObjectContext = database.context(atPath: path + "-rebuilt.sql")
emit("rebuilt.index.count", "\((try? HorosLocalQueryReader.studyIndex(of: database).objectIDs.count) ?? -1)")

// No store: an error, not a crash.
let bare = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
let storeless = TestDatabase(path: path + "-none", context: bare)!
do { _ = try HorosLocalQueryReader.studyIndex(of: storeless); emit("storeless", "read") }
catch { emit("storeless", (error as NSError).domain) }

// A Core Data exception inside the read: an error, not a crash.
do {
    _ = try database.performPrivateRead { context in try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "Nope")) }
    emit("exception", "read")
} catch { emit("exception", (error as NSError).domain) }
emit("after.exception", "\((try? HorosLocalQueryReader.studyIndex(of: database).objectIDs.count) ?? -1)")
emit("end", "yes")
'''

for mark, text in (('LIST_RULES', list_rules), ('LIST_MERGE', list_merge), ('ALBUM_MERGE', album_merge), ('SEARCH_MERGE', search_merge)):
    DRIVER = DRIVER.replace(mark, text)

EXPECTED = {
    'saved': 'yes',
    'background.finished': 'yes',
    'storeless': 'HorosPrivateQueueRead',
    'exception': 'HorosObjCExceptionErrorDomain',
    'later.index.count': '3',
    'rebuilt.index.count': '0',
    'after.exception': '0',
    'copies.chosen': 'yes', 'copies.other': 'none', 'copies.snapshots': "1 another's,1 own", 'copies.sop': '["5.5.1.ID2"]',
    'made.count': '2 1 2', 'made.snapshots': '8.1=2,8.2=2', 'made.shown': '3-1,2-2,5-1', 'made.together': 'yes',
    'node.missing': "list [1] album [0] portal node's,node's", 'node.missing.everyfile': 'whole',
    'node.whole': 'list [] album [] portal own,own', 'node.sent': 'list [] album [] portal own,own',
    'node.pictures': 'list [] album [] portal own,own',
    'end': 'yes',
}
for label in ('main', 'background'):
    EXPECTED.update({
        label + '.index.count': '2',
        label + '.index.uids': '1.2.3,<null>',
        label + '.index.first': 'yes',
        label + '.count.study': '6',
        label + '.count.series': '3',
        label + '.count.noseries': '0',
        label + '.count.gone': '0',
        label + '.sop.study': str(['1.2.3.%d.%d' % (s, i) for s in range(2) for i in range(3)]).replace("'", '"'),
        label + '.sop.series': str(['1.2.3.0.%d' % i for i in range(3)]).replace("'", '"'),
        label + '.sop.emptyseries': '6',
        label + '.sop.none': '0',
        label + '.port.count.study': '6',
        label + '.port.count.series': '3',
        label + '.port.count.gone': '0',
        label + '.snapshots': '1.2.3=6',
        label + '.snapshot.record': 'yes',
    })

missing = [name for name, path in sources.items() if not path.exists()]
if missing:
    failures.append('missing sources: %s' % ', '.join(missing))
else:
    binary, work, error = harness.build(DRIVER, ['Horos/Sources/HorosLocalQueryReader.swift',
                                                 'Horos/Sources/LocalDatabaseStudyReader.swift',
                                                 'Horos/Sources/LocalDatabaseStudyReader+Series.swift'])
    try:
        if error:
            failures.append(error)
        else:
            status, results, stdout, stderr = harness.run(binary, [str(work / 'store' / 'Database.sql')])
            if status != 0:
                failures.append('the reads ended the process (status %d), last output %r:\n%s'
                                % (status, stdout.splitlines()[-1:] or '', stderr[-2000:]))
            for key, value in EXPECTED.items():
                if results.get(key) != value:
                    failures.append('%s: expected %r, got %r' % (key, value, results.get(key)))
    finally:
        shutil.rmtree(work, ignore_errors=True)

if failures:
    print('FAIL')
    for failure in failures:
        print(' -', failure)
    sys.exit(1)
print('ok: the study index, file counts and local instances are read on a private queue, from any thread, and through LocalSeriesReading')
