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

/// A place the web portal offers to send a study to: the computer the request
/// comes from, or a node of Locations. The four values the form of the page
/// sends back are kept as the text the page writes.
public struct PortalSendDestination: Sendable, Equatable {
    public let address: String
    public let port: String
    public let aeTitle: String
    public let transferSyntax: String
    /// The node of Locations; nil for the computer of the request.
    public let node: DICOMNode?

    /// The computer the request comes from, whose AE title nobody knows.
    public init(computerAt address: String, port: String) {
        (self.address, self.port) = (address, port)
        aeTitle = "This Computer"
        transferSyntax = "1" // JPEG 2000 lossless
        node = nil
    }

    public init(node: DICOMNode) {
        func text(_ key: String) -> String { node[key].map { "\($0.object)" } ?? "" }
        address = text(DICOMNode.Key.address)
        port = text(DICOMNode.Key.port)
        aeTitle = text(DICOMNode.Key.aeTitle)
        transferSyntax = text(DICOMNode.Key.transferSyntax)
        self.node = node
    }

    /// The entry a send to it takes: all that Locations stores of the node, its
    /// TLS settings included, with the values of the form. The computer of the
    /// request is no node of Locations, and is sent to without TLS.
    public var entry: [String: Any] {
        var entry = node?.propertyList ?? [:]
        entry[DICOMNode.Key.address] = address
        entry[DICOMNode.Key.port] = port
        entry[DICOMNode.Key.aeTitle] = aeTitle
        entry[DICOMNode.Key.transferSyntax] = transferSyntax
        return entry
    }

    /// The one of `offered` that a form names, as
    /// `address:port:AE title:transfer syntax`; nil for any other, which a form
    /// written by hand can name. Each part is percent-encoded on its own, below
    /// the encoding of the form; an address that is not may hold colons.
    public static func named(by formValue: String?, among offered: [PortalSendDestination]) -> PortalSendDestination? {
        let parts = (formValue ?? "").components(separatedBy: ":").map { $0.removingPercentEncoding ?? $0 }
        guard parts.count >= 4 else { return nil }
        let address = parts.dropLast(3).joined(separator: ":")
        return offered.first { [$0.address, $0.port, $0.aeTitle, $0.transferSyntax] == [address] + parts.suffix(3) }
    }
}
