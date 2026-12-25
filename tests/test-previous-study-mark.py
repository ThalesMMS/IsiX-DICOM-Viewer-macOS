#!/usr/bin/env python3
"""Which open 2D viewers say "Previous".

With studies of one patient open on different days, every study older than
the newest is marked; studies of the same day, a lone study, studies of other
patients and studies without a date are not. Patients are compared without
case, accents or width, as the viewers' study colours compare them.
HorosPreviousStudyMark itself is compiled and asked, with the label it draws:
its selector compares the entries it is given with each other, by the rule of
the module (PreviousStudyRule, IsiXImaging), whose own tests cover the
database as the reference.

The 2D viewer records the mark for every displayed viewer where it computes
the study colours, so opening, closing and switching a study update it, and
draws it only from the Base annotation level up, centred at the bottom; the
label is translated in every host catalog.

What a study is compared with is a choice of the Viewers pane,
PreviousExamReference: the newest study of the patient in the database the
study is in (0, registered), or the newest one open in a viewer (1). The
database is asked where the viewers are marked, never where a view draws, and
what it answered is kept until a database changes; a study a search brought
from another local database is looked up in its own database. A second check,
PreviousExamColoursLoneWindow (on as registered), gives a window alone on
screen the colours of a previous exam, so that its label and its colours say
the same; turned off, that window has the label only. A user who turned it
off has false stored, which is read before the registered value. A change of
either marks the viewers again and draws them again. Both controls are in the
pane's nib, once in each copy, under the check of the label, with their texts
in every catalog.

The mark and the colours are the windows', not the series list's: a build of
a list that is hidden makes no cell and marks the windows all the same
(SeriesListDock.build, IsiXImaging), so a window that opens, closes, comes
forward or changes its study is followed with the lists hidden too. The order
of a patient's studies, which the colour and the rank of each study go by, is
read from the database once for a patient (PatientStudyOrder, IsiXImaging) and
kept, with the newest study, until a database changes; the viewers are then
marked again, colours included.

A database changes for them when images arrive, when a study leaves, and when
a study that stays is given another date, another UID or another patient
(StudyMarkChanges, IsiXImaging): in the study list, by a merge of patients, by
its files read again. The marking hears of all of them at one place, the
changes every database context tells of, and again at the save of a context
that changed such an attribute; none of what writes them calls it.

A build of a list marks the windows once: not once for each view, and not
again in the series menu it builds after the marks. A window that closes is
left out of the marks by its viewer, after it stopped counting among the
displayed ones, not by its views, which may hear of the closing first; windows
that are all off screen then, which build nothing, are marked apart.

A check of the Viewers pane, ShowPreviousExamLabel (on by default), turns it
off: the label is drawn only while it is on, and a change redraws the open
viewers without touching their images. The check is in the pane's nib, once
in each of its copies, in the group of "Only display images of the same
patient", and its title fits its frame in every language.
"""
from pathlib import Path
import plistlib
import subprocess
import tempfile
import isix_modules  # the mark asks the rule of IsiXImaging
import process_graph_stand_in  # the 2D viewer's sources read the catalog's keys through PreferencesSource

root = Path(__file__).resolve().parents[1]

driver = r'''
import AppKit
import IsiXImaging
import IsiXPreferences

func check(_ condition: Bool, _ message: String) {
    if !condition { FileHandle.standardError.write(("FAIL: " + message + "\n").data(using: .utf8)!); exit(1) }
}
func day(_ text: String, _ hour: Int = 10) -> Any {
    var c = DateComponents(); c.calendar = Calendar(identifier: .gregorian)
    let p = text.split(separator: "-").map { Int($0)! }
    c.year = p[0]; c.month = p[1]; c.day = p[2]; c.hour = hour
    return c.date!
}
func previous(_ patients: [String], _ dates: [Any]) -> [Int] {
    Array(PreviousStudyMark.previousIndices(patients: patients, dates: dates))
}

check(previous(["P1"], [day("2026-10-19")]) == [], "a lone study")
check(previous(["P1", "P1"], [day("2026-10-19"), day("2025-03-01")]) == [1], "the older of two")
check(previous(["P1", "P1", "P1"], [day("2024-01-01"), day("2026-10-19"), day("2025-03-01")]) == [0, 2], "all but the newest")
check(previous(["P1", "P1"], [day("2026-10-19", 8), day("2026-10-19", 20)]) == [], "two studies of the same day")
check(previous(["P1", "P2"], [day("2026-10-19"), day("2025-03-01")]) == [], "another patient's study")
check(previous(["P1", "P1", "P2", "P2"], [day("2026-10-19"), day("2025-03-01"), day("2020-01-01"), day("2021-01-01")]) == [1, 2],
      "each patient's own newest")
check(previous(["P1", "P1"], [day("2026-10-19"), NSNull()]) == [], "a study without a date")
check(previous(["", ""], [day("2026-10-19"), day("2025-03-01")]) == [], "studies without a patient")
check(previous(["0", "0"], [day("2026-10-19"), day("2025-03-01")]) == [], "the placeholder patient")
check(previous(["ROSSI^MARIO", "rossi^mário"], [day("2026-10-19"), day("2025-03-01")]) == [1], "case and accents")

// A hidden list: no cell, and the windows are marked all the same.
check(SeriesListDock.build(windowVisible: true, windowClosing: false, listVisible: { false }) == .marks, "a hidden list marks the windows")
check(SeriesListDock.build(windowVisible: true, windowClosing: false, listVisible: { true }) == .cellsAndMarks, "a shown list")
check(SeriesListDock.build(windowVisible: false, windowClosing: false, listVisible: { false }) == .nothing, "a window off screen")
// The order of a patient's studies: one reading for every marking, until a database changes.
var orders = PatientStudyOrder.Kept<String>()
var readings = 0
func order() -> [String?] {
    orders.order(of: PatientStudyOrder.Patient(identifier: "P1", name: "ROSSI^MARIO"), in: "/database") {
        readings += 1
        return [PatientStudyOrder.Study(uid: "1.2", date: day("2025-03-01") as? Date), PatientStudyOrder.Study(uid: "1.3", date: day("2026-10-19") as? Date)]
    }
}
for _ in 0..<20 { check(order() == ["1.3", "1.2"], "newest first") }
check(readings == 1, "the order of a patient's studies is read \(readings) times for twenty markings")
orders.forgetAll()
check(order() == ["1.3", "1.2"] && readings == 2, "a changed database is read again")
// What is kept goes stale with the date and the identity of a study that stays, not with what an import or a note writes.
for attribute in ["date", "patientID", "patientUID", "name", "studyInstanceUID"] {
    check(StudyMarkChanges.makesStale(changed: ["comment", attribute]), "a study given another \(attribute)")
}
check(!StudyMarkChanges.makesStale(changed: ["comment", "stateText", "numberOfImages", "dateAdded", "dateOfBirth"]), "a note, or what an import writes")
// A context that changed one tells again at its save, once; the saves of an import tell nothing.
let unsaved = StudyMarkChanges.Unsaved<String>()
check(!unsaved.saved("import"), "a save without such a change")
unsaved.changed(in: "list")
check(!unsaved.saved("import") && unsaved.saved("list") && !unsaved.saved("list"), "the save of the context that changed a study, once")
// A window closed: the build of a remaining window on screen marks them all; none on screen, they are marked apart.
check(!SeriesListDock.marksApartAfterClosing(remainingWindowsVisible: [false, true]), "a remaining window on screen builds, and marks")
check(SeriesListDock.marksApartAfterClosing(remainingWindowsVisible: [false, false]), "remaining windows all off screen")
check(!SeriesListDock.marksApartAfterClosing(remainingWindowsVisible: [Bool]()), "no window left")

MainActor.assumeIsolated {
    let a = NSObject(), b = NSObject()
    PreviousStudyMark.setPrevious(true, for: a)
    check(PreviousStudyMark.isPrevious(a) && !PreviousStudyMark.isPrevious(b) && !PreviousStudyMark.isPrevious(nil), "recorded per viewer")
    PreviousStudyMark.setPrevious(false, for: a)
    check(!PreviousStudyMark.isPrevious(a), "cleared")
    let label = PreviousStudyMark.label
    check(label.frameSize.width > 60 && label.frameSize.height >= 18, "label size \(label.frameSize)")
    check(PreviousStudyMark.label === label, "the label is made once")
    // Nothing written, the factory settings registered as the application registers them: the database is the
    // reference, and a window alone on screen that shows a previous exam has its colours. Registered only, in
    // memory: nothing is stored in the preferences of this probe.
    check(!PreviousStudyMark.coloursLoneWindow, "nothing registered yet")
    let environment = PreferenceEnvironment(viewer: true, appStore: false, hostName: nil, graphicsMemory: 1 << 30)
    UserDefaults.standard.register(defaults: DefaultPreferences.defaults(in: environment) as? [String: Any] ?? [:])
    check(PreviousStudyMark.reference == .database, "the reference of a previous exam is the database until chosen otherwise")
    check(PreviousStudyMark.coloursLoneWindow, "a window alone on screen has the colours of a previous exam until turned off")
}
print("ok")
'''

with tempfile.TemporaryDirectory() as folder:
    main = Path(folder) / 'main.swift'
    main.write_text(driver)
    binary = Path(folder) / 'check'
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-module-cache-path', str(Path(folder) / 'modules'),
                    str(root / 'Horos/Sources/PreviousStudyMark.swift'), str(root / 'Horos/Sources/AnnotationOverlay.swift'),
                    str(root / 'Horos/Sources/ROICanvas.swift'), str(main),
                    *isix_modules.module_flags('IsiXImaging', Path(folder) / 'isix'),
                    *process_graph_stand_in.swift_flags(Path(folder) / 'isix'), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)


def fail(message):
    print('FAIL:', message)
    raise SystemExit(1)


# -computeColor is Swift (DCMView+Geometry.swift); what it does to the open
# viewers is ViewerStudyColouring's.
geometry = (root / 'Horos/Sources/DCMView+Geometry.swift').read_text()
colouring = (root / 'Horos/Sources/ViewerStudyColouring.swift').read_text()
compute = colouring[colouring.index('    static func mark('):]
compute = compute[:compute.index('\n    }\n')]
if 'let changed = markPrevious(viewers)' not in compute \
        or 'MainActor.assumeIsolated { ViewerWindowBorder.windowsChanged(among: changed) }' not in compute:
    fail('computeColor does not record the previous exams, or a viewer whose mark changed keeps the colours of its former mark')
if compute.index('markPrevious(viewers)') > compute.index('guard windows.contains(where: \\.showsSeries) else { return }'):
    fail('the mark is recorded only when there are studies to colour')
# The colours go by the order of the patient's studies, which every marking
# asks for: the database is read for it once for a patient, as for the newest
# study, and never in the marking itself.
if 'studiesNewestFirst(ofPatientOf: patientStudy[patient])' not in compute or 'objects(forEntity' in compute \
        or 'NSPredicate(' in compute:
    fail('marking the viewers reads the studies of the patient from the database at every asking')
# Each window among the studies of its own patient: the patient of the view
# that asks does not rank the windows of another one.
if 'PatientStudyOrder.marks(of: windows, colourCount: colors.count) { patient in' not in compute \
        or 'studiesNewestFirst(ofPatientOf: study)' in compute or 'StudyColour.marks(' in compute \
        or 'let patient = shown.map { PatientStudyOrder.Patient(identifier: $0.patientUID, name: $0.name) }' not in compute \
        or 'guard let mark else { continue }' not in compute:
    fail('the windows of every patient are ranked among the studies of the patient of the view that asks')
ordered = colouring[colouring.index('    private static func studiesNewestFirst(ofPatientOf study: DicomStudy?) -> [String?] {'):]
ordered = ordered[:ordered.index('\n    }\n')]
if 'return studyOrders.order(of: patient, in: database.baseDirPath ?? "") {' not in ordered \
        or ordered.index('objects(forEntity:') < ordered.index('studyOrders.order(of: patient') \
        or 'PatientStudyOrder.Patient(identifier: study?.patientUID, name: study?.name)' not in ordered:
    fail('the order of the studies of a patient is read from the database at every marking instead of once for a patient')
if 'predicate: patient.studiesPredicate)' not in ordered or 'BEGINSWITH' in colouring or 'NSPredicate(format: "(name' in colouring:
    fail('the studies of a patient are found by the beginning of its identifier, which takes those of another patient')
# So are those of the next and previous series, the Series menu of the MPR and
# the series menu and list of the 2D viewer: with the identifier "-12345-" they
# listed, and opened in the same window, the series of the patient "-12345-1-".
for name, signature in (('ViewerOpener+Navigation.swift', '    func loadNextSeries('), ('MPRController.swift', '    private func patientStudies(of study: DicomStudy)'),
                        ('ViewerController+SeriesPopup.swift', '    func patientStudies(of study: DicomStudy, ')):
    text = (root / 'Horos/Sources' / name).read_text()
    lookup = text[text.index(signature):]
    lookup = lookup[:lookup.index('\n    }\n')]
    if 'PatientStudyOrder.Patient(identifier: study' not in lookup or '.studiesPredicate' not in lookup \
            or 'BEGINSWITH' in lookup or 'format: "(name' in lookup:
        fail('%s finds the studies of a patient by the beginning of its identifier, which takes those of another patient' % name)
if ordered.index('let history = browser?.comparativeStudies') > ordered.index('studyOrders.order(of: patient'):
    fail("the browser's history of the patient, which has the distant studies, no longer comes before the database")
previous = colouring[colouring.index('    static func markPrevious('):]
previous = previous[:previous.index('\n    }\n')]
if 'let reference = PreviousStudyMark.reference' not in previous \
        or 'PreviousStudyRule.previousIndices(among: studies, reference: reference)' not in previous \
        or 'PreviousStudyMark.setPrevious(isPrevious, for: viewer)' not in previous:
    fail('the previous exams are not marked by the rule of the module over the reference the Viewers pane has')
if 'newestInDatabase: reference == .database ? study.flatMap { newestStudyDate(ofPatientOf: $0) } : nil' not in previous:
    fail('the database is asked when it is not the reference, or not asked when it is')
lookup = colouring[colouring.index('    private static func newestStudyDate(ofPatientOf study: DicomStudy) -> Date? {'):]
lookup = lookup[:lookup.index('\n    }\n')]
if 'FederatedStudySearch.origin(of: study, besides: shown) ?? shown' not in lookup:
    fail('the newest study of a patient is not looked up in the database the study is in')
if 'return newestStudies.newest(of: patient, in: database.baseDirPath ?? "") {' not in lookup \
        or lookup.index('objects(forEntity:') < lookup.index('newestStudies.newest(of: patient'):
    fail('the database is read at every marking instead of once for a patient')
watched = colouring[colouring.index('    private static func watchDatabases() {'):]
changed = watched[watched.index('    private nonisolated static func databaseChanged() {'):]
watched = watched[:watched.index('\n    }\n')]
deletes = colouring[colouring.index('    private nonisolated static func deletesStudy(_ note: Notification) -> Bool {'):]
deletes = deletes[:deletes.index('\n    }\n')]
if 'forName: .OsirixAddToDB' not in watched or 'forName: .NSManagedObjectContextObjectsDidChange' not in watched \
        or 'guard edited || ViewerStudyColouring.deletesStudy(note) else { return }' not in watched \
        or 'NSDeletedObjectsKey' not in deletes or '$0 is DicomStudy' not in deletes or 'watchDatabases()' not in previous:
    fail('what was read of a database is kept when images arrive in it or a study leaves it')
# A study that stays and is given another date, UID or patient: told by the
# database contexts themselves, with the attributes written to each study, so
# the study list's edits, a merge of patients and files read again need no
# call. Only the studies among the changed objects are asked, and a save
# costs one lookup unless its context changed such an attribute.
edits = colouring[colouring.index('    private nonisolated static func editsStudy(_ note: Notification) -> Bool {'):]
edits = edits[:edits.index('\n    }\n')]
if 'let edited = ViewerStudyColouring.editsStudy(note)' not in watched or 'NSUpdatedObjectsKey' not in edits \
        or 'guard let study = object as? DicomStudy else { return false }' not in edits \
        or 'StudyMarkChanges.makesStale(changed: study.changedValuesForCurrentEvent().keys)' not in edits:
    fail('what was read of a database is kept when a study is given another date, another UID or another patient')
# A study that enters without images, as the marker of an album does, is told
# as an edit is; the studies of an import come with their images, which tell.
inserts = colouring[colouring.index('    private nonisolated static func insertsStudyAlone(_ note: Notification) -> Bool {'):]
inserts = inserts[:inserts.index('\n    }\n')]
if 'let edited = ViewerStudyColouring.editsStudy(note) || ViewerStudyColouring.insertsStudyAlone(note)' not in watched \
        or 'NSInsertedObjectsKey' not in inserts or 'inserted.contains(where: { $0 is DicomStudy })' not in inserts \
        or 'return !inserted.contains(where: { $0 is DicomImage })' not in inserts:
    fail('a study put in a database without images keeps what was read of its patient, or every import is told twice')
if colouring.count('NSInsertedObjectsKey') != 1 or 'NSRefreshedObjectsKey' in colouring:
    fail('every object an import inserts or refreshes is looked at: the images that arrive already tell of it')
if 'forName: .NSManagedObjectContextDidSave' not in watched \
        or 'if edited, let context = note.object as? NSManagedObjectContext { unsaved.changed(in: ObjectIdentifier(context)) }' not in watched \
        or 'guard let context = note.object as? NSManagedObjectContext, unsaved.saved(ObjectIdentifier(context)) else { return }' not in watched:
    fail('a context that changed the date or the patient of a study does not tell again when it saves, or every save does')
if watched.count('ViewerStudyColouring.databaseChanged()') != 3 or colouring.count('databaseChanged()') != 4:
    fail('a change of a database does not go by the one path that forgets what was read and marks the viewers again')
changed = changed[:changed.index('\n    }\n')]
forgotten = colouring[colouring.index('    private static func forgetDatabases() {'):]
forgotten = forgotten[:forgotten.index('\n    }\n')]
if 'newestStudies.forgetAll()' not in forgotten or 'studyOrders.forgetAll()' not in forgotten:
    fail('a change of a database keeps the newest study of a patient, or the order of its studies')
# What was read is forgotten at once and again when the viewers are marked,
# colours included: a viewer may have answered the change in between.
if changed.count('forgetDatabases()') != 2 or 'markDisplayedViewers(asking: asking)' not in changed \
        or 'registry.frontMostDisplayedViewer(on: nil) ?? registry.displayedViewers.first' not in changed \
        or changed.rindex('forgetDatabases()') > changed.index('markDisplayedViewers(asking: asking)'):
    fail('a change of a database does not mark the viewers again over what it has now')
asking = colouring[colouring.index('    static func markDisplayedViewers(asking viewer: ViewerController) {'):]
asking = asking[:asking.index('\n    }\n')]
if 'viewer.imageView()?.computeColor()' not in asking:
    fail('the displayed viewers are not marked as a view of the asking viewer marks them')
if 'ViewerStudyColouring.mark(' not in geometry[geometry.index('    @objc(computeColor)'):]:
    fail('computeColor does not compute the study colours')

text = (root / 'Horos/Sources/DCMView+WindowLevel+Coordinates.swift').read_text()
draw = text[text.index('public dynamic func drawTextualData(_ size: NSRect, annotationsLevel'):]
draw = draw[:draw.index('@objc(drawTextualData::)')]
# The label is drawn where the window shows a previous exam
# (SeriesListPresenter.showsPreviousStudy(in:), over the mark recorded above);
# the frame, the fill of its series in the list and the colour of its series'
# number go by the study the window stands for (windowStudy(of:)), over the
# same mark, so the three colours never name two studies, and a window never
# has the colours of a previous exam without the label. Neither asks a
# database: drawing reads the mark.
LABEL = 'if let viewer2D, PreviousStudyMark.isEnabled, SeriesListPresenter.showsPreviousStudy(in: viewer2D) {'
if LABEL not in draw or 'self.horosDraw(label, bounds:' not in draw[draw.index(LABEL):]:
    fail('drawTextualData does not draw the mark')
if draw.index(LABEL) < draw.index('} else if annotations > annotGraphics {'):
    fail('the mark is drawn below the Base annotation level')
if 'let windowStudy = viewer2D.map { SeriesListPresenter.windowStudy(of: $0) } ?? .current' not in draw[:draw.index(LABEL)] \
        or 'SeriesListIdentification.badge(number: seriesNumber, study: windowStudy)' not in draw[:draw.index(LABEL)]:
    fail('the number of the series is not drawn for the study of the window')
if 'PreviousStudyMark.isPrevious(' in draw:
    fail('the label is drawn by the mark alone, apart from the frame, the fill and the number')
if 'objects(forEntity' in draw or 'markPrevious(' in draw or 'computeColor()' in draw:
    fail('drawing the texts of a view asks the database or marks the viewers')
presenter = (root / 'Horos/Sources/SeriesListPresenter.swift').read_text()
# The marks do not wait for a list to show: a build of a hidden list marks the
# windows before it returns, without a cell, and every change of the windows
# (one opens, closes, goes to the Dock, comes forward, changes its study or
# its Space) builds the lists of the others.
built = presenter[presenter.index('    func build(showSelected: Bool, selectionOnly: Bool = false) {'):]
built = built[:built.index('\n    }\n')]
HIDDEN = 'if steps == .marks {\n            ViewerStudyColouring.markDisplayedViewers(asking: viewer)\n            return\n        }'
if 'let steps = SeriesListDock.build(windowVisible: viewer.window?.isVisible == true, windowClosing: viewer.horos_windowWillClose) {' \
        not in built or HIDDEN not in built or 'if steps == .nothing { return }' not in built:
    fail('a build of a hidden series list does not mark the windows: "Previous" and the frame wait for the list to show')
if built.index(HIDDEN) > built.index('fillCells(showSelected:') or 'isListVisible() == false' in built:
    fail('a hidden series list makes its cells, or returns before the windows are marked')
# A shown list marks the windows once in a build, after its cells and before
# the series menu, which reads the marks for the highlight of the window's
# study: not once for each view of the window, and not again in the menu.
shown = built[built.index('fillCells(showSelected:'):]
if shown.count('ViewerStudyColouring.markDisplayedViewers(asking: viewer)') != 1 or 'viewer.buildSeriesPopup()' not in shown \
        or shown.index('ViewerStudyColouring.markDisplayedViewers(asking: viewer)') > shown.index('viewer.buildSeriesPopup()') \
        or shown.index('if outcome.noStudy { return }') > shown.index('ViewerStudyColouring.markDisplayedViewers(asking: viewer)'):
    fail('a shown series list no longer marks the windows after its cells, before the series menu')
series_menu = (root / 'Horos/Sources/ViewerController+SeriesPopup.swift').read_text()
if 'computeColor()' in presenter or 'computeColor()' in series_menu or 'ViewerStudyColouring.' in series_menu:
    fail('a build of the series list marks the windows more than once: for each view, or again in the series menu')
if series_menu.count('horos_needsToBuildSeriesPopupMenu = true') != 0 or presenter.count('horos_needsToBuildSeriesPopupMenu = true') != 1 \
        or built.index('horos_needsToBuildSeriesPopupMenu = true') > built.index(HIDDEN):
    fail('the series menu may be asked to build without a build of the series list, which is what marks the windows')
# A window that closes: its views do not mark the windows, since a view made
# with its window hears of the closing before the viewer, which still counts
# as displayed then. The viewer has the remaining ones marked once it left the
# register: by their builds, or apart when none of them is on screen.
closing_view = (root / 'Horos/Sources/DCMView+WindowLevel.swift').read_text()
closing_view = closing_view[closing_view.index('    dynamic func windowWillClose(_ notification: NSNotification!) {'):]
closing_view = closing_view[:closing_view.index('\n    }\n')]
if 'computeColor()' in closing_view or 'ViewerStudyColouring.' in closing_view or 'self.prepareToRelease()' not in closing_view:
    fail('a view marks the windows when its window closes, while its viewer may still count as displayed')
closing = (root / 'Horos/Sources/ViewerSessionGraph+WindowLife.swift').read_text()
LEFT = 'ViewerWindowBorder.windowClosed(viewer, remaining: registry.isClosingAllWindows ? [] : registry.displayedViewers)'
if LEFT not in closing or closing.index('viewer.horos_windowWillClose = true') > closing.index(LEFT) \
        or closing.index('registry.viewerWillClose(viewer)') > closing.index(LEFT) \
        or closing.index('registry.unregister(viewer)') > closing.index(LEFT):
    fail('the windows that remain are marked before the closing one stopped counting among the displayed ones')
closed = (root / 'Horos/Sources/ViewerWindowBorder.swift').read_text()
closed = closed[closed.index('    public static func windowClosed(_ viewer: ViewerController, remaining: [ViewerController]) {'):]
closed = closed[:closed.index('\n    }\n')]
APART = ('if SeriesListDock.marksApartAfterClosing(remainingWindowsVisible: remaining.map { $0.window?.isVisible == true }),\n'
         '           let asking = remaining.first {\n            ViewerStudyColouring.markDisplayedViewers(asking: asking)')
if 'windowsChanged(among: remaining)' not in closed or APART not in closed \
        or closed.index('windowsChanged(among: remaining)') > closed.index(APART):
    fail('the windows a closed one leaves are not built again, or not marked when none of them is on screen to build')
again_border = (root / 'Horos/Sources/ViewerWindowBorder.swift').read_text()
again_border = again_border[again_border.index('    public static func windowsChanged(among viewers: [ViewerController]) {'):]
again_border = again_border[:again_border.index('\n    }\n')]
if 'view.needsDisplay = true' not in again_border \
        or 'viewer.seriesListPresenter.build(showSelected: false, selectionOnly: true)' not in again_border:
    fail('windows whose frame changed do not draw again, or their lists are not built again, which marks them')
study = presenter[presenter.index('static func windowStudy(of viewer: ViewerController) -> SeriesIdentity.Study {'):]
study = study[:study.index('\n    }\n')]
if 'let marked = SeriesListIdentification.study(of: viewer)' not in study or 'WindowFrameRule.study(severalOnScreen:' not in study \
        or 'marked: marked, studies: graph.windowStudies,' not in study \
        or 'coloursLoneWindow: PreviousStudyMark.coloursLoneWindow)' not in study:
    fail('the study of a window is not ruled over its mark, the windows on screen, the study it was opened with and the choice '
         'of the colours of a window alone on screen')
shows = presenter[presenter.index('static func showsPreviousStudy(in viewer: ViewerController) -> Bool {'):]
shows = shows[:shows.index('\n    }\n')]
if 'let marked = SeriesListIdentification.study(of: viewer)' not in shows \
        or 'WindowFrameRule.showsPreviousStudy(severalOnScreen: graph.registry.severalViewersAreOnScreen, marked: marked,' not in shows:
    fail('"Previous" is not ruled over the mark of the window and the windows on screen')
border = (root / 'Horos/Sources/ViewerWindowBorder.swift').read_text()
if 'coloursLoneWindow: PreviousStudyMark.coloursLoneWindow) {' not in border[border.index('switch WindowFrameRule.frame('):]:
    fail('the frame of a window is not given the choice of the colours of a window alone on screen')
identification = (root / 'Horos/Sources/SeriesListIdentification.swift').read_text()
if 'PreviousStudyMark.isPrevious(viewer) ? .previous : .current' not in identification \
        or 'return color(of: SeriesListPresenter.windowStudy(of: window))' not in identification:
    fail('the colour of the number of a series is not that of the study of its window')
import sys  # noqa: E402
sys.path.insert(0, str(Path(__file__).resolve().parent))
import default_preferences  # noqa: E402
if default_preferences.registered().get('ShowPreviousExamLabel') is not True:
    fail('ShowPreviousExamLabel is not on by default')
reference = default_preferences.registered().get('PreviousExamReference')
if type(reference) is not int or reference != 0:
    fail('the database is not the registered reference of a previous exam')
if default_preferences.registered().get('PreviousExamColoursLoneWindow') is not True:
    fail('a window alone on screen does not have the colours of a previous exam as registered')
mark = (root / 'Horos/Sources/PreviousStudyMark.swift').read_text()
if 'defaultsKey = ViewerPreferences.showPreviousExamLabel.name' not in mark \
        or 'PreferencesSource.process.preferences[ViewerPreferences.showPreviousExamLabel]' not in mark:
    fail('the mark does not read ShowPreviousExamLabel')
if 'PreviousStudyRule.Reference(stored: PreferencesSource.process.preferences[ViewerPreferences.previousExamReference])' not in mark \
        or 'PreferencesSource.process.preferences[ViewerPreferences.previousExamColoursLoneWindow]' not in mark:
    fail('the mark does not read the reference of a previous exam, or the colours of a window alone on screen')
marks = (root / 'Modules/IsiXPreferences/Sources/PreferenceChange.swift').read_text()
responder = (root / 'Horos/Sources/PreferenceChangeResponder.swift').read_text()
redraw = responder[responder.index('if change.viewerRedraw {'):]
redraw = redraw[:redraw.index('\n        if ')]
if 'viewerRedraw = compared.switchChanged(ViewerPreferences.showPreviousExamLabel)' not in marks \
        or 'showPreviousExamLabel' in marks[marks.index('viewerRefresh = compared'):marks.index('viewerRedraw = compared')] \
        or 'needsDisplay = true' not in redraw or 'needsDisplayUpdate' in redraw:
    fail('a change of the check does not redraw the viewers, or reloads their images')
if 'previousStudyMarks = compared.integerChanged(ViewerPreferences.previousExamReference)' not in marks \
        or '|| compared.switchChanged(ViewerPreferences.previousExamColoursLoneWindow)' not in marks \
        or 'if change.previousStudyMarks {\n            ViewerStudyColouring.previousStudySettingsChanged(among: viewers.displayedViewers)' not in responder:
    fail('a change of the reference of a previous exam, or of the colours of a window alone on screen, does not mark the viewers again')
again = colouring[colouring.index('    static func previousStudySettingsChanged(among viewers: [ViewerController]) {'):]
again = again[:again.index('\n    }\n')]
if 'markPrevious(viewers)' not in again or 'ViewerWindowBorder.windowsChanged(among: viewers)' not in again:
    fail('the viewers are not marked and drawn again when the Viewers pane changes what a previous exam is')
import xml.etree.ElementTree as ET
nibs = sorted(root.glob('Horos/Resources/*.lproj/OSIViewerPreferencePanePref.xib'))
nibs += sorted(root.glob('Preference Panes/OSIViewerPreferencePane/*.lproj/OSIViewerPreferencePanePref.xib'))
if len(nibs) < 10:
    fail(f'{len(nibs)} copies of the Viewers pane')
width = None
for nib in nibs:
    tree = ET.parse(nib).getroot()
    checks = [button for button in tree.iter('button')
              if button.find('.//binding[@name="value"][@keyPath="values.ShowPreviousExamLabel"]') is not None]
    if len(checks) != 1:
        fail(f'{nib.parent.name}: {len(checks)} checks bound to ShowPreviousExamLabel')
        continue
    anchors = [box for box in tree.iter('box')
               if box.find('.//binding[@keyPath="values.onlyDisplayImagesOfSamePatient"]') is not None]
    if not anchors or checks[0] not in list(anchors[0].iter('button')):
        fail(f'{nib.parent.name}: the check is not in the group of "Only display images of the same patient"')
    rect = checks[0].find('rect')
    width = float(rect.get('width')) if width is None else min(width, float(rect.get('width')))
    # The reference and the colours of a window alone on screen: once each, in the same group, under the check.
    popups = [popup for popup in tree.iter('popUpButton')
              if popup.find('.//binding[@name="selectedTag"][@keyPath="values.PreviousExamReference"]') is not None]
    lone = [button for button in tree.iter('button')
            if button.find('.//binding[@name="value"][@keyPath="values.PreviousExamColoursLoneWindow"]') is not None]
    if len(popups) != 1 or len(lone) != 1:
        fail(f'{nib.parent.name}: {len(popups)} pop-ups bound to PreviousExamReference, {len(lone)} checks to PreviousExamColoursLoneWindow')
        continue
    if popups[0] not in list(anchors[0].iter('popUpButton')) or lone[0] not in list(anchors[0].iter('button')):
        fail(f'{nib.parent.name}: the settings of the previous exams are not in the group of the check of the label')
    if [item.get('tag', '0') for item in popups[0].iter('menuItem')] != ['0', '1']:
        fail(f'{nib.parent.name}: the pop-up of the reference does not offer the database (0), then the open viewers (1)')
    below = [float(view.find('rect').get('y')) for view in (popups[0], lone[0])]
    if not float(rect.get('y')) > below[0] > below[1]:
        fail(f'{nib.parent.name}: the settings of the previous exams are not under the check of the label, one row each')

titles = []
for catalog in sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    raw = catalog.read_bytes()
    text = raw.decode('utf-16' if raw[:2] in (b'\xff\xfe', b'\xfe\xff') else 'utf-8')
    found = [line for line in text.splitlines() if line.startswith('"Show \\"Previous\\" on older studies" = "')]
    if not found:
        fail(f'{catalog.parent.name} has no title for the check')
    titles.append(found[0].split('" = "', 1)[1].rsplit('";', 1)[0].replace('\\"', '"'))
measure = r'''
import AppKit
let width = CGFloat(Double(CommandLine.arguments[1])!)
for title in CommandLine.arguments.dropFirst(2) {
    let check = NSButton(checkboxWithTitle: title, target: nil, action: nil)
    if check.fittingSize.width > width { print("too wide: \(title) \(check.fittingSize.width)"); exit(1) }
}
'''
with tempfile.TemporaryDirectory() as folder:
    (Path(folder) / 'measure.swift').write_text(measure)
    subprocess.run(['xcrun', 'swiftc', '-module-cache-path', str(Path(folder) / 'modules'), str(Path(folder) / 'measure.swift'),
                    '-o', str(Path(folder) / 'measure')], check=True)
    if subprocess.run([str(Path(folder) / 'measure'), str(width)] + titles).returncode:
        fail('the title of the check does not fit its place')

for catalog in sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    with open(catalog, 'rb') as handle:
        try:
            table = plistlib.load(handle)
        except Exception:
            raw = catalog.read_bytes()
            table = {}
            text = raw.decode('utf-16' if raw[:2] in (b'\xff\xfe', b'\xfe\xff') else 'utf-8')
            for line in text.splitlines():
                if line.startswith('"Previous" = "'):
                    table['Previous'] = line.split('" = "', 1)[1].rsplit('";', 1)[0]
    value = table.get('Previous')
    if not value:
        fail(f'{catalog.parent.name} has no "Previous"')
    if catalog.parent.name not in ('en.lproj',) and value == 'Previous':
        fail(f'{catalog.parent.name} leaves "Previous" in English')
    if catalog.parent.name == 'it-IT.lproj' and value != 'Precedente':
        fail(f'Italian says {value!r}, not "Precedente"')
SETTINGS = ['"Previous" means older than:', "The patient's newest study in the database",
            "The patient's newest study open in a viewer", "Use the previous study's color even when its viewer is alone on screen"]
for catalog in sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    table = plistlib.loads(subprocess.check_output(['plutil', '-convert', 'binary1', '-o', '-', str(catalog)]))
    for text in SETTINGS:
        value = table.get(text)
        if not value:
            fail(f'{catalog.parent.name} has no text for {text!r}')
        if (catalog.parent.name == 'en.lproj') != (value == text):
            fail(f'{catalog.parent.name} says {value!r} for {text!r}')
print('ok: previous exams marked by patient and day against the database or the open viewers, with the series list shown or hidden, '
      'the order of the studies read once for a patient, drawn from the Base level while the '
      'Viewers pane check is on, with the settings of the reference and of a window alone on screen in every nib and catalog')
