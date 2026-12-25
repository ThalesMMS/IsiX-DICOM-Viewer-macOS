#!/usr/bin/env python3
"""No file a copy between sources put in the database folder is left without a row for good.

A copy into a local database copies its files one at a time and indexes them
every few seconds; one fetched from a shared database moves them in and
indexes them only at its end. Quitting, or cancelling the copy, in between
left the files in the data folder with no row, where nothing looks for them
unless the user asks.

What must stay true:

- both copies keep their files in the value that writes them down in the
  database folder as they come, made with the journal of the destination;
- every indexing of the copy goes through one function, which writes down
  what is not yet before it indexes, and strikes the files out only once the
  indexing ran to its end on a thread that was not cancelled;
- a file the index refused is counted with those that could not be copied;
- an indexing whose turn comes once quitting has begun is not started, and
  its files stay written down;
- what stays written down is indexed at the next launch with the options of
  the last batch of a copy between sources.

The rules of the value are tested with IsiXDatabase
(CopiedFilesAwaitingIndexTests), those of the journal with
CopiedFilesJournalTests, and the pass that indexes what was left is checked
by test-copied-files-left-by-a-quit.py.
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


job = source_text('SourceCopyJob')

made = body(job, 'private func copiesAwaitingIndex(in database: DicomDatabase?) -> CopiedFilesAwaitingIndex')
check('CopiedFilesAwaitingIndex(journal: database.flatMap { ingest.copiedFilesJournal(of: $0) }' in made,
      'the copies are not written down in the folder of the database they are copied into')
check('preset: IngestPreset.sourceCopy.name' in made,
      'what a copy between sources leaves is not indexed, at the next launch, as its last batch is')

local = body(job, 'private func copyToLocalDatabase()')
check('let copied = copiesAwaitingIndex(in: destination)' in local and 'copied.add(kept)' in local and 'kept = renamed' in local,
      'the files copied into a local database are not written down as they come, under the name they keep')
check('copied.append(' not in job and 'var copied: [String]' not in job and 'copied.removeAll()' not in job,
      'a copy keeps files in a list that nothing writes down')
check(local.count('indexCopies(copied, preset: .sourceCopyBatch, in: destination)') == 1
      and local.count('indexCopies(copied, preset: .sourceCopy, in: destination)') == 1,
      'the copy into a local database indexes outside the function that strikes the files out')

fetch = body(job, 'private func fetchFromSharedDatabase()')
check('let copied = copiesAwaitingIndex(in: local)' in fetch, 'the files fetched from a shared database have no journal')
moved = fetch.find('try DatabaseFileCopy.copy(cached, to: copyPath, readOnly: false)')
added = fetch.find('copied.add(copyPath)')
check(-1 < moved < added < fetch.find('if thread.isCancelled { break }'),
      'a file fetched from a shared database is not written down once it is moved into the database folder')
check(fetch.count('indexCopies(copied, preset: .sourceCopy, in: local)') == 1,
      'the fetch from a shared database indexes outside the function that strikes the files out')

index = body(job, 'private func indexCopies(_ copied: CopiedFilesAwaitingIndex, preset: IngestPreset, in database: DicomDatabase?)')
write = index.find('copied.writeDown()')
stopped = index.find('if copied.isWrittenDown, IncomingImportGate.shared.isStopped {')
call = index.find('ingest.indexReturningIDs(paths, preset: preset, in: database, refusals: refusals)')
ran = index.find('ran = true')
settle = index.find('copied.settle(ran: ran, cancelled: Thread.current.isCancelled)')
check(-1 < write < stopped < call < ran < settle,
      'the copies are indexed before they are written down, or struck out whether their indexing ran to its end or not')
left = body(index[stopped:], 'if copied.isWrittenDown, IncomingImportGate.shared.isStopped')
check('copied.settle(ran: false, cancelled: false)' in left and 'return' in left and 'ingest.index' not in left,
      'an indexing is started once quitting has begun, or its files are struck out without being indexed')
check('return ran ? refusals.count : paths.count' in index,
      'a file that was copied and that the index refused is not counted among those that failed')
check(job.count('ingest.index') == 1, 'a copy indexes outside the function that strikes the files out')

ingest = source_text('DatabaseIngest')
preset = body(ingest, 'private func copyPreset(named name: String) -> IngestPreset')
check('.sourceCopy]' in preset, 'the next launch does not know the options of a copy between sources')

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('PASS: the files of a copy between sources are written down as they come and struck out only once indexed')
