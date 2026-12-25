#!/usr/bin/env python3
"""Moving the crossing of an orthogonal MPR or of a PET-CT window gives no window level to the 2D viewers.

Every reslice ended by setting the level again in its three views, through the
call a drag of the user goes by: the 2D viewer took the MPR's level at each
step of the crossing, and saved it with the series. Here the application's
controllers are driven with 2D viewers that count the levels they are given:

- a crossing moved in any view, by a click, a scroll or a change of the slab,
  and a step in time, give none, and leave the level the 2D viewer was put on;
- the three views, and the fused row, which is drawn from the images of the CT
  row and the views of the PET one, keep the level of their window;
- a level set in a view still goes to the 2D viewer of its row, and to it alone.

ImagePresentationStore.storeWindow, which saves a level with the series, also
writes nothing where the level is the one it has.

    python3 tests/test-orthogonal-mpr-keeps-viewer-window.py [<git revision>]
"""
import sys

import orthogonal_mpr_probe

MAIN = r'''
        func views(_ c: OrthogonalMPRController) -> [OrthogonalMPRView] { [c.originalView(), c.xReslicedView(), c.yReslicedView()] }
        func shows(_ c: OrthogonalMPRController, _ level: Float, _ width: Float, _ message: String) {
            for (i, view) in views(c).enumerated() {
                check(view.curDCM.wl == level && view.curDCM.ww == width && view.curWL == level && view.curWW == width,
                      "\(message): view \(i) is at \(view.curDCM.wl)/\(view.curDCM.ww), drawn at \(view.curWL)/\(view.curWW)")
            }
        }
        /// Every way of moving the crossing, from each view.
        func moves(_ c: OrthogonalMPRController) -> [(String, () -> Void)] {
            var all: [(String, () -> Void)] = []
            for (i, view) in views(c).enumerated() {
                all.append(("a click in view \(i)", { view.setCrossPosition(3.5, 2.5) }))
                all.append(("a step in view \(i)", { c.saveCrossPositions(); c.scrollTool(0, 1, view) }))
            }
            return all
        }

        let ct = ViewerController((0..<2).map { makeStack(first: -10, interval: 2, count: 8, offset: Float($0) * 10000) })
        let mpr = OrthogonalMPRViewer(ct), controller = mpr.controller!
        controller.setWLWW(40, 350)
        check(ct.window?.level == 40 && ct.window?.width == 350, "a level set in the window does not go to the 2D viewer")
        ct.setWL(300, ww: 1500)
        var given = ct.windowsGiven
        for (name, move) in moves(controller) + [("a slab", { controller.setThickSlabMode(2); controller.setThickSlab(3) }), ("a time", { mpr.setMovieIndex(1) })] {
            move()
            check(ct.windowsGiven == given && ct.window?.level == 300, "\(name) gives the 2D viewer the level of the MPR")
            given = ct.windowsGiven
            shows(controller, 40, 350, name)
        }
        controller.xReslicedView().setWLWW(0, 80)
        check(ct.windowsGiven > given && ct.window?.level == 0 && ct.window?.width == 80, "a level set in a view does not go to the 2D viewer")
        shows(controller, 0, 80, "a level of zero")
        given = ct.windowsGiven
        controller.yReslicedView().setCrossPosition(2.5, 1.5)
        check(ct.windowsGiven == given, "a crossing moved at a level of zero gives it to the 2D viewer")
        shows(controller, 0, 80, "a crossing moved at a level of zero")

        let host = ViewerController((0..<2).map { _ in makeStack(first: -50, interval: 5, count: 20, size: 40) })
        let pet = ViewerController((0..<2).map { _ in makeStack(first: -48, interval: 3, count: 31, size: 10, spacing: 4) })
        let window = OrthogonalMPRPETCTViewer(host, pet), rows = [window.CTController!, window.PETController!, window.PETCTController!]
        rows[0].setWLWW(40, 350)
        rows[1].setWLWW(5, 10)
        check(host.window?.level == 40 && pet.window?.level == 5, "a level set in a row does not go to its 2D viewer")
        host.setWL(300, ww: 1500)
        pet.setWL(2, ww: 4)
        var counts = [host.windowsGiven, pet.windowsGiven]
        for (index, row) in rows.enumerated() {
            for (name, move) in moves(row) + [("a time", { window.setMovieIndex(window._curMovieIndex == 0 ? 1 : 0) })] {
                let drawn = views(rows[2]).map(\.redrawn)
                move()
                check([host.windowsGiven, pet.windowsGiven] == counts && host.window?.level == 300 && pet.window?.level == 2,
                      "\(name) of row \(index) gives a 2D viewer the level of the PET-CT window")
                counts = [host.windowsGiven, pet.windowsGiven]
                shows(rows[0], 40, 350, "CT row, \(name) of row \(index)")
                shows(rows[1], 5, 10, "PET row, \(name) of row \(index)")
                shows(rows[2], 40, 350, "fused row, \(name) of row \(index)")
                check(zip(views(rows[2]).map(\.redrawn), drawn).allSatisfy { $0 > $1 }, "\(name) of row \(index) does not draw the fused row again")
                for case let pix as DCMPix in host.times.flatMap({ $0 as! [DCMPix] }) { check(pix.wl == 40 && pix.ww == 350, "an image of the 2D viewer changed its level") }
                for (one, other) in zip(views(rows[2]), views(rows[1])) { check(one.blending === other, "the fused row is not over the PET") }
            }
        }
        // The PET row alone is made again for an opacity table: the fused row, drawn from its views, is drawn again.
        let drawn = views(rows[2]).map(\.redrawn)
        rows[1].refreshViews()
        check(zip(views(rows[2]).map(\.redrawn), drawn).allSatisfy { $0 > $1 }, "the fused row is not drawn again with the PET row")

        final class Kept {
            var writes = 0
            var windowWidth: NSNumber! { didSet { writes += 1 } }
            var windowLevel: NSNumber! { didSet { writes += 1 } }
        }
        // The windows of images made from the series, which this one is not (test-derived-viewer-window.py).
        final class DerivedSeriesWindows {
            struct Window { let width: Float, storedLevel: Float }
            func keep(_ window: Window, of series: Kept?) {}
            func keep(_ window: Window?, ofImage image: Kept?, in series: Kept?) {}
        }
        struct Store {
            let series: Kept?, image: Kept?
            let derivedWindows: DerivedSeriesWindows? = nil
@@STORE@@
        }
        let series = Kept(), image = Kept(), store = Store(series: series, image: image)
        store.storeWindow(width: 350, storedLevel: 40, image: .same)
        check(series.windowWidth == 350 && series.windowLevel == 40 && image.windowWidth == 350 && image.windowLevel == 40, "a level is not saved")
        let written = [series.writes, image.writes]
        store.storeWindow(width: 350, storedLevel: 40, image: .same)
        store.storeWindow(width: 350, storedLevel: 40, image: .untouched)
        check([series.writes, image.writes] == written, "the level already saved is written again")
        store.storeWindow(width: 350, storedLevel: 41, image: .cleared)
        check(series.windowLevel == 41 && image.windowWidth == nil && image.windowLevel == nil, "another level is not saved")
        let cleared = image.writes
        store.storeWindow(width: 350, storedLevel: 41, image: .cleared)
        check(image.writes == cleared, "a level already removed is removed again")
        print("the levels of the 2D viewers: checked")
'''

revision = sys.argv[1] if len(sys.argv) > 1 else None
store = orthogonal_mpr_probe.members('ImagePresentationStore', ('enum ImageWindow', 'func storeWindow(', 'private static func same('), revision)
printed = orthogonal_mpr_probe.run(MAIN.replace('@@STORE@@', store), revision)
print(printed, end='')
if 'FAIL' in printed or 'checked' not in printed:
    sys.exit(1)
