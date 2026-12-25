#!/usr/bin/env python3
"""A point marked on the coronal or on the sagittal of the orthogonal MPR goes on the slice of the row it is in.

In a series whose slices ascend the first row is the last slice, and the row was
taken from the count before its fraction was dropped: a point anywhere inside a
row, but on its very edge, went on the slice next to it. The point was also given
the pan of the view for the position of its image, and it came back on the edge of
the row instead of inside it.

The application's controller and views are driven here over stacks of both orders,
acquired tilted, so that each slice has a position of its own:

- a point at any height of a row, drawn or moved there, is on that row's slice;
- it comes back in the same row of the view it was drawn on;
- its image position is the one a point drawn on the original view of that slice has.

    python3 tests/test-orthogonal-mpr-point-slice.py [<git revision>]
"""
import sys

import orthogonal_mpr_probe

MAIN = r'''
        let count = 10
        for interval in [5.0, -5.0] {
            let stack = makeStack(first: -20, interval: interval, count: count, size: 24)
            for (z, pix) in stack.enumerated() { pix.originY += Double(z) * 0.7 }
            let viewer = ViewerController([stack]), opened = OrthogonalMPRViewer(viewer), controller = opened.controller!
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [], backing: .buffered, defer: true)
            for view in opened.views { window.contentView!.addSubview(view) }
            let original = controller.originalView()!
            original.setCrossPosition(10.5, 12.5)
            // A view the user panned: the pan is no place of an image.
            original.origin = NSPoint(x: 31, y: -17)

            func slices(_ row: Int) -> Int { interval > 0 ? count - 1 - row : row }
            /// The slices of the 2D viewer with points, and the point, if it is alone.
            func marked() -> (slices: [Int], point: ROI?) {
                let lists = (0..<count).map { (viewer.roiList(0).object(at: $0) as! NSMutableArray).compactMap { $0 as? ROI } }
                return (lists.indices.filter { !lists[$0].isEmpty }, lists.joined().count == 1 ? lists.joined().first : nil)
            }
            func verify(_ what: String, _ view: OrthogonalMPRView, _ row: Int) {
                let (found, point) = marked(), slice = slices(row)
                check(found == [slice], "\(what): the point is on the slices \(found), not on \(slice)")
                let position = DCMPix.originCorrected(accordingToOrientation: original.pixList().object(at: slice) as? DCMPix)
                check(point?.imageOrigin == position, "\(what): the image position of the point is \(String(describing: point?.imageOrigin)), not \(position)")
                let place = point?.points.firstObject as? MyPoint
                let expected = view === controller.xReslicedView() ? NSPoint(x: 7.25, y: 12.5) : NSPoint(x: 10.5, y: 7.25)
                check(place?.point == expected, "\(what): the point is at \(String(describing: place?.point)) of its slice, not at \(expected)")
                controller.loadROIonReslicedViews(10, 12)
                let shown = view.curRoiList.compactMap { ($0 as? ROI)?.points.firstObject as? MyPoint }
                check(shown.count == 1 && shown[0].x == 7.25 && Int(shown[0].y) == row && shown[0].y != Float(row),
                      "\(what): the point comes back at \(shown.map(\.point)), not inside the row \(row)")
            }

            for (name, view) in [("coronal", controller.xReslicedView()!), ("sagittal", controller.yReslicedView()!)] {
                for row in 0..<count {
                    for height in [0, 0.2, 0.5, 0.7, 0.95] {
                        let what = "interval \(interval), \(name), \(Double(row) + height)"
                        for case let list as NSMutableArray in viewer.roiList(0) { list.removeAllObjects() }
                        let drawn = ROI(type: .t2DPoint, 1, 1, .zero)
                        drawn.rect = NSRect(x: 7.25, y: Double(row) + height, width: 0, height: 0)
                        _ = original.perform(NSSelectorFromString("addROI:"), with: Notification(name: .init("OsirixAddROI"), object: view, userInfo: ["ROI": drawn]))
                        verify(what + ", drawn", view, row)

                        // The mirrored point dragged from there to another row.
                        let target = (row + 3) % count
                        guard let mirrored = view.curRoiList.firstObject as? ROI else { check(false, "\(what): there is no point to move"); continue }
                        mirrored.rect = NSRect(x: 7.25, y: Double(target) + height, width: 0, height: 0)
                        check(window.makeFirstResponder(view), "\(what): the view does not take the press")
                        view.roiChange(Notification(name: .init("OsirixROIChange"), object: mirrored, userInfo: ["action": "mouseUp"]))
                        verify(what + ", moved to \(Double(target) + height)", view, target)
                    }
                }
            }
        }
        print("the slices of the points of the reformatted views: checked")
'''

printed = orthogonal_mpr_probe.run(MAIN, sys.argv[1] if len(sys.argv) > 1 else None)
lines = printed.splitlines()
failed = [line for line in lines if line.startswith('FAIL')]
print('\n'.join(failed[:12] + [f'({len(failed)} failed checks)'] * bool(failed) + [line for line in lines if not line.startswith('FAIL')]))
if failed or 'checked' not in printed:
    sys.exit(1)
