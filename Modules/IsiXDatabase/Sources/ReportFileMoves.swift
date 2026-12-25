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

extension ReportFileUse {
    /// The document `study` has as its report, `attached` being the path its
    /// index answers: where the editor moved it (ReportAttachment.document),
    /// which the index then has, stored relative to `baseFolder` when inside.
    /// On the queue of the study's context.
    @discardableResult
    public static func follow(_ attached: String?, of study: NSManagedObject, inDatabaseAt baseFolder: String?) -> String? {
        let document = ReportAttachment.document(of: attached, fileExists: FileManager.default.fileExists(atPath:))
        if let document, document != attached {
            study.willChangeValue(forKey: "reportURL")
            study.setPrimitiveValue(ReportAttachment.storedPath(document, inDatabaseAt: baseFolder), forKey: "reportURL")
            study.didChangeValue(forKey: "reportURL")
        }
        return document
    }
}
