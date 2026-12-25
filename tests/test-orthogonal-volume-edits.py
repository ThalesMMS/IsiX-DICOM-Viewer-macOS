#!/usr/bin/env python3
"""The orthogonal MPR and its PET-CT window show the pixels edited in another window.

A fill or an inversion in the 2D viewer, scissors and the bone removal write into
the volume those windows cut and tell of it with OsirixUpdateVolumeData. Neither
listened: the three views kept the former image until the crossing moved, and with
the thick slab on the sagittal was read, until the window closed, from a copy of the
volume made before the edit.

The application's controllers are driven here with the windows' own observers:

- an edit told by the list of the time on screen changes the three views, with the
  slab and without it, and the crossing stays;
- however many times it is told in one turn of the run loop, the window reslices once;
- the edit of another list, or of another time of a 4D series, and one told to a
  window that is closing, change nothing;
- an image written in the 2D viewer is one with edited pixels here too, and no other is;
- in the PET-CT window the row of the edited series and the fused one change.

    python3 tests/test-orthogonal-volume-edits.py [<git revision>]
"""
import sys

import orthogonal_mpr_probe

MAIN = r'''
        let mark: Float = 90000
        func shows(_ view: OrthogonalMPRView, _ value: Float) -> Bool {
            let images = view === (view.controller() as OrthogonalMPRController).originalView() ? [view.curDCM!] : view.pixList().map { $0 as! DCMPix }
            return images.contains { pix in (0..<pix.pwidth * pix.pheight).contains { pix.fImage[$0] == value } }
        }
        /// Writes `value` in a voxel of the crossing of `row`, in the images of the 2D viewer.
        func write(_ value: Float, at row: OrthogonalMPRController, in list: NSMutableArray) -> DCMPix {
            let view = row.originalView()!, shown = view.curDCM!
            let image = list.compactMap { $0 as? DCMPix }.first { $0.fImage == shown.fImage }!
            image.fImage[Int(view.crossPositionY()) * image.pwidth + Int(view.crossPositionX())] = value
            image.pixelsWereEdited()
            return image
        }
        func tell(_ list: NSMutableArray) { NotificationCenter.default.post(name: .OsirixUpdateVolumeData, object: list) }
        func turn(_ seconds: Double = 0.05) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
        func reslices(_ body: () -> Void) -> Int { let before = IsiXPluginHost.shared.mpr.changes; body(); return IsiXPluginHost.shared.mpr.changes - before }
        func place(_ row: OrthogonalMPRController) -> [Float] {
            [row.originalView()!, row.xReslicedView()!, row.yReslicedView()!].flatMap { [$0.crossPositionX(), $0.crossPositionY()] }
        }

        for interval in [3.0, -3.0] {
            for slab: Int16 in [0, 5] {
                let viewer = ViewerController((0..<2).map { makeStack(first: -30, interval: interval, count: 20, size: 24, offset: Float($0) * 5000) })
                let window = OrthogonalMPRViewer(viewer), controller = window.controller!, views = window.views
                let name = "interval \(interval), slab \(slab)"
                controller.originalView().setCrossPosition(8.5, 11.5)
                if slab > 0 {
                    controller.setThickSlab(slab)
                    turn(0.3) // the copy the sagittal is read from is full
                    controller.refreshViews()
                }
                let list = viewer.pixList(0)!, before = place(controller), forgotten = controller.originalView().slabsForgotten
                let image = write(mark, at: controller, in: list)
                var made = reslices { tell(list); tell(list); tell(list) }
                check(made == 0, "\(name): the window reslices \(made) times inside the edit")
                made = reslices { turn() }
                check(made == 1, "\(name): three notices in a turn reslice \(made) times")
                for (index, view) in views.enumerated() { check(shows(view, mark), "\(name): view \(index) shows the pixels before the edit") }
                check(place(controller) == before, "\(name): the crossing moved from \(before) to \(place(controller))")
                check(controller.originalView().slabsForgotten > forgotten, "\(name): the original view keeps the slab it reduced")
                let edited = controller.originalDCMPixList().compactMap { $0 as? DCMPix }.filter(\.hasEditedPixels)
                check(edited.count == 1 && edited.first?.fImage == image.fImage, "\(name): \(edited.count) images of the window are edited")

                // The slab again, full: the copy made after the edit has it too.
                if slab > 0 { turn(0.3); controller.refreshViews(); check(shows(views[2], mark), "\(name): the copy made again has the former pixels") }

                _ = write(mark + 1, at: controller, in: list)
                made = reslices { tell(NSMutableArray(array: list)); tell(viewer.pixList(1)); turn() }
                check(made == 0 && !shows(views[1], mark + 1), "\(name): the edit of another list reslices \(made) times")

                window.setMovieIndex(1)
                _ = write(mark + 2, at: controller, in: viewer.pixList(1))
                made = reslices { tell(list); turn() }
                check(made == 0, "\(name): the edit of the time before reslices \(made) times")
                made = reslices { tell(viewer.pixList(1)); turn() }
                check(made == 1 && views.allSatisfy { shows($0, mark + 2) }, "\(name): the edit of the time on screen reslices \(made) times")

                tell(viewer.pixList(1))
                window.horos_windowWillClose = true
                made = reslices { turn() }
                check(made == 0, "\(name): a window that closed reslices")
            }
        }

        let ct = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 24)])
        let pet = ViewerController([makeStack(first: -30, interval: 3, count: 20, size: 24, offset: 5000)])
        let window = OrthogonalMPRPETCTViewer(ct, pet), CT = window.CTController!, PET = window.PETController!, fused = window.PETCTController!
        for (name, row, other, list) in [("CT", CT, PET, ct.pixList()!), ("PET", PET, CT, pet.pixList()!)] {
            CT.originalView().setCrossPosition(8.5, 11.5)
            _ = write(mark + 3, at: row, in: list)
            let fusedViews = [fused.originalView()!, fused.xReslicedView()!, fused.yReslicedView()!], drawn = fusedViews.map(\.redrawn)
            let made = reslices { tell(list); tell(list); turn() }
            check(made == 1, "PET-CT: the edit of the \(name) reslices \(made) times")
            for (index, view) in [row.originalView()!, row.xReslicedView()!, row.yReslicedView()!].enumerated() {
                check(shows(view, mark + 3), "PET-CT: view \(index) of the row of the \(name) shows the pixels before the edit")
                check(fusedViews[index].redrawn > drawn[index], "PET-CT: view \(index) of the fused row is not drawn again for the \(name)")
                let drawnFrom = name == "CT" ? fusedViews[index] : fusedViews[index].blending as! OrthogonalMPRView
                check(shows(drawnFrom, mark + 3), "PET-CT: view \(index) of the fused row shows the \(name) before the edit")
            }
            check(!shows(other.xReslicedView(), mark + 3), "PET-CT: the edit of the \(name) is on the other row")
            for case let image as DCMPix in list { for i in 0..<image.pwidth * image.pheight where image.fImage[i] == mark + 3 { image.fImage[i] = 0 } }
            tell(list); turn()
        }
        print("the edits of the volume of the orthogonal windows: checked")
'''

printed = orthogonal_mpr_probe.run(MAIN, sys.argv[1] if len(sys.argv) > 1 else None)
print(printed[:4000], end='')
if 'FAIL' in printed or 'checked' not in printed:
    sys.exit(1)
