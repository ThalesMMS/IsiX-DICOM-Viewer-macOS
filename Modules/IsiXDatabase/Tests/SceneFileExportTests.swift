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
@testable import IsiXDatabase

@Suite struct SceneFileExportTests {
    private let files = FileManager.default

    /// What the exporter of a scene writes for one triangle with a texture.
    private func writeOBJ(at url: URL) throws {
        let stem = url.deletingPathExtension()
        try Data("""
        #  wavefront obj file

        mtllib \(stem.lastPathComponent).mtl

        v 0 0 0
        v 1 0 0
        v 0 1 0

        g grp1
        usemtl mtl1
        f 1 2 3

        """.utf8).write(to: stem.appendingPathExtension("obj"))
        try Data("newmtl mtl1\nKd 1 0 0\n".utf8).write(to: stem.appendingPathExtension("mtl"))
        try Data([1, 2]).write(to: URL(fileURLWithPath: stem.path + "texture1.png"))
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = files.temporaryDirectory.appendingPathComponent("scene-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            for name in names(folder) { _ = lchflags(folder.appendingPathComponent(name).path, 0) }
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? files.removeItem(at: folder)
        }
        try body(folder)
    }

    private func names(_ folder: URL) -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    @Test func anOBJGoesWithItsMaterialsAndTextures() throws {
        try withFolder { folder in
            let destination = folder.appendingPathComponent("fêmur 1.obj")
            for name in ["fêmur 1.obj", "fêmur 1.mtl"] { try Data("earlier".utf8).write(to: folder.appendingPathComponent(name)) }
            var stage: URL?
            try SceneFileExport.write(to: destination) { stage = $0.deletingLastPathComponent(); try writeOBJ(at: $0) }
            #expect(names(folder).count == 3)
            #expect(try text(destination).contains("mtllib fêmur 1.mtl\n") && text(destination).contains("usemtl mtl1\n"))
            #expect(try text(folder.appendingPathComponent("fêmur 1.mtl")) == "newmtl mtl1\nKd 1 0 0\n")
            #expect(try Data(contentsOf: folder.appendingPathComponent("fêmur 1texture1.png")) == Data([1, 2]))
            #expect(!files.fileExists(atPath: try #require(stage).path))
        }
    }

    /// The exporter adds its own extension to the name, whatever the one typed.
    @Test func aNameTypedInCapitalsIsWritten() throws {
        try withFolder { folder in
            try SceneFileExport.write(to: folder.appendingPathComponent("Bone.OBJ"), writeOBJ)
            #expect(names(folder) == ["Bone.OBJ", "Bone.mtl", "Bonetexture1.png"])
            #expect(try text(folder.appendingPathComponent("Bone.OBJ")).contains("mtllib Bone.mtl\n"))
        }
    }

    /// As in the sandbox, where only the file chosen can be written: the exporter
    /// used to stop at the materials, with the OBJ file made and empty.
    @Test func anOBJWhoseMaterialsAreRefusedKeepsItsGeometry() throws {
        try withFolder { folder in
            let destination = folder.appendingPathComponent("bone.obj"), materials = folder.appendingPathComponent("bone.mtl")
            try Data("earlier".utf8).write(to: destination)
            try Data("locked".utf8).write(to: materials)
            #expect(lchflags(materials.path, UInt32(UF_IMMUTABLE)) == 0)
            try SceneFileExport.write(to: destination, writeOBJ)
            #expect(try text(destination) == "#  wavefront obj file\n\n\nv 0 0 0\nv 1 0 0\nv 0 1 0\n\ng grp1\nf 1 2 3\n")
            #expect(try text(materials) == "locked")
            #expect(names(folder) == ["bone.mtl", "bone.obj"], "a texture stays without its materials")
        }
    }

    @Test func aFailureLeavesTheFolderAsItWas() throws {
        try withFolder { folder in
            let destination = folder.appendingPathComponent("bone.obj")
            // The writer fails after a part of the file.
            #expect(throws: CocoaError.self) {
                try SceneFileExport.write(to: destination) { try Data("v 0".utf8).write(to: $0); throw CocoaError(.fileWriteOutOfSpace) }
            }
            // It says nothing, and there is no file.
            #expect(throws: (any Error).self) { try SceneFileExport.write(to: destination) { _ in } }
            #expect(names(folder).isEmpty)

            // The file itself is refused after its materials went in place.
            try Data("earlier".utf8).write(to: destination)
            try Data("its materials".utf8).write(to: folder.appendingPathComponent("bone.mtl"))
            #expect(lchflags(destination.path, UInt32(UF_IMMUTABLE)) == 0)
            #expect(throws: (any Error).self) { try SceneFileExport.write(to: destination, writeOBJ) }
            #expect(try text(destination) == "earlier")
            #expect(try text(folder.appendingPathComponent("bone.mtl")) == "its materials")
            #expect(names(folder) == ["bone.mtl", "bone.obj"])
        }
    }

    @Test func aFolderThatCannotBeWrittenSaysWhy() throws {
        try withFolder { folder in
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            let error = #expect(throws: (any Error).self) {
                try SceneFileExport.write(to: folder.appendingPathComponent("bone.stl")) { try Data([1]).write(to: $0) }
            }
            #expect(error?.localizedDescription.isEmpty == false)
            #expect(names(folder).isEmpty)
        }
    }

    /// The exporters say nothing of a disk that fills while they write.
    @Test func aFileCutShortByAFullDiskIsNotPublished() throws {
        try withFolder { folder in
            func run(_ arguments: [String]) throws {
                let tool = Process()
                tool.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                tool.arguments = arguments
                tool.standardOutput = FileHandle.nullDevice
                try tool.run()
                tool.waitUntilExit()
                try #require(tool.terminationStatus == 0)
            }
            let image = folder.appendingPathComponent("disk.dmg").path, disk = folder.appendingPathComponent("disk")
            try run(["create", "-quiet", "-size", "8m", "-fs", "HFS+", "-volname", "scene", image])
            try run(["attach", "-quiet", "-nobrowse", "-mountpoint", disk.path, image])
            defer { try? run(["detach", "-quiet", "-force", disk.path]) }
            let destination = disk.appendingPathComponent("bone.wrl")
            try Data("earlier".utf8).write(to: destination)
            #expect(throws: (any Error).self) {
                try SceneFileExport.write(to: destination) { url in
                    let file = try #require(fopen(url.path, "w"))
                    for _ in 0..<200_000 { fputs("0.123456789 0.123456789 0.123456789 0.123456789 0.12345678\n", file) }
                    fclose(file)
                }
            }
            #expect(try text(destination) == "earlier")
            try SceneFileExport.write(to: destination) { try Data("whole".utf8).write(to: $0) }
            #expect(try text(destination) == "whole")
        }
    }

    @Test func aRenderManFileNamesItsPictureAfterItself() throws {
        try withFolder { folder in
            let destination = folder.appendingPathComponent("bone.rib")
            try SceneFileExport.write(to: destination) { url in
                try Data("FrameBegin 1\nDisplay \"\(url.deletingPathExtension().path).tif\" \"file\" \"rgb\"\nFrameEnd".utf8).write(to: url)
            }
            #expect(try text(destination) == "FrameBegin 1\nDisplay \"\(folder.path)/bone.tif\" \"file\" \"rgb\"\nFrameEnd")
        }
    }
}
