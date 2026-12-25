#!/usr/bin/env python3
"""The orthogonal MPR shows another time of a 4D series with images of its own.

The window opens on copies of the 2D viewer's images, and went on with the
viewer's own at the first change of time: its slab, written in the images it
shows, was then what the 2D viewer drew, or switched the viewer's off, and its
opacity table, given to the copies of the first time, no longer reached the
original view. The application's controller opens here on a series of three
times, and after each change of time the slab of the viewer's images, the
pixels, the slab and the table of the three views, the ROI lists and the image
shown are read.

An image exported then takes what the exporter does not write, the times of
its acquisition among it, from a file: that of the first time shown, whatever
the time of the pixels. The statement of each window's export that names the
file runs after each change of time, for the original and the reformatted
views of the orthogonal MPR and of the three rows of the PET-CT window.

    python3 tests/test-orthogonal-mpr-time-images.py [<git revision>]
"""
import sys

import orthogonal_mpr_probe

MAIN = r'''
        for (viewerSlab, slab) in [((Int16(1), Int16(0)), Int16(4)), ((5, 3), 1)] {
            let viewer = ViewerController((0..<3).map { makeStack(first: -10, interval: 2, count: 8, offset: Float($0) * 10000) })
            for case let pix as DCMPix in viewer.times.flatMap({ $0 as! [DCMPix] }) { pix.setFusion(viewerSlab.1, viewerSlab.0, 0) }
            let window = OrthogonalMPRViewer(viewer), controller = window.controller!
            let table = NSData(bytes: [1, 2, 3], length: 3)
            controller.setTransferFunction(table as Data)
            if slab > 1 {
                controller.setThickSlabMode(2)
                controller.setThickSlab(slab)
            }
            controller.originalView().setIndex(5)
            controller.refreshViews()
            let given = controller.originalDCMPixList().object(at: 0) as! DCMPix
            for time in [1, 2, 0, 1] {
                window.setMovieIndex(Int16(time))
                let name = "slab \(slab), time \(time)"
                for case let pix as DCMPix in viewer.times.flatMap({ $0 as! [DCMPix] }) {
                    check(pix.stack == viewerSlab.0 && pix.stackMode == viewerSlab.1, "\(name): an image of the 2D viewer has a slab of \(pix.stack) in mode \(pix.stackMode)")
                }
                let original = controller.originalView()!, x = controller.xReslicedView()!, y = controller.yReslicedView()!
                check(original.curImage == 5, "\(name): the window shows image \(original.curImage)")
                check(viewer.pixList(time).indexOfObjectIdentical(to: original.curDCM!) == NSNotFound, "\(name): the window shows an image of the 2D viewer")
                check(original.dcmPixList === controller.originalDCMPixList(), "\(name): the controller keeps the images of another time")
                check(original.dcmRoiList === viewer.roiList(time), "\(name): what is drawn does not go to the 2D viewer's list")
                let base = Float(time) * 10000
                check(original.curDCM.at(3, 4) == base + 543, "\(name): the original view has the pixels of another time")
                // The series ascends: the last slice is the first row. The views cross in the middle, at 5.
                let column = y.pixList().index(of: y.curDCM!) + 5 - (slab > 1 ? Int(controller.reslicer().yThickSlab) / 2 : 0)
                let row = 5 - (slab > 1 ? Int(controller.reslicer().xThickSlab) / 2 : 0)
                check(x.curDCM.at(3, 0) == base + 700 + Float(row * 10) + 3, "\(name): the coronal has the pixels of another time or row: \(x.curDCM.at(3, 0))")
                check(y.curDCM.at(4, 0) == base + 740 + Float(column), "\(name): the sagittal has the pixels of another time or column: \(y.curDCM.at(4, 0))")
                if slab > 1 {
                    check(original.curDCM.stack == slab && original.curDCM.stackMode == 2, "\(name): the original view lost the slab of the window")
                    check(x.curDCM.stack > 1 && y.curDCM.stack > 1, "\(name): a reformatted view lost the slab of the window")
                }
                check(original.curDCM.array === original.dcmPixList, "\(name): the slab of the original view is not made of its own images")
                for view in [original, x, y] { check(view.curDCM.transferFunctionTaken == table, "\(name): a view lost the opacity table") }
                check(original.curDCM.wl == 40 && original.curDCM.ww == 350, "\(name): the window is \(original.curDCM.wl)/\(original.curDCM.ww)")
            }
            withExtendedLifetime(given) {}
        }
        do {
            let viewer = ViewerController((0..<3).map { makeStack(first: -10, interval: 2, count: 8, offset: Float($0) * 10000) })
            let window = OrthogonalMPRViewer(viewer), controller = window.controller!
            controller.originalView().setIndex(5)
            for time in [0, 1, 2, 0] {
                if time != Int(window._curMovieIndex) { window.setMovieIndex(Int16(time)) }
                check(window.sourceOfExport(controller.originalView()) == "\(time)/5",
                      "time \(time): the original image is exported with the file \(window.sourceOfExport(controller.originalView()) ?? "none")")
                for view in [controller.xReslicedView()!, controller.yReslicedView()!] {
                    check(window.sourceOfExport(view) == "\(time)/0", "time \(time): a reformatted image is exported with the file \(window.sourceOfExport(view) ?? "none")")
                }
            }
        }
        // The PET starts two slices before the CT and has one time only, or as many as the CT.
        for petTimes in [3, 1] {
            let ct = ViewerController((0..<3).map { makeStack(first: -10, interval: 2, count: 8, offset: Float($0) * 10000) })
            let pet = ViewerController((0..<petTimes).map { makeStack(first: -14, interval: 2, count: 10, offset: Float($0) * 10000) })
            let window = OrthogonalMPRPETCTViewer(ct, pet)
            for time in [1, 2, 0] {
                window.setMovieIndex(Int16(time))
                for (name, row, of, first) in [("CT", window.CTController!, time, 0), ("fused", window.PETCTController!, time, 0),
                                               ("PET", window.PETController!, petTimes > 1 ? time : 0, 2)] {
                    let shown = row.originalView().curImage
                    check(window.sourceOfExport(row.originalView()) == "\(of)/\(shown + first)",
                          "PET of \(petTimes), time \(time), \(name): slice \(shown) is exported with the file \(window.sourceOfExport(row.originalView()) ?? "none")")
                    for view in [row.xReslicedView()!, row.yReslicedView()!] {
                        check(window.sourceOfExport(view) == "\(of)/\(first)",
                              "PET of \(petTimes), time \(time), \(name): a reformatted image is exported with the file \(window.sourceOfExport(view) ?? "none")")
                    }
                }
            }
        }
        print("the times of a 4D series: checked")
'''

printed = orthogonal_mpr_probe.run(MAIN, sys.argv[1] if len(sys.argv) > 1 else None)
print(printed, end='')
if 'FAIL' in printed or 'checked' not in printed:
    sys.exit(1)
