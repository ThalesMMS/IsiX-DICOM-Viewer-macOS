#!/usr/bin/env python3
"""An edit of a row of another local database, and a quit, save that row's database.

A search across the local databases lists studies of databases other than the
one the window shows. A value edited in the list (the lock, the state, a
comment) is written in each selected row, in the context of the row's own
database; the window then saved the database it shows only. The other one kept
the change unsaved until it closed, and quitting saved the database shown and
ended the application without closing the others: locking such a study and
quitting left it unlocked in its store.

Which databases a set of rows is of is FederatedListOrigins.kept (IsiXDatabase),
whose module test holds the cases. Read here: the edit and the menu's Lock
and Unlock Studies write through StudyListRowWriter, which saves the databases
of the rows it wrote (test-lock-studies-saved.py runs it), the quit those of the rows the list holds, shown or set
aside by a filter, and only a database that holds changes is saved.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)
        print('FAIL:', message)


def member(text, start, end='\n    }\n'):
    at = text.index(start)
    return text[at:text.index(end, at) + len(end)]


search = (ROOT / 'Horos/Sources/FederatedStudySearch.swift').read_text(encoding='utf-8')
origins = member(search, '    @MainActor static func saveOrigins(of rows: [Any], besides shown: DicomDatabase?) -> [DicomDatabase] {')
check('for origin in FederatedListOrigins.kept(rows: rows, origin: { Self.origin(of: $0, besides: shown) })' in origins,
      'the databases saved are no longer those the rows are of')
check('where origin.managedObjectContext?.hasChanges == true {' in origins and 'if !origin.save(nil) { unsaved.append(origin) }' in origins,
      'a database of a row is not saved, or is saved without changes')
both = member(search, '    @MainActor static func save(_ shown: DicomDatabase?, andOriginsOf rows: [Any]) -> [DicomDatabase] {')
first, then = both.find('shown.map { $0.save(nil) ? [] : [$0] }'), both.find('saveOrigins(of: rows, besides: shown)')
check(0 <= first < then, 'an edit no longer saves the database shown, then those of the rows')

outline = (ROOT / 'Horos/Sources/BrowserController+OutlineDataSource.swift').read_text(encoding='utf-8')
edit = member(outline, '    func setDatabaseValue(_ object: Any!, item: Any!, forKey key: String!) {')
check('StudyListRowWriter.write(changes, shown: horos_databaseIvar)' in edit and '.save(' not in edit and 'setValue(' not in edit,
      'an edit in the list does not go through the writer of the rows')
menus = (ROOT / 'Horos/Sources/BrowserController+Menus.swift').read_text(encoding='utf-8')
lock = member(menus, '    private func writeLock(')
check('writeLock(true, where: StudyLocking.locks)' in member(menus, '    @IBAction func lockStudies(')
      and 'writeLock(false, where: StudyLocking.unlocks)' in member(menus, '    @IBAction func unlockStudies(')
      and 0 <= lock.find('StudyListRowWriter.write(') < lock.find('refreshDatabase(self)') and 'setValue(' not in lock,
      'Lock Studies or Unlock Studies does not write, and save, before the list is refreshed')
writer = member((ROOT / 'Horos/Sources/StudyListRowWriter.swift').read_text(encoding='utf-8'), '    static func write(')
written = writer.find('object.setValue(change.value, forKey: change.key)')
saved = writer.find('FederatedStudySearch.save(shown, andOriginsOf: changes.map(')
check(0 <= written < saved, 'the writer of the rows does not save the databases of the rows it wrote')

# A row of another local database answers for its own database: whether it
# can be edited, and the server of the database shown is not sent its change.
written_in = member(search, '    @MainActor static func database(of item: Any?, shown: DicomDatabase?) -> DicomDatabase? {')
check('origin(of: item, besides: shown) ?? shown' in written_in,
      'the database a row is written in is no longer its own, then the one shown')
server = member(search, '    @MainActor static func server(of item: Any?, shown: DicomDatabase?) -> RemoteDicomDatabase? {')
check('guard let shown, !shown.isLocal(), origin(of: item, besides: shown) == nil else { return nil }' in server
      and 'let server = FederatedStudySearch.server(of: object, shown: shown)' in writer
      and 'server?.object(object, setValue: change.value, forKey: change.key)' in writer,
      'the server of the database shown is sent the change of a row of another local database')
check('if FederatedStudySearch.database(of: item, shown: database)?.isReadOnly ?? false { return }' in outline,
      'a value is set on a row whose own database is read-only')
selection = (ROOT / 'Horos/Sources/BrowserController+DatabaseDragExport+Selection.swift').read_text(encoding='utf-8')
check(selection.count('if FederatedStudySearch.database(of: item, shown: database)?.isReadOnly ?? false {') == 2,
      'editing or tracking a cell asks the database shown, not the row\'s')

agreement = member((ROOT / 'Horos/Sources/BrowserQuitAgreement.swift').read_text(encoding='utf-8'),
                   '    func closeViewersAndDetachDatabase() {')
closed, shown = agreement.find('ViewerController.closeAllWindows()'), agreement.find('_ = shown?.save(nil)')
others = agreement.find('FederatedStudySearch.saveOrigins(of: (browser.horos_outlineViewArray ?? []) '
                        '+ (browser.horos_originalOutlineViewArray ?? []),')
gone = agreement.find('browser.database = nil')
check('let shown = browser.horos_databaseIvar' in agreement and 0 <= closed < shown < others < gone,
      'quitting does not save the databases of the rows of the list, after the viewers closed and before the '
      'database shown is let go')
check('besides: shown)' in agreement[others:gone], 'quitting saves the database shown twice')
held = agreement.find('FederatedStudySearch.saveOpenDatabases(besides: shown)')
check(others < held < gone,
      'quitting does not save the open databases no row of the list is of')
every = member(search, '    @MainActor static func saveOpenDatabases(besides shown: DicomDatabase?) {')
check('in DicomDatabase.allDatabases() ?? []' in every
      and 'where database !== shown && database.isLocal() && database.managedObjectContext?.hasChanges == true {' in every
      and '_ = database.save(nil)' in every,
      'the open databases saved at the end are not the local ones with changes, other than the one shown')
check('if asking' not in agreement,
      'the databases of the rows are saved only when a question of quitting is answered')

if failures:
    sys.exit(1)
print('ok: an edit in the list saves the databases of the rows it wrote, and quitting those of the rows the list '
      'holds')
