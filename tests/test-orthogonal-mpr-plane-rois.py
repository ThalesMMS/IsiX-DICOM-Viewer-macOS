#!/usr/bin/env python3
"""A ROI drawn on the coronal or on the sagittal of an orthogonal MPR comes back with its plane.

Every reslice, a colour table and the removal of any ROI made the lists of the
two reformatted views again from the points and brushes of the original one,
and a Length, an Oval or an Angle drawn there was gone for good. The views now
keep them in ReconstructionPlaneROIs, as the planes of the 3D MPR do. The
application's controllers and views are driven here with a Length, an Oval and
an Angle on each view, and a point and a brush on the original one:

- they stay while the crossing moves along their plane, leave when it moves to
  another row or column, and are back, where they were, with the plane;
- a colour table and the removal of one ROI leave the others;
- a point and a brush of the original view are there once, on their plane;
- a slab shows the ROIs of the rows it holds, and its end brings back thin planes;
- Flip Volume puts them on the same place of the patient;
- another time of a 4D series keeps nothing of the planes of the one before, and
  the same time shown again keeps it all;
- in a stack acquired tilted they stay while the image on screen changes;
- the rows of the PET-CT window do the same, the fused one included;
- what is drawn on the original view of the fused row, or of the CT row, whose 2D
  viewer has the PET fused, stays on its slice and on its time of a 4D series, and
  is not on the other rows or in the 2D viewers;
- that of a window opened on a viewer with no fusion shows the viewer's own ROIs;
- in both windows, a measure deleted, drawn or moved on any of the three views comes
  back or goes with Undo and Redo, the last edit first, in the window or in the 2D
  viewer; one on a plane that is not on screen by then comes back with the plane; a
  click that changes nothing takes no step; and what is not in the window, as a
  measure of the viewer of the CT, is not undone;
- a new ROI takes the name of none of the window, on screen or not, on any view
  and any row, the 2D views of the endoscopy included, and a 2D viewer counts only its own.

    python3 tests/test-orthogonal-mpr-plane-rois.py [<git revision>]
"""
import sys

import orthogonal_mpr_probe

MAIN = r'''
        func draw(_ type: ToolMode, _ ends: [(Double, Double)], on view: OrthogonalMPRView) -> ROI {
            let pix = view.curDCM!
            let roi = ROI(type: type, Float(pix.pixelSpacingX), Float(pix.pixelSpacingY), DCMPix.originCorrected(accordingToOrientation: pix))
            for (x, y) in ends { roi.points.add(MyPoint(x, y)) }
            view.curRoiList.add(roi)
            return roi
        }
        func shows(_ view: OrthogonalMPRView, _ rois: [ROI]) -> Bool {
            let shown = view.curRoiList.compactMap { $0 as? ROI }
            return shown.count == rois.count && rois.allSatisfy { roi in shown.contains { $0 === roi } }
        }
        func millimetres(_ roi: ROI) -> [Double] {
            let ends = roi.points!.map { ($0 as! MyPoint).point }
            return ends.flatMap { [Double($0.x) * roi.pixelSpacingX + Double(roi.imageOrigin.x), Double($0.y) * roi.pixelSpacingY + Double(roi.imageOrigin.y)] }
        }
        func near(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-3 } }

        for reformatted in ["coronal", "sagittal"] {
            let viewer = ViewerController((0..<2).map { makeStack(first: -30, interval: 3, count: 20, size: 24, offset: Float($0) * 10000) })
            let window = OrthogonalMPRViewer(viewer), controller = window.controller!, coronal = reformatted == "coronal"
            let view = coronal ? controller.xReslicedView()! : controller.yReslicedView()!, other = coronal ? controller.yReslicedView()! : controller.xReslicedView()!
            /// The crossing on row or column `at` of the plane's axis, and `along` the plane.
            func cross(_ at: Int, _ along: Int) {
                controller.originalView().setCrossPosition(Float(coronal ? along : at) + 0.5, Float(coronal ? at : along) + 0.5)
            }
            cross(10, 10)
            let length = draw(.tMesure, [(4, 5), (12, 9)], on: view), oval = draw(.tOval, [(6, 6), (9, 8)], on: view), angle = draw(.tAngle, [(3, 3), (8, 3), (8, 9)], on: view)
            let drawn = [length, oval, angle], places = drawn.map(millimetres)
            length.locked = true
            cross(10, 15)
            other.setCrossPosition(9.5, 4.5)
            cross(10, 6)
            view.setCrossPosition(12.5, 7.5)
            check(shows(view, drawn), "\(reformatted): a crossing moved along the plane takes its ROIs away")
            cross(11, 6)
            check(shows(view, []), "\(reformatted): the ROIs of a plane are on the next one")
            let next = draw(.tMesure, [(1, 1), (2, 2)], on: view)
            for step in 12...20 { cross(step, 6) }
            check(shows(view, []), "\(reformatted): a ROI is left on another plane")
            cross(10, 6)
            check(shows(view, drawn) && zip(drawn, places).allSatisfy { near(millimetres($0), $1) }, "\(reformatted): the ROIs did not come back, where they were, with their plane")
            check(length.locked && drawn.allSatisfy { $0.pix === view.curDCM && $0.curView === view }, "\(reformatted): a ROI came back unlocked or on another image")

            controller.applyCLUTString(NSLocalizedString("No CLUT", comment: ""))
            check(shows(view, drawn), "\(reformatted): a colour table takes the ROIs away")
            cross(10, 7)
            check(shows(view, drawn), "\(reformatted): the ROIs are gone at the first move after a colour table")
            view.curRoiList.removeObject(identicalTo: oval)
            NotificationCenter.default.post(name: .OsirixROIRemovedFromArray, object: nil)
            check(shows(view, [length, angle]), "\(reformatted): the removal of a ROI takes the others away")
            cross(14, 7); cross(10, 7)
            check(shows(view, [length, angle]), "\(reformatted): a ROI removed came back")

            // A point and a brush of the original view, on slice 4.
            let slice = viewer.roiList(0).object(at: 4) as! NSMutableArray
            let point = ROI(type: .t2DPoint, 1, 1, .zero), brush = ROI(type: .tPlain, 1, 1, .zero)
            point.rect = NSRect(x: 10, y: 10, width: 0, height: 0)
            brush.name = "brush"
            brush.setTexture(calloc(16, 1).assumingMemoryBound(to: UInt8.self), width: 4, height: 4)
            for i in 0..<16 { brush.textureBuffer[i] = 255 }
            brush.textureUpLeftCornerX = 9; brush.textureUpLeftCornerY = 9
            slice.add(point); slice.add(brush)
            for along in [8, 9, 12] {
                cross(10, along)
                let shown = view.curRoiList.compactMap { $0 as? ROI }
                check(shown.count == 4 && shown.filter { $0.type == .t2DPoint }.count == 1 && shown.filter { $0.type == .tPlain }.count == 1
                      && shown.contains { $0 === length } && shown.contains { $0 === angle }, "\(reformatted): \(shown.count) ROIs, not two and the point and the brush of the original view")
                let place = shown.first { $0.type == .t2DPoint }.map { $0.points.object(at: 0) as! MyPoint }
                check(place?.x == 10 && place?.y == 15.5, "\(reformatted): the mirrored point moved with the ROIs of the plane")
            }
            cross(18, 9)
            check(shows(view, []), "\(reformatted): a point or a brush is mirrored on another plane")
            slice.removeAllObjects()

            // Rows of 1 mm, slices of 3 mm: 2 images make 6 rows, those at less than 3 mm.
            cross(10, 9)
            controller.setThickSlabMode(2)
            controller.setThickSlab(2)
            check(shows(view, [length, angle, next]), "\(reformatted): a slab does not show the ROIs of its rows")
            cross(15, 9)
            check(shows(view, []), "\(reformatted): a slab shows the ROIs of rows it does not hold")
            cross(10, 9)
            controller.setThickSlab(1)
            check(shows(view, [length, angle]), "\(reformatted): the end of the slab does not leave the ROIs of the thin plane")
            check(near(millimetres(length), places[0]), "\(reformatted): the slab moved a ROI")

            controller.flipVolume()
            check(shows(view, [length, angle]), "\(reformatted): Flip Volume takes the ROIs away")
            // The rows run the other way: the same place is at the opposite sign.
            check(near(millimetres(length), places[0].enumerated().map { $0.offset % 2 == 1 ? -$0.element : $0.element }), "\(reformatted): Flip Volume left a ROI on another place")
            controller.flipVolume()

            cross(16, 9)
            window.setMovieIndex(0)
            cross(10, 9)
            check(shows(view, [length, angle]), "\(reformatted): the same time shown again takes the ROIs away")
            cross(16, 9)
            window.setMovieIndex(1)
            cross(10, 9)
            check(shows(view, []), "\(reformatted): a ROI of the first time is on the second")

            let last = draw(.tMesure, [(4, 5), (12, 9)], on: view)
            cross(12, 9)
            view.deletePlaneROIs()
            cross(10, 9)
            check(shows(view, []), "\(reformatted): a ROI deleted with the others came back")
            withExtendedLifetime(last) {}
        }

        // The table moves along z under images leaning by 20 degrees.
        let leaning = makeStack(first: -30, interval: 3, count: 20, size: 24)
        for pix in leaning { pix.cosines = [1, 0, 0, 0, cos(.pi / 9), sin(.pi / 9), 0, -sin(.pi / 9), cos(.pi / 9)] }
        let tiltedWindow = OrthogonalMPRViewer(ViewerController([leaning])), tilted = tiltedWindow.controller!
        tilted.originalView().setCrossPosition(10.5, 10.5)
        let tiltedViews = [tilted.xReslicedView()!, tilted.yReslicedView()!]
        let tiltedROIs = tiltedViews.map { draw(.tMesure, [(2, 3), (5, 6)], on: $0) }
        for slice in [2, 9, 17] {
            tiltedViews[0].setCrossPosition(10.5, Float(slice) + 0.5)
            check(zip(tiltedViews, tiltedROIs).allSatisfy { shows($0, [$1]) }, "a tilted stack: slice \(slice) takes away the ROIs of planes that did not move")
        }
        tilted.originalView().setCrossPosition(10.5, 11.5)
        check(shows(tiltedViews[0], []) && shows(tiltedViews[1], [tiltedROIs[1]]), "a tilted stack: the ROIs do not follow the planes")

        let times = (0..<2).map { _ in makeStack(first: -50, interval: 5, count: 20, size: 40) }
        let ct = ViewerController(times), pet = ViewerController((0..<2).map { _ in makeStack(first: -48, interval: 3, count: 31, size: 10, spacing: 4) })
        let window = OrthogonalMPRPETCTViewer(ct, pet)
        for (name, row) in [("CT", window.CTController!), ("PET", window.PETController!), ("fused", window.PETCTController!)] {
            row.originalView().setCrossPosition(5.5, 5.5)
            let views = [row.xReslicedView()!, row.yReslicedView()!]
            let rois = views.map { draw(.tMesure, [(2, 3), (5, 6)], on: $0) }, places = rois.map(millimetres)
            row.originalView().setCrossPosition(5.5, 9.5)
            check(shows(views[0], []) && shows(views[1], [rois[1]]), "\(name) row: the ROIs do not follow the planes")
            row.originalView().setCrossPosition(9.5, 9.5)
            check(shows(views[1], []), "\(name) row: a ROI is left on another plane")
            row.originalView().setCrossPosition(5.5, 5.5)
            check(zip(views, rois).allSatisfy { shows($0, [$1]) } && zip(rois, places).allSatisfy { near(millimetres($0), $1) }, "\(name) row: the ROIs did not come back")
            row.originalView().setCrossPosition(9.5, 9.5)
            window.setMovieIndex(0)
            row.originalView().setCrossPosition(5.5, 5.5)
            check(zip(views, rois).allSatisfy { shows($0, [$1]) }, "\(name) row: the same time shown again takes the ROIs away")
            row.originalView().setCrossPosition(9.5, 9.5)
            window.setMovieIndex(1)
            row.originalView().setCrossPosition(5.5, 5.5)
            check(views.allSatisfy { shows($0, []) }, "\(name) row: a ROI of the first time is on the second")
            window.setMovieIndex(0)
        }

        // The original views of the fused row and of the CT row: a Length, an Oval and an Angle on one slice, another Length on the next.
        // What the 2D viewer of the CT has on these slices is on neither.
        for time in 0..<2 { for case let list as NSMutableArray in ct.rois[time] { list.add(ROI(type: .tMesure, 1, 1, .zero)) } }
        for (name, mine, others) in [("fused row", window.PETCTController!, [window.CTController!, window.PETController!]),
                                     ("CT row", window.CTController!, [window.PETCTController!, window.PETController!])] {
            let axial = mine.originalView()!, coronal = mine.xReslicedView()!
            axial.setCrossPosition(5.5, 5.5)
            let slice = axial.curImage, row = coronal.crossPositionY()
            let measures = [draw(.tMesure, [(4, 5), (12, 9)], on: axial), draw(.tOval, [(6, 6), (9, 8)], on: axial), draw(.tAngle, [(3, 3), (8, 3), (8, 9)], on: axial)]
            let measured = measures.map(millimetres)
            check(shows(axial, measures), "\(name): the original view has a ROI that was not drawn on it")
            axial.setCrossPosition(9.5, 3.5)
            others[0].originalView().setCrossPosition(20.5, 12.5)
            others[1].originalView().setCrossPosition(4.5, 6.5)
            check(axial.curImage == slice && shows(axial, measures), "\(name): a crossing moved on the slice takes away the ROIs of the original view")
            coronal.setCrossPosition(5.5, row + 1)
            check(axial.curImage != slice && shows(axial, []), "\(name): a ROI of the original view is on another slice")
            let beside = draw(.tMesure, [(1, 1), (2, 2)], on: axial)
            coronal.setCrossPosition(5.5, row)
            check(axial.curImage == slice && shows(axial, measures) && zip(measures, measured).allSatisfy { near(millimetres($0), $1) },
                  "\(name): the ROIs of the original view did not come back, where they were, with their slice")
            coronal.setCrossPosition(5.5, row + 1)
            check(shows(axial, [beside]), "\(name): the ROI of the next slice did not come back")
            coronal.setCrossPosition(5.5, row)
            var elsewhere: [NSMutableArray] = ct.rois + pet.rois
            for controller in others {
                for view in [controller.originalView()!, controller.xReslicedView()!, controller.yReslicedView()!] {
                    elsewhere.append(NSMutableArray(object: view.curRoiList!))
                    if let lists = view.dcmRoiList { elsewhere.append(lists) }
                }
            }
            let found = elsewhere.flatMap { $0.compactMap { $0 as? NSMutableArray } }.flatMap { $0.compactMap { $0 as? ROI } }
            check(!found.contains { roi in roi === beside || measures.contains { $0 === roi } }, "\(name): a ROI of the original view is on another row or in a 2D viewer")
            window.setMovieIndex(0)
            check(shows(axial, measures), "\(name): the same time shown again takes away the ROIs of the original view")
            window.setMovieIndex(1)
            check(axial.curImage == slice && shows(axial, []), "\(name): the second time shows ROIs that were not drawn on it")
            let second = draw(.tMesure, [(2, 2), (6, 6)], on: axial)
            window.setMovieIndex(0)
            check(axial.curImage == slice && !axial.curRoiList.contains(second), "\(name): a ROI of the second time is on the first")
        }

        // With nothing fused, the original view has the lists of the 2D viewer, at each time.
        let plain = ViewerController((0..<2).map { _ in makeStack(first: -30, interval: 3, count: 20, size: 24) })
        let marks = plain.rois.map { lists in lists.map { list in let roi = ROI(type: .tMesure, 1, 1, .zero); (list as! NSMutableArray).add(roi); return roi } }
        let unfused = OrthogonalMPRViewer(plain), shown = unfused.controller.originalView()!
        for time in [0, 1, 0] {
            unfused.setMovieIndex(Int16(time))
            for step in [0, 3] {
                unfused.controller.xReslicedView().setCrossPosition(5.5, 4.5 + Float(step))
                check(shows(shown, [marks[time][shown.curImage]]), "orthogonal MPR: the original view does not show the ROIs of the 2D viewer")
            }
        }

        // Undo. An edit is what a press of the mouse or the Delete key does.
        func edit(_ view: OrthogonalMPRView, _ change: () -> Void = {}) {
            guard let steps = ReconstructionROIUndo.of(view) else { return check(false, "a view has no undo steps") }
            steps.gestureBegan(on: view)
            change()
            steps.gestureEnded(on: view)
        }
        func delete(_ roi: ROI, from view: OrthogonalMPRView) {
            view.curRoiList.removeObject(identicalTo: roi)
            NotificationCenter.default.post(name: .OsirixROIRemovedFromArray, object: nil)
        }
        func measuresOn(_ view: OrthogonalMPRView) -> [ROI] { view.curRoiList.compactMap { $0 as? ROI }.filter { $0.type != .t2DPoint } }
        /// The names on each of the three views of a row.
        func onRow(_ row: OrthogonalMPRController) -> [[String]] {
            [row.originalView()!, row.xReslicedView()!, row.yReslicedView()!].map { measuresOn($0).map(\.name).sorted() }
        }
        func checkUndo(_ name: String, _ row: OrthogonalMPRController, undo: () -> Void, redo: () -> Void, key: (OrthogonalMPRView) -> Void) {
            let axial = row.originalView()!, coronal = row.xReslicedView()!, sagittal = row.yReslicedView()!
            axial.setCrossPosition(5.5, 5.5)
            func measure(_ name: String, on view: OrthogonalMPRView) -> ROI {
                key(view)
                var made: ROI!
                edit(view) { made = draw(.tMesure, [(2, 3), (5, 6)], on: view); made.name = name }
                edit(view)
                return made
            }
            // Undone from the last to the first, whichever view has it, and done again.
            var states = [onRow(row)]
            let first = measure("A1", on: axial)
            states.append(onRow(row))
            let second = measure("C1", on: coronal), place = millimetres(second)
            states.append(onRow(row))
            _ = measure("A2", on: axial)
            states.append(onRow(row))
            _ = measure("S1", on: sagittal)
            states.append(onRow(row))
            edit(coronal) { delete(second, from: coronal) }
            edit(coronal); edit(axial); edit(sagittal)
            states.append(onRow(row))
            check(states == [[[], [], []], [["A1"], [], []], [["A1"], ["C1"], []], [["A1", "A2"], ["C1"], []], [["A1", "A2"], ["C1"], ["S1"]], [["A1", "A2"], [], ["S1"]]],
                  "\(name): the measures drawn are \(states)")
            undo()
            check(onRow(row) == states[4] && measuresOn(coronal).first.map { near(millimetres($0), place) && $0.pix === coronal.curDCM && $0.curView === coronal && !$0.isUnlistedCopy } == true,
                  "\(name): Undo does not bring back the measure deleted on the coronal, where it was: \(onRow(row))")
            for state in states[..<4].reversed() {
                edit(axial); edit(coronal)
                undo()
                check(onRow(row) == state, "\(name): Undo gives \(onRow(row)), not \(state)")
            }
            let beeps = NSSound.beeps
            for state in states[1...] {
                redo()
                check(onRow(row) == state, "\(name): Redo gives \(onRow(row)), not \(state)")
            }
            check(NSSound.beeps == beeps, "\(name): Redo beeps with steps left")

            // Put back while another plane is on screen, and a measure moved.
            undo()
            edit(sagittal) { (measuresOn(sagittal)[0].points.object(at: 0) as! MyPoint).point.x += 2 }
            edit(coronal) { delete(measuresOn(coronal)[0], from: coronal) }
            axial.setCrossPosition(5.5, 8.5)
            undo()
            check(measuresOn(coronal).isEmpty, "\(name): a measure of another plane is on the one shown")
            axial.setCrossPosition(5.5, 5.5)
            check(measuresOn(coronal).map(\.name) == ["C1"] && near(millimetres(measuresOn(coronal)[0]), place), "\(name): a measure undone out of the screen did not come back with its plane")
            let moved = millimetres(measuresOn(sagittal)[0])
            undo()
            check(near(millimetres(measuresOn(sagittal)[0]).enumerated().map { $0.element + ($0.offset == 0 ? 2 * coronal.curDCM.pixelSpacingX : 0) }, moved), "\(name): Undo does not move a measure back")
            // Another edit gives up what was undone.
            edit(coronal) { delete(measuresOn(coronal)[0], from: coronal) }
            redo()
            check(measuresOn(coronal).isEmpty && !near(millimetres(measuresOn(sagittal)[0]), moved), "\(name): Redo after another edit")
            withExtendedLifetime(first) {}
        }
        do {
            let viewer = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 24)]), window = OrthogonalMPRViewer(viewer), row = window.controller!
            checkUndo("orthogonal MPR", row, undo: { window.undo(nil) }, redo: { window.redo(nil) }, key: { _ in })

            // One command that changes the measures of the viewer, with a step of the viewer's, and those of the planes: one step.
            row.originalView().setCrossPosition(9.5, 9.5)
            let coronal = row.xReslicedView()!, axial = row.originalView()!
            edit(axial) { draw(.tMesure, [(1, 1), (4, 4)], on: axial).name = "A" }
            edit(coronal) { draw(.tMesure, [(1, 1), (4, 4)], on: coronal).name = "C" }
            let drawn = onRow(row)
            for _ in 0..<2 {
                row.roiUndo.recording {
                    viewer.add(toUndoQueue: "roi")
                    for case let list as NSMutableArray in viewer.rois[0] { list.removeAllObjects() }
                    coronal.deletePlaneROIs()
                    row.yReslicedView().deletePlaneROIs()
                }
                row.showListedROIs()
                check(onRow(row) == [[], [], []], "orthogonal MPR: Delete All leaves \(onRow(row))")
                window.undo(nil)
                check(onRow(row) == drawn, "orthogonal MPR: Undo of Delete All gives \(onRow(row)), not \(drawn)")
                window.redo(nil)
                check(onRow(row) == [[], [], []], "orthogonal MPR: Redo of Delete All leaves \(onRow(row))")
                window.undo(nil)
                check(onRow(row) == drawn, "orthogonal MPR: the second Undo of Delete All gives \(onRow(row)), not \(drawn)")
            }
            // An edit that only says that it begins, as Paste.
            window.add(toUndoQueue: "roi")
            draw(.tMesure, [(1, 1), (4, 4)], on: coronal).name = "pasted"
            window.undo(nil)
            check(onRow(row) == drawn, "orthogonal MPR: Undo of Paste gives \(onRow(row)), not \(drawn)")
        }
        do {
            let base = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 24)])
            base.fused = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 24)])
            let window = OrthogonalMPRViewer(base)
            checkUndo("orthogonal MPR of a fused viewer", window.controller, undo: { window.undo(nil) }, redo: { window.redo(nil) }, key: { _ in })
            // Delete All deletes what the window shows, but for the locked ROIs, and nothing of the 2D viewer, and is one step.
            let row = window.controller!, axial = row.originalView()!, coronal = row.xReslicedView()!
            for view in [axial, coronal] {
                edit(view) { for name in ["free", "locked"] { let roi = draw(.tMesure, [(1, 1), (4, 4)], on: view); (roi.name, roi.locked) = (name, name == "locked") } }
            }
            (base.rois[0][axial.curImage] as! NSMutableArray).add(ROI(type: .tMesure, 1, 1, .zero))
            let drawn = onRow(row), others = ViewerController.places(base.listed)
            window.roiDeleteAll(nil)
            check(onRow(row) == drawn.map { $0.filter { $0 == "locked" } } && drawn[0].contains("free") && drawn[1].contains("free"),
                  "orthogonal MPR of a fused viewer: Delete All leaves \(onRow(row)) of \(drawn)")
            check(ViewerController.places(base.listed) == others, "orthogonal MPR of a fused viewer: Delete All deletes measures of the 2D viewer, which are not shown")
            window.undo(nil)
            check(onRow(row) == drawn, "orthogonal MPR of a fused viewer: Undo of Delete All gives \(onRow(row)), not \(drawn)")
            check(base.undoAsked.isEmpty, "orthogonal MPR of a fused viewer: the 2D viewer, whose ROIs are not shown, was asked \(base.undoAsked)")
        }
        do {
            let base = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 40)]), overlay = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 10, spacing: 4)])
            let window = OrthogonalMPRPETCTViewer(base, overlay)
            for (name, row) in [("CT", window.CTController!), ("fused", window.PETCTController!), ("PET", window.PETController!)] {
                checkUndo("\(name) row", row, undo: { window.undo(nil) }, redo: { window.redo(nil) }, key: { window.key = $0 })
                if name != "PET" { check(overlay.undoAsked.isEmpty, "\(name) row: the viewer of the PET was asked \(overlay.undoAsked)") }
            }
            check(base.undoAsked.isEmpty, "PET-CT: the viewer of the CT, whose ROIs are not shown, was asked \(base.undoAsked)")
        }

        // The names: a ROI out of the screen keeps its own.
        func inWindow(_ controller: NSWindowController, _ views: [NSView]) {
            let shell = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [], backing: .buffered, defer: true)
            shell.isReleasedWhenClosed = false
            controller.window = shell
            for view in views { shell.contentView?.addSubview(view) }
        }
        func names(_ view: DCMView) -> String { ROIName.availableName(from: "Measurement", existingNames: ViewROIEditing.namesInUse(around: view)) }
        func measure(_ view: OrthogonalMPRView) -> String {
            let name = names(view)
            draw(.tMesure, [(1, 1), (4, 4)], on: view).name = name
            return name
        }
        let numbered = (1...6).map { "Measurement \($0)" }

        var given: [String] = []
        for name in ["orthogonal MPR", "endoscopy"] {
            let flat = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 24)])
            let shell: NSWindowController, planes: OrthogonalMPRController
            if name == "endoscopy" {
                let endoscopy = EndoscopyViewer(flat)
                (shell, planes) = (endoscopy, endoscopy.mprController)
                inWindow(endoscopy, endoscopy.views)
            } else {
                let mpr = OrthogonalMPRViewer(flat)
                (shell, planes) = (mpr, mpr.controller)
                inWindow(mpr, mpr.views)
            }
            let first = planes.xReslicedView()!, second = planes.yReslicedView()!, source = planes.originalView()!
            source.setCrossPosition(10.5, 10.5)
            given = [measure(first)]
            source.setCrossPosition(10.5, 14.5)
            given.append(measure(first))
            given.append(measure(second))
            source.setCrossPosition(16.5, 18.5)
            given.append(measure(source))
            first.setCrossPosition(16.5, first.crossPositionY() + 2)
            given.append(measure(first))
            given.append(measure(source))
            check(given == numbered, "\(name): the measures are \(given)")
            check(names(flat.view) == "Measurement 1", "\(name): a 2D viewer counts the measures of the planes")
            withExtendedLifetime(shell) {}
        }

        let base = ViewerController([times[0]]), overlay = ViewerController([makeStack(first: -48, interval: 3, count: 31, size: 10, spacing: 4)])
        let rows = OrthogonalMPRPETCTViewer(base, overlay)
        inWindow(rows, rows.views)
        let mixed = rows.PETCTController!
        mixed.originalView().setCrossPosition(5.5, 5.5)
        given = [measure(mixed.xReslicedView())]
        mixed.originalView().setCrossPosition(5.5, 9.5)
        given.append(measure(mixed.xReslicedView()))
        given.append(measure(rows.CTController.yReslicedView()))
        given.append(measure(mixed.originalView()))
        mixed.xReslicedView().setCrossPosition(12.5, mixed.xReslicedView().crossPositionY() + 1)
        given.append(measure(rows.PETController.xReslicedView()))
        given.append(measure(rows.CTController.xReslicedView()))
        check(given == numbered, "PET-CT: the measures are \(given)")
        print("the ROIs of the reformatted planes: checked")
'''

printed = orthogonal_mpr_probe.run(MAIN, sys.argv[1] if len(sys.argv) > 1 else None)
print(printed, end='')
if 'FAIL' in printed or 'checked' not in printed:
    sys.exit(1)
