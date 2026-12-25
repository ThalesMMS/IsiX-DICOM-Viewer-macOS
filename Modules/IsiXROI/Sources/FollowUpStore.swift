//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation

/// Neither names nor segment numbers establish an identity between dates.
/// Keep only digests of the source revisions in the local link journal.
public func lesionFingerprint(_ pieces: [String]) -> String {
    let data = Data(pieces.map { String($0.utf8.count)+"#"+$0 }.joined().utf8)
    return Data(SHA256.hash(data: data)).base64EncodedString()
}

/// The series and temporal position an exam takes part with. It is known by its
/// UIDs alone: the patient ID, the name, the birth date and the study date can
/// all be corrected later, and what was reviewed must still be found.
public struct FollowUpExam: Hashable, Sendable {
    public let study: String
    public let series: String
    public let phase: Int
    public init(study: String, series: String, phase: Int) {
        self.study = study
        self.series = series
        self.phase = phase
    }

    private var pieces: [String] { [study,series,String(phase)] }

    /// What names the journal of the links between two visits.
    public static func links(_ earlier: Self, _ later: Self) -> String {
        FollowUpStore.links + lesionFingerprint([lesionFingerprint(earlier.pieces),lesionFingerprint(later.pieces)])
    }

    /// The name earlier versions gave it, which only the identity and the dates
    /// of then lead to.
    public static func formerLinks(_ earlier: Self, _ later: Self, patient: String, dates: (Date,Date)) -> String {
        func visit(_ exam: Self, _ date: Date) -> String {
            lesionFingerprint([patient]+exam.pieces+[String(date.timeIntervalSince1970)])
        }
        return FollowUpStore.links + lesionFingerprint([visit(earlier,dates.0),visit(later,dates.1)])
    }

    /// The source of a ROI. Earlier versions had the patient ID in it.
    public func source(sop: String, frame: Int, roi: UUID, formerPatient: String? = nil) -> String {
        lesionFingerprint((formerPatient.map { [$0] } ?? [])+pieces+[sop,String(frame),roi.uuidString])
    }
}

/// The folders a database keeps the work of the follow-up in: its journals, and
/// the measurement reports with their index, which has the Tracking UID of each
/// lesion. The two are of one database, or a lesion would lose its UID.
public enum FollowUpFolder: String, Sendable {
    case journals = "Lesion Follow-up.noindex", reports = "LinearReports.noindex"

    /// In the local database in use, whose exams the viewers show. What a disc
    /// brings is a copy that goes away with it: the work on its exams is with
    /// that of the default database. Nil when the database has no folder.
    public func url(active: String?, isDiscCopy: Bool, standard: @autoclosure () -> String?) -> URL? {
        guard let database = isDiscCopy ? standard() : active, !database.isEmpty else { return nil }
        return URL(fileURLWithPath:database,isDirectory:true).appendingPathComponent(rawValue,isDirectory:true)
    }
}

/// The journals of the follow-up, the confirmed links of two exams and the
/// assessments of response, one file each in a folder of the database. They are
/// clinical work: no change of the preferences reaches them, and they go with
/// the database into a backup. Earlier versions kept them in the preferences,
/// where a journal is still read until it is taken out of them.
public struct FollowUpStore {
    public enum Failure: Error { case folder, unreadable }
    public static let links = "IsiX.FollowUp.v1.", responses = "IsiX.CTResponse.v1."

    private let folder: URL?
    private let preferences: UserDefaults

    /// Without a folder the journals of the preferences are read and none is written.
    public init(folder: URL?, preferences: UserDefaults) {
        self.folder = folder
        self.preferences = preferences
    }

    /// A digest in Base 64 has characters that part or hide a file.
    private func stem(_ name: String) -> String {
        name.replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"+",with:"-")
    }

    private func file(_ name: String) -> URL? { folder?.appendingPathComponent(stem(name)+".json") }

    private func bytes(_ name: String) throws -> Data? {
        guard let file = file(name) else { return nil }
        do { return try Data(contentsOf:file) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw Failure.unreadable }
    }

    /// The names of the journals that begin with `prefix`, those still in the
    /// preferences included.
    public func names(_ prefix: String) -> [String] {
        let files = folder.flatMap { try? FileManager.default.contentsOfDirectory(atPath:$0.path) } ?? []
        let stored = Set(files.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }.map { String($0.dropLast(5)) })
        let kept = preferences.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) && !stored.contains(stem($0)) }
        return (stored+kept).sorted()
    }

    /// Nil without such a journal. One that is there and cannot be read throws,
    /// so that nobody takes it for an empty one and writes over it.
    public func read<Journal: Decodable>(_ name: String, as type: Journal.Type = Journal.self) throws -> Journal? {
        let data: Data
        if let stored = try bytes(name) { data = stored }
        else {
            guard let kept = preferences.object(forKey:name) else { return nil }
            guard let value = kept as? Data else { throw Failure.unreadable }
            data = value
        }
        guard let journal = try? JSONDecoder().decode(type,from:data) else { throw Failure.unreadable }
        return journal
    }

    /// As `read`, for a journal of the exams that are open: one of the
    /// preferences is moved to its file. It stays where it is when it cannot be.
    public func take<Journal: Codable>(_ name: String, as type: Journal.Type = Journal.self) throws -> Journal? {
        guard let journal = try read(name,as:type) else { return nil }
        if try bytes(name) == nil, let data = preferences.data(forKey:name) { try? put(data,name) }
        return journal
    }

    /// The links of two exams. Those kept under the name of earlier versions,
    /// or from when the dates of the two visits were in the other order, take
    /// the present name.
    public func links(_ earlier: FollowUpExam, _ later: FollowUpExam, former: String) throws -> LesionFollowUp.History? {
        let name = FollowUpExam.links(earlier,later), opposite = FollowUpExam.links(later,earlier)
        if let history = try take(name,as:LesionFollowUp.History.self) { return history }
        for old in [former,opposite] {
            guard var history = try read(old,as:LesionFollowUp.History.self) else { continue }
            if old == opposite { history.reverse() }
            if (try? write(history,name)) != nil { try? remove(old) }
            return history
        }
        return nil
    }

    public func remove(_ name: String) throws {
        if let file = file(name), FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
        preferences.removeObject(forKey:name)
    }

    public func write(_ journal: some Encodable, _ name: String) throws {
        try put(JSONEncoder().encode(journal),name)
    }

    /// The copy of the preferences goes only once the file holds the journal.
    private func put(_ data: Data, _ name: String) throws {
        guard let folder, let file = file(name) else { throw Failure.folder }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try data.write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        guard try Data(contentsOf:file) == data else { throw Failure.unreadable }
        preferences.removeObject(forKey:name)
    }
}
