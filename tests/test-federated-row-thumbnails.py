#!/usr/bin/env python3
"""The thumbnails and the preview of a row of another local database are its own.

A search across the local databases lists studies of databases other than the
one the window shows. With such a row selected the thumbnails stayed on
"loading..." and the preview stayed empty: the load was asked of the database
shown, where the identifiers of the row's images name nothing, so it ended at
the first image with nothing made. And for a study two databases have, a
rebuilt list selected both rows, which share the study's identifier, and the
window showed the thumbnails of the first: the copy of the database shown,
with the row of the other database still selected.

The rule of the selection is FederatedSelectionRestore (IsiXDatabase), whose
module test holds the cases. Read here: the preview reads the row and asks for
its thumbnails in the row's database, and the study list asks the rule which
of the rows found by identifier to select.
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


pane = (ROOT / 'Horos/Sources/BrowserPreviewPane.swift').read_text(encoding='utf-8')
show = member(pane, '    func showThumbnails(of item: Any, sameRow: Bool) {')
check('let origin = FederatedStudySearch.origin(of: item, besides: browser.horos_databaseIvar)' in show,
      'the preview no longer asks which database the selected row is of')
check('database: origin ?? browser.horos_databaseIvar,' in show,
      'the thumbnails of a row of another database are asked of the database shown again')
check('database: browser.horos_databaseIvar,' not in show,
      'the thumbnails of a row of another database are asked of the database shown again')
check('N2ManagedObjectContextPerformAndWait((origin ?? browser.database)?.managedObjectContext)' in show,
      'a row of another database is no longer read in its own database')
check('thumbnailsOrigin = origin' in show and 'thumbnailsOrigin = nil' in member(pane, '    func showNoThumbnails() {'),
      'the preview no longer keeps which database its thumbnails are of')
check('(thumbnailsOrigin ?? browser.database)?.isLocal()' in member(pane, '    private var isRemote: Bool {'),
      'the frames of the preview are decoded as those of the database shown, whatever the row')

# The loader looks each image up in the database of its request, through a
# context of its own.
loader = (ROOT / 'Horos/Sources/ThumbnailLoader.swift').read_text(encoding='utf-8')
check('let database = request.database?.privateQueueIndependentDatabase() as? DicomDatabase' in loader
      and 'database?.object(withID: objectID) as? DicomImage' in loader,
      'the loader no longer reads the images in the database of its request')

study_list = (ROOT / 'Horos/Sources/StudyListContent.swift').read_text(encoding='utf-8')
refresh = member(study_list, '    func refresh(whileHidden: Bool) -> String? {')
found = refresh.find('OutlineSelectionRestore.rows(matching: OutlineSelectionRestore.identifiers(for: previousObjects)')
narrowed = refresh.find('rows = FederatedSelectionRestore.rows(among: rows, listed: currentItems, selected: previousObjects,')
selected = refresh.find('databaseOutline.selectRowIndexes(rows, byExtendingSelection: false)')
check(0 <= found < narrowed < selected,
      'a rebuilt list selects every row with the identifier of a selected one, whatever its database')
check('origin: { ($0 as? HeldOutlineRow)?.origin ?? FederatedStudySearch.origin(of: $0, besides: database)?.baseDirPath }' in refresh,
      'the rows of a rebuilt list are no longer told apart by their database')

rule = (ROOT / 'Modules/IsiXDatabase/Sources/FederatedSelectionRestore.swift').read_text(encoding='utf-8')
check('public static func rows<Row, Origin: Hashable>(among candidates: IndexSet, listed: [Row], selected: [Row],' in rule,
      'the rule of the selection of a rebuilt list is gone')
tests = (ROOT / 'Modules/IsiXDatabase/Tests/FederatedSelectionRestoreTests.swift').read_text(encoding='utf-8')
check('func theCopyOfTheSelectedRowsDatabaseIsTheOneSelected()' in tests
      and 'func withoutARowOfTheSameDatabaseTheIdentifierAloneDecides()' in tests,
      'the module test no longer holds the study two databases have, nor the row whose database is gone')

if failures:
    sys.exit(1)
print('ok: the thumbnails of a row of another local database are asked of that database, and a rebuilt list '
      'selects the copy of the selected row\'s database')
