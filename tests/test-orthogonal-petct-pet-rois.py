#!/usr/bin/env python3
"""The row of the PET of the PET-CT window edits the ROIs of the 2D viewer of the PET, and undoes in it.

The original view of that row lists the ROIs of the 2D viewer of the PET; the
rows of the CT and of the fusion keep what is drawn on them in the window. The
window had no undo: Delete took a measure off the 2D viewer, no step was
recorded and Command-Z did nothing. The application's window is driven here
over stand-ins of the two 2D viewers, which note what their undo is asked:

- with any of the three views of the row of the PET as the key view, a step,
  Undo and Redo go to the viewer of the PET; a ROI deleted there is back in
  the 2D viewer and in the window, with the point of it in the reformatted
  views, and Redo removes it again;
- with a view of the two other rows, or none, no viewer is asked: Undo beeps.

The window shows the slices the two stacks share. Its lists of ROIs were
those of the whole series of the PET, from the first: with a PET that starts
before the CT, a ROI drawn on slice i of the window went on slice i of the
series, as many slices away as were left out. For a stack of the PET that
starts and ends before, with or after the CT, in both orders, as the window
opens and after setMovieIndex to each time:

- a ROI drawn on the original view of the PET is on its own slice of the 2D
  viewer, which has the same place in the patient;
- a point the 2D viewer has is on the slice of the window of the same place, and
  on that slice's row of the reformatted views; one on a slice left out is not shown;
- a new ROI does not take the name of one on a slice left out, nor does a point put in a
  reformatted view;
- where the whole series is shown, the original view has the array of the 2D viewer;
- what is drawn on the CT stays in the window, on its slice and time.

    python3 tests/test-orthogonal-petct-pet-rois.py [<git revision>]
"""
import sys

import orthogonal_mpr_probe

MAIN = r'''
        func shown(_ view: OrthogonalMPRView) -> [ROI] { view.curRoiList.compactMap { $0 as? ROI } }
        func point(_ x: Double, _ y: Double) -> ROI {
            let roi = ROI(type: .t2DPoint, 1, 1, .zero)
            roi.rect = NSRect(x: x, y: y, width: 0, height: 0)
            return roi
        }
        /// `view`, in a window of `controller`.
        func shellFor(_ controller: NSWindowController, _ view: DCMView) -> DCMView {
            let shell = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [], backing: .buffered, defer: true)
            shell.isReleasedWhenClosed = false
            controller.window = shell
            shell.contentView?.addSubview(view)
            return view
        }

        do {
            let ct = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 40)])
            let pet = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 10, spacing: 4)])
            let window = OrthogonalMPRPETCTViewer(ct, pet), row = window.PETController!
            func views(_ row: OrthogonalMPRPETCTController) -> [OrthogonalMPRView] { [row.originalView(), row.xReslicedView(), row.yReslicedView()] }
            for (name, key) in zip(["axial", "coronal", "sagittal"], views(row)) {
                window.key = key
                row.originalView().setCrossPosition(5.5, 5.5)
                let axial = row.originalView()!, list = pet.rois[0].object(at: axial.curImage) as! NSMutableArray, measure = point(5, 5)
                list.setArray([measure])
                row.refreshViews()
                check(shown(axial).elementsEqual([measure], by: ===) && shown(row.xReslicedView()).count == 1, "\(name) of the PET: the ROI of the 2D viewer is not in the window")
                pet.undoAsked = []
                window.add(toUndoQueue: "roi")
                axial.curRoiList.removeObject(identicalTo: measure)
                row.refreshViews()
                window.undo(nil)
                check(list.count == 1 && list.object(at: 0) as AnyObject === measure, "\(name) of the PET: Undo does not bring the ROI back in the 2D viewer")
                check(shown(axial).elementsEqual([measure], by: ===) && shown(row.xReslicedView()).count == 1 && shown(row.yReslicedView()).count == 1,
                      "\(name) of the PET: Undo does not bring the ROI back in the window")
                window.redo(nil)
                check(list.count == 0 && views(row).allSatisfy { shown($0).isEmpty }, "\(name) of the PET: Redo does not remove the ROI again")
                check(pet.undoAsked == ["add roi", "undo", "redo"], "\(name) of the PET: its 2D viewer was asked \(pet.undoAsked)")
            }
            check(ct.undoAsked.isEmpty && NSSound.beeps == 0, "the row of the PET asks the viewer of the CT \(ct.undoAsked), or beeps")
            pet.undoAsked = []
            let others = views(window.CTController) + views(window.PETCTController)
            for key in others + [nil] {
                window.key = key
                window.add(toUndoQueue: "roi")
                window.undo(nil)
                window.redo(nil)
            }
            check(ct.undoAsked.isEmpty && pet.undoAsked.isEmpty, "a row with ROIs of its own asks a 2D viewer: \(ct.undoAsked) and \(pet.undoAsked)")
            check(NSSound.beeps == 2 * (others.count + 1), "Undo and Redo with nothing to undo beeped \(NSSound.beeps) times")
        }

        for (first, count, up) in [(-60.0, 41, true), (-60.0, 41, false), (-30.0, 21, true), (-30.0, 21, false), (-15.0, 10, true), (0.0, 30, false)] {
            // The CT from -30 to 30 mm; the slices of both every 3 mm.
            func stack(_ first: Double, _ count: Int, _ size: Int, _ spacing: Double) -> [DCMPix] {
                makeStack(first: up ? first : first + Double(count - 1) * 3, interval: up ? 3 : -3, count: count, size: size, spacing: spacing)
            }
            let ct = ViewerController((0..<2).map { _ in stack(-30, 21, 40, 1) }), pet = ViewerController((0..<2).map { _ in stack(first, count, 10, 4) })
            let window = OrthogonalMPRPETCTViewer(ct, pet), row = window.PETController!, axial = row.originalView()!
            let name = "PET from \(first) mm, \(count) slices, \(up ? "up" : "down")"
            let k = Array(pet.times[0]).firstIndex { ($0 as! DCMPix).originZ == (row.originalDCMPixList().object(at: 0) as! DCMPix).originZ }!
            for (step, time) in [nil, 1, 0].enumerated() {
                if let time { window.setMovieIndex(Int16(time)) }
                let lists = pet.rois[time ?? 0], images = pet.times[time ?? 0]
                func clear() { for case let list as NSMutableArray in lists { list.removeAllObjects() } }
                clear()
                for slice in [0, 2, row.originalDCMPixList().count - 1] {
                    axial.setIndex(slice)
                    let drawn = point(3, 3)
                    axial.curRoiList.add(drawn)
                    let found = (0..<lists.count).filter { (lists.object(at: $0) as! NSMutableArray).contains(drawn) }
                    check(found == [slice + k] && (images.object(at: slice + k) as! DCMPix).originZ == axial.curDCM.originZ,
                          "\(name), step \(step): a ROI drawn on slice \(slice) is on \(found) of the series, not on \(slice + k)")
                }
                clear()
                let marks = (0..<lists.count).map { _ in point(5, 5) }
                for (list, mark) in zip(lists, marks) { (list as! NSMutableArray).add(mark) }
                axial.setCrossPosition(5.5, 5.5)
                row.refreshViews()
                for slice in 0..<row.originalDCMPixList().count {
                    axial.setIndex(slice)
                    check(shown(axial).elementsEqual([marks[slice + k]], by: ===), "\(name), step \(step): slice \(slice) shows the ROIs of another")
                }
                for view in [row.xReslicedView()!, row.yReslicedView()!] {
                    let mirrored = shown(view)
                    check(mirrored.count == row.originalDCMPixList().count && mirrored.allSatisfy { mark in
                        guard let slice = marks.firstIndex(where: { $0 === mark.parent }) else { return false }
                        let pix = view.curDCM!, y = Double((mark.points.object(at: 0) as! MyPoint).y)
                        return abs(pix.originZ + (y - 0.5) * pix.pixelSpacingY * pix.cosines[5] - (images.object(at: slice) as! DCMPix).originZ) < 1e-3
                    }, "\(name), step \(step): a reformatted view shows \(mirrored.count) points, or one on another row")
                }
                for (slice, mark) in marks.enumerated() { mark.name = "slice \(slice)" }
                check(Set(marks.map(\.name!)).isSubset(of: Set(ViewROIEditing.namesInUse(around: shellFor(window, axial)))), "\(name), step \(step): a name of the series is free")
                // A point put in a reformatted view, as its window tells the original one: the names of "Point 1" up to the last slice are taken.
                for (slice, mark) in marks.enumerated() { mark.name = "Point \(slice + 1)" }
                let put = point(3, 1.5)
                row.xReslicedView().horos_curRoiList.add(put)
                _ = axial.perform(NSSelectorFromString("addROI:"), with: Notification(name: .init("OsirixAddROI"), object: row.xReslicedView(), userInfo: ["ROI": put]))
                check(put.name == "Point \(marks.count + 1)", "\(name), step \(step): a point put in the coronal is \(put.name!), a name of the series")
                check((axial.dcmRoiList === lists) == (row.originalDCMPixList().count == count), "\(name), step \(step): the lists are not those of the slices shown")
                clear()

                let ctView = window.CTController.originalView()!
                ctView.setIndex(4)
                let own = point(7, 7)
                ctView.curRoiList.add(own)
                ctView.setIndex(5)
                check(!ctView.curRoiList.contains(own), "\(name), step \(step): a ROI of the CT is on two slices")
                ctView.setIndex(4)
                check(ctView.curRoiList.contains(own) && ctView.dcmRoiList.count == window.CTController.originalDCMPixList().count
                      && !ct.rois.contains { $0.contains { ($0 as! NSMutableArray).contains(own) } }, "\(name), step \(step): a ROI of the CT is not on its slice")
            }
        }
        print("the ROIs of the row of the PET: checked")
'''

printed = orthogonal_mpr_probe.run(MAIN, sys.argv[1] if len(sys.argv) > 1 else None)
print(printed, end='')
if 'FAIL' in printed or 'checked' not in printed:
    sys.exit(1)
