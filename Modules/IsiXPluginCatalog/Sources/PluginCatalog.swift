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
import IsiXPluginLoading

public struct PluginCatalog: Sendable {
    public enum Failure: Error { case format, unavailable, hash, bundle, incompatible, duplicates }
    public struct Entry: Decodable, Sendable {
        public struct Source: Decodable, Sendable {
            public let url: URL
            public let revision: String
        }
        public struct Download: Decodable, Sendable {
            public let url: URL
            public let size: Int
            public let sha256: String
        }
        public let identifier, name, author, license, bundle, version, minimumIsiXVersion: String
        public let summary: [String: String]
        public let architectures: [String]
        public let source: Source
        public let download: Download

        public func description(for language: String) -> String {
            summary[language] ?? summary[String(language.prefix(2))] ?? summary["en"] ?? ""
        }

        public enum Status: Equatable, Sendable {
            case available, installed, update, requiresVersion, requiresArchitecture
        }

        public func status(appVersion: String, architecture: String, installed: [String: String]) -> Status {
            if !architectures.contains(architecture) { return .requiresArchitecture }
            if PluginCatalog.older(appVersion, than: minimumIsiXVersion) { return .requiresVersion }
            guard let current = installed[identifier] else { return .available }
            return PluginCatalog.older(current, than: version) ? .update : .installed
        }

        /// Inspect the resolved bundle, but update only the entry in a managed folder.
        /// Its location determines activation and whether the plugin is shared.
        public func installedEntry(in locations: [(entry: URL, bundle: URL)]) throws -> URL? {
            let matches = locations.filter { PluginCatalog.identity(at: $0.bundle)?.id == identifier }
            guard matches.count <= 1 else { throw Failure.duplicates }
            return matches.first?.entry
        }

        fileprivate var valid: Bool {
            let path = download.url.pathComponents
            return [identifier, name, author, license, summary["en"] ?? ""].allSatisfy {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } && PluginAdmission.isPluginBundle(bundle) && !bundle.contains("/") && !bundle.contains(":")
                && PluginCatalog.numbers(version) != nil && PluginCatalog.numbers(minimumIsiXVersion) != nil
                && !architectures.isEmpty && Set(architectures).isSubset(of: ["arm64", "x86_64"])
                && source.revision.count == 40 && source.revision.allSatisfy(\.isHexDigit)
                && PluginCatalog.secure(source.url) && PluginCatalog.secure(download.url)
                && path.count >= 5 && path.suffix(4).prefix(2).elementsEqual(["releases", "download"])
                && path[path.count - 2].lowercased() != "latest" && download.url.pathExtension == "zip"
                && download.size > 0 && download.sha256.count == 64 && download.sha256.allSatisfy(\.isHexDigit)
        }
    }

    public let entries: [Entry]
    public let ignored: Int

    private struct Index: Decodable {
        struct Item: Decodable {
            let entry: Entry?
            init(from decoder: Decoder) { entry = try? Entry(from: decoder) }
        }
        let format: Int
        let plugins: [Item]
    }

    public init(data: Data) throws {
        guard let index = try? JSONDecoder().decode(Index.self, from: data), index.format == 1 else { throw Failure.format }
        var seen = Set<String>()
        entries = index.plugins.compactMap(\.entry).filter { $0.valid && seen.insert($0.identifier).inserted }
        ignored = index.plugins.count - entries.count
    }

    static func secure(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil
    }

    private static func numbers(_ value: String) -> [Int]? {
        let parts = value.components(separatedBy: ".")
        let result = parts.compactMap { Int($0) }
        guard parts.count == result.count, result.allSatisfy({ $0 >= 0 }) else { return nil }
        return result
    }

    static func older(_ left: String, than right: String) -> Bool {
        guard var a = numbers(left), var b = numbers(right) else { return false }
        while a.last == 0 { a.removeLast() }
        while b.last == 0 { b.removeLast() }
        return a.lexicographicallyPrecedes(b)
    }

    /// A current copy must not hide another one that still needs updating.
    /// The update action explains the conflict before downloading anything.
    public static func installedVersions(in bundles: [URL]) -> [String: String] {
        var result = [String: String]()
        for bundle in bundles {
            guard let info = identity(at: bundle) else { continue }
            if let current = result[info.id], numbers(current) != nil, !older(info.version, than: current) { continue }
            result[info.id] = info.version
        }
        return result
    }

    public static func identity(at bundle: URL) -> (id: String, version: String)? {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String,
              let version = (info["CFBundleShortVersionString"] ?? info["CFBundleVersion"]) as? String else { return nil }
        return (identifier, version)
    }
}
