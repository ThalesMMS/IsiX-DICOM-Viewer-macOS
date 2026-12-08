//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import CoreData
import IsiXImaging

/// The marks the open viewers show for the studies of one patient: «Previous»
/// on the previous exams, and a colour and a date rank for each study when
/// several are open.
///
/// Which studies are previous exams is PreviousStudyRule's (IsiXImaging), over
/// the reference the Viewers pane has. With the database as the reference, the
/// date of the newest study of each patient is read from the database its
/// study is in, once. The colour and the rank of a study go by the order of
/// the patient's studies (PatientStudyOrder, IsiXImaging), read once too from
/// the database the browser shows. Both are kept until images arrive in a
/// database, a study leaves one or enters one without images, or a study that
/// stays changes its date, its own UID or what its patient is found by
/// (StudyMarkChanges, IsiXImaging), and the viewers are then marked again.
/// Each window is ranked among the studies of its own patient.
/// Marking, which the viewers ask for at every opening, change of series,
/// build of a series list and window that comes forward, several times each,
/// reads no database for a patient already asked about.
///
/// The marks are the windows', not the series list's: a viewer whose list is
/// hidden asks for them where a shown list does (`markDisplayedViewers(asking:)`).
@MainActor
enum ViewerStudyColouring {
    /// The date of the newest study of each patient asked about, by the
    /// folder of its database.
    private static var newestStudies = PreviousStudyRule.NewestStudies<String>()
    /// The studies of each patient asked about, newest first, by the folder
    /// of the database the browser shows.
    private static var studyOrders = PatientStudyOrder.Kept<String>()
    private static var databaseObservations: [any NSObjectProtocol] = []
    private static var marksAgainSoon = false

    /// Marks `viewers`, sorted from the most recent study, each among the
    /// studies of its own patient. `study` is the one of the view that asks:
    /// it does not decide the order for the windows of another patient.
    static func mark(_ viewers: [ViewerController], patientOf study: DicomStudy?) {

        // A list may be what asks for the marks, after it coloured its cells:
        // the viewers whose mark changed draw and recolour once it is done.
        let changed = markPrevious(viewers)
        if !changed.isEmpty {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ViewerWindowBorder.windowsChanged(among: changed) }
            }
        }

        for v in viewers {
            for case let view as DCMView in v.imageViews() ?? [] {
                view.studyColorR = 0
                view.studyColorG = 0
                view.studyColorB = 0
                view.studyDateIndex = UInt(NSNotFound)
                view.needsDisplay = true
            }
        }

        // Each window among the studies of its own patient: the windows on
        // screen may be of several, and the patient of the view that asks
        // does not rank the others (PatientStudyOrder.marks, IsiXImaging).
        var patientStudy: [PatientStudyOrder.Patient: DicomStudy] = [:]
        let windows = viewers.map { v -> PatientStudyOrder.Window in
            let shown: DicomStudy? = v.currentStudy()
            let patient = shown.map { PatientStudyOrder.Patient(identifier: $0.patientUID, name: $0.name) }
            if let patient, let shown, patientStudy[patient] == nil { patientStudy[patient] = shown }
            return PatientStudyOrder.Window(study: v.studyInstanceUID(), patient: patient,
                                            showsSeries: shown != nil && v.currentSeries() != nil)
        }
        guard windows.contains(where: \.showsSeries) else { return }
        let colors: [Any] = ViewerController.studyColors()?.map { $0 } ?? []
        let marks = PatientStudyOrder.marks(of: windows, colourCount: colors.count) { patient in
            studiesNewestFirst(ofPatientOf: patientStudy[patient])
        }
        for (v, mark) in zip(viewers, marks) {
            guard let mark else { continue }
            let boxColor = mark.colourIndex.map { colors[$0] as? NSColor } ?? nil
            for case let view as DCMView in v.imageViews() ?? [] {
                view.studyColorR = Float(boxColor?.redComponent ?? 0)
                view.studyColorG = Float(boxColor?.greenComponent ?? 0)
                view.studyColorB = Float(boxColor?.blueComponent ?? 0)
                view.studyDateIndex = UInt(bitPattern: mark.dateIndex ?? NSNotFound)
                view.needsDisplay = true
            }
        }
    }

    /// Marks the displayed viewers as a view of `viewer` asks, among the
    /// studies of its patient: for a viewer whose series list is hidden,
    /// which makes no cell and has the marks all the same, and after a
    /// database changed.
    static func markDisplayedViewers(asking viewer: ViewerController) {
        viewer.imageView()?.computeColor()
    }

    // MARK: - The order of the studies

    /// The UIDs of the studies of the patient of `study`, newest first: the
    /// browser's history, with the distant studies, when it is this
    /// patient's, else every study of the patient in the database the browser
    /// shows, which is read the first time the patient is asked about.
    private static func studiesNewestFirst(ofPatientOf study: DicomStudy?) -> [String?] {
        let browser = PreferencesSource.process.processGraph.currentBrowser
        let comparativeUID = browser?.comparativePatientUID as NSString?
        if let comparativeUID, let patientUID = study?.patientUID,
           comparativeUID.compare(patientUID, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame,
           let history = browser?.comparativeStudies {
            // The distant studies of the history are not database objects: their UIDs are read by key.
            return history.map { ($0 as AnyObject).value(forKey: "studyInstanceUID") as? String }
        }
        guard let database = browser?.database else { return [] }
        let patient = PatientStudyOrder.Patient(identifier: study?.patientUID, name: study?.name)
        return studyOrders.order(of: patient, in: database.baseDirPath ?? "") {
            // The patient's own studies, by the whole identifier: not those of
            // an identifier that begins with it (PatientStudyOrder.Patient).
            // A fetch that fails is logged by the database and answers nothing: the patient has no study to rank.
            let found = database.objects(forEntity: database.studyEntity(), predicate: patient.studiesPredicate) as [Any]?
            return (found as? [DicomStudy] ?? []).map { PatientStudyOrder.Study(uid: $0.studyInstanceUID, date: $0.date) }
        }
    }

    // MARK: - Previous exams

    /// Records which of `viewers` show a previous exam: a study older than
    /// the newest one of its patient, in the database the study is in or among
    /// the studies of `viewers`, as the Viewers pane has it. Returns those
    /// whose mark changed.
    @discardableResult
    static func markPrevious(_ viewers: [ViewerController]) -> [ViewerController] {
        watchDatabases()
        let reference = PreviousStudyMark.reference
        let studies = viewers.map { viewer -> PreviousStudyRule.OpenStudy in
            let study: DicomStudy? = viewer.currentStudy()
            return PreviousStudyRule.OpenStudy(patient: study?.patientUID ?? "", date: study?.date,
                                               newestInDatabase: reference == .database ? study.flatMap { newestStudyDate(ofPatientOf: $0) } : nil)
        }
        let previous = PreviousStudyRule.previousIndices(among: studies, reference: reference)
        var changed: [ViewerController] = []
        for (index, viewer) in viewers.enumerated() {
            let isPrevious = previous.contains(index)
            if PreviousStudyMark.isPrevious(viewer) != isPrevious { changed.append(viewer) }
            PreviousStudyMark.setPrevious(isPrevious, for: viewer)
        }
        return changed
    }

    /// The date of the newest study of the patient of `study` in the database
    /// `study` is in: its own one for a study a search brought from another
    /// local database, which the database the browser shows does not have.
    /// The database is read the first time a patient is asked about.
    private static func newestStudyDate(ofPatientOf study: DicomStudy) -> Date? {
        guard let patient: String = study.patientUID else { return nil }
        let shown: DicomDatabase? = PreferencesSource.process.processGraph.currentBrowser?.database
        guard let database = FederatedStudySearch.origin(of: study, besides: shown) ?? shown else { return nil }
        return newestStudies.newest(of: patient, in: database.baseDirPath ?? "") {
            // A fetch that fails is logged by the database and answers nothing: no study is newer.
            let predicate = NSPredicate(format: "(patientUID ==[cd] %@)", argumentArray: [patient])
            let found = database.objects(forEntity: database.studyEntity(), predicate: predicate) as [Any]?
            return (found ?? []).map { ($0 as? DicomStudy)?.date }
        }
    }

    /// The Viewers pane changed what a previous exam is compared with, or the
    /// colours of a window alone on screen: `viewers` are marked again, draw
    /// their frames and labels again and recolour their lists.
    static func previousStudySettingsChanged(among viewers: [ViewerController]) {
        markPrevious(viewers)
        ViewerWindowBorder.windowsChanged(among: viewers)
    }

    // MARK: - The databases

    /// Follows the databases from the first marking on: images that arrive
    /// may be a newer study of a patient, a study that is deleted may have
    /// been the newest one, and a study that stays may be given another date
    /// or another patient, in the study list, by a merge of patients or by
    /// its files read again. All are posted on any thread.
    ///
    /// Every database context tells of its changes here, at one place, with
    /// the attributes each study had written: none of what writes them calls.
    /// A context that changed such an attribute tells again when it saves,
    /// since a reading through another context finds the former value until
    /// then. A save with no such change, as those of an import, which the
    /// arriving images already tell of, is answered by one lookup.
    ///
    /// A study that enters a database without images, as the one that stands
    /// in an album for a study the database does not have, is a study of its
    /// patient like the others, in the browser's history too: it is told as
    /// an edit is, since no arriving image tells of it.
    private static func watchDatabases() {
        guard databaseObservations.isEmpty else { return }
        let center = NotificationCenter.default
        let unsaved = StudyMarkChanges.Unsaved<ObjectIdentifier>()
        databaseObservations.append(center.addObserver(forName: .OsirixAddToDB, object: nil, queue: nil) { _ in
            ViewerStudyColouring.databaseChanged()
        })
        databaseObservations.append(center.addObserver(forName: .NSManagedObjectContextObjectsDidChange, object: nil, queue: nil) { note in
            let edited = ViewerStudyColouring.editsStudy(note) || ViewerStudyColouring.insertsStudyAlone(note)
            if edited, let context = note.object as? NSManagedObjectContext { unsaved.changed(in: ObjectIdentifier(context)) }
            guard edited || ViewerStudyColouring.deletesStudy(note) else { return }
            ViewerStudyColouring.databaseChanged()
        })
        databaseObservations.append(center.addObserver(forName: .NSManagedObjectContextDidSave, object: nil, queue: nil) { note in
            guard let context = note.object as? NSManagedObjectContext, unsaved.saved(ObjectIdentifier(context)) else { return }
            ViewerStudyColouring.databaseChanged()
        })
    }

    /// Whether a study leaves the database in the change `note` tells of.
    private nonisolated static func deletesStudy(_ note: Notification) -> Bool {
        guard let deleted = note.userInfo?[NSDeletedObjectsKey] as? NSSet else { return false }
        return deleted.contains(where: { $0 is DicomStudy })
    }

    /// Whether the change `note` tells of puts a study in the database with
    /// no image: not an import, whose studies come with their images and are
    /// told by them.
    private nonisolated static func insertsStudyAlone(_ note: Notification) -> Bool {
        guard let inserted = note.userInfo?[NSInsertedObjectsKey] as? NSSet,
              inserted.contains(where: { $0 is DicomStudy }) else { return false }
        return !inserted.contains(where: { $0 is DicomImage })
    }

    /// Whether a study that stays was given, in the change `note` tells of,
    /// another date, another UID or another patient (StudyMarkChanges,
    /// IsiXImaging). Only the studies among the changed objects are asked
    /// what was written to them, on the thread of their context, where the
    /// change is told: the images and the series of an import are passed by.
    private nonisolated static func editsStudy(_ note: Notification) -> Bool {
        guard let updated = note.userInfo?[NSUpdatedObjectsKey] as? NSSet else { return false }
        return updated.contains(where: { object in
            guard let study = object as? DicomStudy else { return false }
            return StudyMarkChanges.makesStale(changed: study.changedValuesForCurrentEvent().keys)
        })
    }

    /// What was read of the databases is forgotten: the newest study of each
    /// patient and the order of its studies.
    private static func forgetDatabases() {
        newestStudies.forgetAll()
        studyOrders.forgetAll()
    }

    /// A database changed, on any thread: what was read is forgotten, and a
    /// moment later, once for the changes of a burst, the displayed viewers
    /// are marked again, as the front one asks; those whose mark changed draw
    /// again. A viewer that answered the change itself, before what was read
    /// was forgotten, is marked again here over what the database has now.
    private nonisolated static func databaseChanged() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                forgetDatabases()
                guard !marksAgainSoon else { return }
                marksAgainSoon = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    MainActor.assumeIsolated {
                        marksAgainSoon = false
                        forgetDatabases()
                        let registry = PreferencesSource.process.processGraph.viewerRegistry
                        guard let asking = registry.frontMostDisplayedViewer(on: nil) ?? registry.displayedViewers.first else { return }
                        markDisplayedViewers(asking: asking)
                    }
                }
            }
        }
    }
}
