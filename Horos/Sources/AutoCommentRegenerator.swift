/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import IsiXDICOMFile
import IsiXDatabase
import IsiXPreferences

/// What the comment preferences say, read on the main thread and handed to
/// the thread that fills the comments.
private struct AutoCommentSettings: Sendable {
    /// The field filled: comment, comment2, comment3 or comment4.
    let field: String
    let studyLevel: Bool
    let seriesLevel: Bool
    let fromImages: Bool
}

/// "Regenerate Auto Comments": fills the comment field the preferences name
/// again in the studies and series of the database, or of the selection, from
/// the first image of their series, as the comment preferences say, and clears
/// it in those that get none. AutoCommentRule (IsiXDatabase) chooses a study's
/// comment.
///
/// The question and the selection are the browser's, on the main thread; the
/// work runs on an ActivityThread, which Activity lists with its progress and
/// its Cancel button, on a private-queue context of the browser's database, and
/// the list is drawn again when it ends. An Objective-C exception raised by a
/// file is logged as the former @try did, and the next study is filled.
@MainActor final class AutoCommentRegenerator {
    private unowned let browser: BrowserController
    private let preferences: any PreferenceStore

    init(browser: BrowserController, preferences: any PreferenceStore) {
        self.browser = browser
        self.preferences = preferences
    }

    private var settings: AutoCommentSettings? {
        guard let field = preferences[DatabasePreferences.commentFieldForAutoFill] else { return nil }
        return AutoCommentSettings(field: field, studyLevel: preferences[DatabasePreferences.commentsAutoFillStudyLevel],
                                   seriesLevel: preferences[DatabasePreferences.commentsAutoFillSeriesLevel],
                                   fromImages: preferences[DatabasePreferences.commentsAutoFill])
    }

    /// Fills the comments again, of the selection or of the whole database,
    /// after asking.
    func regenerate(selectionOnly: Bool) {
        guard let database = browser.database, let subjects = askedSubjects(selectionOnly: selectionOnly, in: database) else { return }
        guard let settings else { return }
        let status = BrowserObjC.singularPlural(subjects.studies.count, NSLocalizedString("study", comment: ""), NSLocalizedString("studies", comment: ""))
        let browser = self.browser
        let folder = database.dataBaseDirPath as String?
        let source = UncheckedSendableBox(database)
        Task {
            let outcome = await ActivityThread.run(name: NSLocalizedString("Regenerate Auto Comments...", comment: ""), keepsAwake: false, configure: { $0.status = status }) { () -> Outcome? in
                // On a private-queue context, on its queue.
                guard let context = source.value.privateQueueIndependentContext() else { return nil }
                var outcome = Outcome()
                N2ManagedObjectContextPerformAndWait(context) {
                    outcome = Self.regenerate(studies: subjects.studies, series: subjects.series, settings: settings, in: context, folder: folder)
                }
                return outcome
            }
            if outcome != nil { browser.outlineViewRefresh() }
            if let failure = outcome?.failure { Self.tellNotSaved(failure) }
            // On another thread: nothing is indexed on one that was cancelled.
            if let changed = outcome?.changedStudies, !changed.isEmpty {
                await ActivityThread.runWithoutCancel(name: NSLocalizedString("Regenerate Auto Comments...", comment: "")) {
                    guard let context = source.value.privateQueueIndependentContext() else { return }
                    N2ManagedObjectContextPerformAndWait(context) { Self.archiveAnnotations(of: changed, in: context) }
                }
            }
        }
    }

    private static func tellNotSaved(_ reason: String) {
        onMainRunLoop {
            HorosAlertPanel.run(title: NSLocalizedString("Changes Not Saved", comment: "title: a save of the database failed"),
                                message: String(format: NSLocalizedString("Some of the comments could not be saved, and stay as they were: %@", comment: "Regenerate Auto Comments; the reason"), reason),
                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// The studies and series to fill once the user agreed, nil otherwise. They
    /// are those selected when the question was asked, without those that went
    /// meanwhile: the list is made again while it is up, and may have other
    /// rows selected by the time it is answered.
    private func askedSubjects(selectionOnly: Bool, in database: DicomDatabase) -> (studies: [NSManagedObjectID], series: [NSManagedObjectID])? {
        let selected = selectionOnly ? selection() : nil
        guard HorosAlertPanel.runInformational(title: NSLocalizedString("Regenerate Auto Comments", comment: ""),
                                               message: NSLocalizedString("Are you sure you want to regenerate the comments field? It will delete the existing comments of studies and series.", comment: ""),
                                               defaultButton: NSLocalizedString("OK", comment: ""),
                                               alternateButton: NSLocalizedString("Cancel", comment: ""),
                                               otherButton: nil) == HorosAlertPanel.defaultResponse else { return nil }
        guard let selected else { return everything(in: database) }
        func present(_ ids: [NSManagedObjectID]) -> [NSManagedObjectID] {
            ids.filter { (try? database.managedObjectContext?.existingObject(with: $0))?.isDeleted == false }
        }
        return (present(selected.studies), present(selected.series))
    }

    /// Every study and every series of the database.
    private func everything(in database: DicomDatabase) -> (studies: [NSManagedObjectID], series: [NSManagedObjectID]) {
        func allIDs(of entity: String) -> [NSManagedObjectID] {
            let request = NSFetchRequest<NSManagedObjectID>(entityName: entity)
            request.resultType = .managedObjectIDResultType
            request.predicate = NSPredicate(value: true)
            return (try? database.managedObjectContext?.fetch(request)) ?? []
        }
        return (allIDs(of: "Study"), allIDs(of: "Series"))
    }

    /// The studies and series of the selected rows: a study with all its
    /// series, a series with its study. Each is listed once, where it is first
    /// met.
    private func selection() -> (studies: [NSManagedObjectID], series: [NSManagedObjectID]) {
        let outline = browser.horos_databaseOutline
        var studies = UniqueIDs(), allSeries = UniqueIDs()
        for row in Self.rows(of: outline) {
            let object = outline?.item(atRow: row) as AnyObject?
            if let study = object as? DicomStudy {
                studies.append(study.objectID)
                for case let series as NSManagedObject in study.series?.allObjects ?? [] {
                    allSeries.append(series.objectID)
                }
            }
            if let series = object as? DicomSeries {
                if let study = series.study { studies.append(study.objectID) }
                allSeries.append(series.objectID)
            }
        }
        return (studies.ids, allSeries.ids)
    }

    /// Object identifiers in the order they were first appended, each once.
    private struct UniqueIDs {
        private(set) var ids: [NSManagedObjectID] = []
        private var seen: Set<NSManagedObjectID> = []

        mutating func append(_ id: NSManagedObjectID) {
            if seen.insert(id).inserted { ids.append(id) }
        }
    }

    /// The selected rows of the outline, in ascending order, each once.
    private static func rows(of outline: NSOutlineView?) -> [Int] {
        guard let outline else { return [] }
        return Array(outline.selectedRowIndexes)
    }

    // MARK: On the thread of the work

    /// What a run did.
    private struct Outcome: Sendable {
        /// The studies whose comment, or that of one of their series, is
        /// another one now, once saved.
        var changedStudies: Set<NSManagedObjectID> = []
        /// Why the comments could not be saved.
        var failure: String?
    }

    /// Archives again the annotations SR of these studies, once each. The SR
    /// keeps the comments too, and the next file indexed for the study would
    /// bring back from it those it had before. A study without one gets none.
    /// `context` reads the comments as they were saved.
    private nonisolated static func archiveAnnotations(of studies: Set<NSManagedObjectID>, in context: NSManagedObjectContext) {
        for id in studies {
            autoreleasepool {
                guard let study = (try? context.existingObject(with: id)) as? DicomStudy, study.annotationsSRImage() != nil else { return }
                study.archiveAnnotationsAsDICOMSR()
            }
        }
    }

    /// Fills the comment field of the studies and series again from the first
    /// image of their series, each in its turn. One not reached yet keeps its
    /// comment: in the saves, every 100 objects and at the end, and when the
    /// thread is cancelled, which stops at the next object. So does a study
    /// whose series gave none so far; it is cleared at the end of a run that
    /// was not cancelled. `folder` is that of the database, where the comments
    /// copied are marked as such.
    @discardableResult
    private nonisolated static func regenerate(studies: [NSManagedObjectID], series allSeries: [NSManagedObjectID],
                                               settings: AutoCommentSettings, in context: NSManagedObjectContext, folder: String?) -> Outcome {
        autoreleasepool {
            let commentField = settings.field
            let thread = Thread.current
            let copies = CopiedComments()
            /// The studies written so far: the comment each had, and has now.
            var written: [NSManagedObjectID: (former: String?, comment: String?)] = [:]
            /// Those with a series whose comment is another one now.
            var studiesOfChangedSeries: Set<NSManagedObjectID> = []

            func fill(_ study: NSManagedObject, _ comment: String?) {
                let former = if let earlier = written[study.objectID] { earlier.former } else { study.value(forKey: commentField) as? String }
                set(study, field: commentField, comment)
                written[study.objectID] = (former, comment)
            }

            var done = 0
            for studyID in settings.studyLevel && !settings.seriesLevel && settings.fromImages ? studies : [] {
                if thread.isCancelled { break }
                if let exception = HorosObjCException.caught({
                    let study = context.object(with: studyID)
                    for case let series as DicomSeries in (study as? DicomStudy)?.imageSeries() ?? [] {
                        guard DICOMSOPClass.isImageStorage(series.seriesSOPClassUID), !DICOMSOPClass.isPDF(series.seriesSOPClassUID) else { continue }
                        autoreleasepool {
                            // The comment field is the one the preferences name, written by its name.
                            if let file = DicomFile(firstImage(of: series)?.completePath()),
                               let comment = AutoCommentRule.studyComment(read: file.element(forKey: "commentsAutoFill") as? String, current: nil) {
                                fill(study, comment)
                            }
                            done += 1
                            thread.progress = CGFloat(Float(done - 1) / Float(studies.count))
                            if done % 100 == 0 { savePart(of: context) }
                        }
                        break
                    }
                }) {
                    BrowserObjC.log(exception, "-[BrowserController regenerateAutoComments:inContext:]")
                }
            }

            let asked = Set(studies)
            var index = 0
            for seriesID in allSeries {
                if thread.isCancelled { break }
                autoreleasepool {
                    if let exception = HorosObjCException.caught({
                        guard let series = context.object(with: seriesID) as? DicomSeries, DICOMSOPClass.isImageStorage(series.seriesSOPClassUID),
                              !DICOMSOPClass.isPDF(series.seriesSOPClassUID) else { return }
                        let former = series.value(forKey: commentField) as? String
                        if settings.fromImages && settings.seriesLevel {
                            guard let file = DicomFile(firstImage(of: series)?.completePath()) else { return }
                            let comment = file.element(forKey: "commentsAutoFill") as? String
                            set(series, field: commentField, comment)
                            // The study takes the comment of its first series that has one.
                            if settings.studyLevel, let comment, let study = series.study {
                                let current = asked.contains(study.objectID) ? written[study.objectID]?.comment : study.value(forKey: commentField) as? String
                                if (current ?? "").isEmpty { fill(study, comment) }
                            }
                        } else {
                            set(series, field: commentField, nil)
                        }
                        if former ?? "" != series.value(forKey: commentField) as? String ?? "", let study = series.study {
                            studiesOfChangedSeries.insert(study.objectID)
                        }
                        if let uid = series.seriesInstanceUID, let study = series.study?.studyInstanceUID {
                            copies.copied(series.value(forKey: commentField) as? String, over: former,
                                          at: CommentPlace(study: study, series: uid, field: commentField))
                        }
                    }) {
                        BrowserObjC.log(exception, stack: true, "-[BrowserController regenerateAutoComments:inContext:]")
                    }
                }
                index += 1
                thread.progress = CGFloat(Float(index - 1) / Float(allSeries.count))
                if index % 100 == 0 { savePart(of: context) }
            }

            if !thread.isCancelled {
                for studyID in studies where written[studyID] == nil { fill(context.object(with: studyID), nil) }
            }
            for (studyID, change) in written {
                guard let uid = (context.object(with: studyID) as? DicomStudy)?.studyInstanceUID else { continue }
                copies.copied(change.comment, over: change.former, at: CommentPlace(study: uid, field: commentField))
            }
            do {
                try context.save()
            } catch {
                NSLog("---- auto comments: could not be saved: %@", error as NSError)
                return Outcome(failure: error.localizedDescription)
            }
            copies.record(in: folder)
            let changed = written.filter { $0.value.former ?? "" != $0.value.comment ?? "" }.keys
            return Outcome(changedStudies: studiesOfChangedSeries.union(changed))
        }
    }

    /// A save on the way. One that fails leaves its changes to the next, and to
    /// the last one, whose failure the user is told of.
    private nonisolated static func savePart(of context: NSManagedObjectContext) {
        do {
            try context.save()
        } catch {
            NSLog("---- auto comments: could not be saved yet: %@", error as NSError)
        }
    }

    /// One image of a series, the one its set of images answers first.
    private nonisolated static func firstImage(of series: DicomSeries) -> DicomImage? {
        (series.images as NSSet?)?.anyObject() as? DicomImage
    }

    /// The primitive value: the setters archive the annotations, and can write the files, at each comment.
    private nonisolated static func set(_ target: NSManagedObject, field: String, _ comment: String?) {
        target.willChangeValue(forKey: field)
        target.setPrimitiveValue(comment, forKey: field)
        target.didChangeValue(forKey: field)
    }
}
