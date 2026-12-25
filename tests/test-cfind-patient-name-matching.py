#!/usr/bin/env python3
"""A C-FIND PatientName of `*` matches every study, as an empty one does.

The listener's STUDY level builds its PatientName condition with the
database's name search, PatientNameMatching.namePredicate, which the browser's
-patientsnamePredicate:soundex: also hands on. That search stripped the `*` around each name
component and then asked for `name CONTAINS[cd] ""`, which never matches in the
SQLite store: `*`, which PS3.4 C.2.2.2.3 makes universal matching, returned no
study, and so did `SMITH^*`. A `*` or `?` inside a component was compared
literally. A name in ideograms follows the one in Latin letters and an "=":
its family name, not at the start of the whole text, was not found either.

PatientNameMatching.swift is compiled as it is, with xcrun swiftc, and its predicates fetched
from a temporary SQLite Core Data store, next to the SCP's own conjunction with
`hasDICOM`. The control fetch `name CONTAINS[cd] ""` must still find nothing in
that store: it is what the old method produced for `*`. The SCP side is read
from IsiXDICOMNetwork's SCPQueryMatching.swift: a predicate with no condition
is dropped, and the `hasDICOM` condition no longer vanishes when it is the only
one.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402

failures = []
plugins = source_text('BrowserController+Plugins')
start = plugins.index('    @objc(patientsnamePredicate:soundex:)')
method = plugins[start:plugins.index('    @objc(federatedSourceCatalog)', start)]
if 'nonisolated func patientsnamePredicate' not in method \
        or 'PatientNameMatching.namePredicate(s, soundex: soundex ? { DicomStudy.soundex($0) } : nil,' not in method:
    failures.append('the browser\'s -patientsnamePredicate:soundex: is not the database\'s name search, from any thread')

code = r'''
import CoreData
func check(_ c: Bool, _ what: String, line: Int = #line) { if !c { print("FAIL: \(what) (line \(line))"); exit(1) } }
func attribute(_ name: String, _ type: NSAttributeType = .stringAttributeType) -> NSAttributeDescription {
    let a = NSAttributeDescription(); a.name = name; a.attributeType = type; a.isOptional = true; return a
}
let study = NSEntityDescription(); study.name = "Study"; study.managedObjectClassName = "NSManagedObject"
study.properties = [attribute("name"), attribute("soundex"), attribute("hasDICOM", .booleanAttributeType)]
let model = NSManagedObjectModel(); model.entities = [study]
let psc = NSPersistentStoreCoordinator(managedObjectModel: model)
check((try? psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                   at: URL(fileURLWithPath: CommandLine.arguments[1]), options: nil)) != nil, "store")
let ctx = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType); ctx.persistentStoreCoordinator = psc
let names = ["QA^Isolation01", "QA^Isolation02", "QA^Isolation03", "SMITH^JOHN", "O'BRIEN^ANNA", "NOT^DICOM",
             "YAMADA^TAROU=山田^太郎=やまだ^たろう", "WANG^XIAODONG=王^小东"]
ctx.performAndWait {
    for n in names {
        let s = NSEntityDescription.insertNewObject(forEntityName: "Study", into: ctx)
        s.setValue(n, forKey: "name"); s.setValue(n != "NOT^DICOM", forKey: "hasDICOM")
    }
    check((try? ctx.save()) != nil, "save")
}
func fetch(_ p: NSPredicate) -> [String] {
    var result: [String] = []
    ctx.performAndWait {
        let r = NSFetchRequest<NSManagedObject>(entityName: "Study"); r.predicate = p
        result = ((try? ctx.fetch(r)) ?? []).compactMap { $0.value(forKey: "name") as? String }.sorted()
    }
    return result
}
let dicom = NSPredicate(format: "hasDICOM == %d", true)
let all = names.filter { $0 != "NOT^DICOM" }.sorted()
// Control: what the old method asked for "*" finds nothing in this store.
check(fetch(NSPredicate(format: "name CONTAINS[cd] %@", "")).isEmpty, "control: CONTAINS \"\" matches nothing")
let cases: [(String, [String])] = [
    ("", all), ("*", all), ("**", all), ("* *", all), ("^", all),
    ("SMITH^*", ["SMITH^JOHN"]), ("smith", ["SMITH^JOHN"]), ("*JOHN", ["SMITH^JOHN"]),
    ("QA^Isolation02", ["QA^Isolation02"]), ("QA*02", ["QA^Isolation02"]),
    ("QA^Isolation0?", ["QA^Isolation01", "QA^Isolation02", "QA^Isolation03"]),
    ("*solation*", ["QA^Isolation01", "QA^Isolation02", "QA^Isolation03"]),
    ("O'BRIEN", ["O'BRIEN^ANNA"]),
    // The name in ideograms or in the phonetic script, from the start of its group.
    ("山田*", ["YAMADA^TAROU=山田^太郎=やまだ^たろう"]), ("山田^太郎", ["YAMADA^TAROU=山田^太郎=やまだ^たろう"]), ("山?*", ["YAMADA^TAROU=山田^太郎=やまだ^たろう"]),
    ("やまだ*", ["YAMADA^TAROU=山田^太郎=やまだ^たろう"]), ("王*", ["WANG^XIAODONG=王^小东"]), ("wang*", ["WANG^XIAODONG=王^小东"]),
    ("太郎", []), ("太郎*", []), ("太?*", []), ("tarou", []), ("*太郎*", ["YAMADA^TAROU=山田^太郎=やまだ^たろう"]),
    // Negative controls: a real value must still narrow the set.
    ("Nobody", []), ("Nobody*", []), ("*Nobody*", []), ("QA^Isolation04", []), ("?MITHX", []), ("JOHN^SMITH", []),
]
for (value, expected) in cases {
    let p = PatientNameMatching.namePredicate(value, soundex: nil)
    let got = fetch(NSCompoundPredicate(andPredicateWithSubpredicates: [p, dicom]))
    check(got == expected, "PatientName '\(value)': \(got), expected \(expected)")
    if value.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ^")).isEmpty {
        check((p as? NSCompoundPredicate)?.subpredicates.isEmpty == true, "'\(value)' carries no condition")
    }
}
// The SCP's conjunction when PatientName is its only key: hasDICOM alone.
check(fetch(dicom) == all, "hasDICOM alone")
print("PASS: universal '', '*', wildcard components, case, negative controls, hasDICOM conjunction")
'''

with tempfile.TemporaryDirectory(prefix='horos-cfind-pn-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(code)
    # The method also matches the letters a diacritic-insensitive comparison does not fold.
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(p / 'main.swift'),
                            str(Path(__file__).resolve().parents[1] / 'Horos/Sources/PatientNameMatching.swift'), '-o', str(p / 'test')],
                           capture_output=True, text=True)
    if built.returncode:
        failures.append('swiftc failed:\n' + built.stderr[-3000:])
    else:
        run = subprocess.run([str(p / 'test'), str(p / 'test.sql')], capture_output=True, text=True)
        print(run.stdout.strip())
        if run.returncode:
            failures.append('driver failed: ' + (run.stdout + run.stderr)[-2000:])

# The listener's matching is IsiXDICOMNetwork's SCPQueryMatching; the app
# gives it the database's name search.
root = Path(__file__).resolve().parents[1]
matching = (root / 'Modules/IsiXDICOMNetwork/Sources/SCPQueryMatching.swift').read_text()
name = matching[matching.index('case .patientName:'):matching.index('case .patientID:')]
if not re.search(r'environment\.patientNamePredicate\(.*?subpredicates\.isEmpty \{ condition = nil \}', name, re.S):
    failures.append('the STUDY level keeps a PatientName predicate with no condition')
environment = source_text('SCPDatabaseSession+Find')
if 'PatientNameMatching.namePredicate(name, soundex: nil)' not in environment:
    failures.append('the listener does not match PatientName with the database\'s name search')
dicom = matching[matching.index('let hasDICOM: NSPredicate?'):matching.index('result.predicate = compound')]
if not re.search(r'compound = compound\.map \{ NSCompoundPredicate\(andPredicateWithSubpredicates: \[\$0, hasDICOM\]\) \} \?\? hasDICOM',
                 dicom):
    failures.append('hasDICOM is still dropped when compoundPredicate is nil')

for failure in failures:
    print('FAIL:', failure)
sys.exit(1 if failures else 0)
