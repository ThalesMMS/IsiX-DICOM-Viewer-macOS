#!/usr/bin/env python3
"""Reset gives back the turn and the flips of every view of the orthogonal MPR and of the PET-CT window.

It gave them back in the view of the series alone: the two reformatted views
stayed flipped, with the letters of the flipped sides. The application's
windows open here on a series of each orientation; the views are flipped with
the window's own commands, or turned by hand, then reset, and each has to be
turned and flipped as it was when the window opened. A reformatted view that
opens turned or flipped, as those of a sagittal series do, keeps that.

Each reslice gave the reformatted views of a sagittal, of a coronal and of a
reversed axial series the turn and the flips they open with again: a flip was
undone by the next step of the crossing, and a view turned back to 0 degrees
jumped to 90. In the three windows, the endoscopy's too, the views open turned
and flipped as the orientation of the series asks, and are left as the user put
them when the crossing moves in any of them.

    python3 tests/test-orthogonal-mpr-reset-orientation.py [<git revision>]
"""
import sys

import orthogonal_mpr_probe

MAIN = r'''
        struct Turn: Equatable { var rotation: Float, x: Bool, y: Bool }
        func turns(_ views: [OrthogonalMPRView]) -> [Turn] { views.map { Turn(rotation: $0.rotation, x: $0.xFlipped, y: $0.yFlipped) } }
        func series(_ orientation: Int32) -> ViewerController {
            let viewer = ViewerController([makeStack(first: -50, interval: 5, count: 20, size: 40)])
            viewer.orientation = orientation
            return viewer
        }
        func resets(_ name: String, _ views: [OrthogonalMPRView], _ edits: [(String, () -> Void)], _ reset: () -> Void) {
            let opened = turns(views)
            for (edit, make) in edits {
                make()
                check(turns(views) != opened, "\(name): \(edit) changes no view")
                reset()
                check(turns(views) == opened, "\(name): after \(edit) and Reset the views are \(turns(views)), and opened as \(opened)")
            }
        }

        /// How the original, the coronal and the sagittal view open.
        func opening(_ orientation: Int32) -> [Turn] {
            let plain = Turn(rotation: 0, x: false, y: false)
            switch orientation {
            case eSagittalPos, eSagittalNeg: return [plain, Turn(rotation: 90, x: true, y: false), Turn(rotation: 90, x: true, y: false)]
            case eCoronalPos, eCoronalNeg: return [plain, Turn(rotation: 0, x: false, y: true), Turn(rotation: 90, x: false, y: false)]
            case eAxialNeg: return [plain, Turn(rotation: 0, x: false, y: true), Turn(rotation: 0, x: false, y: true)]
            default: return [plain, plain, plain]
            }
        }
        /// `views` as the user turns and flips them, and the crossing moved in each: they stay so.
        func keeps(_ name: String, _ views: [OrthogonalMPRView]) {
            let opened = turns(views)
            for (edit, make) in [("no turn", { (view: OrthogonalMPRView) in view.rotation = 0 }), ("a turn", { $0.rotation = 30 }),
                                 ("a horizontal flip", { $0.xFlipped.toggle() }), ("a vertical flip", { $0.yFlipped.toggle() })] {
                for view in views { make(view) }
                let left = turns(views)
                for (index, view) in views.enumerated() {
                    view.setCrossPosition(view.crossPositionX() + 1, view.crossPositionY() + 1)
                    check(turns(views) == left, "\(name): \(edit), the crossing moved in view \(index) makes the views \(turns(views)), left as \(left)")
                }
                for (view, turn) in zip(views, opened) { view.rotation = turn.rotation; view.xFlipped = turn.x; view.yFlipped = turn.y }
            }
        }

        for orientation in eSagittalPos...eAxialNeg {
            let endoscopy = EndoscopyViewer(series(orientation)), fused = OrthogonalMPRPETCTViewer(series(orientation), series(orientation))
            check(turns(endoscopy.views) == opening(orientation), "endoscopy, orientation \(orientation): the views open as \(turns(endoscopy.views))")
            for (row, first) in [("CT", 0), ("fused", 3), ("PET", 6)] {
                check(turns(Array(fused.views[first..<first + 3])) == opening(orientation), "PET-CT, orientation \(orientation): the row of the \(row) opens as \(turns(fused.views))")
            }
            keeps("endoscopy, orientation \(orientation)", endoscopy.views)

            let window = OrthogonalMPRViewer(series(orientation)), controller = window.controller!, views = window.views
            check(turns(views) == opening(orientation), "MPR, orientation \(orientation): the views open as \(turns(views))")
            keeps("MPR, orientation \(orientation)", views)
            // What the view does with the command, then the controller with the other two views.
            func flip(_ view: OrthogonalMPRView, _ horizontal: Bool) {
                if horizontal { view.xFlipped.toggle(); controller.flipHorizontal(view) } else { view.yFlipped.toggle(); controller.flipVertical(view) }
            }
            var edits: [(String, () -> Void)] = [("a turn by hand", { for view in views { view.rotation += 30 } })]
            for (index, view) in views.enumerated() {
                edits.append(("Flip Vertical in view \(index)", { flip(view, false) }))
                edits.append(("Flip Horizontal in view \(index)", { flip(view, true) }))
            }
            resets("MPR, orientation \(orientation)", views, edits) { controller.resetImage() }
        }

        for orientation in [eAxialPos, eAxialNeg] {
            let window = OrthogonalMPRPETCTViewer(series(orientation), series(orientation)), views = window.views
            // Views 0 to 2 are the CT's, 3 to 5 the fused ones and 6 to 8 the PET's: a flip is of one plane, in the three rows.
            var edits: [(String, () -> Void)] = [("a turn by hand", { for view in views { view.rotation += 30 } })]
            for plane in 0..<3 {
                edits.append(("Flip Vertical of plane \(plane)", { for row in 0..<3 { views[row * 3 + plane].yFlipped.toggle() } }))
                edits.append(("Flip Horizontal of plane \(plane)", { for row in 0..<3 { views[row * 3 + plane].xFlipped.toggle() } }))
            }
            resets("PET-CT, orientation \(orientation)", views, edits) { _ = window.perform(NSSelectorFromString("resetImage:"), with: nil) }
        }
        print("the turn of the views after a reset: checked")
'''

printed = orthogonal_mpr_probe.run(MAIN, sys.argv[1] if len(sys.argv) > 1 else None)
print(printed[:4000], end='')
if 'FAIL' in printed or 'checked' not in printed:
    sys.exit(1)
