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
import IsiXDatabase
import IsiXDICOMNetwork

/// Where the ROIs, annotations and reports of the images of a Send sheet are
/// read, off the main thread: a private-queue database over the index each
/// image was chosen in. The index of a shared database may be replaced under
/// the sheet; the one held here is still there to read, with its files on the
/// other computer.
///
/// @unchecked Sendable: made on the main thread and never changed; the readers
/// are used only on the queues of their contexts.
struct SendCompanionsSource: @unchecked Sendable {
    private let readers: [(database: DicomDatabase, images: [NSManagedObjectID])]

    /// Reads no row and no file.
    @MainActor init(images: [DicomImage]) {
        // One lookup for each store, not for each image.
        let stores = FederatedListOrigins.grouped(images.map(\.objectID)) { $0.persistentStore }
        readers = stores.compactMap { store in
            (databaseOfRow(store.rows.first)?.privateQueueIndependentDatabase() as? DicomDatabase).map { ($0, store.rows) }
        }
    }

    /// The companions as they are now. Never on the main thread: the files of a
    /// shared database that are not on this computer are downloaded.
    func read() -> [DICOMSendSelection.Companion] {
        var companions: [DICOMSendSelection.Companion] = []
        for reader in readers where !Thread.current.isCancelled {
            reader.database.performBlockAndWait {
                if let exception = HorosObjCException.caught({
                    // Another reading may have been of an earlier report.
                    reader.database.managedObjectContext?.refreshAllObjects()
                    let images = (reader.database.objects(withIDs: reader.images) ?? []).compactMap { $0 as? DicomImage }
                    companions += DICOMSendSelection.companions(of: images)
                }) {
                    LogText.log(exception, stack: true, in: "-[SendCompanionsSource read]")
                }
            }
        }
        return companions
    }
}
