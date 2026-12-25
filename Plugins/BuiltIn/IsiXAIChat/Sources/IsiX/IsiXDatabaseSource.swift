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
import IsiXPluginKit

/// IsiX's local database as the mirror reads and changes it, through IsiXPluginKit only: the
/// plugin never sees the application's Core Data store. Needs `database.read` and, for albums,
/// `database.write`.
@MainActor
final class IsiXDatabaseSource: MirrorSource {
    private let database: IsiXDatabase

    init(database: IsiXDatabase) {
        self.database = database
    }

    var databaseName: String { L10n.string("IsiX local database") }

    func studies() throws -> [MirrorStudy] {
        try database.studies(matching: IsiXStudyQuery()).map { study in
            MirrorStudy(studyInstanceUID: study.studyInstanceUID, patientName: study.patientName, patientID: study.patientID,
                        dateOfBirth: study.patientBirthDate, patientSex: study.patientSex, date: study.studyDate,
                        dateAdded: study.dateAdded, modalities: study.modalities, studyDescription: study.studyDescription,
                        accessionNumber: study.accessionNumber, studyID: study.studyID, institutionName: study.institutionName,
                        referringPhysician: study.referringPhysician, performingPhysician: study.performingPhysician,
                        comments: study.comments, state: study.state, reportURL: study.report, isLocked: study.isLocked,
                        numberOfImages: study.imageCount, seriesCount: study.seriesCount)
        }
    }

    func series(ofStudy studyInstanceUID: String) throws -> [MirrorSeries] {
        try database.series(inStudy: studyInstanceUID).map { series in
            MirrorSeries(seriesInstanceUID: series.seriesInstanceUID, seriesDescription: series.seriesDescription,
                         modality: series.modality, seriesNumber: series.seriesNumber, numberOfImages: series.imageCount,
                         date: series.seriesDate, sopClassUID: series.sopClassUID, comment: series.comments.first)
        }
    }

    func albums() throws -> [MirrorAlbum] {
        try database.albums().map { album in
            MirrorAlbum(name: album.name, isSmart: album.isSmart,
                        studyInstanceUIDs: try database.studies(inAlbum: album.name).map(\.studyInstanceUID))
        }
    }

    func createAlbum(named name: String) throws {
        try database.createAlbum(named: name)
    }

    func addStudies(_ studyInstanceUIDs: [String], toAlbum name: String) throws {
        try database.addStudies(studyInstanceUIDs, toAlbum: name)
    }
}

/// What the chat can do in IsiX's windows. The plugin API opens a series of the database in a 2D
/// viewer, but does not select albums or studies in the database window.
@MainActor
final class IsiXViewerActions: BrowserActions {
    /// Viewers opened for one study at most: a study with many series would bury the screen.
    static let maximumViewers = 4
    /// Series that hold no image to view.
    static let documentModalities: Set<String> = ["SR", "PR", "KO", "DOC", "REG", "RTSTRUCT", "RTPLAN", "RTDOSE", "SEG"]

    private let database: IsiXDatabase

    init(database: IsiXDatabase) {
        self.database = database
    }

    var canSelectInBrowser: Bool { false }

    func albumsDidChange(select albumName: String?) {}
    func showAlbum(named name: String) -> Bool { false }
    func revealStudy(_ study: NSManagedObject) -> Bool { false }

    /// Opens the image series of the study, in series order, each in a viewer.
    func openStudy(_ study: NSManagedObject) -> Bool {
        guard let uid = study.value(forKey: "studyInstanceUID") as? String,
              let series = try? database.series(inStudy: uid) else { return false }
        let images = series.filter { $0.imageCount > 0 && !Self.documentModalities.contains(($0.modality ?? "").uppercased()) }
        var opened = 0
        for item in (images.isEmpty ? series : images).prefix(Self.maximumViewers) {
            // The viewer comes back only to a plugin that declared viewer.read, which this one does not.
            do {
                // By its key: echoes the database keeps apart have one UID.
                try database.openViewer(forSeries: item.databaseKey ?? item.seriesInstanceUID)
                opened += 1
            } catch {
                NSLog("IsiXAIChat: could not open series %@: %@", item.seriesInstanceUID, error.localizedDescription)
            }
        }
        return opened > 0
    }
}
