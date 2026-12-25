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

/// What the user made in an earlier application and that application keeps in
/// its data folder, not in its settings: report templates, 3D presets, 16-bit
/// colour tables and the pages of the HTML export. The database that is open
/// reads the same folders of its own.
///
/// The earlier folder is only read, and nothing of the open database is
/// replaced: a file of a taken name goes beside it, under a numbered one.
public struct LegacyUserFiles: Sendable, Equatable {
    /// Where the files are, in the earlier folder as in the open database.
    enum Place: CaseIterable {
        case wordTemplates, pagesTemplates, documentTemplates, presets3D, colourTables, htmlTemplates

        func folder(in location: DocumentsLocation) -> String? {
            func documents(_ name: String) -> String? {
                location.documentsDirectory.flatMap { (($0 as NSString).appendingPathComponent(name) as NSString).resolvingSymlinksAndAliases() }
            }
            return switch self {
            case .wordTemplates: documents("WORD TEMPLATES")
            case .pagesTemplates: documents("PAGES TEMPLATES")
            case .documentTemplates: documents("")
            case .presets3D: location.path(of: .presets3D)
            case .colourTables: location.path(of: .colourTables)
            case .htmlTemplates: location.path(of: .htmlTemplates)
            }
        }

        /// Whether subfolders are read too, as the menus do.
        var isDeep: Bool { self != .documentTemplates && self != .colourTables }

        func holds(_ name: String) -> Bool {
            let kind = (name as NSString).pathExtension.lowercased()
            return switch self {
            case .wordTemplates: kind.hasPrefix("doc")
            case .pagesTemplates: Self.packages.contains(kind)
            case .documentTemplates: kind == "odt" || name == "ReportTemplate.rtf"
            case .presets3D: kind == "plist"
            // One of an early version has no extension.
            case .colourTables: kind == "plist" || kind.isEmpty
            case .htmlTemplates: true
            }
        }

        /// A document that may be a folder.
        static let packages = ["pages", "template"]
    }

    struct Item: Sendable, Equatable {
        let place: Place
        /// The path from the folder of the place.
        let path: String
        let source: String
    }

    let items: [Item]
    let destination: DocumentsLocation

    public var count: Int { items.count }

    /// The files of `earlier` that `destination` has not, by their contents,
    /// those of `shipped` (what the application itself installs) left out.
    public init(of earlier: LegacyDatabase, missingFrom destination: DocumentsLocation, shipped: [URL], fileManager: FileManager = .default) {
        self.destination = destination
        let location = DocumentsLocation(documentsDirectory: earlier.folder.path, dataDirectory: earlier.folder.path)
        var items: [Item] = []
        for place in Place.allCases {
            guard let folder = place.folder(in: location), let own = place.folder(in: destination), folder != own else { continue }
            for path in Self.files(of: place, in: folder, fileManager: fileManager) {
                let item = Item(place: place, path: path, source: (folder as NSString).appendingPathComponent(path))
                if shipped.contains(where: { fileManager.contentsEqual(atPath: $0.path, andPath: item.source) }) { continue }
                if Self.target(of: item, in: own, fileManager: fileManager) != nil { items.append(item) }
            }
        }
        self.items = items
    }

    /// Copies the files, and answers how many could not be.
    public func copy(fileManager: FileManager = .default) -> Int {
        items.count { item in
            guard let own = item.place.folder(in: destination) else { return true }
            // It came by another import since: there is nothing to do.
            guard let target = Self.target(of: item, in: own, fileManager: fileManager) else { return false }
            let folder = (target as NSString).deletingLastPathComponent
            // Whole, or not under its name: a full disk leaves no half of a file.
            let draft = (folder as NSString).appendingPathComponent("." + UUID().uuidString)
            do {
                try fileManager.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try fileManager.copyItem(atPath: (item.source as NSString).resolvingSymlinksInPath, toPath: draft)
                try fileManager.moveItem(atPath: draft, toPath: target)
                return false
            } catch {
                try? fileManager.removeItem(atPath: draft)
                return true
            }
        }
    }

    /// The paths of the files of `place` from its folder, sorted.
    private static func files(of place: Place, in folder: String, fileManager: FileManager) -> [String] {
        guard let enumerator = fileManager.enumerator(atPath: folder) else { return [] }
        var found: [String] = []
        while let path = enumerator.nextObject() as? String {
            let name = (path as NSString).lastPathComponent
            var isFolder: ObjCBool = false
            guard !name.hasPrefix("."), fileManager.fileExists(atPath: (folder as NSString).appendingPathComponent(path), isDirectory: &isFolder) else {
                enumerator.skipDescendants()
                continue
            }
            if isFolder.boolValue {
                let isDocument = place == .pagesTemplates && place.holds(name)
                if isDocument { found.append(path) }
                if isDocument || !place.isDeep { enumerator.skipDescendants() }
            } else if place.holds(name) {
                found.append(path)
            }
        }
        return found.sorted()
    }

    /// Where `item` goes in `own`: its path, or the first numbered name that
    /// is free. Nil when one of them already has its contents.
    private static func target(of item: Item, in own: String, fileManager: FileManager) -> String? {
        let path = (own as NSString).appendingPathComponent(item.path) as NSString
        let kind = path.pathExtension
        var candidate = path as String, number = 1
        // The attributes, not fileExists: a link to nothing takes a name too.
        while (try? fileManager.attributesOfItem(atPath: candidate)) != nil {
            if fileManager.contentsEqual(atPath: candidate, andPath: item.source) { return nil }
            number += 1
            candidate = path.deletingPathExtension + " \(number)" + (kind.isEmpty ? "" : "." + kind)
        }
        return candidate
    }
}
