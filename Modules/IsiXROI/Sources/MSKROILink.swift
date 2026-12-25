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

/// One measurement can span several images. Its membership is independent of
/// the editable ROI names, selection groups and the plugin identity of each ROI.
public struct MSKROILink: Sendable, Hashable {
    public struct Session: Sendable, Hashable {
        public let id: UUID
        public let protocolID: String

        public init(protocolID: String, id: UUID = UUID()) {
            self.protocolID = protocolID
            self.id = id
        }
    }

    public enum Role: String, Sendable {
        case landmark, guide, result
    }

    public let session: Session
    public let role: Role
    public let index: Int

    public init(_ session: Session, _ role: Role, index: Int = 0) {
        self.session = session
        self.role = role
        self.index = index
    }

    /// Retain the final string field of the unkeyed ROI archive. Readers
    /// unaware of this prefix can still draw the ordinary points and lines.
    public func archived(originalLink: String?) -> String {
        ["isix-msk-1", session.id.uuidString, session.protocolID, role.rawValue,
         String(index), originalLink ?? ""].joined(separator: "|")
    }

    public static func read(_ text: String?) -> (link: Self, originalLink: String?)? {
        guard let text, text.hasPrefix("isix-msk-1|"), text.utf8.count <= 320 else { return nil }
        let fields = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 6, let id = UUID(uuidString: fields[1]),
              !fields[2].isEmpty, fields[2].utf8.count <= 64,
              let role = Role(rawValue: fields[3]), let index = Int(fields[4]),
              (0..<64).contains(index), role != .result || index == 0 else { return nil }
        let session = Session(protocolID: fields[2], id: id)
        return (Self(session, role, index: index), fields[5].isEmpty ? nil : fields[5])
    }
}
