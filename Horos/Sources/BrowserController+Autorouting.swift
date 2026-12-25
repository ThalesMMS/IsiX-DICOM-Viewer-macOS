/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit

// The autorouting functions of the browser: checking the routing filters of
// the preferences and sending the selection through a rule by hand, which
// SourceCopyJob does. The rules themselves are applied by DatabaseRouting,
// through DicomDatabase (Routing).

extension BrowserController {

    /// Tries every routing filter of the preferences on the images of one
    /// study, and says which one has a syntax error.
    @objc(testAutorouting)
    func testAutorouting() {
        SourceCopyJob.checkRoutingFilters(of: database, preferences: sourceList.preferences) { smartAlbumPredicateString($0) }
    }

    /// The study of the row last selected in the thumbnails, else in the list.
    /// A menu asks for it as it opens: the files of a shared database are not
    /// downloaded for it, nor is the person told of those that are missing.
    @objc(selectedStudy)
    func selectedStudy() -> DicomStudy! {
        func study(ofRow row: Any?) -> DicomStudy? {
            (row as? DicomImage)?.series?.study ?? (row as? DicomSeries)?.study ?? row as? DicomStudy
        }
        let cells = horos_oMatrix?.selectedCells ?? [], outline = horos_databaseOutline
        return cells.reversed().lazy.filter(\.isEnabled).compactMap { study(ofRow: ViewerOpener.thumbnailRow($0, of: self.horos_matrixViewArray)) }.first
            ?? (outline?.selectedRowIndexes ?? IndexSet()).reversed().lazy.compactMap { study(ofRow: outline?.item(atRow: $0)) }.first
    }

    /// Sends the selection through the menu item's rule, or through every
    /// rule without one: the database window's contextual menu.
    @objc(applyRoutingRule:)
    func applyRoutingRule(_ sender: Any!) {
        let fromThumbnails = isThumbnailMenuItem(sender) || window?.firstResponder === horos_oMatrix
        if fromThumbnails { NSLog("applyRoutingRule from matrix") }

        // With the ROIs of the open viewers and the reports as they are now.
        let objects = SelectedFiles(of: self, thumbnails: fromThumbnails, onlyImages: false).objects
        SourceCopyJob.route(objects, through: (sender as? NSMenuItem)?.representedObject ?? (sender as? NSCell)?.representedObject,
                            in: database)
    }
}
