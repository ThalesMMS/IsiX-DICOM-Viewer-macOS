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

import Cocoa
import IsiXDatabase

/// The name of the exception an HorosObjCException.perform error carries.
private func exception(_ error: Error) -> NSException? {
    return (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException
}

/// C's conversion of a floating-point value to int: truncation toward zero, as
/// `int width += size.width` did.
private func cInt(_ value: CGFloat) -> Int32 {
    return Int32(truncatingIfNeeded: Int64(value))
}

private let MARGIN: Int32 = 3

/// The thumbnails matrix of the database window, customClass of its xib.
///
/// Implemented in Swift: the Objective-C name and <Horos/BrowserMatrix.h>
/// are those of the former class. The former class declared
/// NSPasteboardItemDataProvider without implementing its required method; the
/// Swift class does not declare it.
@objc(BrowserMatrix)
public final class BrowserMatrix: NSMatrix, NSDraggingSource {
    /// The graph of the database window this matrix is in, which hands it the
    /// browser whose thumbnails it shows; nil outside that window.
    private var browserWindow: BrowserWindowGraph? {
        PreferencesSource.process.processGraph.browserWindow(of: window)
    }

    public override func acceptsFirstMouse(for theEvent: NSEvent?) -> Bool {
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let pitch = cellSize.height + intercellSpacing.height
        guard pitch > 0, numberOfRows > 0 else { return }
        let first = max(0, Int((dirtyRect.minY - bounds.minY) / pitch))
        let end = min(numberOfRows, Int((dirtyRect.maxY - bounds.minY) / pitch) + 1)
        guard first < end else { return }
        for row in first..<end {
            for column in 0..<numberOfColumns {
                if let button = cell(atRow: row, column: column) as? NSButtonCell {
                    MRThumbnailLabels.draw(button, in: cellFrame(atRow: row, column: column), flipped: isFlipped)
                }
            }
        }
    }

    public override func selectedCell() -> NSCell? {
        let s = super.selectedCell()

        if (s as? NSButtonCell)?.isTransparent ?? false {
            for case let c as NSButtonCell in super.selectedCells {
                if c.isTransparent == false {
                    return c
                }
            }
        }

        return s
    }

    /// The selected button cells that are not transparent.
    public override var selectedCells: [NSCell] {
        return super.selectedCells.filter { ($0 as? NSButtonCell)?.isTransparent == false }
    }

    @objc(selectCellEvent:)
    func selectCellEvent(_ theEvent: NSEvent) {
        var row = 0, column = 0

        if self.getRow(&row, column: &column, for: self.convert(theEvent.locationInWindow, from: nil)) {
            // With no thumbnail selected, as after a click on an empty place, there is nothing to extend.
            // The range is highlighted: without that, the matrix takes it out of the selection.
            if theEvent.modifierFlags.contains(.shift), let first = self.selectedCells.first {
                let start = (self.cells as NSArray).index(of: first)
                let end = (self.cells as NSArray).index(of: self.cell(atRow: row, column: column) as Any)

                self.setSelectionFrom(start, to: end, anchor: start, highlight: true)

            } else if theEvent.modifierFlags.contains(.command) {
                // One already selected stays so, and the others with it. One added is highlighted: the menu's
                // commands and the drag act on it too.
                if !(self.selectedCells as NSArray).contains(self.cell(atRow: row, column: column) as Any) {
                    let end = (self.cells as NSArray).index(of: self.cell(atRow: row, column: column) as Any)

                    self.setSelectionFrom(end, to: end, anchor: end, highlight: true)
                }

            } else {
                if self.cell(atRow: row, column: column)?.isHighlighted == false { self.selectCell(atRow: row, column: column) }
            }
        }
    }

    @objc(startDrag:)
    func startDrag(_ event: NSEvent) {
        do {
            try HorosObjCException.perform {
                let event_location = event.locationInWindow
                var local_point = self.convert(event_location, from: nil)

                local_point.x -= 35
                local_point.y += 35

                let cells = self.selectedCells

                if cells.count > 0 {
                    let subArray = cells.prefix(20)

                    var width: Int32 = 0
                    let firstCell = subArray[0].image

                    width += MARGIN
                    for cell in subArray {
                        width = cInt(CGFloat(width) + (cell.image?.size.width ?? 0))
                        width += MARGIN
                    }

                    let dragImages = subArray.map(\.image)
                    let thumbnail = NSImage(size: NSMakeSize(CGFloat(width), 70+6), flipped: false) { bounds in
                        NSColor.gray.set()
                        bounds.fill(using: .copy)

                        var drawingWidth = MARGIN
                        for i in 0..<dragImages.count {
                            NSMakeRect(CGFloat(drawingWidth), 0, firstCell?.size.width ?? 0, firstCell?.size.height ?? 0).fill(using: .copy)

                            let im = dragImages[i]
                            im?.draw(at: NSMakePoint(CGFloat(drawingWidth), 3), from: NSMakeRect(0, 0, im?.size.width ?? 0, im?.size.height ?? 0), operation: .copy, fraction: 0.8)

                            drawingWidth = cInt(CGFloat(drawingWidth) + (im?.size.width ?? 0))
                            drawingWidth += MARGIN
                        }
                        return true
                    }

                    // The selection is captured now, as object identifiers; the drop reads
                    // nothing from this matrix. A placeholder of an excluded series names
                    // no row; with nothing else selected there is nothing to drag.
                    guard let browser = self.browserWindow?.browser else { return }
                    let objects = ThumbnailCellTag.rows(tags: cells.map(\.tag), of: browser.matrixViewArray ?? [])
                    if objects.isEmpty { return }
                    let promise = browser.filePromise(forDatabaseObjects: objects)
                    if promise == nil { return }

                    let di = NSDraggingItem(pasteboardWriter: promise!)
                    let p = self.convert(event.locationInWindow, from: nil)
                    di.setDraggingFrame(NSMakeRect(p.x-thumbnail.size.width/2, p.y-thumbnail.size.height/2, thumbnail.size.width, thumbnail.size.height), contents: thumbnail)

                    let session = self.beginDraggingSession(with: [di], event: event, source: self)
                    session.animatesToStartingPositionsOnCancelOrFail = true
                }
            }
        } catch {
            if let e = exception(error) { _N2LogExceptionImpl(e, false, "-[BrowserMatrix startDrag:]") }
        }
    }

    public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .generic
    }

    // Option-drag: the displayed frame of an image thumbnail as one JPEG, or a
    // folder of JPEGs and PDF reports for a series or study thumbnail.
    @objc(startDragJPEG:)
    func startDragJPEG(_ event: NSEvent) {
        var row = 0, column = 0
        if !self.getRow(&row, column: &column, for: self.convert(event.locationInWindow, from: nil)) {
            return
        }
        guard let selectedButtonCell = self.cell(atRow: row, column: column) as? NSButtonCell,
              let browser = self.browserWindow?.browser else { return }
        let objects = browser.matrixViewArray ?? []
        if selectedButtonCell.isTransparent || !selectedButtonCell.isEnabled {
            return
        }
        guard let selectedButtonCellTag = ThumbnailCellTag.rowIndex(tag: selectedButtonCell.tag, count: objects.count) else { return }
        self.selectCell(atRow: row, column: column)
        browser.matrixPressed(self)
        let selectedObject = objects[selectedButtonCellTag] as? NSManagedObject
        do {
            try HorosObjCException.perform {
                let image = selectedButtonCell.image
                let thumbnailWidth = cInt((image?.size.width ?? 0) + 6)
                let thumbnail = NSImage(size: NSMakeSize(CGFloat(thumbnailWidth), 70+6), flipped: false) { _ in
                    NSColor.gray.set()
                    NSMakeRect(0, 0, CGFloat(thumbnailWidth), 70+6).fill(using: .copy)
                    NSMakeRect(3, 0, image?.size.width ?? 0, image?.size.height ?? 0).fill(using: .copy)
                    image?.draw(at: NSMakePoint(3, 3), from: NSMakeRect(0, 0, image?.size.width ?? 0, image?.size.height ?? 0), operation: .copy, fraction: 0.8)
                    return true
                }

                var promise: NSPasteboardWriting? = nil
                if let selectedImage = selectedObject as? DicomImage, selectedImage.isImageStorage()?.boolValue ?? false,
                   !BrowserController.isReportSeries(forFileExport: selectedImage.series) {
                    // The frame of that image, as displayed, captured before the drag starts.
                    guard let pix = browser.previewPane.frame(of: selectedImage), !pix.notAbleToLoadImage else { return }
                    let jpeg = NSBitmapImageRep.representationOfImageReps(in: pix.deliveredImage()?.representations ?? [], using: .jpeg, properties: [.compressionFactor: NSNumber(value: 0.9)])
                    let name = String(format: "%@.%ld.jpg", ((selectedImage.completePath() as NSString?)?.lastPathComponent ?? "(null)") as NSString, pix.frameNo)
                    promise = browser.filePromise(forJPEGData: jpeg, name: name)
                } else {
                    promise = browser.filePromise(forDatabaseObjects: [selectedObject as Any], asJPEG: true)
                }
                if promise == nil { return }

                let di = NSDraggingItem(pasteboardWriter: promise!)
                let p = self.convert(event.locationInWindow, from: nil)
                di.setDraggingFrame(NSMakeRect(p.x-thumbnail.size.width/2, p.y-thumbnail.size.height/2, thumbnail.size.width, thumbnail.size.height), contents: thumbnail)

                let session = self.beginDraggingSession(with: [di], event: event, source: self)
                session.animatesToStartingPositionsOnCancelOrFail = true
            }
        } catch {
            if let e = exception(error) { _N2LogExceptionImpl(e, false, "-[BrowserMatrix startDragJPEG:]") }
        }
    }

    // Three gestures share this mouse-down. A click selects, and its original
    // event (with its click count and modifiers) reaches NSMatrix untouched. A drag
    // of at least four points starts a DICOM file promise, or a JPEG/PDF one with
    // Option. Holding the button still for one second starts the drag as well,
    // which is the behaviour a trackpad needs and the periodic pump that keeps the
    // second-long hold measurable.
    public override func mouseDown(with event: NSEvent) {
        self.window?.makeFirstResponder(self)
        var row = 0, column = 0
        if !self.getRow(&row, column: &column, for: self.convert(event.locationInWindow, from: nil)) {
            super.mouseDown(with: event)
            return
        }
        let cell = self.cell(atRow: row, column: column) as? NSButtonCell
        if (cell?.isTransparent ?? false) || !(cell?.isEnabled ?? false) || event.clickCount > 1 {
            super.mouseDown(with: event)
            return
        }

        do {
            try HorosObjCException.perform {
                NSEvent.stopPeriodicEvents()
                NSEvent.startPeriodicEvents(afterDelay: 0, withPeriod: 0.001)
            }
        } catch {
            if let e = exception(error) { _N2LogExceptionImpl(e, false, "-[BrowserMatrix mouseDown:]") }
        }

        let start = Date()
        let mask: NSEvent.EventTypeMask = [.leftMouseUp, .leftMouseDragged, .periodic]

        // A return inside the former @try left the method; this is set before each.
        var returned = false
        do {
            try HorosObjCException.perform {
                while true {
                    // Peek: a mouse-up must stay queued so NSMatrix handles the click
                    // with the mouse-down event this method was given.
                    let nextEvent = self.window?.nextEvent(matching: mask, until: Date.distantFuture,
                                                           inMode: .eventTracking, dequeue: false)
                    if nextEvent == nil {
                        break
                    }

                    if nextEvent!.type == .leftMouseUp {
                        NSEvent.stopPeriodicEvents()
                        super.mouseDown(with: event)
                        returned = true
                        return
                    }

                    _ = self.window?.nextEvent(matching: mask, until: Date.distantPast,
                                               inMode: .eventTracking, dequeue: true)

                    if nextEvent!.type == .leftMouseDragged {
                        let dx = nextEvent!.locationInWindow.x - event.locationInWindow.x
                        let dy = nextEvent!.locationInWindow.y - event.locationInWindow.y
                        if dx * dx + dy * dy < 16.0 {
                            continue
                        }

                        NSEvent.stopPeriodicEvents()
                        if event.modifierFlags.contains(.option) {
                            self.startDragJPEG(event)
                        } else {
                            if !(self.selectedCells as NSArray).contains(cell as Any) {
                                self.selectCellEvent(event)
                            }
                            self.startDrag(nextEvent!)
                        }
                        returned = true
                        return
                    }

                    if start.timeIntervalSinceNow >= -1 { // still inside the one second hold
                        continue
                    }

                    NSEvent.stopPeriodicEvents()
                    if event.modifierFlags.contains(.option) {
                        self.startDragJPEG(event)
                    } else {
                        self.selectCellEvent(event)
                        self.startDrag(event)
                    }
                    returned = true
                    return
                }
            }
        } catch {
            if let e = exception(error) { _N2LogExceptionImpl(e, false, "-[BrowserMatrix mouseDown:]") }
        }
        if returned {
            return
        }

        NSEvent.stopPeriodicEvents()
    }

    /// The commands of the thumbnails' menu act on the selected cells: the one
    /// clicked is selected, and the thumbnails get the focus, before it opens.
    private func prepareMenu(for event: NSEvent) {
        self.selectCellEvent(event)

        browserWindow?.browser.matrixPressed(self)
    }

    public override func rightMouseDown(with theEvent: NSEvent) {
        prepareMenu(for: theEvent)

        super.rightMouseDown(with: theEvent)
    }

    /// AppKit asks for the menu of a Control-click with the press of the left
    /// button, and sends no right button event.
    public override func menu(for event: NSEvent) -> NSMenu? {
        if event.type == .leftMouseDown && event.modifierFlags.contains(.control) { prepareMenu(for: event) }

        return super.menu(for: event)
    }
}
