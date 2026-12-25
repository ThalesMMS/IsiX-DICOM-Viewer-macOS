#!/usr/bin/env python3
"""A node's rules leave series out of a retrieve by their description.

RetrievePlan and RetrieveInventory, compiled together:
- a rule is a literal substring of the description, whatever the case and
  accents of either; nothing is read into it (no synonym, no translation); an
  empty description matches no rule; rules are trimmed, without empty ones or
  repeats, read from a list or from text separated by commas or lines;
- a plan with rules leaves out the series a rule matches, keeps those without
  a description, asks for each series on its own, falls back to one request
  for the study when nothing is left out and the order is the node's own,
  knows when everything is left out, and drops their WADO-URI URLs; without
  rules nothing changes; a running retrieve does not take a series it leaves
  out as a priority, so that series is retrieved on its own;
- the inventory records what was left out and why: a second pass does not ask
  for it, it is no failure, the scope counts leave it out, and the summary
  names each series and rule without calling the study complete.

And in the sources: the series listing asks for SeriesDescription; WADO-RS
asks only for the eligible series (or the whole study when that suffices, or
nothing), skips their instances, records the exclusion before the second pass
and tells the operator; WADO-URI drops their URLs and tells the operator; a
series asked for by itself is retrieved and the operator told why; Option
(asking for everything again) ignores the rules; the viewing state settles on
the scope; both editors offer the rules, localized in every catalog.
"""
import subprocess
import sys
import tempfile
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import retrieve_inventory_harness  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


driver = r'''
import Foundation
let directory = CommandLine.arguments[1]
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); exit(1) } }
typealias P = RetrievePlan
// Matching.
check(P.exclusionRule(for: "SCOUT 3-plane", rules: ["scout"]) == "scout", "case")
check(P.exclusionRule(for: "Córonal MPR", rules: ["coronal"]) == "coronal", "accents in the description")
check(P.exclusionRule(for: "Coronal MPR", rules: ["córonal"]) == "córonal", "accents in the rule")
check(P.exclusionRule(for: "Sagital", rules: ["sagittal"]) == nil, "no synonym or translation")
check(P.exclusionRule(for: "Localizer", rules: ["scout"]) == nil, "nothing read into a rule")
check(P.exclusionRule(for: "", rules: ["scout"]) == nil, "an empty description is retrieved")
check(P.exclusionRule(for: "Axial", rules: ["", "  "]) == nil, "empty rules match nothing")
check(P.exclusionRules(forStoredValue: " scout , Localizer\ncoronal,,SCOUT") == ["scout", "Localizer", "coronal"], "text: \(P.exclusionRules(forStoredValue: " scout , Localizer\ncoronal,,SCOUT"))")
check(P.exclusionRules(forStoredValue: ["scout", 3, " "]) == ["scout"] && P.exclusionRules(forStoredValue: nil).isEmpty, "list, nothing")
check(P.text(forExclusionRules: ["scout", "localizer"]) == "scout, localizer", "as the editors show them")
// A plan with rules.
let plan = RetrievePlan(order: .asListed)
check(!plan.controlsSeries, "no rules: one request")
plan.exclude(matching: ["scout"])
check(plan.controlsSeries && plan.hasExclusionRules, "rules: each series on its own")
plan.add(series: "1.1", number: 1, instances: 12, description: "Axial")
plan.add(series: "1.2", number: 2, instances: 3, description: "Scout")
plan.add(series: "1.3", number: 3, instances: 5, description: nil)
check(plan.orderedSeries == ["1.1", "1.3"] && plan.isExcluded(series: "1.2"), "the scout left out, the undescribed kept")
check(plan.excludedSeries == ["1.2": ["Scout", "scout"]], "what and why: \(plan.excludedSeries)")
check(!plan.wholeStudySuffices && !plan.excludesEverything, "not the whole study, not nothing")
func url(_ series: String) -> URL { URL(string: "http://h/wado?requestType=WADO&studyUID=9&seriesUID=\(series)&objectUID=1")! }
check(plan.eligible(urls: [url("1.1"), url("1.2"), url("1.3")]) == [url("1.1"), url("1.3")], "WADO-URI drops the scout")
plan.begin(endpoint: "node", study: "9")
check(!RetrievePlan.prioritize(series: "1.2", study: "9", endpoint: "node"), "a left-out series is retrieved on its own")
check(RetrievePlan.prioritize(series: "1.3", study: "9", endpoint: "node"), "an eligible one goes first")
plan.end(endpoint: "node", study: "9")
let none = RetrievePlan(order: .asListed)
none.exclude(matching: ["scout"])
none.add(series: "2.1", number: 1, instances: 1, description: "Axial")
check(none.wholeStudySuffices, "nothing left out, the node's order: the whole study")
none.markSeriesListed(partial: true)
check(!none.wholeStudySuffices && !none.allowsWholeStudy && none.orderedSeries == ["2.1"],
      "an unlisted series could match the rule, even when none of the listed ones do")
let unrestricted = RetrievePlan(order: .asListed)
unrestricted.add(series: "2.1", number: 1, instances: 1, description: "Axial")
unrestricted.markSeriesListed(partial: true)
check(unrestricted.allowsWholeStudy && unrestricted.wholeStudySuffices, "without exclusion rules a whole study is safe")
let all = RetrievePlan(order: .seriesNumber)
all.exclude(matching: ["scout", "loc"])
all.add(series: "3.1", number: 1, instances: 1, description: "SCOUT")
all.add(series: "3.2", number: 2, instances: 1, description: "Localizer")
check(all.excludesEverything && all.orderedSeries.isEmpty, "everything left out")
check(!RetrievePlan(order: .asListed).excludesEverything, "an empty plan leaves out nothing")
// The inventory.
let m = RetrieveInventory.begin(study: "9", series: "", endpoint: "node", database: directory, instances: [], confirmed: false, reported: 6, seriesReported: [:])
m.updateImportedUIDs([])
for uid in ["a1", "a2"] { m.record(uid: uid, status: 0) }
m.confirm(instances: [["uid": "a1", "series": "1.1"], ["uid": "a2", "series": "1.1"], ["uid": "a3", "series": "1.1"],
                      ["uid": "s1", "series": "1.2"], ["uid": "s2", "series": "1.2"], ["uid": "u1", "series": "1.3"]],
          confirmed: true, reported: 6, seriesReported: [:], discovery: "confirmed")
m.exclude(series: plan.excludedSeries)
check(m.unreceivedSeries == ["1.1": ["a3"], "1.3": ["u1"]], "the second pass skips the scout: \(m.unreceivedSeries)")
m.updateImportedUIDs(["a1", "a2", "a3", "u1"])
check(!m.needsAttention, "a left-out series is no failure")
check(m.scopeExpectedCount == 4 && m.scopeImportedCount == 4 && m.expectedCount == 6, "the scope")
check(!m.isComplete && m.summary.contains("the study is not complete") && m.summary.contains("\"Scout\" (rule \"scout\")"), m.summary)
check(m.excludedSeries == ["1.2": ["Scout", "scout"]], "recorded")
check(!m.isSatisfied && m.isSatisfied(leavingOut: P.stillExcluded(m.excludedSeries, rules: ["localizer", "SCOUT"])),
      "nothing left to ask for while a rule still leaves the scout out")
check(P.stillExcluded(m.excludedSeries, rules: []).isEmpty && !m.isSatisfied(leavingOut: P.stillExcluded(m.excludedSeries, rules: ["localizer"])),
      "the rule has gone: the scout is asked for")
m.exclude(series: [:])
check(m.excludedSeries.isEmpty && m.needsAttention && m.scopeExpectedCount == 6, "an attempt without rules misses the scout")
m.finish()
let e = RetrieveInventory.begin(study: "8", series: "", endpoint: "node", database: directory, instances: [], confirmed: false, reported: 2, seriesReported: [:])
e.updateImportedUIDs([])
e.confirm(instances: [["uid": "x1", "series": "3.1"], ["uid": "x2", "series": "3.2"]], confirmed: true, reported: 2, seriesReported: [:], discovery: "confirmed")
e.exclude(series: all.excludedSeries)
check(e.summary.hasPrefix("Not retrieved: the node's rules leave out every series") && e.scopeExpectedCount == 0 && !e.needsAttention, e.summary)
e.finish()
print("PASS: matching, rules, plan exclusion, whole study or nothing, URLs, explicit series, inventory scope and summary")
'''

with tempfile.TemporaryDirectory(prefix='horos-series-exclusion-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(driver)
    (p / 'db').mkdir()
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(root / 'Horos/Sources/RetrievePlan.swift'),
                    *retrieve_inventory_harness.swiftc_arguments(p / 'harness'), str(p / 'main.swift'), '-o', str(p / 'test')],
                   check=True, timeout=300)
    run = subprocess.run([str(p / 'test'), str(p / 'db')], capture_output=True, text=True, timeout=60)
    print((run.stdout + run.stderr).strip())
    check(run.returncode == 0, 'the exclusion check failed')

# The query node is Swift, split by responsibility into DCMTKQueryNode+*.swift;
# its query identifiers come from IsiXDICOMNetwork.
sys.path.insert(0, str(root / 'tests'))
from sources import class_text  # noqa: E402
node = class_text('DCMTKQueryNode')


def block(name):
    start = node.index(name)
    return node[start:node.index('\n    }\n', start)]


hierarchy = block('func queryImagesHierarchically(forStudy studyInstanceUID: String?) -> Bool')
identifiers = (root / 'Modules/IsiXDICOMNetwork/Sources/QueryIdentifier.swift').read_text()
listing = identifiers[identifiers.index('public static func seriesListing('):]
listing = listing[:listing.index('return identifier')]
check('QueryIdentifiers.seriesListing(study: studyInstanceUID)' in hierarchy and '.seriesDescription' in listing and
      'description: seriesDescriptionsStorage?[uid] as? String)' in hierarchy, 'the series listing gives the plan each description')
retrieve = block('func retrieveDICOMweb() -> Bool')
check('if !noSmartMode { plan?.exclude(matching: node?.excludedSeries ?? []) }' in retrieve, 'Option ignores the rules')
check('if plan.wholeStudySuffices || (ordered.isEmpty && !plan.excludesEverything) {\n                    session.enqueue(base)' in retrieve,
      'the whole study only when nothing is left out; nothing when everything is')
check('!(plan?.isExcluded(series: seriesUID) ?? false)' in retrieve, 'no instance of a left-out series')
check(retrieve.index('inventory.exclude(series: excluded)') < retrieve.index('inventory.unreceivedSeries'),
      'the exclusion is recorded before the second pass')
check('if !succeeded && !whole && plan?.allowsWholeStudy != false {\n                session.enqueue(base)' in retrieve,
      'a failed listing does not bring back what the rules leave out')
check('noteExcludedSeries(excluded, everything: plan?.excludesEverything ?? false)' in retrieve and
      'noteExplicitRetrieveOfSeriesExcluded(byRule: rule)' in retrieve, 'the operator is told')
check('inventory.scopeExpectedCount' in retrieve, 'what was asked for, not what was left out')
wado = block('func wadoRetrieve(study: DCMTKQueryNode?, listing: [String: String]?)')
check(wado.count('plan.eligible(urls: plan.order(urls: urlToDownload))') == 2, 'WADO-URI drops left-out URLs')
check('noSmartMode ? [] : RetrievePlan.exclusionRules(forStoredValue:' in wado and
      'if plan.excludesEverything {' in wado and wado.count('noteExcludedSeries(') == 3, 'WADO-URI rules, nothing to ask, told')
query = (root / 'Horos/Sources/QueryController+Retrieve.swift').read_text(encoding='utf-8')
check('expected = inventory.scopeExpectedCount\n' in query and 'localCount = inventory.scopeImportedCount' in query, 'the viewing state settles on the scope')
# The automatic query and a retrieve of what is missing do not ask again for a
# study that lacks only what the rules leave out; the Local column does not call it complete.
ports = (root / 'Horos/Sources/QueryWindowAutoQueryPorts.swift').read_text(encoding='utf-8')
column = (root / 'Horos/Sources/QueryController+Results.swift').read_text(encoding='utf-8')
rules = block('private var seriesExclusionRules: [String]')
check('isSatisfied: node.leavesNothingToAsk(inventory))' in ports and 'node?.leavesNothingToAsk(inventory) != true || listingShort' in query
      and 'value.completeButExpectedAbsences = (current && inventory.isSatisfied) || judged' in column,
      'a study that lacks only series its rules leave out is asked for on every cycle, or called complete')
check('DICOMwebSources.node(forServer: parameters)?.excludedSeries' in rules and 'parameters[RetrievePlan.wadoExclusionKey]' in rules
      and 'DICOMRetrieveMode.wado.rawValue' in rules, 'the rules are not those the retrieve would follow now')
editor = (root / 'Horos/Sources/DICOMwebNodeEditor.swift').read_text()
check('node.excludedSeries = RetrievePlan.exclusionRules(forStoredValue: text)' in editor, 'the DICOMweb table edits the rules')
pane = (root / 'Preference Panes/OSILocationsPreferencePane/OSILocationsPreferencePanePref.swift').read_text()
check('field.bind(.value, to: self, withKeyPath: "WADOExcludeSeries"' in pane and 'forKey: RetrievePlan.wadoExclusionKey as NSString' in pane,
      'the WADO sheet edits and saves the rules')
# The stored form is the module's record.
dicomweb_node = (root / 'Horos/Sources/DICOMwebNode.swift').read_text() + (root / 'Modules/IsiXDICOMNetwork/Sources/DICOMwebNodeRecord.swift').read_text()
check('node[Key.excludeSeries] = excludedSeries.isEmpty ? nil' in dicomweb_node and 'public var excludedSeries: [String] = []' in dicomweb_node,
      'a DICOMweb node keeps its rules, none by default')
keys = ['Exclude Series', 'Exclude Series:', 'e.g. scout, localizer', 'Nothing Retrieved', 'Series Left Out', 'Series Retrieved Despite a Rule']
for catalog in sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    data = catalog.read_bytes()
    text = data.decode('utf-16') if data[:2] in (b'\xff\xfe', b'\xfe\xff') else data.decode('utf-8')
    missing = [key for key in keys if f'"{key}" =' not in text]
    check(not missing and 'Series whose description contains one of these words or phrases' in text, f'{catalog.parent.name}: {missing}')

for failure in failures:
    print('FAIL:', failure)
sys.exit(1 if failures else 0)
