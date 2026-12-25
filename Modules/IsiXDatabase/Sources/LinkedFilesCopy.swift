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

/// What a copy of linked files asks of the database it copies them into.
public protocol LinkedFilesDatabase {
    associatedtype Image
    associatedtype Series: Hashable

    func series(of image: Image) -> Series?
    /// The images of `series`, one per frame of its files.
    func images(of series: Series) -> [Image]
    /// Where the file of `image` is.
    func file(of image: Image) -> String?
    /// Copies `file`, that of `image`, into the data folder, whole or not at
    /// all; answers the name it has there.
    func copy(_ file: String, of image: Image) throws -> String
    /// Has `image` open the file `name` of the data folder.
    func open(_ name: String, for image: Image)
    /// Whether what was changed is on the disk.
    func save() -> Bool
}

/// Copies the files of linked images into the data folder of their database,
/// one at a time, for the command that does it with a selection.
///
/// A file that cannot be copied is counted, and its images keep opening the
/// original. What was changed is saved every few seconds, and once more by
/// `finish`: until then a crash would leave copies that no image opens, and the
/// index on a medium that may be gone.
///
/// For one thread, that of the context of the images.
public final class LinkedFilesCopy<Database: LinkedFilesDatabase> {
    private let database: Database
    private let saveInterval: TimeInterval
    private var lastSave = Date.timeIntervalSinceReferenceDate
    private var isSaved = true
    private var grouped: [Database.Series: LinkedFileImages<Database.Image>] = [:]
    /// The files that were not copied.
    public private(set) var failures = 0

    public init(into database: Database, saveInterval: TimeInterval = 5) {
        self.database = database
        self.saveInterval = saveInterval
    }

    /// Copies the file of `image`, which is linked, and has every image of its
    /// series with that file open the copy.
    public func copy(_ image: Database.Image) {
        do {
            guard let file = database.file(of: image) else { throw CocoaError(.fileNoSuchFile) }
            let images = images(ofFile: file, with: image)
            let name = try database.copy(file, of: image)
            isSaved = false
            for image in images { database.open(name, for: image) }
        } catch {
            NSLog("---- linked files: a file could not be copied into the database folder: %@", error.localizedDescription)
            countFailure()
        }
        if Date.timeIntervalSinceReferenceDate - lastSave >= saveInterval { save() }
    }

    /// One more file that was not copied: the reading of the database raised.
    public func countFailure() { failures += 1 }

    /// Saves what is not saved yet, once the last file was copied or the copy
    /// was cancelled.
    public func finish() { save() }

    private func save() {
        if !isSaved { isSaved = database.save() }
        lastSave = Date.timeIntervalSinceReferenceDate
    }

    /// The images of the series with that file. The series is read once, before
    /// its first copy: read for each file, thousands of images took seconds.
    private func images(ofFile file: String, with image: Database.Image) -> [Database.Image] {
        guard let series = database.series(of: image) else { return [image] }
        if grouped[series] == nil { grouped[series] = LinkedFileImages(database.images(of: series), file: database.file(of:)) }
        return grouped[series]?[file] ?? [image]
    }
}

/// The images of a series by the file each opens: one image for a file of one
/// frame, all of them for a multiframe one.
struct LinkedFileImages<Image> {
    /// By the name as it is written: two that differ only in their Unicode
    /// normalization, equal as `String`s, are two files on some volumes.
    private var images: [NSString: [Image]] = [:]

    init(_ images: [Image], file: (Image) -> String?) {
        for image in images {
            guard let file = file(image) else { continue }
            self.images[file as NSString, default: []].append(image)
        }
    }

    subscript(file: String) -> [Image]? { images[file as NSString] }
}
