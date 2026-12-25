#!/usr/bin/env python3
"""A file an import cannot read is named, and a damaged disc does not hang.

`-[DicomDatabase addFilesAtPaths:…]` builds a dictionary for every path it is
given and drops the ones it cannot. The drop was silent unless the file was
already inside the database folder:

    if (curFile) { ... if (curDict) { add } else { /* only if in dataDirPath */ } }

Measured on a disc with six good CT instances and five broken ones - a truncated
file, an empty one, a text file wearing a .dcm name, a DICOM whose transfer
syntax does not exist, and a link to nothing:

    HOROSCD: 16 file(s) on the medium, 6 named by the index, 1 more found by
             reading it, 7 instance(s) to take
    not able to load the image : /Volumes/HOROSCD/BROKEN/truncated.dcm
    studies 1  series 3  images 7

The import did not hang - it took 241 ms - and said nothing at all about the four
files it refused. The truncated one parsed far enough to be indexed and failed
later, when its thumbnail was wanted.

Four of the five never reached `addFilesAtPaths:` at all: the scan filters with
`[DicomFile isDICOMFile:]` first, so that is where a damaged medium loses its
files. Both places record now, and `HorosImportRefusals` looks at each refused
file and says why.

The application does not stop either. An AppleEvent is delivered to the main run
loop, so a reply to one is proof the main thread ran - an XML-RPC call is not,
because `N2XMLRPCConnection` answers on the connection's own thread. Asked every
200 ms through an import of 1200 instances, the main thread answered 221 times
with a worst reply of 73 ms, and 219 times at 81 ms with the disc pulled out one
second in. The other half of
the issue is that a slow medium stays cancellable, which is checked in source
here: every loop that touches a file on the medium asks whether the thread was
cancelled, and moves the progress the panel shows.

The log is not the user: the damaged files are counted and named in the question
about the disc, or in the alert at the end of a copy nobody was asked about, and
the viewer, the leaflets and the DICOMDIR of a disc are not among them. The dialog
is compiled as it is and opened from the nib of each language, never shown: the
names must fit in it, above its buttons.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []
refusals = root / 'Horos/Sources/ImportRefusals.swift'
# DicomDatabase is Swift: -addFilesAtPaths:... is DicomFileIndexer.swift.
database = (root / 'Horos/Sources/DicomFileIndexer.swift').read_text()
scan = (root / 'Horos/Sources/MediaVolumeScan.swift').read_text(encoding='utf-8')

DRIVER = '''
import Foundation

func emit(_ key: String, _ value: String) { print("\\(key)\\t\\(value)") }

let directory = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("horos-refusals-\\(getpid())")
try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }

func write(_ name: String, _ bytes: [UInt8]) -> String {
    let url = directory.appendingPathComponent(name)
    try! Data(bytes).write(to: url)
    return url.path
}

let empty = write("empty.dcm", [])
var dicom = [UInt8](repeating: 0, count: 128)
dicom.append(contentsOf: Array("DICM".utf8))
dicom.append(contentsOf: Array("rubbish".utf8))
let unparseable = write("unknown-syntax.dcm", dicom)
let text = write("notes.dcm", Array("This is not a DICOM file.\\n".utf8))
let link = directory.appendingPathComponent("dangling.dcm")
try! FileManager.default.createSymbolicLink(at: link, withDestinationURL:
    directory.appendingPathComponent("nowhere.dcm"))
let gone = directory.appendingPathComponent("never-existed.dcm").path

emit("empty", ImportRefusals.reason(for: empty))
emit("unparseable", ImportRefusals.reason(for: unparseable))
emit("text", ImportRefusals.reason(for: text))
emit("link", ImportRefusals.reason(for: link.path))
emit("gone", ImportRefusals.reason(for: gone))

// Nothing refused says nothing.
emit("quiet", ImportRefusals(considered: 11).summary)

let some = ImportRefusals(considered: 11)
some.refuse(empty)
some.refuse(text)
some.refuse(link.path)
emit("count", String(some.count))
emit("some", some.summary)

// More than the report will name: the names stop and the kinds are counted.
let many = ImportRefusals(considered: 40)
for _ in 0..<7 { many.refuse(empty) }
for _ in 0..<5 { many.refuse(text) }
emit("many", many.summary)

// What the user is told of a medium: the images that are damaged, and neither the
// programs and texts that come with them nor its index.
let dataSet = [UInt8](repeating: 0, count: 128) + Array("DICM".utf8) + Array("cut".utf8)
let medium = ImportRefusals(considered: 0)
for path in [write("IM000001", dataSet), write("IM000002", []), write("1.2.840.7", []), write("DICOMDIR", dataSet), write("DICOMDIR.BAK", []),
             write("README", Array("Read me".utf8)), write("LEIAME.PDF", Array("%PDF".utf8)), write("AUTORUN.INF", Array("[autorun]".utf8)),
             write("viewer.dll", [UInt8](repeating: 7, count: 400)), write("lock", []), write("setup.1st", [])] { medium.refuse(path) }
try! FileManager.default.createSymbolicLink(atPath: directory.path + "/libviewer.so", withDestinationPath: "nowhere")
medium.refuse(directory.path + "/libviewer.so")
let unreadable = write("IM000003", dataSet)
try! FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable)
medium.refuse(unreadable)
emit("damaged", medium.damagedFiles.map { ($0 as NSString).lastPathComponent }.joined(separator: " "))

// One file considered, one refused.
let single = ImportRefusals(considered: 1)
single.refuse(empty)
emit("single", single.summary)
'''

# Exercise the scan's decision with an ordinary index, a multi-frame entry
# that the scan must reopen, and an index that could not be read. A second
# index, a loose image and a broken link must still reach the normal filters.
mark = re.search(r'if [^\n]*index\.[^\n]+\{\s*indexedPaths\.add\(dicomdirPath\)\s*\}', scan)
if not mark or 'if indexedPaths.contains(path) { continue }' not in scan:
    failures.append('a readable DICOMDIR can be reported as an unreadable image')
else:
    DRIVER += '''
func remaining(_ index: (entries: [Any], pathsToScanAnyway: [Any])) -> [String] {
    let dicomdirPath = directory.appendingPathComponent("DICOMDIR").path
    let backup = directory.appendingPathComponent("extra/DICOMDIR").path
    let indexedPaths = NSMutableSet()
    ''' + mark.group() + '''
    return [dicomdirPath, backup, text, link.path].filter { !indexedPaths.contains($0) }
}
let complete = remaining(([], []))
precondition(complete.count == 4)
precondition(remaining((["record"], [])) == Array(complete.dropFirst()))
precondition(remaining(([], [text])) == Array(complete.dropFirst()))
'''

results = {}
if not refusals.exists():
    failures.append('nothing says which files an import could not read')
else:
    swiftc = subprocess.run(['xcrun', '--sdk', 'macosx', '-f', 'swiftc'], capture_output=True, text=True)
    if swiftc.returncode != 0:
        failures.append('no swiftc here: %s' % (swiftc.stderr or '').strip())
    else:
        with tempfile.TemporaryDirectory(prefix='horos-refusals-') as directory:
            (Path(directory) / 'main.swift').write_text(DRIVER)
            binary = Path(directory) / 'refusals'
            built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary),
                                    str(refusals), str(Path(directory) / 'main.swift')],
                                   capture_output=True, text=True)
            if built.returncode != 0:
                failures.append('the refusal report does not compile:\n%s' % built.stderr[-1500:])
            else:
                run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=120)
                if run.returncode != 0:
                    failures.append('the driver failed: %s' % run.stderr[-800:])
                for line in run.stdout.splitlines():
                    key, _, value = line.partition('\t')
                    results[key] = value

if results:
    expected = {
        'empty': 'is empty',
        'unparseable': 'is DICOM the parser could not read',
        'text': 'was not recognised as DICOM',
        'link': 'is a link to nothing',
        'gone': 'is no longer there',
        'quiet': '',
        'count': '3',
        'some': '3 of 11 files could not be indexed: empty.dcm is empty, '
                'notes.dcm was not recognised as DICOM, dangling.dcm is a link to nothing',
        'many': '12 of 40 files could not be indexed: empty.dcm is empty, empty.dcm is empty, '
                'empty.dcm is empty, empty.dcm is empty, empty.dcm is empty, empty.dcm is empty, '
                'empty.dcm is empty, notes.dcm was not recognised as DICOM, and 4 more '
                '(7 is empty, 5 was not recognised as DICOM)',
        'damaged': 'IM000001 IM000002 1.2.840.7 IM000003',
        'single': '1 of 1 file could not be indexed: empty.dcm is empty',
    }
    for key, want in expected.items():
        if results.get(key) != want:
            failures.append('%s: expected %r, got %r' % (key, want, results.get(key)))

# --- the import uses it -------------------------------------------------------
start = database.find('func addFiles(atPaths paths: NSArray?, postNotifications: Bool, '
                      'dicomOnly: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool,')
if start < 0:
    failures.append('-addFilesAtPaths:... is gone')
else:
    region = re.sub(r'//[^\n]*', '', database[start:database.find('// MARK: - Add files described in dictionaries', start + 10)])
    if 'ImportRefusals(considered:' not in region:
        failures.append('the import does not record what it could not read')
    if region.count('refusals.refuse(newFile ?? "")') < 2:
        failures.append('a file is refused on only one of the two ways it can fail: a file that '
                        'could not be opened at all, and one that opened and could not be indexed')
    if 'refusals.summary' not in region:
        failures.append('what could not be read is never said')
    at = region.find('refusals.summary')
    if at > 0 and 'if refusals.count != 0 {' not in region[at - 120:at]:
        failures.append('an import that refused nothing still logs a line')

# --- the scan uses it too, which is where a damaged medium loses its files ----
code = re.sub(r'//[^\n]*', '', scan)
if 'ImportRefusals(considered:' not in code:
    failures.append('a file the scan itself would not take is dropped without a word, and that is '
                    'where a damaged medium loses its files: isDICOMFile: says no and they never '
                    'reach addFilesAtPaths:')
else:
    if 'refusals.refuse(path)' not in code:
        failures.append('the scan records nothing')
    if 'refusals.considered = examined' not in code:
        failures.append('the scan counts its refusals against the wrong total')
    at = code.find('refusals.summary')
    if at < 0:
        failures.append('the scan never says what it would not take')
    elif 'if refusals.count != 0 {' not in code[at - 120:at]:
        failures.append('a medium with nothing wrong with it still logs a line')

# --- and the user is told, once: in the question, or when the copy ends --------
job = re.sub(r'//[^\n]*', '', (root / 'Horos/Sources/MediaImportJob.swift').read_text(encoding='utf-8'))
if 'preset: .mediaScan, in: database, refusals: refusals)' not in code or 'var damaged = refusals.damagedFiles' not in code:
    failures.append('the files the indexing of a medium refuses are lost')
if not re.search(r'mode = questions\.whatToDo\(withMedium: path, instances: images\.count, damaged: damaged\)\s*damaged = \[\]', code):
    failures.append('the question does not name the damaged files, or they are told again after the copy')
if 'damagedOnMedium: damagedOnMedium).run()' not in code or 'let refusedSources = damagedOnMedium + damaged' not in job:
    failures.append('a copy nobody was asked about does not say which files of the medium are damaged')
if 'let damaged = unread.damagedFiles + counts.refusedSources' not in job or job.count('unread.refuse(srcPath)') != 3:
    failures.append('the files of a medium read where they are that do not open are only logged')

DIALOG = '''
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
func frames(_ damaged: Int) -> (label: NSTextField, buttons: [NSRect], content: NSRect) {
    let dialog = DiscMountedAskTheUserDialogController(mountedPath: "/Volumes/CD", dicomFilesCount: 394)
    let names = (1...max(damaged, 1)).map { "IMAGES/STUDY0001/SERIES0002/IM00000\\($0)" }
    if damaged > 0 { dialog.addToQuestion("Damaged: \\(damaged)\\n" + names.joined(separator: "\\n")) }
    let content = dialog.window!.contentView!
    return (dialog.label!, content.subviews.filter { $0 is NSButton }.map(\\.frame), content.frame)
}
let plain = frames(0), told = frames(6)
let needed = told.label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: told.label.frame.width, height: 10_000)).height
precondition(told.label.stringValue.hasPrefix(plain.label.stringValue) && told.label.stringValue.hasSuffix("IM000006"), "the files are not named")
precondition(told.label.frame.height >= needed, "the names are cut: \\(told.label.frame) for \\(needed)")
precondition(told.buttons == plain.buttons, "the buttons moved: \\(told.buttons)")
precondition(told.buttons.allSatisfy { !$0.intersects(told.label.frame) } && told.content.contains(told.label.frame), "\\(told.label.frame) in \\(told.content)")
'''
with tempfile.TemporaryDirectory(prefix='horos-disc-dialog-') as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(DIALOG)
    pane = root / 'Preference Panes/OSICDPreferencePane'
    built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-suppress-warnings', '-module-name', 'Horos', '-o', str(work / 'dialog'),
                            str(pane / 'DiscMountedAskTheUserDialogController.swift'), str(work / 'main.swift')], capture_output=True, text=True)
    if built.returncode:
        failures.append('the question about a disc does not compile:\n%s' % built.stderr[-1500:])
    else:
        nibs = sorted([*pane.glob('*.lproj/DiscMountedAskTheUserDialog.xib'), *root.glob('Horos/Resources/*.lproj/DiscMountedAskTheUserDialog.xib')])
        for xib in nibs:
            subprocess.run(['xcrun', 'ibtool', '--compile', str(work / 'DiscMountedAskTheUserDialog.nib'), str(xib)], check=True, capture_output=True)
            run = subprocess.run([str(work / 'dialog')], capture_output=True, text=True, timeout=60)
            if run.returncode:
                failures.append('%s: the damaged files do not show: %s' % (xib.parent.name, run.stderr[-300:]))

# --- and a slow medium stays cancellable, with progress to show --------------
at = code.find('for i in 0..<allpaths.count {')
if at < 0:
    failures.append('the loop that reads the medium is gone')
else:
    window = code[at:code.find('timing.end("reading"', at)]
    if 'thread.isCancelled' not in window:
        failures.append('reading the medium cannot be cancelled')
    if 'thread.progress' not in window:
        failures.append('reading the medium shows no progress')

# The copy runs on the scan's thread: cancelling that thread stops it, and the
# progress it writes is that thread's.
job = re.sub(r'//[^\n]*', '', (root / 'Horos/Sources/MediaImportJob.swift').read_text(encoding='utf-8'))
copying = job[job.find('private func importing() -> MediaImportOutcome'):job.find('lane.finishAndWait()')]
if 'let copy = copying(paths' not in code or '.run()' not in code[code.find('func copying('):code.find('func eject(')]:
    failures.append('the copy no longer runs on the thread of the scan')
if 'Thread.current.isCancelled' not in copying:
    failures.append('a copy from a slow medium cannot be cancelled while it runs')
if 'Thread.current.progress =' not in copying:
    failures.append('the copy\'s progress is not shown, so a slow copy looks stalled')

adding = re.sub(r'//[^\n]*', '', database)
if not re.search(r'stopped = thread\.isCancelled\n.*?if stopped \{.*?dicomFilesArray\.removeAllObjects\(\)\s*break\n', adding, re.S):
    failures.append('indexing a medium cannot be cancelled part way')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: every file an import could not read is named with the reason, and each loop over a '
      'slow medium reports progress and can be cancelled')
