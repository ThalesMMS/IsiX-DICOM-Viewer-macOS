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

/// Shared by the brush planes of one segmentation, independent of the name,
/// the viewer's selection groups and each plane's own plugin identifier.
public struct ROIStructureLink: Sendable, Equatable {
    public let id: UUID
    public var showsAxes: Bool

    public init(id: UUID = UUID(), showsAxes: Bool = false) {
        self.id = id
        self.showsAxes = showsAxes
    }

    /// A partial rename splits the rows in the manager. Keep that boundary
    /// without pulling unrelated brushes bearing the same name into a volume.
    public struct Group: Hashable, Sendable {
        public let id: UUID
        public let name: String
    }

    public func group(named name: String?) -> Group {
        Group(id: id, name: name ?? "")
    }

    /// The unkeyed archive must keep its field count. A brush never carries
    /// a length ratio, so its existing optional link can store both IDs.
    private static let prefix = "isix-structure:"

    public func archived(identifier: UUID?) -> String {
        Self.prefix + id.uuidString + (showsAxes ? "/1/" : "/0/") + (identifier?.uuidString ?? "")
    }

    public static func read(_ text: String?) -> (structure: Self, identifier: UUID?)? {
        guard let text, text.hasPrefix(prefix), text.utf8.count <= 100 else { return nil }
        let parts = text.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, let id = UUID(uuidString: String(parts[0])),
              parts[1] == "0" || parts[1] == "1" else { return nil }
        let identifier = UUID(uuidString: String(parts[2]))
        guard parts[2].isEmpty || identifier != nil else { return nil }
        return (Self(id: id, showsAxes: parts[1] == "1"), identifier)
    }

    /// Only for previous automatic masks with the original generated title
    /// and style. New masks carry the link even after a rename or recolour.
    public static func legacy(name: String, opacity: Float, format: String, anatomy: Set<String>) -> Self? {
        guard abs(opacity - 0.48) < 0.0001, let separator = name.range(of: " · "),
              anatomy.contains(String(name[separator.upperBound...])) else { return nil }
        let title = String(name[..<separator.lowerBound])
        guard let number = Int(title.filter(\.isNumber)), number > 0,
              title == String(format: format, number) else { return nil }
        return Self(id: ROIPersistentIdentifier.derived(from: "structure:" + name))
    }
}
