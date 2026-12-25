//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData

/// The studies kept in an album, as the database stores them.
///
/// A smart album shows what its filter finds and keeps no study. One tied to it
/// all the same counts as kept in an album: the automatic cleanup never takes it
/// and its deletion asks first, while nothing on the screen shows the tie or
/// undoes it.
public enum AlbumStudies {

    /// Adds to `album` the studies it does not have, unless it is a smart album.
    /// Answers whether it changed. On the queue of its context.
    public static func add(_ studies: [NSManagedObject], to album: NSManagedObject) -> Bool {
        guard (album.value(forKey: "smartAlbum") as? NSNumber)?.boolValue != true else { return false }
        let kept = album.mutableSetValue(forKey: "studies")
        let missing = studies.filter { !kept.contains($0) }
        kept.addObjects(from: missing)
        return !missing.isEmpty
    }

    /// Takes out the studies tied to smart albums, which earlier versions added
    /// when a disc was copied with one of them selected. Answers how many albums
    /// changed; nothing is saved. On the queue of `context`.
    public static func releaseFromSmartAlbums(in context: NSManagedObjectContext) throws -> Int {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Album")
        request.predicate = NSPredicate(format: "smartAlbum == YES AND studies.@count > 0")
        let albums = try context.fetch(request)
        for album in albums { album.mutableSetValue(forKey: "studies").removeAllObjects() }
        return albums.count
    }
}
