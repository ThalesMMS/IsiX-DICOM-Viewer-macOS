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

/// Where the lists that replace preferences, DICOM nodes or database servers may
/// come from. What they hold overwrites the application's settings, so a plain
/// `http:` address, which anyone on the way can rewrite, is not read.
public enum RemoteConfigurationURL {

    /// An `https:` address, or a file the person chose or that is local.
    public static func isAcceptable(_ url: URL?) -> Bool {
        guard let url else { return false }
        if url.isFileURL { return url.path.hasPrefix("/") }
        return url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
    }

    /// Validate the entire list before a manual refresh replaces any editable rows.
    public static func locations(from url: URL) async throws -> [[String: PropertyListValue]] {
        guard isAcceptable(url) else { throw URLError(.badURL) }
        let data: Data
        if url.isFileURL {
            data = try await Task.detached { try Data(contentsOf: url) }.value
        } else {
            let (bytes, response) = try await URLSession.shared.data(for: URLRequest(url: url), delegate: Redirects())
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  isAcceptable(http.url) else { throw URLError(.badServerResponse) }
            data = bytes
        }
        return try locations(in: data)
    }

    /// The rows of a list the user chose as a file, each with the `keys` a row
    /// of its kind has at least: a list of something else is refused whole,
    /// before it replaces any editable row.
    public static func locations(fromFile url: URL, requiring keys: [String]) throws -> [[String: PropertyListValue]] {
        let rows = try locations(in: Data(contentsOf: url))
        let isComplete = rows.allSatisfy { row in
            keys.allSatisfy { key in
                switch row[key] {
                case .string, .integer, .real: true
                default: false
                }
            }
        }
        guard isComplete else { throw CocoaError(.propertyListReadCorrupt) }
        return rows
    }

    private static func locations(in data: Data) throws -> [[String: PropertyListValue]] {
        guard let list = try PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return try list.map { item in
            guard let row = PropertyListValue.dictionary(item) else { throw CocoaError(.propertyListReadCorrupt) }
            return row
        }
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme?.lowercased() == "https" && isAcceptable(request.url) ? request : nil)
        }
    }
}
