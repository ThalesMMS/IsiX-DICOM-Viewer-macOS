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
import IsiXDatabase

// What the browser's selection holds: the children of a study or a series,
// the images a series or a study gives, and the files and objects of the
// rows selected in the outline, downloaded first from a remote database.
// The children of a row are DatabaseItemChildren's; which image of each series
// a study gives and what an empty study loses are IsiXDatabase's
// SelectionImages. The selectors are those of the former
// Objective-C methods, which the viewers, the plugins and the web portal
// call.

/// The toolbar item of the ROIs and key images.
private let OpenKeyImagesAndROIsToolbarItemIdentifier = "ROIsAndKeys.tif"

/// The files a remote database sends at a time.
private let BONJOURPACKETS = 50

/// [object valueForKey: @"type"] is `type`.
nonisolated private func isType(_ object: Any?, _ type: String) -> Bool {
    return BrowserObjC.literallyEqual((object as AnyObject?)?.value(forKey: "type") as? String, type)
}

/// The files of images selected in the shared database that a window shows, or
/// in the local databases a search brought rows of.
struct ShownDatabaseFiles: SelectionFileSource {
    let database: DicomDatabase?

    func path(of image: Any) -> String? {
        (image as? DicomImage)?.completePath()
    }

    func file(of image: Any) -> String? {
        DatabaseImageFiles.localFile(of: image as? NSManagedObject, in: FederatedStudySearch.database(of: image, shown: database), maxFiles: BONJOURPACKETS)
    }

    func isAnswering() -> Bool {
        (database as? RemoteDicomDatabase)?.fetchDatabaseVersion() != nil
    }
}

/// The images of rows of the study list.
@MainActor enum SelectedRowImages {
    /// Adds the images of `rows`, studies and series, to `images`, and the
    /// rows' objects to `tree`. A study gives its images and loses its "No
    /// Autodeletion" series once it has some. A study without any image gives
    /// none and stays: this answers exports and routing too, and only "Delete"
    /// deletes it, after its questions.
    static func gather(_ rows: [NSManagedObject], images correspondingManagedObjects: NSMutableArray, tree treeManagedObjects: NSMutableSet,
                       onlyImages: Bool, browser: BrowserController) {
        for curObj in rows {
            if isType(curObj, "Series") {
                autoreleasepool {
                    correspondingManagedObjects.addObjects(from: browser.imagesArray(curObj, onlyImages: onlyImages) ?? [])
                }
            }

            if isType(curObj, "Study") {
                autoreleasepool {
                    let seriesArray = browser.childrenArray(curObj, onlyImages: onlyImages) ?? []
                    var totImage: Int32 = 0
                    var dontDelete: NSManagedObject?

                    for obj in seriesArray {
                        let imagesArray = browser.imagesArray(obj, onlyImages: onlyImages) ?? []
                        totImage = totImage &+ Int32(truncatingIfNeeded: imagesArray.count)
                        correspondingManagedObjects.addObjects(from: imagesArray)

                        let series = obj as AnyObject
                        if SelectionImages.isNoAutodeletionSeries(name: series.value(forKey: "name") as? String,
                                                                  id: BrowserObjC.intValue(series.value(forKey: "id"))) {
                            dontDelete = obj as? NSManagedObject
                        }
                    }

                    if SelectionImages.losesNoAutodeletionSeries(imageCount: Int(totImage), hasNoAutodeletionSeries: dontDelete != nil),
                       let dontDelete { // there are images, remove the "No Autodeletion" series
                        // In its own context: a search may have brought the row from another database.
                        dontDelete.managedObjectContext?.delete(dontDelete)
                    }
                }
            }

            if !curObj.isDeleted {
                treeManagedObjects.add(curObj)
            }
        }
    }
}

extension BrowserController {

    // MARK: Children and images

    /// The series of a study or the sorted images of a series: DatabaseItemChildren's.
    @discardableResult
    @objc(childrenArray:onlyImages:)
    nonisolated func childrenArray(_ item: Any!, onlyImages: Bool) -> [Any]! {
        DatabaseItemChildren.children(of: item, onlyImages: onlyImages)
    }

    @discardableResult
    @objc(childrenArray:)
    nonisolated func childrenArray(_ item: Any!) -> [Any]! {
        DatabaseItemChildren.children(of: item)
    }

    /// The images of a series, or one image of each series of a study: any
    /// image, the middle one or the first, as `preferredObject` says (see
    /// SelectionImages.Walk).
    @discardableResult
    @objc(imagesArray:preferredObject:onlyImages:)
    nonisolated func imagesArray(_ item: Any!, preferredObject: Int32, onlyImages: Bool) -> [Any]! {
        guard let childrenArray = childrenArray(item, onlyImages: onlyImages) else { return nil }
        var imagesPathArray: NSMutableArray?

        if let raised = HorosObjCException.caught({
            if isType(item, "Series") {
                imagesPathArray = NSMutableArray(array: childrenArray)
            } else if isType(item, "Study") {
                let images = NSMutableArray(capacity: childrenArray.count)
                imagesPathArray = images
                var walk = SelectionImages.Walk(preferred: preferredObject)

                for i in childrenArray {
                    let whichObject = walk.next(hasThumbnail: {
                        (i as? NSManagedObject)?.primitiveValue(forKey: "thumbnail") != nil
                    })

                    switch whichObject {
                    case SelectionImages.any:
                        if let obj = ((i as AnyObject).value(forKey: "images") as? NSSet)?.anyObject() {
                            images.add(obj)
                        }
                    case SelectionImages.middle:
                        // Get the middle image of the series
                        let seriesArray = (self.childrenArray(i, onlyImages: onlyImages) ?? []) as NSArray
                        if let middle = SelectionImages.middleIndex(count: seriesArray.count) {
                            images.add(seriesArray.object(at: middle))
                        }
                    case SelectionImages.firstForFirst:
                        let seriesArray = (self.childrenArray(i, onlyImages: onlyImages) ?? []) as NSArray
                        if seriesArray.count > 0 {
                            images.add(seriesArray.object(at: 0))
                        }
                    default:
                        break
                    }
                }
            }
        }) {
            BrowserObjC.log(raised, stack: true, "-[BrowserController imagesArray:preferredObject:onlyImages:]")
        }

        return imagesPathArray as? [Any]
    }

    /// Any image of each series: the preferred object asked is not used, as
    /// it never was.
    @discardableResult
    @objc(imagesArray:preferredObject:)
    nonisolated func imagesArray(_ item: Any!, preferredObject: Int32) -> [Any]! {
        return imagesArray(item, preferredObject: SelectionImages.any, onlyImages: true)
    }

    @discardableResult
    @objc(imagesArray:onlyImages:)
    nonisolated func imagesArray(_ item: Any!, onlyImages: Bool) -> [Any]! {
        return imagesArray(item, preferredObject: SelectionImages.any, onlyImages: onlyImages)
    }

    @discardableResult
    @objc(imagesArray:)
    nonisolated func imagesArray(_ item: Any!) -> [Any]! {
        return imagesArray(item, preferredObject: SelectionImages.any)
    }

    @discardableResult
    @objc(imagesPathArray:)
    nonisolated func imagesPathArray(_ item: NSManagedObject!) -> [Any]! {
        return (imagesArray(item) as NSArray?)?.value(forKey: "completePath") as? [Any]
    }

    // MARK: The files of the selection

    /// An image of the row selected: of its first series for a study.
    @discardableResult
    func firstObjectForDatabaseOutlineSelection() -> NSManagedObject! {
        guard let databaseOutline = horos_databaseOutline else { return nil }
        var aFile = databaseOutline.item(atRow: databaseOutline.selectedRow) as AnyObject?

        if isType(aFile, "Study") {
            aFile = (aFile?.value(forKey: "series") as? NSSet)?.anyObject() as AnyObject?
        }
        if isType(aFile, "Series") {
            aFile = (aFile?.value(forKey: "images") as? NSSet)?.anyObject() as AnyObject?
        }
        return aFile as? NSManagedObject
    }

    /// The files of the rows selected in the outline, their image objects in
    /// `correspondingManagedObjects` and the rows' objects in
    /// `treeManagedObjects` (SelectedRowImages). The files of a remote database
    /// are downloaded first; the images of those that cannot be are left out,
    /// and the person is told. The last selection of images that was whole is
    /// remembered and answered again while the rows stay the same.
    @discardableResult
    @objc(filesForDatabaseOutlineSelection:treeObjects:onlyImages:)
    func files(forDatabaseOutlineSelection correspondingManagedObjects: NSMutableArray!, treeObjects treeManagedObjects: NSMutableSet!,
                                          onlyImages: Bool) -> NSMutableArray! {
        let selectedFiles = NSMutableArray()
        let databaseOutline = horos_databaseOutline
        let rowEnumerator = databaseOutline?.selectedRowIndexes ?? IndexSet()

        if let cachedIndex = horos_cachedFilesForDatabaseOutlineSelectionIndex,
           let selected = databaseOutline?.selectedRowIndexes, selected == cachedIndex, onlyImages {
            selectedFiles.addObjects(from: (horos_cachedFilesForDatabaseOutlineSelectionSelectedFiles as? [Any]) ?? [])
            correspondingManagedObjects?.addObjects(from: (horos_cachedFilesForDatabaseOutlineSelectionCorrespondingObjects as? [Any]) ?? [])
            treeManagedObjects?.addObjects(from: horos_cachedFilesForDatabaseOutlineSelectionTreeObjects?.allObjects ?? [])
            return selectedFiles
        }

        let database = self.database
        let context = database?.managedObjectContext
        let correspondingManagedObjects = correspondingManagedObjects ?? NSMutableArray()
        let treeManagedObjects = treeManagedObjects ?? NSMutableSet()
        var isWhole = false, missing = 0

        N2ManagedObjectContextPerformAndWait(context) {
            if let raised = HorosObjCException.caught({
                // Without the distant studies.
                SelectedRowImages.gather(rowEnumerator.compactMap { databaseOutline?.item(atRow: $0) as? NSManagedObject }, images: correspondingManagedObjects,
                                         tree: treeManagedObjects, onlyImages: onlyImages, browser: self)

                correspondingManagedObjects.removeDuplicatedObjects()

                if database?.isLocal() != true {
                    let downloaded = SelectionDownload.run(correspondingManagedObjects as [AnyObject], from: ShownDatabaseFiles(database: database), sender: self)
                    correspondingManagedObjects.setArray(downloaded.images)
                    selectedFiles.addObjects(from: downloaded.files)
                    (isWhole, missing) = (downloaded.isWhole, downloaded.missing.count)
                } else {
                    selectedFiles.addObjects(from: (correspondingManagedObjects.value(forKey: "completePath") as? [Any]) ?? [])
                    isWhole = true
                }

                if correspondingManagedObjects.count != selectedFiles.count {
                    NSLog("****** WARNING [correspondingManagedObjects count] != [selectedFiles count]")
                }
            }) {
                BrowserObjC.log(raised, stack: true, "-[BrowserController filesForDatabaseOutlineSelection:treeObjects:onlyImages:]")
            }

            try? context?.save()
        }

        if onlyImages {
            // One cancelled, or with files missing, is not remembered: the same
            // command would find nothing, or the same files missing, until the
            // selection changed.
            horos_cachedFilesForDatabaseOutlineSelectionIndex = isWhole ? databaseOutline?.selectedRowIndexes : nil
            horos_cachedFilesForDatabaseOutlineSelectionSelectedFiles = isWhole ? selectedFiles.mutableCopy() as? NSMutableArray : nil
            horos_cachedFilesForDatabaseOutlineSelectionTreeObjects = isWhole ? treeManagedObjects.mutableCopy() as? NSMutableSet : nil
            horos_cachedFilesForDatabaseOutlineSelectionCorrespondingObjects = isWhole ? correspondingManagedObjects.mutableCopy() as? NSMutableArray : nil
        }
        SelectionDownload.tellMissing(missing)

        return selectedFiles
    }

    @discardableResult
    @objc(filesForDatabaseOutlineSelection:onlyImages:)
    func files(forDatabaseOutlineSelection correspondingManagedObjects: NSMutableArray!, onlyImages: Bool) -> NSMutableArray! {
        return files(forDatabaseOutlineSelection: correspondingManagedObjects, treeObjects: nil, onlyImages: onlyImages)
    }

    @discardableResult
    @objc(filesForDatabaseOutlineSelection:)
    func files(forDatabaseOutlineSelection correspondingManagedObjects: NSMutableArray!) -> NSMutableArray! {
        return files(forDatabaseOutlineSelection: correspondingManagedObjects, onlyImages: true)
    }

    // MARK: The ROIs and key images button

    /// Whether the toolbar's "ROIs and key images" button is available: on a
    /// local database, at once for five rows or more, otherwise when the
    /// selection has key images (Option), ROI images (Shift) or either.
    @objc(resetROIsAndKeysButton)
    func resetROIsAndKeysButton() {
        horos_ROIsAndKeyImagesButtonAvailable = false

        let identifiers = (horos_toolbar?.items ?? []).map { $0.itemIdentifier.rawValue }
        guard identifiers.contains(where: { BrowserObjC.literallyEqual($0, OpenKeyImagesAndROIsToolbarItemIdentifier) }),
              self.database?.isLocal() == true else { return }

        if (horos_databaseOutline?.selectedRowIndexes.count ?? 0) >= 5 {
            horos_ROIsAndKeyImagesButtonAvailable = true
        } else {
            let flags = NSApplication.shared.currentEvent?.modifierFlags ?? []
            if flags.contains(.option) {
                horos_ROIsAndKeyImagesButtonAvailable = markedImages.hasKeyImages(nil)
            } else if flags.contains(.shift) {
                horos_ROIsAndKeyImagesButtonAvailable = markedImages.hasROIImages(nil)
            } else {
                horos_ROIsAndKeyImagesButtonAvailable = markedImages.hasROIsOrKeyImages(nil)
            }
        }
    }
}
