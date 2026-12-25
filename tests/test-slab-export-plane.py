#!/usr/bin/env python3
"""The picture of a thick slab is exported where the slab is, as thick as it is.

The DICOM export of the orthogonal MPR wrote a coronal or a sagittal with a slab
at its first row, one pixel thick: with rows of 0.7 mm a slab of 29 rows was 9.8 mm
off and said 0.7 mm for 20.3. That of the 2D viewer wrote the location of the slab
and the position of the image shown, two planes for an even slab and near the ends
of the series, where the slab is pulled back inside it.

SyncedSlab.place, which the three exporters ask, runs here on the views of the
application's orthogonal MPR and on a view of a 2D viewer:

- with a slab the three views of the MPR are written on the plane of the crossing,
  as without one, with the thickness of the rows or images they fuse;
- in the 2D viewer the position and the location are of one plane, the middle of the
  slab, at the ends of the series and for an even slab too;
- without a slab they are those of the image shown.

    python3 tests/test-slab-export-plane.py
"""
import sys

import orthogonal_mpr_probe

MAIN = r'''
        /// What an export of `view` writes: the origin is captured from the image shown.
        func written(_ view: DCMView) -> (origin: [Float], thickness: Double, location: Float) {
            let shown = view.curDCM!
            var origin = [Float(shown.originX), Float(shown.originY), Float(shown.originZ)]
            let place = SyncedSlab.place(&origin, of: view)
            return (origin, place.thickness, place.location)
        }
        func near(_ a: [Float], _ b: [Float]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-3 } }

        for interval in [2.9, -2.9] {
            let window = OrthogonalMPRViewer(ViewerController([makeStack(first: -40, interval: interval, count: 30, size: 60, spacing: 0.7)]))
            let controller = window.controller!
            controller.originalView().setCrossPosition(27.5, 31.5)
            let thin = window.views.map(written)
            for (index, view) in window.views.enumerated() {
                let shown = view.curDCM!
                check(thin[index].thickness == Double(Float(shown.sliceThickness)) && thin[index].location == Float(shown.sliceLocation),
                      "interval \(interval), view \(index): without a slab the export says \(thin[index])")
            }
            controller.setThickSlab(7)
            for (index, view) in window.views.enumerated() {
                let slab = written(view), name = "interval \(interval), view \(index)"
                check(near(slab.origin, thin[index].origin), "\(name): the slab is written at \(slab.origin), and the crossing is at \(thin[index].origin)")
                check(abs(slab.location - thin[index].location) < 1e-3, "\(name): the location is \(slab.location), not \(thin[index].location)")
                check(abs(slab.thickness - 20.3) < 1e-3, "\(name): the slab is \(slab.thickness) mm thick, not 20.3")
            }
            // The image the reformatted views draw from is the first row of the slab.
            check(abs(abs(window.views[1].curDCM.originY - Double(thin[1].origin[1])) - 9.8) < 1e-3, "interval \(interval): the slab of the coronal has not 29 rows")
        }

        // The images of a 2D viewer, 2 mm apart, the first at 100 mm.
        let view = DCMView(frame: .zero), stack = NSMutableArray(array: makeStack(first: 100, interval: 2, count: 60))
        view.setPixels(stack, files: nil, rois: nil, firstImage: 0, level: 105, reset: false)
        for (images, shown, middle) in [(1, 30, 160), (9, 30, 160), (9, 58, 210), (9, 59, 210), (9, 0, 108), (8, 30, 161), (8, 59, 211)] as [(Int16, Int, Float)] {
            view.setFusion(1, images)
            view.setIndex(shown)
            let slab = written(view)
            check(slab.origin[2] == middle && slab.location == middle, "2D viewer, \(images) images at \(shown): the position is \(slab.origin[2]) and the location \(slab.location), not \(middle)")
            check(slab.thickness == 2 * Double(images), "2D viewer, \(images) images at \(shown): the slab is \(slab.thickness) mm thick")
        }
        print("the plane of the exported slabs: checked")
'''

printed = orthogonal_mpr_probe.run(MAIN)
print(printed[:4000], end='')
if 'FAIL' in printed or 'checked' not in printed:
    sys.exit(1)
