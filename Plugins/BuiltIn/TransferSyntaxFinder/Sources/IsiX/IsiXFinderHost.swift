import Foundation
import IsiXPluginKit

// The finder in IsiX DICOM Viewer, through IsiXPluginKit only (database.read, database.write).
// The kit gives each image of the database with its file, for reading; it gives no codec and
// forbids changing, moving or removing a database file. So this host searches, makes albums,
// exports CSV and reveals files, and offers no compression.

extension FinderHost {
    @MainActor
    static func isix(database: IsiXDatabase) -> FinderHost {
        FinderHost(name: "IsiX",
                   capture: { selected in try MainActor.assumeIsolated { try IsiXFinderSession.capture(database: database, selectedStudies: selected) } },
                   codec: nil)
    }
}

/// The studies in scope when the search started, as IsiX gave them.
final class IsiXFinderSession: FinderSession, @unchecked Sendable {
    struct Study {
        let uid: String
        let patient: String
        let patientID: String
        let description: String
        let date: Date?
    }

    private let database: IsiXDatabase
    private let studies: [Study]

    let dataDirectory = ""
    let databaseIdentifier = "IsiX"
    let readOnly = true

    private init(database: IsiXDatabase, studies: [Study]) {
        self.database = database
        self.studies = studies
    }

    @MainActor
    static func capture(database: IsiXDatabase, selectedStudies: Bool) throws -> IsiXFinderSession {
        let records: [IsiXStudy]
        if selectedStudies {
            records = try database.selectedStudies()
            guard !records.isEmpty else { throw FinderError.message(L10n.string("error.noSelection")) }
        } else {
            records = try database.studies(matching: IsiXStudyQuery())
        }
        return IsiXFinderSession(database: database, studies: records.map {
            Study(uid: $0.studyInstanceUID, patient: $0.patientName ?? "", patientID: $0.patientID ?? "",
                  description: $0.studyDescription ?? "", date: $0.studyDate)
        })
    }

    func isCurrent() -> Bool { true }

    func restrictedSession(toStudies studyUIDs: [String]) -> FinderSession {
        let wanted = Set(studyUIDs)
        return IsiXFinderSession(database: database, studies: studies.filter { wanted.contains($0.uid) })
    }

    /// Runs on the main actor, where the kit's database lives, from any thread.
    private func onMain<T>(_ body: @MainActor () throws -> T) rethrows -> T {
        if Thread.isMainThread { return try MainActor.assumeIsolated(body) }
        return try DispatchQueue.main.sync { try MainActor.assumeIsolated(body) }
    }

    func createAlbum(named name: String, studyUIDs: [String]) throws -> [String: Any] {
        try onMain {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = trimmed.isEmpty ? "Transfer Syntax Finder" : trimmed
            let taken = Set(try database.albums().map { $0.name.lowercased() })
            var unique = base, counter = 2
            while taken.contains(unique.lowercased()) { unique = "\(base) \(counter)"; counter += 1 }
            // The kit adds all the studies or none: leave out those no longer in the database.
            let present = try studyUIDs.filter { try database.studies(matching: IsiXStudyQuery(studyInstanceUID: $0)).isEmpty == false }
            let album = try database.createAlbum(named: unique)
            if !present.isEmpty { try database.addStudies(present, toAlbum: album.name) }
            return ["name": album.name, "studies": NSNumber(value: present.count)]
        }
    }

    func enumerateImages(sampled: Bool, visitor: @escaping ([String: Any]) -> Void,
                         cancelled: @escaping () -> Bool) throws {
        for study in studies {
            if cancelled() { return }
            // One study's records at a time on the main actor, so the windows keep responding.
            let rows: [[String: Any]] = try onMain {
                var rows: [[String: Any]] = []
                for series in try database.series(inStudy: study.uid) {
                    // One image per file: a multi-frame file is listed once per frame.
                    var images = try database.images(inSeries: series.seriesInstanceUID).filter { $0.frame == 0 }
                    if sampled {
                        images = Array(images.sorted { ($0.instanceNumber ?? .max, $0.sopInstanceUID) < ($1.instanceNumber ?? .max, $1.sopInstanceUID) }.prefix(1))
                    }
                    for image in images {
                        rows.append(["path": image.file?.path ?? "", "studyUID": study.uid, "patient": study.patient,
                                     "patientID": study.patientID, "description": study.description,
                                     "modality": image.modality ?? series.modality ?? "",
                                     "date": study.date ?? NSNull(), "owned": NSNumber(value: false)])
                    }
                }
                return rows
            }
            for row in rows {
                if cancelled() { return }
                visitor(row)
            }
        }
    }
}
