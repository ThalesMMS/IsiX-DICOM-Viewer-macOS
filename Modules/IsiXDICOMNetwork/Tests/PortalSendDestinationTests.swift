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
import IsiXPreferences
import Testing
@testable import IsiXDICOMNetwork

/// Where the web portal sends a study, by what the form of the page says.
struct PortalSendDestinationTests {
    private let computer = PortalSendDestination(computerAt: "192.168.1.20", port: "11112")

    private func node(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> PortalSendDestination {
        var entry = StoredDICOMNodes.locations
        change(&entry)
        return PortalSendDestination(node: try #require(DICOMNode(propertyList: entry)))
    }

    /// The value the page writes for a destination, its parts percent-encoded.
    private func formValue(_ parts: String...) throws -> String {
        try parts.map { try #require($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)) }.joined(separator: ":")
    }

    @Test func aFormNamesOneOfTheDestinationsOffered() throws {
        let archive = try node(), numbered = try node { $0["Port"] = 4096; $0["AETitle"] = "WS: 1%20" }
        let address6 = try node { $0["Address"] = "fe80::1" }, bare = try node { $0["TransferSyntax"] = nil }
        let offered = [computer, archive, numbered, address6, bare]
        func named(_ value: String?) -> PortalSendDestination? { PortalSendDestination.named(by: value, among: offered) }
        #expect(try named(formValue("192.168.1.20", "11112", "This Computer", "1")) == computer)
        #expect(try named(formValue("pacs.example", "104", "PACS", "0")) == archive)
        #expect(try named(formValue("pacs.example", "4096", "WS: 1%20", "0")) == numbered)
        #expect(try named(formValue("fe80::1", "104", "PACS", "0")) == address6)
        #expect(named("fe80::1:104:PACS:0") == address6, "a page that encodes nothing")
        #expect(named("pacs.example:104:PACS:") == bare)
    }

    @Test func aFormWrittenByHandNamesNoOtherComputer() throws {
        let offered = [computer, try node()]
        for value in [nil, "", "PACS", "104:PACS:0", "evil.example:104:PACS:0", "pacs.example:105:PACS:0", "pacs.example:104:OTHER:0",
                      "x:pacs.example:104:PACS:0", "192.168.1.21:11112:This%20Computer:1"] {
            #expect(PortalSendDestination.named(by: value, among: offered) == nil, "\(value ?? "nil")")
        }
        #expect(PortalSendDestination.named(by: "pacs.example:104:PACS:0", among: [computer]) == nil, "a node the account may not send to")
        #expect(PortalSendDestination.named(by: "pacs.example:104:PACS:0", among: []) == nil)
    }

    @Test func aSendTakesTheTLSSettingsOfItsNode() throws {
        let secure = try node {
            ($0["TLSEnabled"], $0["TLSAuthenticated"], $0["TLSCertificateVerification"]) = (true, true, 1)
            ($0["TLSUseDHParameterFileURL"], $0["TLSDHParameterFileURL"]) = (true, "/dh.pem")
        }
        let tls = TLSNodeSettings(extraParameters: secure.entry)
        #expect(tls.enabled && tls.authenticated && tls.storedCertificateVerification == 1 && tls.dhParameterFile == "/dh.pem")
        #expect(tls.cipherSuites == ["TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256"])
        #expect(TLSNodeSettings(extraParameters: try node().entry) == TLSNodeSettings(), "a node without TLS")
        #expect(TLSNodeSettings(extraParameters: computer.entry) == TLSNodeSettings(), "the computer of the request")
    }

    @Test func aSendGoesWhereTheFormSays() throws {
        #expect(samePropertyList(computer.entry, ["Address": "192.168.1.20", "Port": "11112", "AETitle": "This Computer", "TransferSyntax": "1"]))
        let entry = try node { $0["Port"] = 4096 }.entry
        #expect(entry["Address"] as? String == "pacs.example" && entry["Port"] as? String == "4096")
        #expect(entry["AETitle"] as? String == "PACS" && entry["TransferSyntax"] as? String == "0")
    }
}
