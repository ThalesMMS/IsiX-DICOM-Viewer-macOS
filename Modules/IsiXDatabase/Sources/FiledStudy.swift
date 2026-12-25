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

/// The study the index has a file in, and what it says the study is.
///
/// A file made from another repeats its patient and its study. After patients
/// were unified, or studies merged, in the database alone, the files still say
/// what they were: what is made from one of them needs the study it is in.
///
/// An object, which a class implemented for an Objective-C header can store.
public final class FiledStudy: Sendable {
    public let objectID: NSManagedObjectID
    public let studyInstanceUID: String?, studyID: String?, studyDescription: String?
    public let patientName: String?, patientID: String?, patientUID: String?, patientSex: String?
    public let dateOfBirth: Date?, date: Date?

    /// The values as they are stored: the accessors of a study change its texts
    /// as the preferences ask, to show them.
    public init(_ study: NSManagedObject) {
        func stored(_ key: String) -> Any? {
            study.willAccessValue(forKey: key)
            defer { study.didAccessValue(forKey: key) }
            return study.primitiveValue(forKey: key)
        }
        objectID = study.objectID
        studyInstanceUID = stored("studyInstanceUID") as? String
        studyID = stored("id") as? String
        studyDescription = stored("studyName") as? String
        patientName = stored("name") as? String
        patientID = stored("patientID") as? String
        patientUID = stored("patientUID") as? String
        patientSex = stored("patientSex") as? String
        dateOfBirth = stored("dateOfBirth") as? Date
        date = stored("date") as? Date
    }

    /// Which rows of Image are of the file at `path`, in a database whose files
    /// are in `dataFolder`: one of them is stored by its number, or by its name
    /// when it is not a .dcm, and one linked where it is by its path.
    public static func images(ofFileAt path: String, dataFolder: String) -> NSPredicate {
        guard isFile(path, in: dataFolder) else { return NSPredicate(format: "pathString == %@", path) }
        let name = (path as NSString).lastPathComponent as NSString
        guard name.pathExtension == "dcm" else { return NSPredicate(format: "pathString == %@", name) }
        return NSPredicate(format: "pathNumber == %d", name.intValue)
    }

    public static func isFile(_ path: String, in folder: String) -> Bool {
        !folder.isEmpty && path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// The study of the rows of Image that match `images`, those of one file;
    /// nil when there is none, or they are of several, and nothing tells which.
    ///
    /// Image has no index on what names a file. So the studies the file can be
    /// in are looked in first, through the index of their series: `last`, the
    /// one the file before it was in, and those with the Study Instance UID the
    /// file says. Only a file in none of them, one a merge of the index alone
    /// moved, is looked for among all the images.
    ///
    /// To be called on the queue of `context`.
    public static func having(images: NSPredicate, studyInstanceUID: String?, last: NSManagedObjectID?, in context: NSManagedObjectContext) throws -> FiledStudy? {
        func study(with predicate: NSPredicate) throws -> NSManagedObject? {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Image")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [images, predicate])
            request.fetchLimit = 1
            return try context.fetch(request).first?.value(forKeyPath: "series.study") as? NSManagedObject
        }
        var candidates: [NSManagedObjectID] = last.map { [$0] } ?? []
        if let studyInstanceUID, !studyInstanceUID.isEmpty {
            let request = NSFetchRequest<NSManagedObjectID>(entityName: "Study")
            request.resultType = .managedObjectIDResultType
            request.predicate = NSPredicate(format: "studyInstanceUID == %@", studyInstanceUID)
            candidates += try context.fetch(request).filter { $0 != last }
        }
        let found = try candidates.compactMap { try study(with: NSPredicate(format: "series.study == %@", $0)) }
        if found.count > 1 { return nil }
        if let found = found.first { return FiledStudy(found) }
        guard let first = try study(with: NSPredicate(format: "series.study != nil")),
              try study(with: NSPredicate(format: "series.study != nil AND series.study != %@", first)) == nil else { return nil }
        return FiledStudy(first)
    }
}
