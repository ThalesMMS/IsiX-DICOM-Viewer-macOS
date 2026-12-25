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

/// The patient a client gives a study of the shared database (`PATNT`).
///
/// The index files images by Study Instance UID and patient, so the files of a
/// corrected patient, sent alone, made another study beside the one that kept
/// the wrong name, the report and the ROIs. Files alone do not say which they
/// are, a correction or another copy of the study, such as an anonymized one:
/// the client says it, before it sends them.
///
/// The study is named by what every index has of it, not by its row: a row the
/// client added has no counterpart on the server until the next index.
public struct SharedDatabasePatientCorrection: Sendable, Equatable {
    public var studyInstanceUID: String
    /// The patient identifier the index has for the study; nil when it has none.
    public var formerPatientUID: String?
    public var name: String?
    public var patientID: String?
    /// As DICOM writes it, YYYYMMDD: a date in seconds would be another day in
    /// another time zone.
    public var birthDate: String?

    public init(studyInstanceUID: String, formerPatientUID: String?, name: String?, patientID: String?, birthDate: String?) {
        self.studyInstanceUID = studyInstanceUID
        self.formerPatientUID = formerPatientUID
        self.name = name
        self.patientID = patientID
        self.birthDate = birthDate
    }

    /// The request, with its command. nil goes as a string of no length.
    public var request: Data {
        var data = Data(SharedDatabaseCommand.patientCorrection.rawValue.utf8) + [0]
        for value in [studyInstanceUID, formerPatientUID, name, patientID, birthDate] {
            guard let value else {
                data.append(SharedDatabaseReply.integer(0))
                continue
            }
            let bytes = value.utf8.filter { $0 != 0 } + [0]
            data.append(SharedDatabaseReply.integer(UInt32(truncatingIfNeeded: bytes.count)))
            data.append(contentsOf: bytes)
        }
        return data
    }

    /// What the server answered.
    public enum Answer: Sendable, Equatable {
        /// The study keeps its patient; nothing changed.
        case refused
        /// The study has the new patient. `filesLeft` of its files on the
        /// server do not, nil when the answer ends before saying how many.
        case corrected(filesLeft: Int?)

        /// Reads the whole answer: nil or a short one, which a server that does
        /// not know the command gives, is a refusal.
        public init(_ reply: Data?) {
            let values = Self.integers(reply ?? Data())
            guard values.first == 1 else {
                self = .refused
                return
            }
            let last = values.count > 1 ? values.last : nil
            self = .corrected(filesLeft: last.flatMap { $0 == SharedDatabaseReply.patientCorrectionUnderWay ? nil : Int($0) })
        }

        private static func integers(_ data: Data) -> [UInt32] {
            let bytes = [UInt8](data)
            return stride(from: 0, to: bytes.count - bytes.count % 4, by: 4).map { at in
                bytes[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) }
            }
        }
    }
}
