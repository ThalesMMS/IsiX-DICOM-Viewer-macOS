#!/usr/bin/env python3
"""Exporting, dragging, copying and deleting a row of another local database act in that database.

A search across the local databases lists studies of databases other than the
one the window shows. These commands looked for every row in the one shown,
where such a row names nothing: an export wrote nothing, even of the rows of
the database shown selected with it, a drag to the Finder and a deletion ended
in an error, and a drop on another source copied nothing in silence.

The grouping is FederatedListOrigins.grouped (IsiXDatabase), whose module test
holds the cases; the drag is run by test-database-drag-writer.py and the
deletion by test-list-delete-empty-studies.py. Read here: each command asks
which database its rows are of, and acts there.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)
        print('FAIL:', message)


def source(name):
    return (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8')


def member(text, start):
    at = text.index(start)
    return text[at:text.index('\n    }\n', at) + 7]


check('func theRowsOfASelectionAreGroupedByTheirDatabase()' in
      (ROOT / 'Modules/IsiXDatabase/Tests/FederatedListOriginsTests.swift').read_text(encoding='utf-8'),
      'the module test no longer holds the rows of a selection grouped by their database')

# Export: every database at once, one publication, in the order of the selection.
export = source('DICOMFolderExport.swift')
run = member(export, '    func run(_ request: DICOMFolderExportRequest, for browser: BrowserController)')
check('var databases = Self.databases(of: request.objects)' in run and 'result = run(request, in: databases)' in run
      and 'databases.compactMap { $0.privateQueueIndependentDatabase() as? DicomDatabase }' in run,
      'an export reads its images in the database shown again, or not on private queues')
check('$0.persistentStore' in member(export, '    static func databases(of images:') and 'flatMap(databaseOfRow)' in export,
      'an export no longer finds the databases of its images by their stores')
check('database.performBlockAndWait { perform(on: databases.dropFirst(), body) }' in export
      and export.count('try ExportPublication(directory: location)') == 1,
      'an export of several databases is not one publication read on the queue of each')
images = member(export, '    private static func images(withIDs')
check('$0.persistentStore?.persistentStoreCoordinator === coordinator' in images and 'return ids.compactMap { found[$0] }' in images,
      'the images of several databases lose the order of the selection')
choose = member(export, '    @MainActor static func chooseFolderAndExport(')
check('withExtendedLifetime(origins) { export.run(request, for: browser) }' in choose,
      'a database a search opened may close while its images are exported')
check('FederatedStudySearch.database(of: obj, shown: horos_databaseIvar)' in member(source('BrowserController+Bonjour.swift'), '    func getLocalDCMPath('),
      'the file of a row of another database is asked of the shared database shown')

# Drag to the Finder.
drag = source('DatabaseFilePromiseWriter.swift')
promise = member(drag, '    func promise(forDatabaseObjects items: [Any]?')
check('FederatedStudySearch.database(of: managedObject, shown: browser.database)' in promise
      and 'if !rootObjectIDs.isEmpty && origin !== database { return nil }' in promise and 'database: database, jpeg:' in promise,
      'a dragged row is read in the database shown, or one promise reads two databases')
check('.run(request, in: database).error' in drag, 'the files of a dragged row are exported from the database shown')

# Drop on a source; test-source-list-drop.py runs it.
sources = source('SourceList.swift')
check('draggedDatabaseRow(named: $0, shown: browser.database, open: open)' in member(sources, '    private func rows(draggedBy'),
      'a row dropped on a source is looked up in the database shown only')
copy = member(sources, '    func copy(_ images: [Any]?')
check('FederatedListOrigins.grouped(images)' in copy and 'SourceCopyJob.initiate(images: group.rows, of: group.database,' in copy,
      'the images dropped on a source are not copied from their own databases')
check('where source(for: group.database)?.isEqual(to: destination) != true' in copy, 'the images of a database are copied into itself')
job = member(source('SourceCopyJob.swift'), '    static func initiate(')
check('guard !images.isEmpty, let destination,' in job, 'a copy of nothing opens an activity')
check('browser.database' not in job and 'Databases(source: database,' in job, 'a copy reads its images in the database shown')

# Delete.
deletion = source('StudyDeletionJob.swift')
selection = member(deletion, '    func deleteSelection(sender: Any?)')
check(selection.count('level) + subject + naming(origins)') == 2, 'the question does not name the other databases the images are deleted from')
check('self.present(asked)' in selection and 'selectedRow' not in selection[selection.index('N2ManagedObjectContextPerformAndWait'):],
      'the deletion reads the selection of the list again after its question')
check('for database in databases where database.isLocal() {' in selection and 'in: database)' in selection,
      'the rows of another database are deleted in the one shown')
check('in: database) else { break }' in selection, 'a deletion cancelled for one database goes on in the next')
check('.prefix(matrixThumbnails ? 1 : .max)' in selection, 'the thumbnails of the first row are deleted in the databases of every row selected')
check('let database = target ?? browser.horos_databaseIvar' in member(deletion, '    func proceedDelete('),
      'the deletion of a row of another database is recorded in the one shown')

if failures:
    sys.exit(1)
print('ok: an export, a drag, a copy to a source and a deletion act in the database each row is of')
