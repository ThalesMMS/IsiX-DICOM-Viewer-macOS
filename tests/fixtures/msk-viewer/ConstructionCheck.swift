//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.


import AppKit
import IsiXImaging
import IsiXROI

// The app supplies these viewer services. No windows, files or plugins are needed.
enum ToolMode { case t2DPoint, tMesure, tOval, tText }
final class DCMPix: NSObject {
    var pwidth = 320, pheight = 256
    var pixelSpacingX = 0.5, pixelSpacingY = 1.0
    var originX = 0.0, originY = 0.0, originZ = 0.0
    var isOriginDefined = true
    var frameofReferenceUID: String? = "2.25.1"
    var measurementScaleSource = ImageScaleSource.patient
    func orientationDouble(_ d: inout [Double]) { d = [1,0,0, 0,1,0, 0,0,1] }
    static func originCorrected(accordingToOrientation: DCMPix) -> NSPoint { .zero }
}

final class ROI: NSObject {
    let type: ToolMode
    var mskLink: MSKROILink?
    var rect = NSRect.zero, pix: DCMPix!, name = "", points = NSMutableArray()
    var textNameOnly = false, displayTextualData = true, locked = false
    init!(type: ToolMode, _ x: Float = 0, _ y: Float = 0, _ origin: NSPoint = .zero) { self.type = type }
}

final class DCMView {
    var needsDisplay = false
    func roiSet(_ roi: ROI) {}
}

final class ViewerController {
    var horos_imageView: DCMView? = DCMView()
    let images: NSMutableArray = [DCMPix(), DCMPix(), DCMPix()]
    let lists: NSMutableArray = [NSMutableArray(), NSMutableArray(), NSMutableArray()]
    var undoCount = 0
    func windowWillClose() -> Bool { false }
    func horos_pixList(at movie: Int) -> NSMutableArray? { images }
    func horos_roiList(at movie: Int) -> NSMutableArray? { lists }
    func add(toUndoQueue: String) { undoCount += 1 }
}

func viewerArrayAdd(_ roi: ROI, to list: NSMutableArray) { list.add(roi) }
enum ViewerROIInterchange {
    static func myPoints(_ points: [NSPoint]) -> NSMutableArray { NSMutableArray(array: points.map(NSValue.init(point:))) }
}
enum ROIEventEmitter {
    static func added(_ roi: ROI, to: DCMView, slice: Int32) {}
    static func changed(_ roi: ROI) {}
    static func willRemove(_ roi: ROI) {}
    static func removedFromList() {}
}

@main enum ConstructionCheck {
    @MainActor static func main() {
        let viewer = ViewerController()
        let slices = ViewerROISlices(viewer, movie: 0)!
        let disc = MSKROILink.Session(protocolID: "sp.disc")
        let knee = MSKROILink.Session(protocolID: "knee.tttg")
        func model(_ session: MSKROILink.Session) -> ViewerMSKConstruction {
            ViewerMSKConstruction(viewer, movie: 0, session: session)!
        }
        let locked = ROI(type: .tMesure)!
        locked.name = MSKMeasurement.named(disc.protocolID)!.displayName
        locked.locked = true
        slices.list(at: 0)!.add(locked)

        let original = [(0, NSPoint(x: 90, y: 144)), (0, NSPoint(x: 90, y: 154)),
                        (0, NSPoint(x: 156, y: 144)), (0, NSPoint(x: 156, y: 154))]
        precondition(model(disc).apply(original, replacing: false))
        model(disc).refresh()
        let before = slices.rois(at: 0)
        precondition(model(disc).result?.value == 10)
        precondition(before.count == 8 && viewer.undoCount == 1)
        var edited = original
        edited[1] = edited[0]
        precondition(!model(disc).apply(edited, replacing: true))
        edited[1].1.y += 6
        precondition(!model(disc).apply(edited, replacing: false))
        precondition(slices.rois(at: 0) == before && viewer.undoCount == 1)
        precondition(model(disc).apply(edited, replacing: true))
        model(disc).refresh()
        precondition(model(disc).result?.value == 8 && viewer.undoCount == 2)
        let first = viewer.images[0] as! DCMPix
        first.pixelSpacingY = 2
        model(disc).refresh()
        let label = slices.rois(at: 0).first { $0.mskLink?.role == .result }!
        precondition(model(disc).result?.value == 16 && label.name == model(disc).label)
        first.measurementScaleSource = .pixels
        model(disc).refresh()
        precondition(model(disc).result?.unit == "px" && model(disc).result?.value == 8)
        precondition(label.name == model(disc).label && !label.name.contains("mm"))
        first.measurementScaleSource = .patient
        first.pixelSpacingY = 1

        let positions = [(0, 10, 80), (0, 100, 80), (1, 70, 70), (2, 106, 135)]
        for (slice, x, y) in positions {
            let roi = ROI(type: .t2DPoint)!
            roi.rect.origin = NSPoint(x: x, y: y)
            slices.list(at: slice)!.add(roi)
            (viewer.images[slice] as! DCMPix).originZ = Double(slice) * 2
            precondition(model(knee).take(roi, slice: slice))
        }
        model(knee).refresh()
        precondition(model(knee).result?.value == 18)
        let end = model(knee).landmarks.last!.roi
        end.rect.origin.x += 10
        model(knee).refresh()
        precondition(model(knee).result?.value == 23)
        let other = viewer.images[1] as! DCMPix
        other.frameofReferenceUID = "2.25.2"
        model(knee).refresh()
        precondition(model(knee).label == nil)
        precondition(slices.all.joined().filter { $0.mskLink?.session == knee }.count == 4)
        other.frameofReferenceUID = first.frameofReferenceUID
        other.isOriginDefined = false
        precondition(model(knee).label == nil)
        other.isOriginDefined = true
        other.measurementScaleSource = .pixels
        precondition(model(knee).label == nil)
        model(knee).clear(lastOnly: true)
        precondition(model(knee).next == 3 && model(disc).result?.value == 8)
        model(knee).clear(lastOnly: false)
        model(disc).clear(lastOnly: false)
        precondition(Array(slices.all.joined()) == [locked] && locked.locked)
        print("PASS MSK replacement, calibration, multi-slice landmarks and scoped cleanup")
    }
}
