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
import Foundation

/// Finds the images of a SOP Instance UID in the index, which stores it encoded
/// (DicomImage's sopInstanceUIDEncode).
///
/// The attribute has no index: a search is one scan of the table of images, in
/// the store. Reading the images one by one to compare them takes minutes in a
/// database of millions, and keeps them in memory.
public enum SOPInstanceSearch {
    /// The rows of Image with one of these encoded identifiers. A stored one
    /// can have a zero byte after it, and is the same identifier.
    public static func images(encoded: [Data]) -> NSPredicate {
        let named = encoded.filter { !$0.isEmpty }
        return NSPredicate(format: "compressedSopInstanceUID IN %@", named + named.map { $0 + [0] })
    }

    /// An image of this encoded identifier in a series of the SOP class; nil
    /// when there is none. Only that image is read. To be called on the queue
    /// of `context`.
    public static func image(encoded: Data, sopClassUID: String, in context: NSManagedObjectContext) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Image")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            images(encoded: [encoded]), NSPredicate(format: "series.seriesSOPClassUID == %@", sopClassUID),
        ])
        request.fetchLimit = 1
        return try context.fetch(request).first
    }
}
