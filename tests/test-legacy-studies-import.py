#!/usr/bin/env python3
"""File > Import > Import Studies from Horos or OsiriX…

The studies of the data folder an earlier application left come into the
database that is open. What reads that folder (LegacyDatabase, in IsiXStorage)
is tested in its module: found by name, read without changing a byte, the
notes only filling what is empty. This checks what stands around it in the
application:

* the command is in the Import submenu of every language's File menu, with
  its title from the catalog, aimed at the database commands' object, which
  enables it only for a local database that can be written;
* the files go through the import of dropped files, copied or indexed where
  they are as the dialog's button says, never asked a second time, on a thread
  of the Activity list;
* the albums are made before the files arrive, since a study's own
  annotations only put it in albums that exist, and the comments, states and locks
  wait for each study to be added, those of every import under way (the table
  that keeps them, LegacyStudyNotes, is tested in its module);
* nothing writes into the earlier folder;
* the line that counts the files the earlier database no longer lists says
  what becomes of them as the box now stands: left out, or imported too.
"""
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
TITLE = 'Import Studies from Horos or OsiriX…'
SELECTOR = 'importStudiesFromEarlierApplication:'
failures = []


def need(text, fragments, where):
    for fragment, what in fragments:
        if fragment not in text:
            failures.append(f'{where}: {what} ({fragment!r} not found)')


def catalog(language):
    path = root / 'Horos/Resources' / f'{language}.lproj' / 'Localizable.strings'
    return plistlib.loads(subprocess.check_output(['plutil', '-convert', 'binary1', '-o', '-', str(path)]))


# The menu, in every language.
menus = sorted((root / 'Horos/Resources').glob('*.lproj/MainMenu.xib'))
if len(menus) < 12:
    failures.append(f'{len(menus)} main menus')
for path in menus:
    language = path.parent.stem
    tree = ET.parse(path).getroot()
    parents = {child: parent for parent in tree.iter() for child in parent}
    actions = [node for node in tree.iter('action') if node.get('selector') == SELECTOR]
    if len(actions) != 1:
        failures.append(f'{language}: {len(actions)} menu items send {SELECTOR}')
        continue
    item = parents[parents[actions[0]]]
    target = next((node for node in tree.iter('customObject') if node.get('id') == actions[0].get('target')), None)
    if target is None or target.get('customClass') != 'IsiXDatabaseStudyCommands':
        failures.append(f'{language}: the command is not aimed at the database commands')
    expected = TITLE if language == 'en' else catalog(language).get(TITLE)
    if item.get('title') != expected:
        failures.append(f'{language}: the item is titled {item.get("title")!r}, the catalog says {expected!r}')
    if language != 'en' and expected == TITLE:
        failures.append(f'{language}: the title is not translated')
    siblings = list(parents[item])
    if not any(node.get('selector') == 'selectFilesAndFoldersToAdd:' for sibling in siblings for node in sibling.iter('action')):
        failures.append(f'{language}: the command is not in the Import submenu')
    if siblings[siblings.index(item) - 1].get('isSeparatorItem') != 'YES':
        failures.append(f'{language}: the command is not set apart from the file imports')

commands = (root / 'Horos/Sources/DatabaseStudyCommands.swift').read_text()
need(commands, [
    ('@IBAction @objc(importStudiesFromEarlierApplication:)', 'the action of the menu item'),
    ('LegacyStudiesImport.shared.run(in: browser)', 'the command runs the import'),
    ('case #selector(importStudiesFromEarlierApplication(_:)):\n            return LegacyStudiesImport.canImport(into: browser)', 'the item is validated'),
    ('@objc(importStudiesFromFolderAtPath:copying:)', 'the command without its dialog'),
], 'DatabaseStudyCommands.swift')

source = (root / 'Horos/Sources/LegacyStudiesImport.swift').read_text()
need(source, [
    ('return database.isLocal() && !database.isReadOnly', 'only a local database that can be written takes the studies'),
    ('LegacyDatabase.found(inDocuments: $0)', 'the folders are looked for in the documents folder'),
    ('folders.removeAll { Self.isSame($0, as: openFolder) }', 'the open database is not offered to itself'),
    ('try SandboxFileAccess.retain(url)', 'a chosen folder keeps its access'),
    ('NSLocalizedString("Access to this folder could not be kept: %@", comment: ""), error.localizedDescription)', 'and the reason is said when it cannot'),
    ('"COPYDATABASE": NSNumber(value: choice == .copy)', 'the button decides between copying and indexing in place'),
    ('"COPYDATABASEMODE": NSNumber(value: DatabaseCopyRule.always)', 'the copy is not asked a second time'),
    ('"async": NSNumber(value: true)', 'the import runs on a thread of the Activity list'),
    ('browser.droppedFiles.importFiles(files, options: [', 'the files go through the import of dropped files'),
    ('survey.files.paths + (unlisted.state == .on ? survey.files.unlisted : [])', 'the files the earlier database no longer lists come only when asked for'),
    ('survey.files.paths + (includingUnlisted ? survey.files.unlisted : [])', 'and without the dialog too'),
    ('LegacyDatabase.holding(imagesFolder:', 'an image folder chosen on the way to a database is read with the database beside it'),
    ('ask([legacy], openFolder: openFolder, database: database, browser: browser)', 'by the dialog of the command, which asks whether to copy or to link'),
    ('dialog.run() else { return false }', 'whoever asked for it is told when the dialog was cancelled'),
    ('browser.droppedFiles.addInBackground([folder], copying: copyingWholeFolder, started: started)', 'a folder without a database is imported whole'),
    ('LegacyStudiesImport.unlistedText(read.files, imported: unlisted.state == .on)', 'the line of the files no longer listed says what the box asks for'),
    ('@objc private func unlistedChosen(_ sender: Any?) {\n        if let survey { show(survey) }', 'and is shown again when the box changes'),
    ('onMainRunLoop { started(self.askForChosenFolder(legacy, in: browser)) }', 'asked from the main run loop, not from the main queue'),
    ('access.isHidden = read.files.unreadLinked.isEmpty', 'the linked files that could not be read have a button that asks for their folder'),
    ('for folder in LegacyDatabase.foldersHolding(survey.files.unreadLinked) {', 'a panel per disk'),
    ('if allowed { read() }', 'and the database is read again with the access given'),
    ('if files == 0 {', 'a database without a file to import says so'),
    ('name: .OsirixAddToDB', 'the notes wait for the studies to be added'),
    ('notes.notesMissing(comments: current', 'the notes only fill what is empty'),
    ('isLocked: study.lockedStudy?.boolValue ?? false)', 'the lock the study has here is looked at'),
    ('if missing.locks { study.lockedStudy = true }', 'a study locked in the earlier database is locked, and none is unlocked'),
    ('notes.begin(contents.studies, into: ObjectIdentifier(database))', 'the notes join those another import still has to bring, by database'),
    ('notes.studies(waitingIn: ObjectIdentifier(database))', 'the studies added to a database get the notes that wait in it'),
    ('notes.take(uid, in: ObjectIdentifier(database))', 'of every import that waits for them'),
    ('if files.isEmpty { withdrawNotes(of: waiting) }', 'an import without files leaves no notes waiting'),
    ('ReportAttachment.isReachable(stored: location', 'the studies that have a report before the import are known'),
    ('kept[uid] = Kept(location: location, copy: Self.copy(location, into: folder))', 'their documents are copied apart'),
    ('for (uid, report) in kept { autoreleasepool { giveBack(', 'and given back when an SR of the import took their place, cancelled or not'),
    ('guard kept[uid] == nil else { return false }', 'and not replaced by the document of the earlier application'),
    ('if DicomDatabaseReportsHaveSameContents(currentReport(ofStudyWithUID: uid, in: worker), report.location) { return true }', 'the document that came in the report SR is not attached again'),
    ('try StudyReports.attach(report.location, toStudyWithUID: uid, in: worker, importing: true)', 'the document of the earlier application is attached, to a locked study too, in place of the one of its SR'),
    ('AutoCleanupScope(preferences: preferences).includes(database.baseDirPath)', 'the limit of the automatic cleanup counts only where it applies'),
    ('} else if let limit = cleanupLimitCrossed(byCopying: needed) {', 'a copy that leaves less than that limit says so'),
    ('setButtons(copy: fits && (files > 0 || copiesUserFiles), link: files > 0)', 'copying is refused without room for it, and nothing is imported without files'),
    ('if let userFiles { Self.copy(userFiles, of: dialog.folder) }', 'the templates, presets and colour tables come with either button'),
    ('copiesUserFiles ? userFiles : nil', 'unless the box is taken off'),
    ('bringsUserFiles.isHidden = found == 0', 'and without any there is no box'),
    ('bringsUserFiles.state = .on', 'the box is checked at first'),
    ('bringsUserFiles.cell?.wraps = true', 'its count, at the end, is not cut off in the languages where the text takes two lines'),
    ('database.survey(isCancelled: { Task.isCancelled })', 'the folder is read off the main thread, and stops when another is chosen'),
], 'LegacyStudiesImport.swift')
prepare = source[source.index('private func prepareNotes('):]
prepare = prepare[:prepare.index('\n    }\n')]
if not prepare.index('createAlbums(') < prepare.index('applyNotes('):
    failures.append('the albums are not made before the notes are applied')
run = source[source.index('private func ask(_ folders: [LegacyDatabase]'):]
run = run[:run.index('\n    }\n')]
if not run.index('prepareNotes(') < run.index('importFiles('):
    failures.append('the albums are not made before the files are imported')

if source.count('completion: { self.notesEnded(waiting); reports.run() })') != 2:
    failures.append('the notes left are not withdrawn and the reports attached at the end of both ways to import')
withdraw = source[source.index('private func withdrawNotes('):]
withdraw = withdraw[:withdraw.index('\n    }\n')]
if not 0 < withdraw.find('applyNotes(') < withdraw.find('notes.end(waiting)'):
    failures.append('the notes are withdrawn before the studies whose notice is on its way get theirs')
dropped = (root / 'Horos/Sources/DroppedFilesImport.swift').read_text()
need(dropped, [('            job.run()\n            completion?()', 'the completion runs on the thread of the import, after it')], 'DroppedFilesImport.swift')
LEFT = 'Reports that were not imported: %@. The earlier database has them in %@.\n\nA report is not imported when its study has another report here, when its study was not imported, or when its file could not be found or read.'

# Nothing here or in the reader writes, moves or removes, but for the copies of
# the reports the studies had here, in the temporary folder of the open database.
COPIES = [
    'let folder = ((database.tempDirPath() ?? NSTemporaryDirectory()) as NSString).appendingPathComponent("reports-" + UUID().uuidString)',
    'let place = (folder as NSString).appendingPathComponent(UUID().uuidString)',
    'let copy = (place as NSString).appendingPathComponent((location as NSString).lastPathComponent)',
    'try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)',
    'try FileManager.default.copyItem(atPath: location, toPath: copy)',
    'keptFolder = folder',
    'defer { try? FileManager.default.removeItem(atPath: keptFolder) }',
]
need(source, [(line, 'the copies of the reports stay in their own temporary folder') for line in COPIES], 'LegacyStudiesImport.swift')
written = source
for line in COPIES:
    written = written.replace(line, '', 1)
reader = (root / 'Modules/IsiXStorage/Sources/LegacyDatabase.swift').read_text()
index = (root / 'Modules/IsiXStorage/Sources/LegacyFileIndex.swift').read_text()
for name, text in (('LegacyStudiesImport.swift', written), ('LegacyDatabase.swift', reader), ('LegacyFileIndex.swift', index)):
    for call in re.findall(r'\b(removeItem|moveItem|copyItem|createDirectory|createFile|write\(to|SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE)\b', text):
        failures.append(f'{name} calls {call}')
need(reader, [('SQLITE_OPEN_READONLY | SQLITE_OPEN_URI', 'the database is opened read-only'), ('"?immutable=1"', 'and as immutable when nothing has it open')],
     'LegacyDatabase.swift')

# The files the earlier database no longer lists: the texts that count them,
# offer them and say when none is left out are in every language's catalog.
TEXTS = [
    'Files in the folder that the database no longer lists, such as those of deleted studies: %@ (%@). They are left out unless you choose to import them too.',
    'Files in the folder that the database no longer lists, such as those of deleted studies: %@ (%@). They are imported too.',
    'Also import the files the database no longer lists',
    'Files the database links to that could not be read: %@, in %@. They are left out. Check that their disk is connected, or choose Allow Access… and select that folder.',
    'Allow Access…',
    'Allow Access',
    'Select the folder of the files the database links to, to let the application read them: %@',
    'Access to this folder could not be kept: %@',
    'No file of this database was found to import.',
    'Every file in the folder is imported, including those of studies deleted in the earlier application.',
    'This database does not record where its files are.',
    'Albums, comments, states, locks and report documents do not come with them.',
    'The studies are imported into the database that is open. The earlier database is only read: nothing in it is changed. Albums, comments, states and locks come with the studies.',
    'Reports: %@',
    'Reports whose file was not found: %@, in %@.',
    'Importing the reports...',
    'Copying these files leaves less than the %@ the automatic cleanup keeps free: it may delete studies that are neither locked nor in an album.',
]
TEXTS.append(LEFT)
TEXTS += [
    'Also copy report templates, 3D presets and colour tables: %@',
    'Report templates, 3D presets and colour tables that could not be copied: %@. They are still in %@.',
]
for text in TEXTS:
    if 'NSLocalizedString("%s", comment: "' % text.replace('\n', '\\n') not in source:
        failures.append(f'LegacyStudiesImport.swift does not show {text!r}')
for path in sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    language, strings = path.parent.stem, catalog(path.parent.stem)
    for text in TEXTS:
        translated = strings.get(text)
        if translated is None:
            failures.append(f'{language}: no entry for {text!r}')
        elif language != 'en' and translated == text:
            failures.append(f'{language}: {text!r} is not translated')
        elif translated.count('%@') != text.count('%@'):
            failures.append(f'{language}: {text!r} lost a placeholder')
choice = (root / 'Horos/Sources/ForeignDatabaseChoice.swift').read_text()
need(choice, [('LegacyStudiesImport.shared.importImagesFolder(folder, into: browser)', 'the import of a chosen Horos database leaves out what it no longer lists'),
              ('onMainRunLoop { importIntoCurrentDatabase(folder, browserWindow: databaseWindow) }', 'the import that waited for the first database starts from the main run loop')],
     'ForeignDatabaseChoice.swift')

if failures:
    print('\n'.join('FAIL: ' + failure for failure in failures))
    sys.exit(1)
print('ok: the command is in the Import submenu of %d languages, imports through the dropped-files path and only reads the earlier folder' % len(menus))
