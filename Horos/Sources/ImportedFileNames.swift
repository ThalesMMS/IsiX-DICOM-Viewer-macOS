//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXDatabase
import Synchronization

/// The name and the folder a file arrived with (`ImportedFileOrigin`), from the
/// moment it is copied into the database to that of reading it.
///
/// A file that is not DICOM has no identity of its own: `DicomFile`'s
/// `readImageFile` makes one out of the file's **name**, and a trailing number is
/// what turns `scan001.jpg`, `scan002.jpg`, … into one series. The database
/// copies the file to a numbered name of its own first - `2173.tif` - so what
/// the reader saw was that number: every raster file, whatever it was called,
/// came out with the same empty stem and they all fell into a single series.
///
/// The database leaves the origin here on its way past, and the reader takes it.
/// It is written in the stored file too, for whoever reads that file later: a
/// rebuild of the index, or another database it is copied to. An entry that is
/// never taken is dropped once the table grows past what an import can hold.
@objc(HorosImportedFileNames)
public final class ImportedFileNames: NSObject {
    /// The origins by path, and the paths in the order they came.
    private static let table = Mutex<(origins: [String: ImportedFileOrigin], order: [String])>(([:], []))
    /// An import hands over its files in one batch, so the table only has to
    /// hold a batch; well past that, the oldest entries were never claimed.
    private static let limit = 20_000

    /// The origin of the file at `path`, which the database owns: written in it.
    static func remember(_ origin: ImportedFileOrigin, forPath path: String) {
        keep(origin, forPath: path)
        origin.write(at: path)
    }

    /// The origin of a file that is about to be read where it is. It is the
    /// person's, and nothing is written in it.
    static func rememberInPlace(_ path: String) {
        keep(ImportedFileOrigin(inPlace: path), forPath: path)
    }

    /// The name alone, from code built when nothing else was kept: a plug-in finds
    /// the selector it was linked against. The folder is the one `path` is in, so
    /// files numbered in sequence still make one series.
    @objc(rememberName:forPath:)
    public static func remember(_ name: String?, forPath path: String?) {
        guard let name, !name.isEmpty, let path, !path.isEmpty else { return }
        let folder = (path as NSString).deletingLastPathComponent as NSString
        keep(ImportedFileOrigin(inPlace: folder.appendingPathComponent(name)), forPath: path)
    }

    private static func keep(_ origin: ImportedFileOrigin, forPath path: String) {
        guard !origin.name.isEmpty, !path.isEmpty else { return }
        table.withLock { table in
            if table.origins.updateValue(origin, forKey: path) == nil { table.order.append(path) }
            while table.order.count > limit {
                table.origins.removeValue(forKey: table.order.removeFirst())
            }
        }
    }

    /// The origin left here for the file, and it is forgotten: a stored file is
    /// read once on the way in. Else the one written in the file.
    static func origin(forPath path: String?) -> ImportedFileOrigin? {
        guard let path else { return nil }
        let kept: ImportedFileOrigin? = table.withLock { table in
            guard let origin = table.origins.removeValue(forKey: path) else { return nil }
            if let position = table.order.firstIndex(of: path) { table.order.remove(at: position) }
            return origin
        }
        return kept ?? .written(at: path)
    }

    /// The name the file arrived with.
    @objc(nameForPath:)
    public static func name(forPath path: String?) -> String? {
        origin(forPath: path)?.name
    }

    @objc public static func forgetAll() {
        table.withLock { table in
            table.origins.removeAll()
            table.order.removeAll()
        }
    }

    @objc public static var count: Int {
        table.withLock { $0.origins.count }
    }
}
