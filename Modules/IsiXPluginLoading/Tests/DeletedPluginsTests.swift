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
@testable import IsiXPluginLoading

@Suite struct DeletedPluginsTests {

    private func isReinstallation(_ path: String, _ identifier: String?, of deleted: inout DeletedPlugins) -> Bool {
        return deleted.takeReinstallation(path: path, identifier: identifier)
    }

    @Test func aDeletedPluginInstalledAgainIsToldOnce() {
        var deleted = DeletedPlugins()
        #expect(!isReinstallation("/a/Tool.isixplugin", "org.example.tool", of: &deleted))
        deleted.add(path: "/a/Tool.isixplugin", identifier: "org.example.tool")
        #expect(!isReinstallation("/a/Other.isixplugin", "org.example.other", of: &deleted))
        #expect(isReinstallation("/b/tool.isixplugin", nil, of: &deleted))
        // It is installed now: another one of its name is a second copy.
        #expect(!isReinstallation("/c/Tool.isixplugin", "org.example.tool", of: &deleted))
    }

    @Test func aPluginInstalledAgainUnderAnotherNameIsTheSame() {
        var deleted = DeletedPlugins()
        deleted.add(path: "/a/Renamed.isixplugin", identifier: "org.example.tool")
        deleted.add(path: "/a/Bare.isixplugin", identifier: nil)
        // Two bundles without an identifier have nothing in common.
        #expect(!isReinstallation("/a/Another.isixplugin", nil, of: &deleted))
        #expect(isReinstallation("/a/Tool.isixplugin", "org.example.tool", of: &deleted))
        #expect(isReinstallation("/a/Bare.isixplugin", nil, of: &deleted))
    }

    @Test func theIdentifierIsReadFromTheFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".isixplugin")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(DeletedPlugins.identifier(ofBundleAt: folder) == nil)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.tool"], format: .xml, options: 0)
            .write(to: folder.appendingPathComponent("Contents/Info.plist"))
        #expect(DeletedPlugins.identifier(ofBundleAt: folder) == "org.example.tool")
    }
}
