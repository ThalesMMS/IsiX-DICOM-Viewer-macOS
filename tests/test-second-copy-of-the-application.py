#!/usr/bin/env python3
"""A second copy of the application on one database ends before it touches it.

Two copies opened by one user shared the database without a word, and the
second emptied, on opening and on quitting, the folders the first was receiving
into: the first then refused every C-STORE.

The hold itself, with two processes, is DatabaseUseLockTests (IsiXStorage). This
reads where the launch takes it: before anything it moves or deletes, before the
database opens, first use included, and with no way on for a copy refused but
its end, which clears nothing.

Copies on different databases share the temporary folder all the same: a start and
a quit empty it only while no other copy is open.

A database opened later, from the Sources list or any other way, asks the same:
DicomDatabase's initializer, before it reads or changes anything of it, and what
is refused is said and leaves the database shown.
"""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402
lifecycle = source_text('ApplicationLifecycle')
failures = []


def body(signature):
    """The method, to the brace that closes it in the column of its declaration."""
    at = lifecycle.find('    ' + signature)
    return lifecycle[at:lifecycle.index('\n    }\n', at)] if at >= 0 else ''


def ordered(text, *parts):
    places = [text.find(part) for part in parts]
    return -1 not in places and places == sorted(places)


start = body('static func initializeProcess() {')
if not ordered(start, 'waitForDatabaseVolumes(', 'if !DatabaseFirstUse.hasPendingChoice { takeDatabase() }',
               'LegacySupportImportPrompt.importIfNeeded()', 'appendingPathComponent("Loading")', 'withdrawIndex(for:'):
    failures.append('a start changes something of the database, or of its folders, before it knows that no other copy has it')
launch = body('func willFinishLaunching() {')
if not ordered(launch, 'DatabaseFirstUse.choosePreparedLocation()', 'ApplicationLifecycle.takeDatabase()',
               'ApplicationLifecycle.removeTemporaryFolder()',
               'browser?.completeFirstUseDatabaseSetup()', 'moveInterruptedFilesToIncoming()'):
    failures.append('the database chosen at first use opens without asking whether another copy has it')
# The temporary folder is shared by the copies of one user: with first use still to answer,
# nothing has said yet whether another copy is using it.
if 'if !DatabaseFirstUse.hasPendingChoice { ApplicationLifecycle.removeTemporaryFolder() }' not in body('func prepareProcess() {') \
        or lifecycle.count('removeItem(atPath: FileManager.default.tmpDirPath())') != 1:
    failures.append('a start with first use to answer deletes the temporary folder of a copy already open')
# A copy on another database shares it too: the hold (TemporaryFolderUseTests, IsiXStorage) is taken
# before anything is deleted, and what an opening and a quit delete there waits for the last copy.
if not ordered(start, '_ = Once.temporaryFolder', 'takeDatabase()'):
    failures.append('a start does not say that it uses the temporary folder')
# The file manager raises when the folder cannot be made, which ends the process in a static initializer.
if 'static let temporaryFolder = TemporaryFolderUse(in: NSTemporaryDirectory())' not in lifecycle:
    failures.append('the hold on the temporary folder needs the folder to be there, or is not on what holds it')
alone = r'Once\.temporaryFolder\.whileAlone \{(?: .* \}\n|\n(?:            .*\n|\n)*?        \}\n)'
guarded, free = ''.join(re.findall(alone, lifecycle)), re.sub(alone, '', lifecycle)
for deleted in ('DICOMTLS.eraseKeys()', 'removeItem(atPath: FileManager.default.tmpDirPath())', 'named: "tmpDirPath"',
                '"zippedCD"', 'hasPrefix("process_state-")'):
    if deleted not in guarded or deleted in free:
        failures.append('a copy that opens or quits deletes what another one has in the temporary folder: ' + deleted)

take = body('private static func takeDatabase() {')
refused = take[take.find('case .inUse('):]
if 'Once.databaseUse = lock' not in take:
    failures.append('the hold on the database is not kept to the end of the process')
if not refused.rstrip().rstrip('}').rstrip().endswith('abandonLaunch()'):
    failures.append('a copy refused goes on')
if '_exit(0)' not in body('static func abandonLaunch() -> Never {'):
    failures.append('a copy refused ends through a quit, which clears the folders of the other one')
if any(changes in take for changes in ('removeItem', 'moveItem', 'write(', 'terminate(')):
    failures.append('a copy refused changes something before it ends')

# The copy a restart opens waits for the former process, which holds the database until it has ended.
script = source_text('HorosApplicationInstaller')
if r'while /bin/kill -0 \(pid) 2>/dev/null; do' not in script:
    failures.append('a restart no longer waits for the former process to end before it opens the next')

# Every other database, as it opens.
database, hold = source_text('DicomDatabase'), source_text('DatabaseHold')
at = database.index('override init?(path p: String!, context c: NSManagedObjectContext!, mainDatabase')
opening = database[at:database.index('\n    }\n', at)]
if not ordered(opening, 'main = DicomDatabase.existingDatabase(atPath: basePath)', 'if main == nil { hold = DatabaseHold(onFolder: basePath) }',
               'if hold.isRefused { return }', 'InterruptedRebuildOpening.continuesRebuild(', 'if hold.isRefused { return nil }',
               'useLock = hold.lock', 'super.init(path: sqlFilePath', 'self.finishOpening('):
    failures.append('a database opens, or something of it changes, before it is known that no other copy has it')
refusal, free = hold[hold.find('case .inUse(let holder):'):], hold[hold.find('case .unavailable(let error):'):hold.find('case .inUse(let holder):')]
if not ordered(refusal, 'isRefused = true', 'DatabaseNotice.notOpened('):
    failures.append('a database another copy has is refused without a word')
if 'NSLog(' not in free or 'isRefused' in free:
    failures.append('a volume without such locks no longer opens its databases')
for name in ('DroppedFilesImport', 'MyOutlineView', 'BrowserController+DatabaseSwitching'):
    if 'database = DicomDatabase(atPath' in source_text(name).replace('if let database = DicomDatabase(atPath', ''):
        failures.append(name + ' shows no database in the place of the one shown when the one asked for is refused')

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('PASS: the launch takes the database before it moves or deletes anything, first use included; a copy refused only ends; a database opened later is refused, and said, before anything of it changes')
