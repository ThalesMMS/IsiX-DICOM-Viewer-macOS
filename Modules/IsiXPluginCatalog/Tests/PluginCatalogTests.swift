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
import Testing
@testable import IsiXPluginCatalog

@Suite struct PluginCatalogTests {
    let entry = """
    {"identifier":"org.example.test","name":"Test","author":"Test","license":"MIT","summary":{"en":"Example"},
    "source":{"url":"https://example.org", "revision":"0123456789012345678901234567890123456789"},
    "version":"1.10","minimumIsiXVersion":"6.0","bundle":"Sample.isixplugin","architectures":["arm64"],
    "download":{"url":"https://example.org/releases/download/v1/plugin.zip","size":4,
    "sha256":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}}
    """

    func catalog(_ items: [String], format: Int = 1) throws -> PluginCatalog {
        try PluginCatalog(data: Data("{\"format\":\(format),\"plugins\":[\(items.joined(separator: ","))]}".utf8))
    }

    @Test func validatesAndMatchesByIdentifier() throws {
        let result = try catalog(["{}", entry, entry, entry.replacingOccurrences(of: "https:", with: "http:"),
                                  entry.replacingOccurrences(of: "/v1/", with: "/latest/")])
        #expect(result.ignored == 4)
        let plugin = try #require(result.entries.first)
        #expect(plugin.description(for: "pt-BR") == "Example")
        #expect(plugin.status(appVersion: "6", architecture: "arm64", installed: ["Test":"1"]) == .available)
        #expect(plugin.status(appVersion: "6", architecture: "arm64", installed: [plugin.identifier:"1.9"]) == .update)
        #expect(plugin.status(appVersion: "6", architecture: "arm64", installed: [plugin.identifier:"1.10.0"]) == .installed)
        #expect(plugin.status(appVersion: "5.9", architecture: "arm64", installed: [:]) == .requiresVersion)
        #expect(plugin.status(appVersion: "6", architecture: "x86_64", installed: [:]) == .requiresArchitecture)
        #expect(throws: PluginCatalog.Failure.format) { try catalog([], format: 2) }
    }
}
