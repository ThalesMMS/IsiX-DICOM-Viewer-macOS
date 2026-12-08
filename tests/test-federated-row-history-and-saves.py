#!/usr/bin/env python3
"""The history and the stored thumbnails of a row of another local database are that database's.

A search across the local databases lists studies of databases other than the
one the window shows. With such a row selected, the history beside the
thumbnails stayed empty: the study's identifier was looked up in the database
shown, where it names nothing, and the search ended there. It stayed empty
for the rows of the same patient selected next, since the history is searched
again only when the patient changes.

The thumbnails stored with the series of such a row, and those forgotten to
be made anew, are changes of the row's database. Only the database shown was
saved: the other kept them unsaved until it closed, and the thumbnails made
anew were read from a store that still held the former ones.

The rule of the history searched again is ComparativeHistory.historyChanged
(IsiXDatabase), whose module test holds the cases. Read here: the history is
searched and shown in the row's database, and the preview saves that database
after writing in it.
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


history = (ROOT / 'Horos/Sources/PatientHistoryList.swift').read_text(encoding='utf-8')
changed = member(history, '    func selectionChanged(to studySelected: Any?) {')
check('let origin = FederatedStudySearch.origin(of: studySelected, besides: browser.horos_databaseIvar)' in changed,
      'the history no longer asks which database the selected row is of')
check('ComparativeHistory.historyChanged(' in changed and 'sameDatabase: origin === historyOrigin)' in changed,
      'the same patient selected in another database keeps the history of the former one')
check('historyOrigin = origin' in changed, 'the history no longer keeps which database it is of')
check('historyOrigin = nil' in member(history, '    func clear() {'),
      'a history cleared still holds the database of a row of another one')

search = member(history, '    func search(_ subject: Any?) {')
check('guard let database = historyDatabase(of: subject) else { return }' in search,
      'the study of a row of another database is looked up in the database shown again')
check('guard let database = browser.database else { return }' not in search,
      'the study of a row of another database is looked up in the database shown again')
check('guard isShown(patientUID, in: database) else { return }' in search and 'if isShown(patientUID, in: database) {' in search,
      'a history searched in one database is shown over the same patient\'s history of another')
check('guard let patient, historyOrigin == nil, asksNodes() else { return }' in search,
      'the nodes are asked for the history of a row of another database')
resolved = member(history, '    private func historyDatabase(of subject: Any?) -> DicomDatabase? {')
check('identifier.persistentStore?.persistentStoreCoordinator' in resolved and 'else { return browser.database }' in resolved,
      'a study is no longer searched in the database its identifier is of')
check('let database = historyOrigin ?? browser.database' in member(history, '    func show(_ newStudies: [Any]?) {'),
      'the studies of a history of another database are taken in the database shown')

rule = (ROOT / 'Modules/IsiXDatabase/Sources/StudyListRowRules.swift').read_text(encoding='utf-8')
check('public static func historyChanged(selected: Any?, shown: Any?, sameDatabase: Bool) -> Bool {' in rule,
      'the rule of the history searched again is gone')
tests = (ROOT / 'Modules/IsiXDatabase/Tests/StudyListRowRulesTests.swift').read_text(encoding='utf-8')
check('func historyOfTheSelectedRowsDatabase()' in tests,
      'the module test no longer holds the same patient selected in another database')

pane = (ROOT / 'Horos/Sources/BrowserPreviewPane.swift').read_text(encoding='utf-8')
save = member(pane, '    private func saveThumbnailsOrigin() {')
check('guard let origin = thumbnailsOrigin, origin.managedObjectContext?.hasChanges == true else { return }' in save
      and '_ = origin.save(nil)' in save,
      'the database of a row of another one is no longer saved when the preview changed it, or is saved without changes')
display = member(pane, '    func displayIcons() {')
check(display.rstrip().endswith('saveThumbnailsOrigin()\n    }'),
      'the thumbnails stored with the series of a row of another database are left unsaved')
rebuild = member(pane, '    func rebuildThumbnails() {')
shown = rebuild.find('_ = self.browser.database?.save(nil)')
others = rebuild.find('for origin in FederatedListOrigins.kept(rows: selected, origin: { FederatedStudySearch.origin(of: $0, besides: shown) }) {')
again = rebuild.find('browser.refreshMatrix(browser)')
check(0 <= shown < others < again and '_ = origin.save(nil)' in rebuild[others:again],
      'the thumbnails forgotten for a row of another database are not saved before they are made anew')

if failures:
    sys.exit(1)
print('ok: the history of a row of another local database is searched in that database, and the thumbnails '
      'the preview stores or forgets for it are saved there')
