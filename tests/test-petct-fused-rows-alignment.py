#!/usr/bin/env python3
"""The PET lies over the CT along the slices too, in the coronal and the sagittal of the PET-CT window.

The two stacks are cut to the slices they share, each at whole slices of its
own, so the centres of the cuts are up to a slice apart; the window put one
centre over the other. The application's window opens here on a CT of 5 mm
slices and a PET of 3 mm slices that starts 2 mm away, in both orders of each
stack, and the patient's place under a point of the coronal and of the
sagittal is read in the three rows: after the opening, a pan, a zoom, a move
of the crossing and a reset, given in the CT row, in the PET row and in the
fused one. Stacks of one grid stay centred on each other.

The axial of the PET opens on its slice nearest the one the CT opens on, the
middle of its stack: the middle of the PET was up to a slice away, until the
first move of the crossing along the slices. With a thin CT it opens on its own
middle, as it did.

The crossing given in the row of the CT, on any column, row or slice, is on the
nearest one of the PET: the rows of the PET and of the fusion showed the next
one in many places, half a pixel of the CT taken for half a pixel of the PET.

    python3 tests/test-petct-fused-rows-alignment.py [<git revision>]
"""
import sys

import orthogonal_mpr_probe

MAIN = r'''
        /// The patient's z and in-plane place under a point of the view, `x` and `y` from its centre.
        func place(_ view: OrthogonalMPRView, _ x: Double, _ y: Double) -> SIMD3<Double> {
            let pix = view.curDCM!, scale = Double(view.scaleValue), ratio = pix.pixelRatio
            let column = (x - Double(view.origin.x)) / scale + Double(pix.pwidth) / 2
            let row = ((y + Double(view.origin.y)) / scale + Double(pix.pheight) * ratio / 2) / ratio
            var p = SIMD3(pix.originX, pix.originY, pix.originZ)
            for i in 0..<3 { p[i] += pix.cosines[i] * (column - 0.5) * pix.pixelSpacingX + pix.cosines[3 + i] * (row - 0.5) * pix.pixelSpacingY }
            return p
        }
        func ct(_ up: Bool) -> [DCMPix] { makeStack(first: up ? -50 : 45, interval: up ? 5 : -5, count: 20, size: 40) }
        func pet(_ up: Bool) -> [DCMPix] { makeStack(first: up ? -48 : 42, interval: up ? 3 : -3, count: 31, size: 10, spacing: 4) }

        for (a, b) in [(true, true), (false, true), (true, false), (false, false)] {
            let window = OrthogonalMPRPETCTViewer(ViewerController([ct(a)]), ViewerController([pet(b)]))
            let rows = [window.CTController!, window.PETCTController!, window.PETController!]
            func aligned(_ after: String) {
                for (name, view) in [("coronal", { (c: OrthogonalMPRPETCTController) in c.xReslicedView()! }), ("sagittal", { $0.yReslicedView()! })] {
                    let places = rows.map { place(view($0), 7, -11) }
                    for i in 1...2 {
                        let away = places[i] - places[0]
                        check(abs(away.z) < 0.01, "\(name), CT \(a) PET \(b), after \(after): row \(i) is \(away.z) mm away along the slices")
                        let across = name == "coronal" ? away.x : away.y
                        check(abs(across) < 0.01, "\(name), CT \(a) PET \(b), after \(after): row \(i) is \(across) mm away across them")
                    }
                }
            }
            aligned("the opening")
            let opened = rows.map { $0.originalView().curDCM.originZ }, slices = window.PETController.originalDCMPixList() as! [DCMPix]
            let nearest = slices.map { abs($0.originZ - opened[0]) }.min()!
            check(opened[0] == opened[1] && abs(abs(opened[2] - opened[0]) - nearest) < 0.01,
                  "CT \(a) PET \(b): opens with the slice of the PET \(abs(opened[2] - opened[0])) mm from that of the CT, and one lies at \(nearest) mm")
            for (row, slice) in zip(rows, opened) {
                let coronal = row.xReslicedView()!, pix = coronal.curDCM!
                let line = pix.originZ + floor(Double(coronal.crossPositionY())) * pix.pixelSpacingY * pix.cosines[5]
                check(abs(line - slice) < 0.01, "CT \(a) PET \(b): the line of a coronal opens at \(line), its axial at \(slice)")
            }
            for (index, row) in rows.enumerated() {
                for view in [row.xReslicedView()!, row.yReslicedView()!] {
                    view.origin = NSPoint(x: 12 + 5 * index, y: -30)
                    view.blendingPropagate()
                    aligned("a pan in row \(index)")
                    view.scaleValue = view.scaleValue * 2.5
                    view.blendingPropagate()
                    aligned("a zoom in row \(index)")
                    view.setCrossPosition(view.crossPositionX() + 1, view.crossPositionY() + 2)
                    aligned("a move of the crossing in row \(index)")
                }
            }
            _ = window.perform(NSSelectorFromString("resetImage:"), with: nil)
            aligned("a reset")

            // The crossing given in the CT row, on each column, row and slice: that of the PET is on its nearest one.
            let (near, far) = (window.CTController!, window.PETController!)
            func centre(_ view: OrthogonalMPRView, across: Bool) -> Double {
                let pix = view.curDCM!, step = across ? 0 : 3
                let pixel = floor(Double(across ? view.crossPositionX() : view.crossPositionY()))
                return (0..<3).map { [pix.originX, pix.originY, pix.originZ][$0] * pix.cosines[step + $0] }.reduce(0, +)
                    + pixel * (across ? pix.pixelSpacingX : pix.pixelSpacingY)
            }
            for pixel in 1..<39 {
                near.originalView().setCrossPosition(Float(pixel) + 0.5, Float(39 - pixel) + 0.5)
                for across in [true, false] {
                    let away = abs(centre(far.originalView(), across: across) - centre(near.originalView(), across: across))
                    check(away <= 2.0001, "CT \(a) PET \(b): the \(across ? "column" : "row") of the PET is \(away) mm from that of the CT, of 4 mm")
                }
            }
            for row in 1..<near.originalDCMPixList().count - 1 {
                near.xReslicedView().setCrossPosition(20.5, Float(row) + 0.5)
                let away = abs(far.originalView().curDCM.originZ - near.originalView().curDCM.originZ)
                check(away <= 1.5001, "CT \(a) PET \(b): the slice of the PET is \(away) mm from that of the CT, of 3 mm")
            }
        }

        for up in [true, false] {
            let thin = makeStack(first: up ? -50 : 45, interval: up ? 1.25 : -1.25, count: 77, size: 40)
            let window = OrthogonalMPRPETCTViewer(ViewerController([thin]), ViewerController([pet(up)]))
            let view = window.PETController.originalView()!
            check(view.curImage == window.PETController.originalDCMPixList().count / 2, "a thin CT, \(up): the PET opens on slice \(view.curImage), not on its middle")
        }

        let one = OrthogonalMPRPETCTViewer(ViewerController([makeStack(first: -30.3, interval: 3.27, count: 20, size: 40)]),
                                           ViewerController([makeStack(first: -30.3, interval: 3.27, count: 20, size: 10, spacing: 4)]))
        check(one.CTController.originalDCMPixList().count == 20 && one.PETController.originalDCMPixList().count == 20, "stacks of one grid lost a slice")
        for (x, y) in [(one.CTController.xReslicedView()!, one.PETController.xReslicedView()!), (one.CTController.yReslicedView()!, one.PETController.yReslicedView()!)] {
            check(x.origin.y == y.origin.y, "stacks of one grid are not centred on each other: \(x.origin.y) and \(y.origin.y)")
        }
        print("the rows of the PET-CT window: checked")
'''

printed = orthogonal_mpr_probe.run(MAIN, sys.argv[1] if len(sys.argv) > 1 else None)
print(printed, end='')
if 'FAIL' in printed or 'checked' not in printed:
    sys.exit(1)
