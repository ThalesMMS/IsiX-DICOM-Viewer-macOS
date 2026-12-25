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

/// Pinned, open CT models. Share verified installations with the model
/// library. No image, selection, or study identifier enters the downloader.
public struct CTOrganModel: Sendable {
    public enum Failure: Error { case missing, damaged, invalidModel, unavailable, invalidImage, ambiguous, truncated }
    public enum Scope: Sendable {
        case organs, extended

        fileprivate var dataset: String { self == .organs ? "291" : "297" }
        var resolution: Double { self == .organs ? 1.5 : 3 }
        var levels: Int { self == .organs ? 5 : 4 }

        // CT clipping percentiles, mean and standard deviation of the
        // corresponding full-resolution training plan.
        func normalized(_ hu: Float) -> Float {
            switch self {
            case .organs: (min(276, max(-1024, hu)) + 370.0004) / 436.59987
            case .extended: (min(1588, max(-1004, hu)) + 50.38698) / 503.39236
            }
        }
    }
    public let scope: Scope
    let weights: Data

    private struct Asset: Sendable {
        let name: String
        let size: Int
        let hash: String

        init(_ name: String, _ size: Int, _ hash: String) {
            self.name = name
            self.size = size
            self.hash = hash
        }

        func verified(at url: URL) throws -> Data {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == size
            else { throw Failure.invalidModel }
            let data = try Data(contentsOf: url)
            guard data.count == size, digest(data) == hash else { throw Failure.invalidModel }
            return data
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // Keep filenames sorted for compatibility with the shared model store's
    // directory digest. Install the original license and provenance too.
    private static let license = Asset("LICENSE-TotalSegmentator.txt", 11357, "c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4")
    private static let organs = [
        license,
        Asset("NOTICE.txt", 698, "81420c89edc5f78cace10bcf4b7540b3814bc7d7c8fbe45887a3725998390e61"),
        Asset("dataset.json", 1035, "09089590277fe1e62e73857145617c2392f449fe98a6c752a67aa6dc2023b1e2"),
        Asset("mlx-manifest.json", 63553, "5f29a5502ab772cd34318441fef4fe0f1317c5f7e55d35ce25892ebf93775ed7"),
        Asset("plans.json", 11186, "d77d815eb2bd11ec79b623161561dab4cef3def17dec0a0fe0f8d8dee3a761d5"),
        Asset("weights-fold0.safetensors", 62400122, "6f845ad5d48050e2ead5942548e8a1b90cbf251299c4124df3be3ee5ab828f47")
    ]
    private static let extended = [
        license,
        Asset("NOTICE.txt", 688, "1d382587037a484732d3b39e3a4e0de3c7f1b2cd31b4ac676de2d25183e58c4a"),
        Asset("dataset.json", 3796, "e804e08ad8912e3a6f541741c8c78799d75acbd3f4f3f18ff5f211bbd3da961a"),
        Asset("mlx-manifest.json", 55517, "7317fb2feacde20fbe64aef335e93554bd55e68662b84b72571e52bacb3c7f43"),
        Asset("plans.json", 7110, "d1cb3c15f53dc36fdb618e0f9082573d1f50b74a9b5fa73094ac8680845839f1"),
        Asset("weights-fold0.safetensors", 33109636, "f883c389fb26b8af06583e8fd40097ecbf0c71c4a046c98f8809005c973dc6e4")
    ]

    private static func assets(_ scope: Scope) -> [Asset] { scope == .organs ? organs : extended }

    static var root: URL {
        if let path = ProcessInfo.processInfo.environment["ISIX_TOTALSEGMENTATOR_MODELS"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return URL.applicationSupportDirectory.appending(path: "IsiX/TotalSegmentator/Models", directoryHint: .isDirectory)
    }

    static func directory(in root: URL, scope: Scope = .organs) -> URL {
        let input = assets(scope).map { $0.name + "\n" + $0.hash + "\n" }.joined()
        return root.appending(path: scope.dataset + "-" + digest(Data(input.utf8)), directoryHint: .isDirectory)
    }

    init(directory: URL, scope: Scope = .organs) throws {
        self.scope = scope
        let files = Self.assets(scope)
        for asset in files.dropLast() {
            try Task.checkCancellation()
            _ = try asset.verified(at: directory.appending(path: asset.name))
        }
        guard let tensors = files.last else { throw Failure.invalidModel }
        weights = try tensors.verified(at: directory.appending(path: tensors.name))
    }

    /// Throws `missing` or `damaged` when a download can bring the model back.
    public static func installed(_ scope: Scope = .organs) async throws -> Self {
        try installed(at: directory(in: root, scope: scope), scope: scope)
    }

    static func installed(at url: URL, scope: Scope = .organs) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.missing }
        do {
            return try Self(directory: url, scope: scope)
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            throw Failure.damaged
        }
    }

    /// Removes what a download left when the application quit during it. A
    /// recent folder can be of another process that is still downloading.
    static func removeAbandonedDownloads(in root: URL, now: Date = Date()) {
        let fm = FileManager.default
        let found = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in found where url.lastPathComponent.hasPrefix(stagingPrefix) {
            guard let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(changed) > 24 * 60 * 60 else { continue }
            try? fm.removeItem(at: url)
        }
    }

    /// Puts a complete download in its place. An installation that validates,
    /// which another process may have made meanwhile, is kept; one that does
    /// not is replaced.
    static func install<Model>(_ staging: URL, at destination: URL, validate: (URL) throws -> Model) throws -> Model {
        let fm = FileManager.default
        let model = try validate(staging)
        try Task.checkCancellation()
        if !fm.fileExists(atPath: destination.path) {
            do {
                try fm.moveItem(at: staging, to: destination)
                return model
            } catch {
                // Another process may have installed it since the line above.
                guard fm.fileExists(atPath: destination.path) else { throw error }
            }
        }
        do {
            return try validate(destination)
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            _ = try fm.replaceItemAt(destination, withItemAt: staging, options: .usingNewMetadataOnly)
            return model
        }
    }

    private static let stagingPrefix = ".install-"

    /// Only called after the user requests the download. Incomplete installs
    /// are invisible to readers, including other processes sharing the store.
    public static func download(_ scope: Scope = .organs) async throws -> Self {
        let base = "https://github.com/ThalesMMS/TotalSegmentator-MLX/releases/download/models-2026-12-08-d75c48d/"
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let fm = FileManager.default
        removeAbandonedDownloads(in: root)
        let staging = root.appending(path: stagingPrefix + UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for asset in assets(scope) {
            try Task.checkCancellation()
            guard let url = URL(string: base + scope.dataset + "-float16-" + asset.name) else { throw Failure.invalidModel }
            let (file, response) = try await session.download(from: url)
            defer { try? fm.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.invalidModel }
            try fm.moveItem(at: file, to: staging.appending(path: asset.name))
        }
        return try install(staging, at: directory(in: root, scope: scope)) { try Self(directory: $0, scope: scope) }
    }
}
