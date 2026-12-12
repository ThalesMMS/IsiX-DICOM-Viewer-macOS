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
import CryptoKit
import IsiXPluginLoading

public final class CatalogTransport: NSObject, URLSessionTaskDelegate, Sendable {
    public static let index = URL(string: "https://raw.githubusercontent.com/ThalesMMS/isixplugins/main/index.json")!

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                           completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(PluginCatalog.secure) == true ? request : nil)
    }

    private func session(timeout: Double) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = timeout
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    private func accept(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.url.map(PluginCatalog.secure) == true else { throw PluginCatalog.Failure.unavailable }
    }

    public func load() async throws -> PluginCatalog {
        var address = Self.index
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["HOROS_PLUGIN_CATALOG_TEST_URL"],
           let url = URL(string: raw), PluginCatalog.secure(url), ["localhost", "127.0.0.1", "::1"].contains(url.host) {
            address = url
        }
        #endif
        let session = session(timeout: 10)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: address)
        try accept(response)
        let catalog = try PluginCatalog(data: data)
        if catalog.ignored > 0 { NSLog("Skipped %ld invalid or duplicate plugin entries", catalog.ignored) }
        return catalog
    }

    public func stage(_ entry: PluginCatalog.Entry, in directory: URL) async throws -> URL {
        let session = session(timeout: 300)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(from: entry.download.url)
        defer { try? FileManager.default.removeItem(at: file) }
        try accept(response)
        return try Self.unpack(file, entry: entry, in: directory)
    }

    static func unpack(_ file: URL, entry: PluginCatalog.Entry, in directory: URL) throws -> URL {
        let failure = PluginCatalog.Failure.bundle
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == entry.download.size else {
            throw PluginCatalog.Failure.hash
        }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard sha == entry.download.sha256.lowercased() else { throw PluginCatalog.Failure.hash }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", file.path, directory.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, try manager.contentsOfDirectory(atPath: directory.path) == [entry.bundle] else {
            throw failure
        }
        let bundle = directory.appendingPathComponent(entry.bundle)
        guard let children = manager.enumerator(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { throw failure }
        for case let url as URL in children {
            guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw failure }
        }
        guard let actual = PluginCatalog.identity(at: bundle), actual.id == entry.identifier,
              actual.version == entry.version, PluginAdmission.refusal(forBundleAt: bundle) == nil else { throw failure }
        return bundle
    }
}
