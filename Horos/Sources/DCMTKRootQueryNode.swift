/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IsiXDICOMNetwork
import IsiXPreferences

/// The root of a search of a node: its children are the studies found.
/// @usableFromInline because plugins built against the former SDK look up its
/// Objective-C class: without it, the class symbol of an internal Swift class is
/// private external, which a Release build, having no testability, leaves
/// unexported. The attribute gives it public linkage and changes nothing else.
@objc(DCMTKRootQueryNode) @usableFromInline
final class DCMTKRootQueryNode: DCMTKQueryNode, @unchecked Sendable {

    override func queryPrototype() -> DICOMQueryIdentifier? {
        let preferences = PreferencesSource.process.preferences
        var identifier = QueryIdentifiers.studies(options: QueryReturnKeyOptions(
            bodyPartExamined: preferences[NetworkPreferences.cfindBodyPartExaminedSupport],
            commentsAndStatus: preferences[NetworkPreferences.cfindCommentsAndStatusSupport],
            modalitiesInStudy: preferences[NetworkPreferences.supportsQRModalitiesInStudy]))
        identifier.requestReturn(.issuerOfPatientID)
        return identifier
    }

    /// Under childrenLock, as the children it is said of.
    private var cutAtLimit: Int?
    override var cutAt: Int? {
        childrenLock.lock(); defer { childrenLock.unlock() }
        return cutAtLimit
    }

    override func purgeChildren() {
        childrenLock.lock(); defer { childrenLock.unlock() }
        cutAtLimit = nil
        super.purgeChildren()
    }

    override func addChild(_ response: IsiXDCMTKDataset?) {
        childrenLock.lock(); defer { childrenLock.unlock() }
        if childrenStorage == nil { childrenStorage = NSMutableArray() }
        guard let response, let children = childrenStorage else { return }
        let limit = PreferencesSource.process.preferences[NetworkPreferences.maximumNumberOfCFindObjects]
        // At the limit, not past it: the comparison after the fact kept one more.
        if limit > 0 && children.count >= limit {
            guard cutAtLimit == nil else { return }
            cutAtLimit = limit
            NSLog("----- C-Find maximumNumberOfCFindObjects reached: %d, %d", Int32(truncatingIfNeeded: children.count),
                  Int32(truncatingIfNeeded: limit))
            return
        }
        insert(child(DCMTKStudyQueryNode.self, from: response))
        NotificationCenter.default.post(name: NSNotification.Name("realtimeCFindResults"), object: self)
    }
}
