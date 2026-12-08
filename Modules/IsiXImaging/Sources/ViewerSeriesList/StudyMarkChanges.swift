//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Synchronization

/// Which changes of the studies a database already has make stale what the
/// 2D windows keep of it: the newest study of each patient
/// (PreviousStudyRule.NewestStudies) and the order of a patient's studies
/// (PatientStudyOrder.Kept).
///
/// Images that arrive and a study that leaves are told apart, by whoever
/// follows the database. This is for the study that stays and is edited: its
/// date in the study list, the identity of its patient there or by a merge of
/// patients, or its files read again after their fields were changed.
public enum StudyMarkChanges {

    /// The attributes of a study what is kept was read from, as the database
    /// names them: the date the studies are ordered by, what the studies of
    /// one patient are found by (the patient's UID, or the name of a study
    /// without one, and the ID the UID may be made of), and the study's own
    /// UID, which a window's study is found by in the order.
    public static let attributes: Set<String> = ["date", "patientID", "patientUID", "name", "studyInstanceUID"]

    /// Whether a study whose `changed` attributes were written makes stale
    /// what is kept. Its comment, its state, its description or the count of
    /// its images, which an import writes at every batch, do not.
    public static func makesStale(changed: some Sequence<String>) -> Bool {
        changed.contains { attributes.contains($0) }
    }

    /// The database contexts that changed such an attribute and have not
    /// saved it yet. Until a context saves, the store has the former value,
    /// which is what a reading through another context finds: what was read
    /// in between is forgotten once more when the save comes.
    ///
    /// Changes and saves come on the thread of each context.
    public final class Unsaved<Context: Hashable & Sendable>: Sendable {
        private let contexts = Mutex<Set<Context>>([])

        public init() {}

        /// `context` changed an attribute of `attributes` of a study.
        public func changed(in context: Context) {
            contexts.withLock { _ = $0.insert(context) }
        }

        /// `context` saved. Whether it had such a change to save: true once
        /// for the changes since its last save, false for every other save,
        /// as those of an import are.
        public func saved(_ context: Context) -> Bool {
            contexts.withLock { $0.remove(context) != nil }
        }
    }
}
