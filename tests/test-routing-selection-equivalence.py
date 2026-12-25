#!/usr/bin/env python3
"""The autorouting queues and sends the same files to the same nodes as before.

DicomDatabase+Routing.swift applied the rules itself: it filtered the imported
images with each rule's smart-album filter, its filter type and "images only",
added the earlier studies of the patient, left out the studies the destination
already had (its C-FIND test), queued the images by object ID merged with those
already queued for the rule, and every ten seconds sent the queue one patient
at a time, queueing a failed batch again while the rule allowed. The rules are
now typed values (RoutingRule), the choice and the queue are IsiXDICOMNetwork's
(RoutingSelection, RoutingQueue), and the app hands them values read from the
database (DatabaseRoutingCatalog) and sends through the send queue
(DatabaseRoutingDelivery).

The same driver is compiled with DicomDatabase+Routing.swift, RoutingSchedule,
RoutingDestination and PreviousRoutingStudies of the revision before that
change, and with this tree's routing, over the doubles of routing_harness.py,
and every case must record the same lines: what is queued for each rule (its
destination name, its tries left and its files), each association (calling and
called AE titles, host, port, transfer syntax, compression, its files and the
TLS settings it reads), in order for each destination, which no longer waits
for the others, and each C-FIND of a destination.

- modality: two rules by modality, to two nodes, given as the menu gives one;
- preferences: the rules of the preferences, as the pane writes them (numbers
  as text, no "activated" or "version" key), deactivated by a Boolean and by
  text, filter types 1 and 2, a filter hidden by an earlier version, images
  only, and a TLS node with its syntax as text and its port as a number;
- dedupe: a rule applied twice and the images a plugin queues for it, merged
  without the images already queued, and another rule apart;
- unresolved: a rule to two nodes of one name, to a deactivated node, to no
  node, without a destination, and to a node without an "Activated" key;
- priors: earlier studies of the patient by modality and by description, with
  images only, recorded so that they are not queued twice;
- cfind: the destination already has a study, not all of another, two answers
  for a third; a node asked is the first with "Activated" set;
- bad-filter: a filter that cannot be read and one that cannot be evaluated
  queue nothing, and the other rule still does;
- scheduled: a delay of 0 hours and an open time window are applied by
  themselves after the run loop turns. A window that cannot be read was applied
  at once, and now queues nothing: the one deliberate difference;
- failure: a batch that fails is queued again with one try fewer, reported
  once, and dropped when its tries are spent; the next patient is sent. The
  next try now waits for the 30 seconds the rule promises;
- missing-gone: a file not on disk and an image deleted after queueing are not
  sent, and a patient without an ID is a batch per image.

Five cases are of this tree only. The Routing pane asks why a filter cannot be a
rule's before it stores it:
- filter-problem: one that cannot be read and one that asks for a field no image
  has, though another comparison decides before it, have a reason, without the
  address of the image it was tried on. An attribute that image does not have,
  a filter that matches nothing and an empty one have none, nor has an unknown
  field without an image to try it on.
A filter by a DICOM attribute read from the file ended the whole rule when one
image of the import did not have it:
- attribute: only the images that match are queued, by the attribute, by it or
  another condition, and by its negation, which an image without it does not
  match. A name that is no attribute still ends its rule, and only that one.

The former routing applied a rule with a schedule on the main thread, to the
database active at that time:
- scheduled-thread: neither the images nor the destination are asked for on the
  main thread, whose modal window would stop the application at each study;
- scheduled-other-database: the rule is applied to the images of the database
  they came to while another one is active;
- scheduled-later: a rule whose time has not come leaves the images in the
  folder of their database, and queues nothing.

Exits 2 when the history does not reach the revision before the routing moved.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import itertools
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import history_reference  # noqa: E402
import routing_harness as harness  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
ROUTING = 'Horos/Sources/DicomDatabase+Routing.swift'
MARK = 'private func __applyRoutingRules('
OLD_HELPERS = ('Horos/Sources/RoutingSchedule.swift', 'Horos/Sources/RoutingDestination.swift',
               'Horos/Sources/PreviousRoutingStudies.swift')
reference = ('HEAD' if MARK in history_reference.show('HEAD', ROUTING).decode('utf-8')
             else history_reference.before_text_removed(ROUTING, MARK))
if reference is None:
    print('skipped: the history does not reach the revision before the routing moved to IsiXDICOMNetwork')
    sys.exit(2)
if MARK in (ROOT / ROUTING).read_text(encoding='utf-8'):
    print('skipped: this tree still applies the rules in DicomDatabase+Routing.swift')
    sys.exit(2)

old_sources = {Path(path).name: history_reference.show(reference, path).decode('utf-8')
               for path in (ROUTING, *OLD_HELPERS)}
new_sources = {Path(path).name: (ROOT / path).read_text(encoding='utf-8')
               for path in (ROUTING, 'Horos/Sources/DatabaseRouting.swift', 'Horos/Sources/DatabaseRoutingCatalog.swift',
                            'Horos/Sources/DatabaseRoutingDelivery.swift')}

DRIVER = harness.DRIVER_PRELUDE + r'''
/// The contrast agent of the files that have one: the others raise, as Core
/// Data does for the application's images.
nonisolated(unsafe) var contrast: [String: String] = [:]
extension DicomImage {
    override func value(forUndefinedKey key: String) -> Any? {
        guard key == "ContrastBolusAgent", let agent = contrast[(pathString as NSString).lastPathComponent] else {
            return super.value(forUndefinedKey: key)
        }
        return agent
    }
}

UserDefaults.standard.register(defaults: [
    "SERVERS": servers,
    "ShowErrorMessagesForAutorouting": false,
    "MaximumSendGlobalControllerConcurrentThreads": 4,
])
database.initRouting()

func rule(_ name: String, _ server: String?, _ filter: String = "", _ extra: [String: Any] = [:]) -> [String: Any] {
    var entry: [String: Any] = ["name": name, "activated": true, "filter": filter, "filterType": 0, "version": 1,
                                "failureRetry": 0, "scheduleType": 0]
    entry["server"] = server
    for (key, value) in extra { entry[key] = value }
    return entry
}

let ct = study("P1", "1.2.1", "CT", "CHEST CT", days: 0,
               files: [("p1-ct-1", image: true, generated: false, imported: false),
                       ("p1-ct-2", image: true, generated: false, imported: false),
                       ("p1-ct-sr", image: false, generated: false, imported: false)])
let mr = study("P2", "1.2.2", "MR", "BRAIN MR", days: 0,
               files: [("p2-mr-1", image: true, generated: false, imported: false),
                       ("p2-mr-gen", image: true, generated: true, imported: false),
                       ("p2-mr-imp", image: true, generated: false, imported: true)])
let us = study(nil, "1.2.3", "US", "ABDOMEN", days: 0, files: plain("nopid-us-1", "nopid-us-2"))
let imported = ct + mr + us

switch CommandLine.arguments[1] {
case "modality":
    apply([rule("ct", "PACS", "series.study.modality == \"CT\""), rule("mr", "ARCHIVE", "series.study.modality == \"MR\"")],
          imported)
case "preferences":
    UserDefaults.standard.register(defaults: [RoutingRuleKey: [
        ["name": "new route", "description": "", "filter": "(series.study.modality contains[c] \"CT\")", "server": "PACS",
         "failureRetry": "20", "filterType": "0", "imagesOnly": false, "scheduleType": "0", "delayTime": "2",
         "fromTime": "21:00", "toTime": "06:00"],
        rule("off", "PACS", "", ["activated": false]),
        rule("offText", "PACS", "", ["activated": "0"]),
        rule("generated", "ARCHIVE", "", ["filterType": NSNumber(value: Int32(1))]),
        rule("imported", "PACS", "series.study.modality == \"MR\"", ["filterType": "2", "imagesOnly": NSNumber(value: Int32(1))]),
        rule("old", "ARCHIVE", "series.study.modality == \"XX\"", ["filterType": 2, "version": 0]),
        rule("secure", "SECURE", "", ["imagesOnly": true]),
    ]])
    apply(nil, imported)
case "dedupe":
    let all = rule("all", "PACS", "", ["failureRetry": "3"])
    apply([all], Array(imported.prefix(4)))
    apply([all], imported)
    queueForRule([ct[0], mr[0]], all)
    queueForRule([ct[0]], rule("other", "ARCHIVE"))
case "unresolved":
    apply([rule("twin", "TWIN"), rule("off", "OFF"), rule("gone", "MISSING"), rule("nowhere", nil),
           rule("nokey", "NOKEY", "series.study.modality == \"CT\"")], imported)
case "priors":
    study("P1", "1.1.1", "CT", "CHEST CT", days: 30, files: plain("p1-prior-ct-1", "p1-prior-ct-2"))
    study("P1", "1.1.2", "CT", "CHEST", days: 60, files: plain("p1-prior-ct2-1"))
    study("P1", "1.1.3", "MR", "KNEE", days: 10,
          files: [("p1-prior-mr-1", image: true, generated: false, imported: false),
                  ("p1-prior-mr-sr", image: false, generated: false, imported: false)])
    study("P1", "1.1.4", "CT", "CHEST CT", days: -5, files: plain("p1-later-ct-1"))
    study("P9", "1.1.5", "CT", "CHEST CT", days: 20, files: plain("p9-other-ct-1"), patientUID: "P1x")
    apply([rule("byModality", "PACS", "", ["previousStudies": 2, "previousModality": true]),
           rule("byDescription", "ARCHIVE", "", ["previousStudies": "1", "previousDescription": true, "imagesOnly": true]),
           rule("any", "SECURE", "", ["previousStudies": 5])], ct)
    // Recorded: the same earlier studies are not queued again for the same node.
    apply([rule("byModality", "PACS", "", ["previousStudies": 2, "previousModality": true])], ct)
case "cfind":
    remoteCounts = ["1.2.1": [3], "1.2.2": [1], "1.2.3": [5, 2]]
    apply([rule("asks", "ARCHIVE", "", ["cfindTest": true]), rule("nothing", "PACS", "", ["cfindTest": NSNumber(value: true)]),
           rule("nokey", "NOKEY", "", ["cfindTest": "1"])], imported)
case "bad-filter":
    apply([rule("unreadable", "PACS", "modality == "), rule("unknownKey", "PACS", "series.study.nonexistent == 1"),
           rule("good", "ARCHIVE", "series.study.modality == \"US\"")], imported)
case "scheduled":
    UserDefaults.standard.register(defaults: [RoutingRuleKey: [
        rule("later", "PACS", "series.study.modality == \"CT\"", ["scheduleType": 1, "delayTime": "0"]),
        rule("window", "ARCHIVE", "series.study.modality == \"MR\"", ["scheduleType": "2", "fromTime": "00:00", "toTime": "23:59"]),
        rule("unreadable", "PACS", "series.study.modality == \"US\"", ["scheduleType": 2, "fromTime": "soon", "toTime": "later"]),
        rule("now", "SECURE", "series.study.modality == \"CT\""),
    ]])
    apply(nil, imported)
    spin(1)
#if ROUTING_ACTOR
case "filter-problem":
    for filter in ["", "series.study.modality == \"NONE\"", "series.study.ContrastBolusAgent == \"Yes\" OR series.study.modality == \"CT\"",
                   "(series.study.modality contains[c] CT\")", "series.study.modality != \"NONE\" OR (series.study.modalty == \"CT\")"] {
        record(DatabaseRoutingCatalog.problem(ofFilter: filter, in: DicomDatabase.shared) ?? "none")
    }
    record(DatabaseRoutingCatalog.problem(ofFilter: "series.study.modalty == 1", in: DicomDatabase(folder: folder)) ?? "none")
case "attribute":
    contrast = ["p1-ct-2.dcm": "IODINE", "p2-mr-1.dcm": "GADOLINIUM"]
    apply([rule("agent", "PACS", "ContrastBolusAgent == \"IODINE\""),
           rule("either", "ARCHIVE", "ContrastBolusAgent == \"IODINE\" OR series.study.modality == \"MR\""),
           rule("both", "PACS", "ContrastBolusAgent != \"NONE\" AND series.study.modality == \"MR\""),
           rule("not", "ARCHIVE", "NOT (ContrastBolusAgent == \"IODINE\")"),
           rule("noAttribute", "PACS", "ContrastBolusAgent == \"IODINE\" OR ContrastBolusAgnt == \"IODINE\"")], imported)
    // What is queued is the choice: nothing is left to send.
    for image in imported { try! FileManager.default.removeItem(atPath: image.completePath()) }
case "scheduled-thread":
    remoteCounts = ["1.2.1": [3]]
    apply([rule("asks", "ARCHIVE", "", ["cfindTest": true, "scheduleType": 1, "delayTime": 0])], ct + mr)
    spin(1)
    record("on the main thread: \(DicomDatabase.readsOnMain) reads, \(queriesOnMain) queries")
case "scheduled-other-database":
    let active = folder + "/other"
    try! FileManager.default.createDirectory(atPath: active, withIntermediateDirectories: true)
    DicomDatabase.other = DicomDatabase(folder: active)
    apply([rule("later", "PACS", "", ["scheduleType": 1, "delayTime": 0])], ct)
    spin(1)
case "scheduled-later":
    apply([rule("later", "PACS", "", ["scheduleType": 1, "delayTime": 1])], ct)
    spin(1)
    record("kept: \(FileManager.default.fileExists(atPath: folder + "/PendingRouting.plist"))")
#endif
case "failure":
    let failing = study("P4", "1.2.4", "CT", "FAIL", days: 0, files: plain("p4-fail-1", "p4-fail-2"))
    apply([rule("retried", "PACS", "", ["failureRetry": "1"])], ct + failing)
case "missing-gone":
    let missing = study("P5", "1.2.5", "CR", "HAND", days: 0, files: plain("p5-missing-1", "p5-ok-1"))
    apply([rule("all", "ARCHIVE")], imported + missing)
    recordQueue()
    deleteImage(ct[1])
default:
    print("unknown case")
    exit(1)
}

recordQueue()
drain()
recordQueue()
if CommandLine.arguments[1] == "failure" {
#if ROUTING_ACTOR
    // The next try is 30 seconds after the failure; the former queue made it with the next drain.
    spin(30.5)
#endif
    drain()
    recordQueue()
}
''' + harness.DRIVER_END

CASES = ('modality', 'preferences', 'dedupe', 'unresolved', 'priors', 'cfind', 'bad-filter', 'scheduled', 'failure',
         'missing-gone')

CT = 'p1-ct-1.dcm,p1-ct-2.dcm,p1-ct-sr.dcm'
MR = 'p2-mr-1.dcm,p2-mr-gen.dcm,p2-mr-imp.dcm'
# The cases of this tree only, and what they record.
OWN = {
    'filter-problem': ['none', 'none', 'none', 'Unable to parse the format string "(series.study.modality contains[c] CT")"',
                       '[<DicomStudy> valueForUndefinedKey:]: the entity Study is not key value coding-compliant for the key "modalty".', 'none'],
    'attribute': ['queue agent -> PACS retry 0 | p1-ct-2.dcm', f'queue either -> ARCHIVE retry 0 | p1-ct-2.dcm,{MR}',
                  'queue both -> PACS retry 0 | p2-mr-1.dcm', 'queue not -> ARCHIVE retry 0 | p2-mr-1.dcm'],
    'scheduled-thread': ['on the main thread: 0 reads, 0 queries', f'queue asks -> ARCHIVE retry 0 | {MR}',
                         f'store HARNESS -> ARCH@127.0.0.1:104 syntax 5 compression 1.0 | {MR} | tls - -',
                         'cfind 1.2.1 @ ARCH', 'cfind 1.2.2 @ ARCH'],
    'scheduled-other-database': [f'queue later -> PACS retry 0 | {CT}',
                                 f'store HARNESS -> PACS@127.0.0.1:11112 syntax 0 compression 1.0 | {CT} | tls - -'],
    'scheduled-later': ['kept: true'],
}


def comparable(lines):
    """The records in order; the C-FIND lines as a set, asked in any order, and
    the associations of a drain by destination, in their order for each one."""
    records = []
    for sends, group in itertools.groupby((line for line in lines if not line.startswith('cfind ')),
                                          key=lambda line: line.startswith('store ')):
        records += sorted(group, key=lambda line: line.split(' syntax ')[0]) if sends else group
    return records + sorted(line for line in lines if line.startswith('cfind '))


failures = []
with tempfile.TemporaryDirectory(prefix='horos-routing-equivalence-') as directory:
    folder = Path(directory)
    builds = {}
    for side, sources, actor in (('old', old_sources, False), ('new', new_sources, True)):
        driver = DRIVER.replace('RoutingRuleKey', '"AUTOROUTINGDICTIONARY"')
        try:
            builds[side] = harness.build(folder, sources, driver, f'routing-{side}', actor)
        except subprocess.CalledProcessError as error:
            output = error.stderr.decode(errors='replace') if isinstance(error.stderr, bytes) else str(error.stderr)
            print(f'FAIL: the {side} routing does not build with the driver:\n' + output[-4000:])
            sys.exit(1)
    for case in CASES:
        outputs = {}
        for side in builds:
            data = folder / f'data-{side}-{case}'
            data.mkdir()
            result = harness.run(builds[side], case, data)
            lines = result.stdout.strip().splitlines()
            if result.returncode != 0 or not lines or lines[0] != 'finished':
                failures.append(f'{case}: the {side} routing did not finish (exit {result.returncode}): '
                                f'{(result.stdout + result.stderr)[-1200:]}')
            outputs[side] = comparable(lines[1:])
        if any(failure.startswith(case + ':') for failure in failures):
            continue
        if case == 'scheduled':
            # The rule with the unreadable window is the only one of the ultrasound study.
            unreadable = [line for line in outputs['old'] if 'nopid-us-' in line]
            if len(unreadable) != 3:
                failures.append(f'{case}: the former routing sent something else for the unreadable window: {unreadable}')
            outputs['old'] = [line for line in outputs['old'] if line not in unreadable]
        if outputs['old'] != outputs['new']:
            failures.append(f'{case}: the routing differs\n  before: {outputs["old"]}\n  now:    {outputs["new"]}')
        elif not outputs['new']:
            failures.append(f'{case}: nothing was recorded')
        else:
            print(f'ok: {case} ({len(outputs["new"])} records)')
            if '--verbose' in sys.argv:
                print('\n'.join('    ' + line for line in outputs['new']))

    for case, expected in OWN.items():
        data = folder / f'data-new-{case}'
        data.mkdir()
        result = harness.run(builds['new'], case, data)
        lines = result.stdout.strip().splitlines()
        if result.returncode != 0 or lines[:1] != ['finished'] or comparable(lines[1:]) != expected:
            failures.append(f'{case}: expected {expected}\n  now: {(result.stdout + result.stderr)[-1500:]}')
        else:
            print(f'ok: {case}')

if failures:
    for failure in failures:
        print('FAIL:', failure)
    sys.exit(1)
print(f'PASS: {len(CASES)} cases queue the same files for the same rules and destinations, with the same tries, '
      'and send the same batches to the same nodes with the same syntax, compression and TLS, '
      f'as {reference[:9]} did')
