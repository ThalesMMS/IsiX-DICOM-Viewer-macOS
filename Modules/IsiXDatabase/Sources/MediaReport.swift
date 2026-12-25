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
import Synchronization

/// Reports are optional on a medium. Each successful copy has its own
/// name, even when timestamps and modalities are identical.
public struct MediaReport {
    private let folder: URL
    private let stem: String

    public init(folder: URL, modality: String, date: String) {
        self.folder = folder
        stem = "Report-\(modality) \(date)".replacingOccurrences(of: "/", with: "-")
    }

    public func destination(extension suffix: String) -> URL {
        let ext = suffix.isEmpty ? "" : "." + suffix.replacingOccurrences(of: "/", with: "-")
        var number = 1
        var file = folder.appendingPathComponent(stem + ext)
        while FileManager.default.fileExists(atPath: file.path) {
            number += 1
            file = folder.appendingPathComponent("\(stem) (\(number))\(ext)")
        }
        return file
    }

    /// Called on the burn worker. Do not decode a binary response as text
    /// or publish an HTTP error page as the report.
    public func download(_ url: URL, timeout: TimeInterval = 30, cancelled: () -> Bool) throws {
        guard ["http", "https"].contains(url.scheme?.lowercased()) else { throw URLError(.badURL) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let result = Mutex<Result<(Data, String), Error>?>(nil)
        let signal = DispatchSemaphore(value: 0)
        session.dataTask(with: url) { data, response, error in
            defer { signal.signal() }
            result.withLock { value in
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      error == nil, let data, !data.isEmpty else {
                    value = .failure(error ?? URLError(.badServerResponse))
                    return
                }
                let suffix: String
                switch http.mimeType {
                case "application/pdf": suffix = "pdf"
                case "text/html": suffix = "html"
                default: suffix = url.pathExtension.isEmpty ? "bin" : url.pathExtension
                }
                value = .success((data, suffix))
            }
        }.resume()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while signal.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            if cancelled() { throw CocoaError(.userCancelled) }
            if ProcessInfo.processInfo.systemUptime >= deadline { throw URLError(.timedOut) }
        }
        if cancelled() { throw CocoaError(.userCancelled) }
        guard let (data, ext) = try result.withLock({ try $0?.get() }) else { throw URLError(.badServerResponse) }
        try data.write(to: destination(extension: ext), options: .atomic)
    }
}
