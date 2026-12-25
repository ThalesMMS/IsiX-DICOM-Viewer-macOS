#!/usr/bin/env python3
"""A study that was deleted does not come back, and a deletion that could not be
recorded says so.

`-[BrowserController proceedDeleteObjects:tree:]` (now Swift, the deletion
without questions of StudyDeletionJob.swift) ended with

    [database save];

and dropped the result. On a volume that is full, or read-only, or gone, the rows
stayed in the store while the outline was reloaded without them: the deletion
looked done, and the studies were there again at the next launch.

The automatic cleaning takes the other approach and is measured to work — with
the index made read-only it stops and says `Auto-clean stopped: study deletion
could not be saved: … Code=513`, and the study is still there afterwards. The
manual path now has to be no worse.
"""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402

failures = []
deletion = (root / 'Horos/Sources/StudyDeletionJob.swift').read_text()
# The automatic cleanup is DatabaseCleanupService.
clean = source_text('DatabaseCleanupService')


def body(signature, source):
    at = source.find(signature)
    if at < 0:
        return ''
    opening = source.index('{', at)
    depth, index = 0, opening
    while index < len(source):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[opening:index + 1]
        index += 1
    return ''


# --- the manual deletion has to look at whether it was recorded --------------
start = deletion.find('func proceedDelete(_ objectsToDelete: [Any]?, tree treeObjs: NSSet?,')
# Past the parameters: the default of `leftover` has braces of its own.
proceed = body(') -> Bool {', deletion[start:]) if start >= 0 else ''
if not proceed:
    failures.append('-proceedDeleteObjects:tree: is gone')
else:
    if '.save()' in proceed or 'save(nil)' in proceed:
        failures.append('the deletion is saved with the result thrown away, so a save that fails '
                        'still empties the outline and the studies come back at the next launch')
    if 'save(&saveError)' not in proceed:
        failures.append('nothing captures why the deletion could not be recorded')
    if 'rollback' not in proceed:
        failures.append('a deletion that was not recorded is left in the context, so the outline '
                        'shows a deletion the store never took')
    if 'Delete Failed' not in proceed:
        failures.append('a deletion that was not recorded is not reported to the user')
    if 'return deletionSaved' not in proceed or 'let saved = self.proceedDelete(' not in deletion or \
            not re.search(r'StudyDeletion\.removeLinkedFiles\(.+, deletionSaved: saved\)', deletion):
        failures.append('deleting linked originals must depend on the result of the store save')

# --- and the automatic cleaning has to keep the discipline it has ------------
if 'Auto-clean stopped: study deletion could not be saved' not in clean:
    failures.append('the space cleaning no longer stops when a deletion cannot be saved')
if 'Auto-clean stopped: date-based deletion could not be saved' not in clean:
    failures.append('the date cleaning no longer stops when a deletion cannot be saved')
if clean.count('performAtomicChanges {') < 3:
    failures.append('the cleaning no longer commits its deletions atomically, so a partial '
                    'deletion can be left behind')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: a deletion that the store did not take is rolled back and reported instead of being '
      'shown as done')
