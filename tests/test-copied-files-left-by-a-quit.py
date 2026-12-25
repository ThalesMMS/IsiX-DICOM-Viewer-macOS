#!/usr/bin/env python3
"""No file copied into the database folder is left without a row for good.

An import that copies does it in batches: a batch is copied, then indexed on a
thread of its own while the next is copied. Quitting cancels every thread,
those of the batches too, and waits for the imports only so long; the batch
being indexed stopped at its next file and the files it had not reached stayed
in the data folder with no row, where nothing looks for them unless the user
asks. A quit less than a second after a copy of 3000 files left all 3000 so.

What must stay true:

- a batch of copies is written down in the database folder before it is handed
  to the indexing, and only a batch of copies: files indexed where they are
  are not the database folder's;
- it is struck out only once its indexing ran to the end on a thread that was
  not cancelled; an indexing that raised leaves it written down;
- a batch whose turn comes once quitting has begun is not started;
- a pass over the database indexes first what an earlier run left written
  down, inside the gate of the imports, leaving out what the index has.

The rules of the journal are tested with IsiXDatabase (CopiedFilesJournalTests)
and the pass that indexes what was left runs in test-incoming-space.py.
"""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def body(source, signature):
    at = source.find(signature)
    if at < 0:
        return ''
    opening = source.index('{', at)
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[opening:index + 1]
    return ''


job = source_text('MediaImportJob')
copying = body(job, 'private func importing() -> MediaImportOutcome')
check('let journal = copyFiles ? ingest.copiedFilesJournal(of: database) : nil' in copying,
      'the copy has no journal of its batches, or writes down files it did not copy')
recorded = copying.find('let recorded = journal?.record(copiedFiles, preset: presetName)')
check(-1 < recorded < copying.find('lane.deliver(MediaImportBatch(files: copiedFiles, sources: sourceOfCopy, recorded: recorded))'),
      'a batch of copies is not written down before it is handed to the indexing')

indexing = body(job, 'private func indexRaising(_ batch: MediaImportBatch)')
skipped = indexing.find('if batch.recorded != nil, IncomingImportGate.shared.isStopped {')
check(-1 < skipped < indexing.find('filesRefused(byValidation:'),
      'a batch written down is started once quitting has begun, to be cancelled part way')
check('strikeOut' not in body(indexing[skipped:], 'if batch.recorded != nil, IncomingImportGate.shared.isStopped'),
      'a batch not indexed because quitting had begun is struck out')
ran = indexing.find('ran = true')
call = indexing.find('ingest.indexOnOwnContext(acceptedFiles, preset: request.preset, of: database, refusals: refusals) {')
after = indexing.find('strikeOut(batch, ran: ran)')
check(-1 < call < ran < after, 'a batch is struck out before its indexing has run, or whether it ran or not')
strike = body(job, 'private func strikeOut(_ batch: MediaImportBatch, ran: Bool)')
check('if CopiedFilesJournal.isIndexed(ran: ran, cancelled: Thread.current.isCancelled) {' in strike
      and strike.find('isIndexed(') < strike.find('.clear(recorded)') < strike.find('} else {'),
      'a batch whose indexing was cancelled is struck out')
index = body(job, 'func index(_ batch: MediaImportBatch)')
check('strikeOut' not in index and '.clear(' not in index, 'a batch whose indexing raised is struck out')

ingest = source_text('DatabaseIngest')
run_pass = body(ingest, 'func runPass(over database: DicomDatabase)')
check(-1 < run_pass.find('indexCopiesLeftByEarlierRuns(in: database)') < run_pass.find('database.hasFilesToImport()'),
      'a pass over the database does not index first what an earlier run copied and did not index')
left = body(ingest, 'func indexCopiesLeftByEarlierRuns(in database: DicomDatabase) -> Int')
check('journal.entriesLeftByEarlierRuns()' in left and left.find('entriesLeftByEarlierRuns()') < left.find('whileAdmitted {'),
      'the copies left are read when nothing is written down, or indexed outside the gate of the imports')
check('CopiedFilesJournal.toIndex(batch, indexed: indexed)' in left,
      'a file the index already has is imported again, as a second copy of its own image')
check('guard objectIDs != nil else { return }' in body(ingest, 'func indexOnOwnContext('),
      'a failed index save clears the just-copied batch')
check('guard saved else { break }' in left and 'in: worker).objectIDs != nil' in left,
      'a failed retry loses the outstanding batch')
check(-1 < left.find('journal.adopt(entry)') < left.find('indexReturningIDs(files, preset: preset, in: worker)')
      < left.find('if CopiedFilesJournal.isIndexed(ran: true, cancelled: Thread.current.isCancelled) {') < left.find('journal.clear(entry)\n                }\n            }'),
      'a batch left is struck out before its indexing ran to the end, or is tried at every pass when it raises')
journal = body(ingest, 'func copiedFilesJournal(of database: DicomDatabase) -> CopiedFilesJournal?')
check('CopiedFilesJournal(databaseFolder: folder, dataFolder: data)' in journal and 'database.baseDirPath' in journal,
      'the journal is not in the database folder, beside the data folder')

lifecycle = source_text('ApplicationLifecycle')
check('CopiedFilesJournal' not in body(lifecycle, 'func willTerminate()') and 'COPIED.noindex' not in lifecycle,
      'quitting touches what the next launch has to index')

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('PASS: a batch of copies is written down before it is indexed and struck out only once it is; '
      'the first pass of a launch indexes what an earlier run left')
