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
import Security

/// The choices of a client certificate menu. A renewed certificate usually
/// keeps the name of the one it replaces, so a name does not tell two of them
/// apart: each certificate has its own choice, and those of one name say in
/// their titles until when they are valid and, when that is the same too, how
/// their serial numbers end.
public enum ClientCertificateMenu {

    /// A certificate of the Keychain that has a private key.
    public struct Candidate: Equatable, Sendable {
        public let name: String
        public let reference: Data
        public let expiration: Date?
        public let serialNumber: Data

        public init(name: String, reference: Data, expiration: Date?, serialNumber: Data) {
            self.name = name
            self.reference = reference
            self.expiration = expiration
            self.serialNumber = serialNumber
        }

        public init(name: String, reference: Data, certificate: SecCertificate) {
            self.init(name: name, reference: reference, expiration: PortalCertificateManager.expiration(of: certificate),
                      serialNumber: SecCertificateCopySerialNumberData(certificate, nil) as Data? ?? Data())
        }
    }

    /// One line of the menu: what it shows, and the name and the reference a
    /// node keeps when it is chosen.
    public struct Choice: Equatable, Sendable {
        public let title: String
        public let name: String
        public let reference: Data
    }

    /// The certificates in the order given, and the place of the one in use.
    /// One in use that the Keychain no longer has comes last and says so: it
    /// stays, so that saving other settings does not drop it unasked.
    public static func choices(_ candidates: [Candidate], inUse: (name: String, reference: Data)?)
        -> (choices: [Choice], selected: Int?) {
        let dated = candidates.map { candidate in
            candidates.count { $0.name == candidate.name } == 1 ? candidate.name : datedTitle(candidate)
        }
        var choices = candidates.indices.map { index in
            let candidate = candidates[index]
            let title = dated.count { $0 == dated[index] } == 1 ? dated[index] : numberedTitle(candidate)
            return Choice(title: title, name: candidate.name, reference: candidate.reference)
        }
        guard let inUse else { return (choices, nil) }
        if let selected = choices.firstIndex(where: { $0.reference == inUse.reference }) { return (choices, selected) }
        let title = String(format: NSLocalizedString("%@ (not in the Keychain)", comment: "Client certificate menu: the certificate a node uses, no longer in the Keychain"),
                           inUse.name.isEmpty ? "?" : inUse.name)
        choices.append(Choice(title: title, name: inUse.name, reference: inUse.reference))
        return (choices, choices.count - 1)
    }

    private static func day(_ date: Date?) -> String {
        date.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .none) } ?? "?"
    }

    private static func datedTitle(_ candidate: Candidate) -> String {
        String(format: NSLocalizedString("%@ (expires %@)", comment: "Client certificate menu: name and expiration date"),
               candidate.name, day(candidate.expiration))
    }

    /// The end of the serial number, which is where the numbers of one issuer differ.
    private static func numberedTitle(_ candidate: Candidate) -> String {
        let serial = candidate.serialNumber.suffix(4).map { String(format: "%02X", $0) }.joined()
        return String(format: NSLocalizedString("%@ (expires %@, serial number ending in %@)", comment: "Client certificate menu: name, expiration date and end of the serial number"),
                      candidate.name, day(candidate.expiration), serial)
    }
}
