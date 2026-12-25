//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import IsiXDatabase

extension DicomStudy {
    /// What the next annotations SR of the study holds, over `latest`, what its
    /// latest one does; nil when that one says it already.
    ///
    /// A client of a shared database also says what the edit changed: the rest is
    /// its copy of the server's index, which is not brought again while a viewer
    /// shows it, and the server takes that part alone. The SR it gets from there
    /// is not the study's until the study has one of its own with everything.
    ///
    /// What the latest SR has and the study no longer does is said to be taken out.
    @nonobjc func annotationsToArchive(over latest: [AnyHashable: Any]?, in database: DicomDatabase) -> [String: Any]? {
        let latest = latest as? AnnotationsSRContents.Contents, isShared = !database.isLocal()
        var current = annotations(over: latest)
        if let latest, isShared || latest[AnnotationsSRContents.changesKey] == nil, AnnotationsSRContents.isSame(latest, as: current) { return nil }
        if isShared, let changes = changes(to: current, over: latest) { current[AnnotationsSRContents.changesKey] = changes }
        return current
    }

    /// What the study has now, with what was taken out since `latest`.
    private func annotations(over latest: AnnotationsSRContents.Contents?) -> AnnotationsSRContents.Contents {
        AnnotationsSRContents.keepingRemovals(of: latest, in: annotationsAsDictionary() as? AnnotationsSRContents.Contents ?? [:])
    }

    /// The images of the study by what an entry of an annotations SR names them with.
    @nonobjc func imagesByAnnotation() -> KeyImageAnnotation.Index<DicomImage, NSManagedObject> {
        var index = KeyImageAnnotation.Index<DicomImage, NSManagedObject>()
        for case let series as DicomSeries in self.series ?? [] {
            for case let image as DicomImage in series.images ?? [] {
                index.add(image, uid: image.compressedSopInstanceUID, row: .init(frameID: image.frameID, numberOfFrames: image.numberOfFrames), of: series)
            }
        }
        return index
    }

    /// Takes from `received`, what an SR earlier than the study's latest one
    /// says, what the study has nothing of. Answers whether there was any.
    @nonobjc fileprivate func takeWhatIsMissing(from received: AnnotationsSRContents.Contents) -> Bool {
        let current = annotations(over: AnnotationsSRArrivals.annotations(of: annotationsSRImage()))
        guard let missing = AnnotationsSRContents.missing(from: received, in: current) else { return false }
        applyAnnotations(fromDictionary: missing as NSDictionary)
        return true
    }

    /// What the edit under way changed in `current`: what is not saved yet. A
    /// change that was saved before it asked for the SR is what `latest` does not
    /// say. Nil without either, when the SR is the study's first.
    private func changes(to current: AnnotationsSRContents.Contents, over latest: AnnotationsSRContents.Contents?) -> AnnotationsSRContents.Contents? {
        let saved = annotationsAsDictionary(saved: true) as? AnnotationsSRContents.Contents ?? [:]
        let edited = AnnotationsSRContents.changes(from: saved, to: current)
        // An album the study left is a change the SR does not say.
        if hasChanges || !AnnotationsSRContents.isEmpty(edited) { return edited }
        return latest.map { AnnotationsSRContents.changes(from: $0, to: current) }
    }
}

/// The annotations SRs that come from another computer, which a study can have
/// been annotated on too. The study reads back its latest SR alone, whole. An
/// earlier one that arrives was made without knowing it: what it says and the
/// study has nothing of, key images and comments, would show nowhere, and go with
/// it at the next edit here.
enum AnnotationsSRArrivals {
    /// Once the studies of `added`, what an import put in `database`, have the
    /// annotations of their latest SR: gives them what the earlier SRs among it
    /// say besides, and notes those that took something. The index of a server
    /// is not changed here: the server does this when it is sent the files.
    static func take(from added: DicomDatabaseImportBatch, in database: DicomDatabase) {
        guard database.isLocal() else { return }
        let received = added.indexedImages.filter { $0.series.map(AnnotationsSRPruning.isAnnotations) ?? false }
        added.unitedAnnotations = Array(Set(received.compactMap { $0.series?.study })).filter { study in
            let (rows, members) = AnnotationsSRPruning.rows(of: study)
            guard let earlier = AnnotationsSRSuccession.earlierArrival(of: Set(received.map(\.objectID)), among: rows),
                  let annotations = Self.annotations(of: members[earlier]) else { return false }
            return study.takeWhatIsMissing(from: annotations)
        }
    }

    /// Once the import is saved: an SR with all that `studies` have now, or an
    /// index made again would read the latest one, which does not have it. The
    /// earlier ones stay until the next edit: whoever asked for the import is
    /// still to read the images it added, the SR that arrived with them.
    static func archive(_ studies: [DicomStudy]) {
        for study in studies { study.archiveAnnotations(replacingEarlier: false) }
    }

    /// What the annotations SR `image` says; of one a client of the shared
    /// database is sending, what its edit changed.
    static func annotations(of image: DicomImage?) -> AnnotationsSRContents.Contents? {
        guard let path = image?.completePath(), let all = SRAnnotation(contentsOfFile: path)?.annotations() as? AnnotationsSRContents.Contents else { return nil }
        guard AnnotationsSRPruning.isUploading(path), let changes = all[AnnotationsSRContents.changesKey] as? AnnotationsSRContents.Contents else { return all }
        return changes
    }
}
