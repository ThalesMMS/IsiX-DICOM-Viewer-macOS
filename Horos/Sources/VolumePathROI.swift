//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Cocoa
import IsiXROI

/// An open polygon whose vertices were clicked on several images of a series:
/// a path through the volume, kept as the positions of its vertices in the
/// patient. It is a measure of the volume as the length between two images
/// is, one object for the series, saved, undone and carried to a reslice the
/// same way; where that one has two ends, this one has a list of vertices and
/// may be smoothed.
///
/// An image the path reaches shows the whole of it where it projects on the
/// image, dashed as the length between two images is, and over it what the
/// path has on that image: the stretches inside the slice, a dot where the
/// path goes through the plane, the vertices in the slice. Nothing of it is
/// drawn on an image it does not reach, and its length is measured along the
/// same curve. The points of the ROI are only what the image last drawn
/// showed.
@objc(IsiXVolumePathROI)
public final class VolumePathROI: HorosVolumeLengthROI {

    /// The vertex being dragged, or -1.
    private var dragVertex = -1

    /// The curve of the payload it was made from, which is replaced whole
    /// when the path changes.
    private var sampled: (payload: NSDictionary, path: ROIPatientSpacePath, curve: ROIPatientSpacePath.Curve)?

    // MARK: Geometry

    /// The path the payload holds, and its curve; nil for a payload that is none.
    private func geometry() -> (path: ROIPatientSpacePath, curve: ROIPatientSpacePath.Curve)? {
        guard let payload = volumeLengthDictionary() else { return nil }
        if let sampled, sampled.payload === payload { return (sampled.path, sampled.curve) }
        guard let path = ROIPatientSpacePath(payload: payload) else { return nil }
        let curve = path.curve()
        sampled = (payload, path, curve)
        return (path, curve)
    }

    /// The path in the patient; nil when the payload holds none.
    public var path: ROIPatientSpacePath? { geometry()?.path }

    /// The payload of `path` for the image `pix`, of the time point
    /// `temporalIndex`: nil when the image has no series or frame of reference
    /// to tie the path to.
    static func payload(of path: ROIPatientSpacePath, pix: DCMPix, temporalIndex: Int) -> [AnyHashable: Any]? {
        guard let series = pix.imageObj()?.series?.seriesDICOMUID, !series.isEmpty,
              let frameOfReference = pix.frameofReferenceUID, !frameOfReference.isEmpty else { return nil }
        let payload: [AnyHashable: Any] = [
            "version": NSNumber(value: 1), "id": NSUUID().uuidString, "points": path.payloadPoints,
            "smoothed": NSNumber(value: path.smoothed), "series": series, "frameOfReference": frameOfReference,
            "temporalIndex": NSNumber(value: temporalIndex),
            ROIPatientPositionRevision.key: NSNumber(value: ROIPatientPositionRevision.current),
        ]
        return ROIPatientSpacePath.isValid(payload: payload) ? payload : nil
    }

    /// Keeps `path` in place of the one held; false when it is no path.
    @discardableResult
    private func store(_ path: ROIPatientSpacePath, notifying: Bool = true) -> Bool {
        let updated = NSMutableDictionary(dictionary: volumeLengthDictionary() ?? NSDictionary())
        updated["points"] = path.payloadPoints
        updated["smoothed"] = NSNumber(value: path.smoothed)
        guard ROIPatientSpacePath.isValid(payload: updated) else { return false }
        setVolumeLengthDictionary(updated)
        recompute()
        if notifying { postChange(nil) }
        return true
    }

    @discardableResult
    public override func valid() -> Bool {
        ROIPatientSpacePath.isValid(payload: volumeLengthDictionary())
    }

    /// The length along the path, in millimetres.
    public override var distanceMM: Double {
        geometry()?.curve.length ?? 0
    }

    /// What the view's image shows of the path; nil on an image it does not
    /// reach, of another frame of reference, or outside a 2D viewer. Sets the
    /// points to what is shown.
    private func appearance() -> ROIPatientSpacePath.Appearance? {
        guard let view, let pix = view.curDCM, view.is2DViewer(), let curve = geometry()?.curve,
              let plane = HorosVolumeLengthROI.plane(of: pix), plane.isValid,
              let frame = pix.frameofReferenceUID, let reference = volumeLengthDictionary()?["frameOfReference"] as? String,
              (frame as NSString).isEqual(to: reference) else { return nil }
        let depth = HorosVolumeLengthROI.slab(of: pix, in: view)
        let slab = ROIPatientSpacePath.Slab(half: depth.half, lower: depth.lower, upper: depth.upper, stacked: pix.stack > 1)
        let shown = ROIPatientSpacePath.appearance(of: curve, on: plane, slab: slab)
        guard shown.isVisible else { return nil }
        showPoints(shown.points)
        return shown
    }

    /// The points are transient drawing coordinates, which the label hangs
    /// from. The archived vertices remain authoritative.
    func showPoints(_ points: [CGPoint]) {
        _points.removeAllObjects()
        for point in points { _points.add(MyPoint(point: point)) }
    }

    // MARK: Interaction

    @discardableResult
    public override func click(inROI pt: NSPoint, _ offsetx: Float, _ offsety: Float, _ scale: Float, _ testDrawRect: Bool) -> Int {
        // The label is the base class's text box.
        if testDrawRect { return super.click(inROI: pt, offsetx, offsety, scale, true) }
        if !self.selectable || self.hidden { return ROI_sleep }
        guard let shown = appearance() else { return ROI_sleep }
        let ratio = view?.curDCM?.pixelRatio ?? 0
        let tolerance = 7.0 * Double(view?.roiWindow?.backingScaleFactor ?? 0) / fmax(Double(scale), 0.001)
        func distance(_ p: CGPoint) -> Double {
            hypot(Double(pt.x - p.x), Double(pt.y - p.y) * ratio)
        }
        if !self.locked, let handle = shown.handles.first(where: { distance($0.point) <= tolerance }) {
            dragVertex = handle.vertex
            return ROI_selectedModify
        }
        if shown.handles.contains(where: { distance($0.point) <= tolerance }) || shown.crossings.contains(where: { distance($0) <= tolerance }) {
            return ROI_selected
        }
        // Anywhere on the path as it is drawn, the stretches of other slices too.
        for (a, b) in zip(shown.outline, shown.outline.dropFirst()) {
            let ax = Double(pt.x - a.x), ay = Double(pt.y - a.y) * ratio
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y) * ratio
            let squared = dx * dx + dy * dy
            let t = squared > 0 ? fmax(0, fmin(1, (ax * dx + ay * dy) / squared)) : 0
            if hypot(ax - t * dx, ay - t * dy) <= tolerance { return ROI_selected }
        }
        return ROI_sleep
    }

    /// A vertex is dragged on the image that shows it, and stays in its plane.
    @discardableResult
    public override func mouseRoiDragged(_ pt: NSPoint, _ modifier: UInt32, _ scale: Float) -> Bool {
        guard let pix = view?.curDCM else { return false }
        if mode != ROI_selectedModify || dragVertex < 0 || self.locked || pix.stack > 1 { return false }
        guard let moved = HorosVolumeLengthROI.patientPoint(pt, pix: pix) as? [NSNumber], moved.count == 3, let path else { return false }
        let point = ROIPatientSpacePath.Point(moved[0].doubleValue, moved[1].doubleValue, moved[2].doubleValue)
        return store(path.moving(vertex: dragVertex, to: point))
    }

    @discardableResult
    public override func mouseRoiUp(_ pt: NSPoint, scaleValue: Float) -> Bool {
        dragVertex = -1
        return super.mouseRoiUp(pt, scaleValue: scaleValue)
    }

    /// The whole path moves along the image shown, every vertex by the same
    /// distance: its shape, its length and its depth from this plane stay.
    public override func roiMove(_ offset: NSPoint, _ sendNotification: Bool) {
        if self.locked || mode != ROI_selected { return }
        guard let plane = HorosVolumeLengthROI.plane(of: view?.curDCM), plane.isValid, let path else { return }
        let o = plane.orientation
        let dx = Double(offset.x) * plane.spacingX, dy = Double(offset.y) * plane.spacingY
        let shift = ROIPatientSpacePath.Point(dx * o[0] + dy * o[3], dx * o[1] + dy * o[4], dx * o[2] + dy * o[5])
        store(path.translated(by: shift), notifying: sendNotification)
    }

    public override func roiMove(_ offset: NSPoint) {
        roiMove(offset, true)
    }

    @discardableResult
    public override func dataString() -> NSMutableDictionary! {
        NSMutableDictionary(dictionary: ["Length3DMM": NSNumber(value: self.distanceMM),
                                         "PatientPoints": path?.payloadPoints ?? [],
                                         "Geometry": "Patient-space path; use the ROI archive to preserve geometry"])
    }

    // MARK: Drawing

    public override func draw(withScaleValue scaleValue: Float, offsetX offsetx: Float, offsetY offsety: Float, pixelSpacingX spacingX: Float,
                              pixelSpacingY spacingY: Float, highlightIfSelected: Bool, thickness thick: Float, prepareTextualData: Bool) {
        _textualBoxLine1 = nil; _textualBoxLine2 = nil; _textualBoxLine3 = nil
        _textualBoxLine4 = nil; _textualBoxLine5 = nil; _textualBoxLine6 = nil
        if self.hidden { return }
        guard let shown = appearance(), let canvas = ROICanvas.current else { return }
        let sf = backingScaleFactor
        func vertex(_ q: CGPoint) {
            ROIGL.vertex2d((Double(q.x) - Double(offsetx)) * Double(scaleValue), (Double(q.y) - Double(offsety)) * Double(scaleValue))
        }
        func pathColor() {
            ROIGL.color4f(Float(Double(rgbcolor.red) / 65535.0), Float(Double(rgbcolor.green) / 65535.0), Float(Double(rgbcolor.blue) / 65535.0), opacity)
        }
        let selected = highlightIfSelected && mode != ROI_sleep
        canvas.pushAttributes()
        ROIGL.enable(ROIGL.blend)
        ROIGL.blendFunc(ROIGL.srcAlpha, ROIGL.oneMinusSrcAlpha)
        pathColor()
        ROIGL.lineWidth(Float(fmax(1, Double(thick * sf))))
        // The whole path where it projects on this image, dashed: most of it
        // lies on other slices.
        ROIGL.enable(ROICanvas.lineStipple)
        canvas.lineStipple(factor: 1, pattern: 0x0F0F)
        ROIGL.begin(ROIGL.lineStrip)
        shown.outline.forEach(vertex)
        ROIGL.end()
        ROIGL.disable(ROICanvas.lineStipple)
        // What lies in this slice, in a full line over it.
        for run in shown.runs {
            ROIGL.begin(ROIGL.lineStrip)
            run.forEach(vertex)
            ROIGL.end()
        }
        // Where the path goes through the plane.
        ROIGL.pointSize(Float(selected ? 8 : 5) * sf)
        ROIGL.begin(ROIGL.points)
        shown.crossings.forEach(vertex)
        ROIGL.end()
        // The vertices of this slice: handles when the path is selected.
        ROIGL.pointSize(Float(selected ? 10 : 7) * sf)
        ROIGL.begin(ROIGL.points)
        for handle in shown.handles {
            if selected {
                if handle.vertex == dragVertex { ROIGL.color3f(1.0, 0.2, 0.2) } else { ROIGL.color3f(0.5, 0.5, 1.0) }
            }
            vertex(handle.point)
        }
        ROIGL.end()
        canvas.popAttributes()
        if prepareTextualData && self.isTextualDataDisplayed {
            _textualBoxLine1 = labelName
            _textualBoxLine2 = String(format: NSLocalizedString("Length 3D: %@", comment: ""), LengthPresentation.string(millimetres: self.distanceMM)) as NSString
            self.prepareTextualData(lowerRightPoint())
        }
    }
}
