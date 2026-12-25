/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Cocoa
import IsiXImaging
import IsiXPreferences
import IsiXROI

// A ROI's label: the lines it shows (its name, its measurement and the
// statistics of the pixels inside it), where it is laid out among the other
// labels of the view, and how it is written on the view's text layer.
extension ROI {

    // MARK: Pictures of text

    /// A picture of a string rasterized as the viewer's text is.
    @discardableResult
    func textPicture(_ str: String, font: NSFont) -> AnnotationText {
        return AnnotationText.text(for: str, font: font, scale: view?.roiWindow?.backingScaleFactor ?? 0, cacheToken: textureCacheToken)
    }

    /// A length in centimetres as the labels write it.
    @objc(formattedLength:)
    public class func formattedLength(_ lCm: Float) -> String! {
        LengthPresentation.string(centimetres: Double(lCm))
    }

    /// The size of a text ROI's string.
    @discardableResult
    func textFrameSize() -> NSSize {
        guard let textString, let font = stanStringAttrib?[NSAttributedString.Key.font] as? NSFont else { return .zero }
        return textPicture(textString as String, font: font).frameSize
    }

    /// Puts a picture whose top left the canvas's current transform takes (x,
    /// y) to on the view's text layer, with its shadow a pixel right and down.
    static func overlayText(_ view: ROIDrawingView?, _ text: AnnotationText?, _ x: Float, _ y: Float, _ textColor: NSColor, _ shadowColor: NSColor, _ blendOnAlpha: Bool) {
        guard let canvas = ROICanvas.current, let view, let text else { return }
        let a = canvas.devicePoint(x: CGFloat(x), y: CGFloat(y))
        let b = canvas.devicePoint(x: CGFloat(x + Float(text.pixelWidth)), y: CGFloat(y + Float(text.pixelHeight)))
        ROI.textLayer(of: view).add(text: text, x: roiMin(a.x, b.x), y: roiMin(a.y, b.y), textColor: textColor, shadowColor: shadowColor,
                                    blendOnAlpha: blendOnAlpha)
    }

    /// The picture of a label line, in the label font. Each ROI keeps the
    /// pictures of its own labels, as it kept their textures.
    @objc(stringTextureForString:)
    @discardableResult
    func stringTexture(for str: String) -> AnnotationText {
        if stringTextureCache == nil {
            let cache = NSCache<NSArray, AnnotationText>()
            cache.countLimit = 50
            stringTextureCache = cache
        }
        let key: NSArray = [str, NSNumber(value: Double(view?.roiWindow?.backingScaleFactor ?? 0)), textureCacheToken]
        if let kept = stringTextureCache?.object(forKey: key) { return kept }

        // ROI layout reads the size before drawing, at the view's current scale.
        let preferences = PreferencesSource.process.preferences
        let size = CGFloat(preferences[ViewerPreferences.labelFONTSIZE])
        // A font saved on another Mac may no longer be installed.
        let font = preferences[ViewerPreferences.labelFONTNAME].flatMap { NSFont(name: $0, size: size) }
            ?? NSFont.userFixedPitchFont(ofSize: size) ?? NSFont.systemFont(ofSize: size)
        let kept = textPicture(str, font: font)
        stringTextureCache?.setObject(kept, forKey: key)
        return kept
    }

    @objc(maxStringWidth:max:)
    @discardableResult
    func maxStringWidth(_ str: String, max: Int) -> Int {
        if str.isEmpty { return max }
        let width = stringTexture(for: str).pixelWidth
        return width > max ? width : max
    }

    /// Writes a label line at (x, y), `line` lines down.
    @objc(glStr::::)
    public func writeLabelLine(_ str: String!, _ x: Float, _ y: Float, _ line: Float) {
        guard let str, !str.isEmpty else { return }
        let scale = view?.roiWindow?.backingScaleFactor ?? 0
        let lineOffset = Float(Double(line) * (Double(ROI.fontHeight) * Double(scale)))
        let xx = x, yy = y + lineOffset
        let sT = stringTexture(for: str)
        let xc = ROIBrushMask.int32(Double(xx) - 2 * Double(scale))
        let yc = ROIBrushMask.int32(Double(yy - Float(sT.pixelHeight)))

        // Over its box the text is opaque, in the ROI's colour lightened until
        // it reads over the box whatever is beneath.
        if let box = labelBoxColor() {
            ROI.overlayText(view, sT, Float(xc), Float(yc),
                            ROILabelContrast.textColor(for: NSColor(deviceRed: CGFloat(Double(color.red) / 65535.0), green: CGFloat(Double(color.green) / 65535.0),
                                                                    blue: CGFloat(Double(color.blue) / 65535.0), alpha: 1), overBox: box),
                            NSColor.black, false)
            return
        }
        // The picture is premultiplied, so the colour carries the opacity as
        // well as the alpha; premultiplied black is black, so the shadow needs
        // the alpha only.
        ROI.overlayText(view, sT, Float(xc), Float(yc),
                        NSColor(deviceRed: CGFloat(Double(_opacity * Float(color.red)) / 65535.0), green: CGFloat(Double(_opacity * Float(color.green)) / 65535.0),
                                blue: CGFloat(Double(_opacity * Float(color.blue)) / 65535.0), alpha: CGFloat(_opacity)),
                        NSColor(deviceRed: 0, green: 0, blue: 0, alpha: CGFloat(_opacity)), false)
    }

    /// The box behind this ROI's label, or nil when the labels have none.
    @discardableResult
    @objc func labelBoxColor() -> NSColor? {
        let boxOpacity = ROILabelContrast.backgroundOpacity
        if boxOpacity <= 0 { return nil }
        return ROILabelContrast.boxColor(selected: mode != ROI_sleep, opacity: boxOpacity)
    }

    // MARK: Layout

    /// The ROI's outline bounds in the view, which its label avoids.
    @discardableResult
    @objc public func textualDataContourRect() -> NSRect {
        guard let view else { return .zero }
        var vertices: [NSPoint] = []
        if _type == .tPlain {
            // The texture's bounds: no contour is extracted at every frame.
            for x in [mask.upLeftX, mask.downRightX] {
                for y in [mask.upLeftY, mask.downRightY] { vertices.append(NSPoint(x: CGFloat(x), y: CGFloat(y))) }
            }
        } else if _type == .tOval || _type == .tROI {
            let bounds = _type == .tOval
                ? NSRect(x: _rect.origin.x - _rect.size.width, y: _rect.origin.y - _rect.size.height, width: 2 * _rect.size.width, height: 2 * _rect.size.height)
                : _rect
            for x in [bounds.origin.x, bounds.origin.x + bounds.size.width] {
                for y in [bounds.origin.y, bounds.origin.y + bounds.size.height] { vertices.append(NSPoint(x: x, y: y)) }
            }
        } else {
            for case let point as MyPoint in _points { vertices.append(point.point) }
        }
        if vertices.isEmpty { return .zero }
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for vertex in vertices {
            let point = view.convertFromGL2View(vertex)
            if !point.x.isFinite || !point.y.isFinite { return .zero }
            minX = roiMin(minX, point.x)
            maxX = roiMax(maxX, point.x)
            minY = roiMin(minY, point.y)
            maxY = roiMax(maxY, point.y)
        }
        let padding = 3 * (view.roiWindow?.backingScaleFactor ?? 0)
        return NSRect(x: minX - padding, y: minY - padding, width: maxX - minX + 2 * padding, height: maxY - minY + 2 * padding)
    }

    /// The view's frame, from its centre.
    private var labelViewport: NSRect {
        var viewport = view?.drawingFrameRect ?? .zero
        viewport.origin = NSPoint(x: -viewport.size.width / 2, y: -viewport.size.height / 2)
        return viewport
    }

    private var labelPlacedByHand: Bool { offsetTextBox_x != 0 || offsetTextBox_y != 0 }

    /// Where the label goes: near `dRect`, where no other label of the frame
    /// is; recorded among them. `moved` tells whether it is not where it hangs.
    @objc(findAnEmptySpaceForMyRect::)
    @discardableResult
    func findAnEmptySpace(forMyRect dRect: NSRect, _ moved: UnsafeMutablePointer<ObjCBool>) -> NSRect {
        let rectArray = view?.rectArray
        let desired = NSRect(x: dRect.origin.x + 8, y: dRect.origin.y + 8, width: dRect.size.width, height: dRect.size.height)
        let placed = ROILabelPresentation.placeLabelRect(desired, inViewport: labelViewport, avoiding: (rectArray as? [NSValue]) ?? [],
                                                         roiBounds: textualDataContourRect(), manuallyPlaced: labelPlacedByHand)
        moved.pointee = ObjCBool(!ROI.equalRects(desired, placed) || labelPlacedByHand)
        rectArray?.add(NSValue(rect: placed))
        return placed
    }

    /// An angle that does not have its three points yet: it has no value to
    /// write, and no label. The ROI's own choice (`displayTextualData`) is
    /// left as it is, and holds again once the angle is complete.
    var isAngleIncomplete: Bool {
        _type == .tAngle && _points.count != 3
    }

    /// Whether the label is shown: not for a ROI whose label was switched off
    /// (`displayTextualData`), a hidden ROI, a calcium score or an angle
    /// without its three points, and, as the preferences say, only for a
    /// selected ROI or the one under the pointer; never for a polygon, pencil
    /// or brush being drawn.
    @objc public var isTextualDataDisplayed: Bool {
        if !_displayTextualData || isAngleIncomplete { return false }
        if _hidden { return false }
        // No text for a calcium score.
        if _displayCalciumScoring { return false }
        let s = ROI.settings
        var drawTextBox = false
        if !s.textIfSelected || mode == ROI_selected || mode == ROI_selectedModify || mode == ROI_drawing { drawTextBox = true }
        if s.textIfSelected && _mouseOverROI { drawTextBox = true }
        if mode == ROI_selectedModify || mode == ROI_drawing {
            if _type == .tOPolygon || _type == .tCPolygon || _type == .tPencil || _type == .tPlain { drawTextBox = false }
        }
        return drawTextBox
    }

    /// The lines the label shows, and its size: as many lines as there is room
    /// for, once the frame's fixed annotations have their rectangles.
    @discardableResult
    @objc func fitTextualDataToAvailableSpace() -> [String] {
        var drawingLines = renderedTextualLines()
        let viewportLines = drawingLines
        let lineCount = viewportLines.filter { !$0.isEmpty }.count
        let viewport = labelViewport
        let roiContourBounds = textualDataContourRect()
        let scale = Double(view?.roiWindow?.backingScaleFactor ?? 0)
        var budget = lineCount
        while budget >= 1 {
            drawingLines = ROILabelPresentation.fitLines(viewportLines, maximumLineCount: budget)
            var maxWidth = 0
            for text in drawingLines { maxWidth = maxStringWidth(text, max: maxWidth) }
            drawRect.size = NSSize(width: CGFloat(maxWidth + 8), height: CGFloat(Double(Float(budget) * ROI.fontHeight) * scale + 2))
            let candidate = NSRect(x: drawRect.origin.x + 8, y: drawRect.origin.y + 8, width: drawRect.size.width, height: drawRect.size.height)
            if ROILabelPresentation.hasUnoccupiedPlacement(forLabelRect: candidate, inViewport: viewport, avoiding: (view?.rectArray as? [NSValue]) ?? [],
                                                            roiBounds: roiContourBounds, manuallyPlaced: labelPlacedByHand) {
                break
            }
            budget -= 1
        }
        return drawingLines
    }

    /// Writes the label: its box and lines, with a curve from where it hangs
    /// when it was moved away.
    @objc public func drawTextualData() {
        if _hidden {
            drawRect = .zero
            return
        }
        let lines = [_textualBoxLine1, _textualBoxLine2, _textualBoxLine3, _textualBoxLine4, _textualBoxLine5, _textualBoxLine6]
        if lines.allSatisfy({ ($0?.length ?? 0) == 0 }) {
            drawRect = .zero
            return
        }
        if !_displayTextualData || isAngleIncomplete {
            drawRect = .zero
            return
        }
        guard let view else { return }
        let drawingLines = fitTextualDataToAvailableSpace()
        var movedFlag: ObjCBool = false
        drawRect = findAnEmptySpace(forMyRect: drawRect, &movedFlag)
        var moved = movedFlag.boolValue
        if _type == .tDynAngle || _type == .tTAGT || _type == .tAxis || _type == .tCPolygon || _type == .tOPolygon || _type == .tPencil { moved = true }

        let scale = view.roiWindow?.backingScaleFactor ?? 0
        let frame = view.drawingFrameRect
        if moved && !view.suppressLabels && self.isTextualDataDisplayed {
            // The curve from where the label hangs.
            var anchor = originAnchor
            if _type == .tPlain {
                anchor = view.convertFromGL2View(_textNameOnly ? textureLabelPoint()
                    : NSPoint(x: CGFloat(mask.downRightX - mask.width / 2), y: CGFloat(mask.downRightY - mask.height / 2)))
            }
            guard ROICanvas.current != nil else { return }
            ROIGL.loadIdentity()
            ROIGL.scalef(Float(2.0 / Double(frame.size.width)), Float(-2.0 / Double(frame.size.height)), 1)

            let endpoint = NSPoint(x: roiMin(roiMax(anchor.x, drawRect.origin.x), drawRect.origin.x + drawRect.size.width),
                                   y: roiMin(roiMax(anchor.y, drawRect.origin.y), drawRect.origin.y + drawRect.size.height))
            let control: [Float] = [Float(endpoint.x), Float(endpoint.y), 0,
                                    Float((endpoint.x + anchor.x) / 2), Float((endpoint.y + anchor.y) / 2), 0,
                                    Float(anchor.x), Float(anchor.y), 0]
            ROIGL.lineWidth(Float(3.0 * Double(scale)))
            if mode == ROI_sleep { ROIGL.color4f(0, 0, 0, 0) } else { ROIGL.color4f(0.3, 0, 0, 0) }
            ROIGL.map1f(control, order: 3)
            ROIGL.enable(ROIGL.map1Vertex3)
            ROIGL.begin(ROIGL.lineStrip)
            for i in 0...30 { ROIGL.evalCoord1f(Float(Double(Float(i)) / 30.0)) }
            ROIGL.end()
            ROIGL.disable(ROIGL.map1Vertex3)

            ROIGL.lineWidth(Float(1.0 * Double(scale)))
            ROIGL.color4f(1.0, 1.0, 1.0, 0.5)
            ROIGL.map1f(control, order: 3)
            ROIGL.enable(ROIGL.map1Vertex3)
            ROIGL.begin(ROIGL.lineStrip)
            for i in 0...30 { ROIGL.evalCoord1f(Float(Double(Float(i)) / 30.0)) }
            ROIGL.end()
            ROIGL.disable(ROIGL.map1Vertex3)
            view.applyImageTransformation()
        }

        if self.isTextualDataDisplayed {
            if _type != .tText {
                guard let canvas = ROICanvas.current else { return }
                ROIGL.loadIdentity()
                ROIGL.enable(ROIGL.blend)
                ROIGL.blendFunc(ROIGL.one, ROIGL.oneMinusSrcAlpha)
                let sf = Float(scale)
                ROIGL.scalef(Float(2.0 / Double(frame.size.width)), Float(-2.0 / Double(frame.size.height)), 1)

                // The box is added to what is beneath it through (ONE,
                // ONE_MINUS_SRC_ALPHA), premultiplied. It goes with the
                // label's text, above the graphics. Switched off, a selected
                // label's box is the colour with no alpha it always was.
                let a = canvas.devicePoint(x: drawRect.origin.x, y: drawRect.origin.y - 1)
                let b = canvas.devicePoint(x: drawRect.origin.x + drawRect.size.width, y: drawRect.origin.y + drawRect.size.height)
                let boxRect = NSRect(x: roiMin(a.x, b.x), y: roiMin(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                if let box = labelBoxColor() {
                    ROI.textLayer(of: view).addFill(red: box.redComponent * box.alphaComponent, green: box.greenComponent * box.alphaComponent,
                                                    blue: box.blueComponent * box.alphaComponent, alpha: box.alphaComponent, rect: boxRect)
                } else if mode != ROI_sleep {
                    ROI.textLayer(of: view).addFill(red: 0.3, green: 0, blue: 0, alpha: 0, rect: boxRect)
                }

                let tPt = NSPoint(x: Double(drawRect.origin.x) + Double(4 * sf), y: Double(drawRect.origin.y) + Double((2 * sf).addingProduct(ROI.fontHeight, sf)))
                var line: Int = 0
                for text in drawingLines {
                    writeLabelLine(text, Float(tPt.x), Float(tPt.y), Float(line))
                    if !text.isEmpty { line += 1 }
                }
                ROIGL.disable(ROIGL.blend)
                view.applyImageTransformation()
            }
        } else {
            drawRect = .zero
        }
    }

    // MARK: Lines

    /// The lines as the label shows them: wrapped to the view's width, and as
    /// many as its height holds. The lines themselves and the exports stay complete.
    @discardableResult
    @objc func renderedTextualLines() -> [String] {
        let preferences = PreferencesSource.process.preferences
        let size = CGFloat(preferences[ViewerPreferences.labelFONTSIZE])
        let font = preferences[ViewerPreferences.labelFONTNAME].flatMap { NSFont(name: $0, size: size) }
            ?? NSFont.userFixedPitchFont(ofSize: size) ?? NSFont.systemFont(ofSize: size)
        let scale = view?.roiWindow?.backingScaleFactor ?? 0
        let linesWithScale = measurementLabelLines()
        if scale <= 0 { return linesWithScale }
        let frame = view?.drawingFrameRect ?? .zero
        // A picture carries 8 points of padding across, and the box an inset.
        let width = frame.size.width / scale - 20
        let wrapped = ROILabelPresentation.wrapLines(linesWithScale, font: font, maximumWidth: width)
        // The height in backing pixels, the border included, as prepareTextualData counts it.
        let height = frame.size.height
        if ROI.fontHeight <= 0 || !height.isFinite { return wrapped }
        let lines = Swift.max(0, Int(((height - 2) / (CGFloat(ROI.fontHeight) * scale)).rounded(.down)))
        return ROILabelPresentation.fitLines(wrapped, maximumLineCount: lines)
    }

    /// A segment of a textual box line: see ROILabelPresentation.text(ofSegments:hiding:).
    static func labelSegment(_ kind: String, _ text: String?) -> [String] {
        [kind, text ?? ""]
    }

    /// Writes the complete line, and keeps its segments for
    /// displayedTextualLines(), which leaves out the statistics whose check is
    /// off in the Viewers pane.
    @objc(setTextualBoxLine:segments:)
    func setTextualBoxLine(_ line: Int32, segments: [[String]]) {
        let text = ROILabelPresentation.text(ofSegments: segments, hiding: []) as NSString
        switch line {
        case 2: _textualBoxLine2 = text
        case 3: _textualBoxLine3 = text
        case 4: _textualBoxLine4 = text
        case 5: _textualBoxLine5 = text
        case 6: _textualBoxLine6 = text
        default: return
        }
        let all = NSMutableDictionary(dictionary: textualBoxSegments ?? [:])
        all[NSNumber(value: line)] = segments
        textualBoxSegments = all.copy() as? NSDictionary
    }

    @objc(setTextualBoxLine:area:width:height:)
    func setTextualBoxLine(_ line: Int32, area: String, width: String, height: String) {
        setTextualBoxLine(line, segments: [ROI.labelSegment("Area", area),
                                           ROI.labelSegment("WH", String(format: NSLocalizedString("(W: %@ H: %@)", comment: "W = Width, H = Height"), width, height))])
    }

    /// The mean, standard deviation, sum and median line, then the minimum
    /// and maximum line, of the image or, with `fused`, of the fused image.
    @objc(setStatisticsLines:mean:sdev:sum:median:min:max:skewness:kurtosis:unit:fused:)
    func setStatisticsLines(_ line: Int32, mean: Float, sdev: Float, sum: Float, median: Double, min: Float, max: Float,
                            skewness: Float, kurtosis: Float, unit: String, fused: Bool) {
        var values: [[String]] = [], range: [[String]] = []
        if fused {
            let prefix = ROI.labelSegment(ROILabelPresentation.prefixKind, NSLocalizedString("Fused Image", comment: "Names the ROI label lines of the fused image's statistics"))
            values.append(prefix)
            range.append(prefix)
        }
        if let result = fused ? fusedQuantitativeResult : quantitativeResult {
            let coverage = "\(result.count)/\(result.requested)"
            if result.count == 0 {
                values.append(ROI.labelSegment("Count", Self.unavailable(result) + " · " + coverage))
            } else {
                let suffix = result.unit.isEmpty ? "" : " " + result.unit
                // Preserve the precision of the source even when the usual
                // fixed three decimal places would round a nonzero mean to zero.
                func number(_ format: String, _ value: Double) -> String {
                    let precise = format.replacingOccurrences(of: "%0.3f", with: "%.17g")
                        .replacingOccurrences(of: "%0.0f", with: "%.17g")
                    return String(format: precise, value, suffix)
                }
                values.append(ROI.labelSegment("Count", [result.quantity, coverage].filter { !$0.isEmpty }.joined(separator: " · ")))
                values.append(ROI.labelSegment("Mean", number(NSLocalizedString("Mean: %0.3f%@", comment: ""), result.mean)))
                values.append(ROI.labelSegment("SDev", number(NSLocalizedString("SDev: %0.3f%@", comment: ""), result.deviation)))
                values.append(ROI.labelSegment("Sum", number(NSLocalizedString("Sum: %0.0f%@", comment: ""), result.total)))
                values.append(ROI.labelSegment("Median", String(format: NSLocalizedString("Median: %@%@", comment: ""), result.text(result.median), suffix)))
                func sample(_ format: String, _ value: Double) -> String {
                    String(format: format.replacingOccurrences(of: "%0.3f", with: "%@"), result.text(value), suffix)
                }
                range.append(ROI.labelSegment("Min", sample(NSLocalizedString("Min: %0.3f%@", comment: ""), result.minimum)))
                range.append(ROI.labelSegment("Max", sample(NSLocalizedString("Max: %0.3f%@", comment: ""), result.maximum)))
                if result.skewness != 0 || result.kurtosis != 0 {
                    range.append(ROI.labelSegment("Shape", String(format: NSLocalizedString("Skewness: %0.3f Kurtosis: %0.3f", comment: ""),
                                                                   result.skewness, result.kurtosis)))
                }
            }
            setTextualBoxLine(line, segments: values)
            setTextualBoxLine(line + 1, segments: range)
            return
        }
        // A map of small values, as an ADC in mm²/s, would read 0.001 everywhere.
        let decimals = MeasuredValueFormat.decimals(minimum: Double(min), maximum: Double(max))
        func text(_ format: String, _ value: Float) -> String {
            String(format: MeasuredValueFormat.format(format, decimals: decimals), Double(value), unit)
        }
        let medianText = median.isFinite ? String(format: MeasuredValueFormat.format("%0.3f", decimals: decimals), median) : NSLocalizedString("N/A", comment: "")
        values.append(ROI.labelSegment("Mean", text(NSLocalizedString("Mean: %0.3f%@", comment: "ROI label statistic"), mean)))
        values.append(ROI.labelSegment("SDev", text(NSLocalizedString("SDev: %0.3f%@", comment: "ROI label statistic"), sdev)))
        values.append(ROI.labelSegment("Sum", text(NSLocalizedString("Sum: %0.0f%@", comment: "ROI label statistic"), sum)))
        values.append(ROI.labelSegment("Median", String(format: NSLocalizedString("Median: %@%@", comment: "ROI label statistic"), medianText, unit)))
        range.append(ROI.labelSegment("Min", text(NSLocalizedString("Min: %0.3f%@", comment: "ROI label statistic"), min)))
        range.append(ROI.labelSegment("Max", text(NSLocalizedString("Max: %0.3f%@", comment: "ROI label statistic"), max)))
        if skewness != 0 || kurtosis != 0 {
            range.append(ROI.labelSegment("Shape", String(format: NSLocalizedString("Skewness: %0.3f Kurtosis: %0.3f", comment: ""), Double(skewness), Double(kurtosis))))
        }
        setTextualBoxLine(line, segments: values)
        setTextualBoxLine(line + 1, segments: range)
    }

    /// The lines without the statistics whose check is off. A line keeps its
    /// complete text when it was written otherwise since its segments were.
    @discardableResult
    func linesWithoutHiddenStatistics(_ lines: [String]) -> [String] {
        let hidden = ROILabelPresentation.hiddenStatistics()
        guard let segmentsByLine = textualBoxSegments, !hidden.isEmpty, segmentsByLine.count > 0 else { return lines }
        var result = lines
        for case let (line as NSNumber, segments as [[String]]) in segmentsByLine {
            let index = line.intValue - 1
            if index < 0 || index >= result.count { continue }
            if !(result[index] as NSString).isEqual(to: ROILabelPresentation.text(ofSegments: segments, hiding: [])) { continue }
            result[index] = ROILabelPresentation.text(ofSegments: segments, hiding: hidden)
        }
        return result
    }

    /// The lines the label shows: the primary measurement only, when the
    /// preferences ask for it; the complete lines otherwise.
    @discardableResult
    @objc func displayedTextualLines() -> [String] {
        let full = [_textualBoxLine1, _textualBoxLine2, _textualBoxLine3, _textualBoxLine4, _textualBoxLine5, _textualBoxLine6]
            .map { ($0 ?? "") as String }
        if ROI.settings.textNameOnly || _textNameOnly { return full }
        if !PreferencesSource.process.preferences[ViewerPreferences.roiPrimaryMeasurementOnly] { return linesWithoutHiddenStatistics(full) }

        let primary: NSString?
        switch _type {
        case .tOPolygon:
            primary = _textualBoxLine5
        case .tMesure, .tAngle, .tOval, .tROI, .tCPolygon, .tPencil, .tPlain:
            primary = _textualBoxLine2
        case .tDynAngle:
            // The angles, without the lengths of the lines.
            return linesWithoutHiddenStatistics(Array(full.prefix(3)))
        default:
            return linesWithoutHiddenStatistics(full)
        }
        if let compact = ROILabelPresentation.compactMeasurement(primary as String?, primaryAngle: _type == .tAngle) {
            return [compact]
        }
        return linesWithoutHiddenStatistics(full)
    }

    /// The label's size, and where it hangs: at `tPt`, offset by hand, or at
    /// the lowest point of a polygon.
    @objc(prepareTextualData:)
    func prepareTextualData(_ point: NSPoint) {
        let view = self.view
        func toView(_ p: NSPoint) -> NSPoint { view?.convertFromGL2View(p) ?? .zero }
        var ctPt = point
        var tPt = toView(ctPt)
        originAnchor = tPt
        ctPt.x += CGFloat(offsetTextBox_x)
        ctPt.y += CGFloat(offsetTextBox_y)
        tPt = toView(ctPt)
        drawRect.origin = tPt

        var line = 0, maxWidth = 0
        for text in renderedTextualLines() {
            maxWidth = maxStringWidth(text, max: maxWidth)
            if !text.isEmpty { line += 1 }
        }
        let scale = Double(view?.roiWindow?.backingScaleFactor ?? 0)
        drawRect.size.height = CGFloat(Double(Float(line) * ROI.fontHeight) * scale + 2)
        drawRect.size.width = CGFloat(maxWidth + 8)

        if _type == .tDynAngle || _type == .tAxis || _type == .tTAGT || _type == .tCPolygon || _type == .tOPolygon || _type == .tPencil {
            if _points.count > 0 {
                var ymin = myPoint(0).y
                tPt = NSPoint(x: CGFloat(myPoint(0).x), y: CGFloat(myPoint(0).y))
                for i in 0..<_points.count where myPoint(i).y > ymin {
                    ymin = myPoint(i).y
                    tPt = NSPoint(x: CGFloat(myPoint(i).x), y: CGFloat(myPoint(i).y))
                }
                ctPt = tPt
                originAnchor = toView(ctPt)
                tPt = ctPt
                tPt.x += CGFloat(offsetTextBox_x)
                tPt.y += CGFloat(offsetTextBox_y)
                drawRect.origin = toView(tPt)
            }
        }
    }

    // MARK: What each kind of ROI says

    /// Resolve on demand. Moving a ruler between two panels changes its
    /// calibration even though the image and the ruler are still the same.
    private var measurementScale: (source: ImageScaleSource, index: Int?)? {
        if self is HorosVolumeLengthROI { return (.patient, nil) }
        let code = Int(_type.rawValue)
        guard ROICSVExport.hasScale(typeCode: code) else { return nil }
        let source = pix?.measurementScaleSource ?? .unknown
        if hasUltrasoundRegions {
            let regions = ultrasoundRegions
            let region: USRegion?
            if _type == .tMesure, _points.count >= 2 {
                region = ultrasoundRegion(holding: myPoint(0).point, myPoint(1).point, in: regions)
            } else if let (a,b) = ultrasoundAreaCorners {
                region = ultrasound2DRegion(holding: a, b)
            } else { region = nil }
            return ultrasoundScale(in: region)
        }
        guard ImageScaleSource.usable(_pixelSpacingX, _pixelSpacingY), source != .pixels,
              source != .ultrasound else { return (.pixels, nil) }
        // An imported ROI may carry its own spacing. Do not attribute that
        // scale to the detector or ruler of a different image.
        if let pix, source != .unknown,
           Float(_pixelSpacingX) != Float(pix.pixelSpacingX) || Float(_pixelSpacingY) != Float(pix.pixelSpacingY) {
            return (.unknown, nil)
        }
        return (source, nil)
    }

    /// The scale of what is measured in `region` of an ultrasound image: pixels in none.
    private func ultrasoundScale(in region: USRegion?) -> (source: ImageScaleSource, index: Int?) {
        guard let region, region.pixelSpacing != nil,
              let index = ultrasoundRegions.firstIndex(where: { $0 === region }) else { return (.pixels, nil) }
        return (pix?.measurementScaleSource == .manual ? .manual : .ultrasound, index + 1)
    }

    var hasPhysicalScale: Bool {
        if let scale = measurementScale { return scale.source != .pixels }
        return ImageScaleSource.usable(_pixelSpacingX, _pixelSpacingY)
    }

    /// Language-independent provenance for CSV consumers.
    @objc var measurementScaleCode: String {
        guard let scale = measurementScale else { return "" }
        return scale.source.rawValue + (scale.index.map { (scale.source == .manual ? " US " : " ") + String($0) } ?? "")
    }

    @objc var measurementScaleLabel: String {
        measurementScale.map(Self.label(ofScale:)) ?? ""
    }

    private static func label(ofScale scale: (source: ImageScaleSource, index: Int?)) -> String {
        switch scale.source {
        case .pixels: return "px"
        case .unknown: return NSLocalizedString("Scale ?", comment: "Physical units, unknown calibration source")
        case .detector: return NSLocalizedString("Detector", comment: "ROI measured on the detector")
        case .magnification: return NSLocalizedString("Mag. corrected", comment: "Magnification corrected by the viewer")
        case .adjusted: return NSLocalizedString("DICOM adjusted", comment: "Pixel spacing differs from detector spacing")
        case .calibrated: return NSLocalizedString("DICOM calibrated", comment: "DICOM states a calibration method")
        case .manual:
            return NSLocalizedString("Manual", comment: "Measurement calibrated by hand")
                + (scale.index.map { " · US \($0)" } ?? "")
        case .ultrasound: return "US \(scale.index ?? 0)"
        case .patient: return "3D"
        }
    }

    /// Keep the original textualBoxLine values for plugins. Add the source
    /// after applying the visibility preferences but before layout and wrapping.
    @objc func measurementLabelLines() -> [String] {
        var lines = displayedTextualLines()
        guard !ROI.settings.textNameOnly, !_textNameOnly, !_displayCalciumScoring,
              _type != .tPlain || structureLink == nil,
              [.tMesure, .tROI, .tOval, .tPlain, .tCPolygon, .tPencil, .tOPolygon, .tDynAngle].contains(_type),
              !(self is HorosVolumeLengthROI) else { return lines }
        func tell(_ scale: String, in i: Int) {
            guard lines.indices.contains(i), !lines[i].isEmpty, !scale.isEmpty, scale != "px" else { return }
            lines[i] += " · " + scale
        }
        if _type == .tDynAngle {
            // An angle needs no scale. Each line has the one of where it lies:
            // on an ultrasound image, of a region of its own.
            for (i, start) in [(3, 0), (4, 2)] where _points.count > start + 1 {
                tell(hasUltrasoundRegions
                     ? Self.label(ofScale: ultrasoundScale(in: ultrasoundRegion(holding: myPoint(start).point, myPoint(start + 1).point, in: ultrasoundRegions)))
                     : measurementScaleLabel, in: i)
            }
        } else {
            tell(measurementScaleLabel, in: lines.count == 1 ? 0 : (_type == .tOPolygon ? 4 : 1))
        }
        return lines
    }

    /// The first line: the name, unless the ROI is unnamed.
    var labelName: NSString? {
        guard let name = _name else { return nil }
        if name.isEqual(to: "Unnamed") || name.isEqual(to: NSLocalizedString("Unnamed", comment: "")) { return nil }
        return name
    }

    /// " HU ", " SUV ": the unit of an image's values in the label. An image
    /// with no known unit, a calculated one that has none, or no image, gives
    /// none: the value stands alone. So does that of a colour picture, which a
    /// plane is in volume rendering, whatever the unit of its series.
    static func pixelUnit(of pix: DCMPix?) -> String {
        if pix?.isRGB == true { return PixelValueUnit.labelSuffix(rescaleType: nil, suvConverted: false) }
        return PixelValueUnit.labelSuffix(rescaleType: pix?.rescaleType, suvConverted: pix?.suvConverted == true,
                                   calculated: pix?.calculatedUnit, suv: NSLocalizedString("SUV", comment: "SUV = Standard Uptake Value"))
    }

    /// Whether the ROI's image has ultrasound regions: not without an image.
    var hasUltrasoundRegions: Bool { (self.pix as DCMPix?)?.hasUSRegions() ?? false }

    /// The ultrasound regions of the ROI's image, read by message as the
    /// Objective-C ROI read them, whatever the class of the objects that answer.
    var ultrasoundRegions: [USRegion] {
        guard let regions = (self.pix as DCMPix?)?.usRegions else { return [] }
        return regions.map { unsafeBitCast($0 as AnyObject, to: USRegion.self) }
    }

    /// The first 2D region of the ROI's ultrasound image that holds the
    /// rectangle from `a` to `b`; an area in it is in the region's units.
    func ultrasound2DRegion(holding a: NSPoint, _ b: NSPoint) -> USRegion? {
        guard hasUltrasoundRegions else { return nil }
        let ax = ROIBrushMask.int32(Double(a.x)), ay = ROIBrushMask.int32(Double(a.y))
        let bx = ROIBrushMask.int32(Double(b.x)), by = ROIBrushMask.int32(Double(b.y))
        return ultrasoundRegions.first { $0.regionSpatialFormat == 1 && $0.holds(x: ax, y: ay) && $0.holds(x: bx, y: by) }
    }

    /// Whether the rectangle from `a` to `b` lies in a 2D region, and the
    /// image's pixel spacing, to give back with `leaveUltrasoundRegion`: until
    /// then the ROI measures with the region's own spacing when the region is
    /// in centimetres. Each 2D region of an ultrasound image has a scale of
    /// its own, and the image's is that of one of them only.
    func enterUltrasoundRegion(holding a: NSPoint, _ b: NSPoint) -> (inside: Bool, image: (x: Double, y: Double)) {
        let image = (x: _pixelSpacingX, y: _pixelSpacingY)
        if let own = ultrasound2DRegion(holding: a, b)?.pixelSpacing {
            _pixelSpacingX = own.x
            _pixelSpacingY = own.y
            return (true, image)
        }
        if hasUltrasoundRegions || !hasPhysicalScale {
            _pixelSpacingX = 0
            _pixelSpacingY = 0
        }
        return (false, image)
    }

    func leaveUltrasoundRegion(_ image: (x: Double, y: Double)) {
        _pixelSpacingX = image.x
        _pixelSpacingY = image.y
    }

    /// The corners of what the ROI covers, by its kind, for the region its
    /// area is measured in; nil for a kind that has no area.
    var ultrasoundAreaCorners: (NSPoint, NSPoint)? {
        switch _type {
        case .tROI:
            return (_rect.origin, NSPoint(x: _rect.origin.x + _rect.size.width, y: _rect.origin.y + _rect.size.height))
        case .tOval:
            return (NSPoint(x: _rect.origin.x - _rect.size.width, y: _rect.origin.y - _rect.size.height),
                    NSPoint(x: _rect.origin.x + _rect.size.width, y: _rect.origin.y + _rect.size.height))
        case .tPlain:
            return (NSPoint(x: CGFloat(mask.upLeftX), y: CGFloat(mask.upLeftY)), NSPoint(x: CGFloat(mask.downRightX), y: CGFloat(mask.downRightY)))
        case .tOPolygon, .tCPolygon, .tPencil:
            // The smoothed contour can extend beyond every control point.
            // Classify the outline used for area and perimeter measurements.
            guard let outline = splinePoints(), outline.count > 0 else { return nil }
            return ultrasoundBounds(of: outline)
        case .tDynAngle, .tAxis:
            return _points.count > 0 ? ultrasoundBounds(of: _points) : nil
        default:
            return nil
        }
    }

    /// Whether the area is in mm2, from the pixel spacing or a 2D ultrasound region.
    func areaIsCalibrated(insideUltrasoundRegion inside: Bool) -> Bool {
        inside || (_pixelSpacingX != 0 && _pixelSpacingY != 0 && !hasUltrasoundRegions)
    }

    /// The area line, in µm2, mm2 or cm2 by size, of `area` square pixels.
    func areaText(_ area: Float) -> String {
        let a = Double(area) * _pixelSpacingX * _pixelSpacingY
        if a < 1.0 {
            return String(format: NSLocalizedString("Area: %0.1f %cm\u{00B2}", comment: ""), a * 1000000.0, Int32(0xB5))
        } else if a / 100.0 < 1.0 {
            return String(format: NSLocalizedString("Area: %0.3f mm\u{00B2}", comment: ""), a)
        }
        return String(format: NSLocalizedString("Area: %0.3f cm\u{00B2}", comment: ""), a / 100.0)
    }

    /// The fused image's statistics, for a ROI drawn on the view's blended image.
    func fusedStatistics(_ blendedROI: ROI, _ blendedPix: DCMPix) {
        blendedPix.computeROI(blendedROI, &Brmean, &Brtotal, &Brdev, &Brmin, &Brmax, &Brskewness, &Brkurtosis)
        fusedQuantitativeResult = blendedROI.quantitativeResult
        Brmedian = blendedROI.median
    }

    private static func unavailable(_ result: QuantitativeStatistics) -> String {
        result.ambiguous ? NSLocalizedString("Ambiguous", comment: "") : NSLocalizedString("Not available", comment: "")
    }

    private static func pointMeasurement(_ result: QuantitativeStatistics) -> String {
        guard result.count > 0 else { return unavailable(result) }
        return [result.quantity, result.text(result.mean), result.unit].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The fused image's statistics of the outline the image is measured in:
    /// the ROI's points, carried over to the blended view, and smoothed as
    /// the ROI is, not as the preference says. An oval's points are its
    /// outline already.
    func fusedPolygonStatistics(_ view: ROIDrawingView, _ blendingView: ROIDrawingView, _ blendedPix: DCMPix) {
        let blendedROI: ROI = ROI(type: _type == .tOPolygon ? .tOPolygon : .tCPolygon, Float(blendedPix.pixelSpacingX), Float(blendedPix.pixelSpacingY),
                                  DCMPix.originCorrected(accordingToOrientation: blendedPix))
        blendedROI.isUnlistedCopy = true
        blendedROI.isSpline = _type != .tOval && isSpline
        let pts = NSMutableArray(array: self.points.map { $0 as! [Any] } ?? [], copyItems: true)
        for case let p as MyPoint in pts { p.point = view.convertFromGL2GL(p.point, toView: blendingView) }
        blendedROI.points = pts
        fusedStatistics(blendedROI, blendedPix)
    }

    func labelLayer() {
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        prepareTextualData(tPt)
    }

    /// A line of a calcium score, with a dash for a value that the slice has no thickness to give.
    private func calciumLine(_ format: String, _ value: Float) -> NSString {
        guard calciumSliceThickness != nil else { return format.replacingOccurrences(of: "%0.1f", with: "—") as NSString }
        return String(format: format, Double(value)) as NSString
    }

    /// Where the image fused over `view` is drawn, as the origin a brush goes
    /// by: its own, or another when the user has moved that series by hand. The
    /// other ROIs are carried over by the two views, and measure what is drawn.
    private func shownOrigin(of blendedPix: DCMPix, in blendingView: ROIDrawingView, over view: ROIDrawingView) -> NSPoint {
        let own = DCMPix.originCorrected(accordingToOrientation: blendedPix)
        let spacing = CGSize(width: _pixelSpacingX, height: _pixelSpacingY)
        let newSpacing = CGSize(width: blendedPix.pixelSpacingX, height: blendedPix.pixelSpacingY)
        guard spacing.width > 0, spacing.height > 0, newSpacing.width > 0, newSpacing.height > 0 else { return own }
        let shown = ROIPlanarGeometry.origin(ofImageShowing: view.convertFromGL2GL(.zero, toView: blendingView), atTheCornerOf: _imageOrigin,
                                             spacing: spacing, newSpacing: newSpacing,
                                             centres: _pix?.originIsFirstPixelCentre ?? viewImage?.originIsFirstPixelCentre ?? true)
        // The conversions of the views round: less than a tenth of a pixel is no shift.
        return abs(shown.x - own.x) < newSpacing.width / 10 && abs(shown.y - own.y) < newSpacing.height / 10 ? own : shown
    }

    func labelBrush() {
        let tPt = _textNameOnly ? textureLabelPoint() : lowerRightPoint()
        _textualBoxLine1 = labelName
        if _textNameOnly {
            // The name alone: no statistics, so nothing is computed.
            _textualBoxLine2 = nil; _textualBoxLine3 = nil; _textualBoxLine4 = nil; _textualBoxLine5 = nil; _textualBoxLine6 = nil
        } else if structureLink != nil && !_displayCalciumScoring {
            if !ROI.settings.textNameOnly, let measurements = structureMeasurements {
                _textualBoxLine2 = measurements.volumeText as NSString?
                if let dimensions = measurements.dimensionsText {
                    _textualBoxLine3 = (dimensions + " mm") as NSString
                }
            }
        } else if !ROI.settings.textNameOnly {
            if rtotal == -1 { computeStatistics(of: viewImage) }
            let area = plainArea()
            if !_displayCalciumScoring {
                let (inside, imageSpacing) = enterUltrasoundRegion(holding: NSPoint(x: CGFloat(mask.upLeftX), y: CGFloat(mask.upLeftY)),
                                                                   NSPoint(x: CGFloat(mask.downRightX), y: CGFloat(mask.downRightY)))
                defer { leaveUltrasoundRegion(imageSpacing) }
                if areaIsCalibrated(insideUltrasoundRegion: inside) {
                    setTextualBoxLine(2, segments: [ROI.labelSegment("Area", areaText(area))])
                } else {
                    setTextualBoxLine(2, segments: [ROI.labelSegment("Area", String(format: NSLocalizedString("Area: %0.3f px²", comment: ""), Double(area)))])
                }
                setStatisticsLines(3, mean: rmean, sdev: rdev, sum: rtotal, median: self.median, min: rmin, max: rmax, skewness: rskewness, kurtosis: rkurtosis,
                                   unit: ROI.pixelUnit(of: self.pix), fused: false)
            } else {
                _textualBoxLine2 = calciumLine(NSLocalizedString("Calcium Score: %0.1f", comment: ""), calciumScore())
                _textualBoxLine3 = calciumLine(NSLocalizedString("Calcium Volume: %0.1f", comment: ""), calciumVolume())
                _textualBoxLine4 = calciumLine(NSLocalizedString("Calcium Mass: %0.1f", comment: ""), calciumMass())
            }
            if let view, let blendingView = view.fusedViewShown, let blendedPix = blendingView.curDCM {
                if let blendedROI = copyROI(with: nil) {
                    blendedROI.isUnlistedCopy = true
                    let origin = shownOrigin(of: blendedPix, in: blendingView, over: view)
                    blendedROI.pix = blendedPix
                    blendedROI.setOriginAndSpacing(Float(blendedPix.pixelSpacingX), Float(blendedPix.pixelSpacingY), origin)
                    fusedStatistics(blendedROI, blendedPix)
                }
                setStatisticsLines(5, mean: Brmean, sdev: Brdev, sum: Brtotal, median: Brmedian, min: Brmin, max: Brmax, skewness: Brskewness,
                                   kurtosis: Brkurtosis, unit: ROI.pixelUnit(of: blendedPix), fused: true)
            }
        }
        prepareTextualData(tPt)
    }

    func labelPoint() {
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        if !ROI.settings.textNameOnly && !_textNameOnly {
            if rtotal == -1 { computeStatistics(of: viewImage) }
            if let view, let blendingView = view.fusedViewShown, let blendedPix = blendingView.curDCM {
                let blendedROI: ROI = ROI(type: _type, Float(blendedPix.pixelSpacingX), Float(blendedPix.pixelSpacingY),
                                          DCMPix.originCorrected(accordingToOrientation: blendedPix))
                blendedROI.isUnlistedCopy = true
                var blendedRect = self.rect
                blendedRect.origin = view.convertFromGL2GL(blendedRect.origin, toView: blendingView)
                blendedROI.rect = blendedRect
                // The point's own skewness and kurtosis receive the fused image's, as they always did.
                blendedPix.computeROI(blendedROI, &Brmean, &Brtotal, &Brdev, &Brmin, &Brmax, &rskewness, &rkurtosis)
                fusedQuantitativeResult = blendedROI.quantitativeResult
                Brmedian = blendedROI.median
            }

            if let quantitativeResult {
                _textualBoxLine2 = Self.pointMeasurement(quantitativeResult) as NSString
            } else {
                _textualBoxLine2 = String(format: MeasuredValueFormat.format(NSLocalizedString("Value: %0.3f%@", comment: ""), decimals: viewImage?.valueDecimals), Double(rmean), ROI.pixelUnit(of: self.pix)) as NSString
            }
            // Those of a fused series that is not drawn here would be of another slice.
            let blendedPix = view?.fusedViewShown?.curDCM
            if blendedPix == nil {
                fusedQuantitativeResult = nil
            } else if let fusedQuantitativeResult {
                _textualBoxLine3 = (NSLocalizedString("Fused Image", comment: "") + " · " + Self.pointMeasurement(fusedQuantitativeResult)) as NSString
            } else if Brtotal != -1 {
                _textualBoxLine3 = String(format: MeasuredValueFormat.format(NSLocalizedString("Fused Image Value: %0.3f%@", comment: ""), decimals: blendedPix?.valueDecimals), Double(Brmean), ROI.pixelUnit(of: blendedPix)) as NSString
            }

            // The first M-mode or spectral region containing the point gives it its units.
            let regions = hasUltrasoundRegions ? ultrasoundRegions : []
            let x = Double(_rect.origin.x), y = Double(_rect.origin.y)
            if let region = regions.first(where: {
                ($0.regionSpatialFormat == 2 || $0.regionSpatialFormat == 3)
                    && $0.holds(x: ROIBrushMask.int32(x), y: ROIBrushMask.int32(y))
            }) {
                // (0018,6024) and (0018,6026) are independent: each axis answers for itself.
                let unitsXCode = region.physicalUnitsXDirection, unitsYCode = region.physicalUnitsYDirection
                let unitsX = ROIUltrasoundUnits.name(of: unitsXCode), unitsY = ROIUltrasoundUnits.name(of: unitsYCode)
                let text: String
                switch region.physicalPosition(x: x, y: y) {
                case let (nil, valueY?):
                    text = String(format: NSLocalizedString("2D Pos: X:n/a %@ Y:%0.3f %@", comment: ""), unitsX, valueY, unitsY)
                case let (valueX?, nil):
                    text = String(format: NSLocalizedString("2D Pos: X:%0.3f %@ Y:n/a %@", comment: ""), valueX, unitsX, unitsY)
                case (nil, nil):
                    text = String(format: NSLocalizedString("2D Pos: X:n/a %@ Y:n/a %@", comment: ""), unitsX, unitsY)
                case let (valueX?, valueY?):
                    text = String(format: NSLocalizedString("2D Pos: X:%0.3f %@ Y:%0.3f %@", comment: ""), valueX, unitsX, valueY, unitsY)
                }
                _textualBoxLine4 = text as NSString
            } else {
                _textualBoxLine4 = String(format: NSLocalizedString("2D Pos: X:%0.3f px Y:%0.3f px", comment: ""), x, y) as NSString
            }

            var location: [Float] = [0, 0, 0]
            if let image = viewImage {
                image.convertX(Float(_rect.origin.x), pixY: Float(_rect.origin.y), toDICOMCoords: &location,
                               pixelCenter: image.originIsFirstPixelCentre)
            }
            _textualBoxLine5 = String(format: NSLocalizedString("3D Pos: X:%0.3f mm Y:%0.3f mm Z:%0.3f mm", comment: ""),
                                      Double(location[0]), Double(location[1]), Double(location[2])) as NSString
        }
        prepareTextualData(tPt)
    }

    private var hasLengthDirection: Bool {
        guard _type == .tMesure, !_hidden, !_displayCMOrPixels, !(self is HorosVolumeLengthROI),
              _points.count == 2, let a = _points[0] as? MyPoint, let b = _points[1] as? MyPoint else { return false }
        return ROIPlanarGeometry.definesDirection(from: a.point, to: b.point)
    }

    /// Resolve the reference from the current image on each draw. Returning
    /// self marks the reference only when it has a second line to compare.
    var lengthAngleReference: ROI? {
        guard ROI.settings.lengthAngles, hasLengthDirection, let lines = view?.curRoiList,
              lines.count > 1, lines.indexOfObjectIdentical(to: self) != NSNotFound else { return nil }
        var first: ROI?
        for case let line as ROI in lines where line.hasLengthDirection {
            if let first { return first }
            if line !== self { return line }
            first = line
        }
        return nil
    }

    private func angleLabel(with reference: ROI) -> NSString? {
        let a = myPoint(0).point, b = myPoint(1).point
        let c = reference.myPoint(0).point, d = reference.myPoint(1).point
        // Measurements in different ultrasound regions have no common scale.
        if hasUltrasoundRegions {
            guard let region = ultrasound2DRegion(holding: a, b),
                  region === ultrasound2DRegion(holding: c, d) else { return nil }
        }
        let scale = spacing(measuring: a, b)
        let angle = ROIPlanarGeometry.acuteAngle(betweenLine: a, b, andLine: c, d, spacingX: scale.x, spacingY: scale.y)
        guard angle.isFinite else { return nil }
        if let name = reference.labelName, name.length > 0 {
            return String(format: NSLocalizedString("Angle: %0.2f%@ with: %@", comment: ""), Double(angle), "°", name) as NSString
        }
        return String(format: NSLocalizedString("Angle: %0.2f%@", comment: ""), Double(angle), "°") as NSString
    }

    func labelLength(reference: ROI?) {
        guard _points.count >= 2 else { return }
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        if _type == .tMesure && !ROI.settings.textNameOnly {
            let regions = hasUltrasoundRegions ? ultrasoundRegions : []
            if hasPhysicalScale || (!regions.isEmpty && !_displayCMOrPixels) {
                var lPix: Float = 0
                let lCm = mesureLength(&lPix)
                if _displayCMOrPixels {   // CPR
                    _textualBoxLine2 = LengthPresentation.string(centimetres: Double(lCm)) as NSString
                } else if hasUltrasoundRegions {
                    _textualBoxLine2 = ultrasoundLengthText(regions, lCm: lCm, lPix: lPix) as NSString
                } else {
                    _textualBoxLine2 = String(format: NSLocalizedString("Length: %@", comment: ""), LengthPresentation.string(centimetres: Double(lCm))) as NSString
                }
            } else {
                let pixels = Double(length(from: myPoint(0).point, to: myPoint(1).point, inPixel: true))
                _textualBoxLine2 = (_displayCMOrPixels ? pixelLengthValue(pixels) : pixelLengthText(pixels)) as NSString
            }
            if let reference, reference !== self, !_textNameOnly {
                _textualBoxLine3 = angleLabel(with: reference)
            }
        }
        prepareTextualData(tPt)
    }

    /// The region of an ultrasound image a line from `a` to `b` is measured
    /// in, among `regions`.
    func ultrasoundRegion(holding a: NSPoint, _ b: NSPoint, in regions: [USRegion]) -> USRegion? {
        USRegion.region(holding: (ROIBrushMask.int32(Double(a.x)), ROIBrushMask.int32(Double(a.y))),
                        (ROIBrushMask.int32(Double(b.x)), ROIBrushMask.int32(Double(b.y))), in: regions)
    }

    /// The pixel spacing, in mm, that measures a line from `a` to `b`: on an
    /// ultrasound image, that of the 2D region in centimetres which holds
    /// both ends. Never borrow the spacing of another region.
    func spacing(measuring a: NSPoint, _ b: NSPoint) -> (x: Double, y: Double) {
        if hasUltrasoundRegions { return ultrasoundRegion(holding: a, b, in: ultrasoundRegions)?.pixelSpacing ?? (0, 0) }
        guard hasPhysicalScale else { return (0, 0) }
        return (_pixelSpacingX, _pixelSpacingY)
    }

    private func pixelLengthValue(_ pixels: Double) -> String {
        LengthPresentation.string(pixels: pixels).replacingOccurrences(of: " pix", with: " px")
    }

    private func pixelLengthText(_ pixels: Double) -> String {
        String(format: NSLocalizedString("Length: %@", comment: ""), pixelLengthValue(pixels))
    }

    private func perimeterText(_ length: Float) -> NSString {
        // The caller has already selected the spacing of the drawn outline.
        if !ImageScaleSource.usable(_pixelSpacingX, _pixelSpacingY) { return pixelLengthText(Double(length)) as NSString }
        return String(format: NSLocalizedString("Length: %@", comment: ""),
                      LengthPresentation.string(centimetres: Double(length))) as NSString
    }

    /// A length on an ultrasound image: in its region's units when both ends
    /// lie in one, in pixels otherwise.
    private func ultrasoundLengthText(_ regions: [USRegion], lCm: Float, lPix: Float) -> String {
        let p1 = myPoint(0).point, p2 = myPoint(1).point
        guard let region = ultrasoundRegion(holding: p1, p2, in: regions),
              region.regionSpatialFormat != 1 || region.pixelSpacing != nil else {
            return pixelLengthText(Double(lPix))
        }
        // 2D, in cm both ways: the length is the region's, which -MesureLength: gave.
        if region.isTwoDimensionalInCentimetres {
            return String(format: NSLocalizedString("Length: %@", comment: ""), LengthPresentation.string(centimetres: Double(lCm)))
        }
        let unitsXCode = region.physicalUnitsXDirection, unitsYCode = region.physicalUnitsYDirection
        let deltaX = region.physicalDeltaX, deltaY = region.physicalDeltaY
        // Independent axes, as for a point. The velocity is along X in a strip turned on its side.
        func measured(_ length: Double, _ units: String) -> (length: Double, units: String) {
            guard units == NSLocalizedString("cm/sec", comment: ""), length >= 100.0 else { return (length, units) }
            return (length / 100.0, NSLocalizedString("m/sec", comment: ""))
        }
        let (lengthX, unitsX) = measured(abs(Double(p2.x - p1.x)) * abs(deltaX), ROIUltrasoundUnits.name(of: unitsXCode))
        let (lengthY, unitsY) = measured(abs(Double(p2.y - p1.y)) * abs(deltaY), ROIUltrasoundUnits.name(of: unitsYCode))
        return String(format: NSLocalizedString("Length: X=%0.3f %@, Y=%0.3f %@", comment: ""), lengthX, unitsX, lengthY, unitsY)
    }

    func labelRectangle() {
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        if !ROI.settings.textNameOnly {
            if rtotal == -1 { computeStatistics(of: viewImage) }
            let (inside, imageSpacing) = enterUltrasoundRegion(holding: _rect.origin,
                                                               NSPoint(x: _rect.origin.x + _rect.size.width, y: _rect.origin.y + _rect.size.height))
            defer { leaveUltrasoundRegion(imageSpacing) }
            let w = Double(_rect.size.width), h = Double(_rect.size.height)
            if areaIsCalibrated(insideUltrasoundRegion: inside) {
                let area = abs(w * _pixelSpacingX * h * _pixelSpacingY)
                if area < 1.0 {
                    setTextualBoxLine(2, area: String(format: NSLocalizedString("Area: %0.1f %cm\u{00B2}", comment: ""), abs(w * _pixelSpacingX * h * _pixelSpacingY * 1000000.0), Int32(0xB5)),
                                      width: String(format: "%0.1f %cm", abs(w * _pixelSpacingX) * 1000.0, Int32(0xB5)),
                                      height: String(format: "%0.1f %cm", abs(h * _pixelSpacingY) * 1000.0, Int32(0xB5)))
                } else if area / 100.0 < 1.0 {
                    setTextualBoxLine(2, area: String(format: NSLocalizedString("Area: %0.3f mm\u{00B2}", comment: ""), area),
                                      width: String(format: "%0.3f mm", abs(w * _pixelSpacingX)), height: String(format: "%0.3f mm", abs(h * _pixelSpacingY)))
                } else {
                    setTextualBoxLine(2, area: String(format: NSLocalizedString("Area: %0.3f cm\u{00B2}", comment: ""), abs(w * _pixelSpacingX * h * _pixelSpacingY / 100.0)),
                                      width: String(format: "%0.3f cm", abs(w * _pixelSpacingX) / 10.0), height: String(format: "%0.3f cm", abs(h * _pixelSpacingY) / 10.0))
                }
            } else {
                setTextualBoxLine(2, area: String(format: NSLocalizedString("Area: %0.3f px²", comment: ""), abs(w * h)),
                                  width: String(format: "%0.3f px", abs(w)), height: String(format: "%0.3f px", abs(h)))
            }
            setStatisticsLines(3, mean: rmean, sdev: rdev, sum: rtotal, median: self.median, min: rmin, max: rmax, skewness: rskewness, kurtosis: rkurtosis,
                               unit: ROI.pixelUnit(of: self.pix), fused: false)

            if let view, let blendingView = view.fusedViewShown, let blendedPix = blendingView.curDCM {
                let blendedROI: ROI = ROI(type: _type, Float(blendedPix.pixelSpacingX), Float(blendedPix.pixelSpacingY),
                                          DCMPix.originCorrected(accordingToOrientation: blendedPix))
                blendedROI.isUnlistedCopy = true
                var blendedRect = self.rect
                var downRight = NSPoint(x: blendedRect.origin.x + blendedRect.size.width, y: blendedRect.origin.y + blendedRect.size.height)
                blendedRect.origin = view.convertFromGL2GL(blendedRect.origin, toView: blendingView)
                downRight = view.convertFromGL2GL(downRight, toView: blendingView)
                blendedRect.size.width = downRight.x - blendedRect.origin.x
                blendedRect.size.height = downRight.y - blendedRect.origin.y
                blendedROI.rect = blendedRect
                fusedStatistics(blendedROI, blendedPix)
                setStatisticsLines(5, mean: Brmean, sdev: Brdev, sum: Brtotal, median: Brmedian, min: Brmin, max: Brmax, skewness: Brskewness,
                                   kurtosis: Brkurtosis, unit: ROI.pixelUnit(of: blendedPix), fused: true)
            }
        }
        prepareTextualData(tPt)
    }

    func labelOval(_ rrect: NSRect) {
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        if !ROI.settings.textNameOnly {
            if rtotal == -1 { computeStatistics(of: viewImage) }
            let (inside, imageSpacing) = enterUltrasoundRegion(holding: NSPoint(x: rrect.origin.x - rrect.size.width, y: rrect.origin.y - rrect.size.height),
                                                               NSPoint(x: rrect.origin.x + rrect.size.width, y: rrect.origin.y + rrect.size.height))
            defer { leaveUltrasoundRegion(imageSpacing) }
            let w = Double(_rect.size.width), h = Double(_rect.size.height)
            if areaIsCalibrated(insideUltrasoundRegion: inside) {
                let area = Double(ellipseArea()) * _pixelSpacingX * _pixelSpacingY
                if area < 1.0 {
                    setTextualBoxLine(2, area: String(format: NSLocalizedString("Area: %0.1f %cm\u{00B2}", comment: ""), area * 1000000.0, Int32(0xB5)),
                                      width: String(format: "%0.1f %cm", 2.0 * abs(w) * _pixelSpacingX * 1000.0, Int32(0xB5)),
                                      height: String(format: "%0.1f %cm", 2.0 * abs(h) * _pixelSpacingY * 1000.0, Int32(0xB5)))
                } else if area / 100.0 < 1.0 {
                    setTextualBoxLine(2, area: String(format: NSLocalizedString("Area: %0.3f mm\u{00B2}", comment: ""), area),
                                      width: String(format: "%0.3f mm", 2.0 * abs(w) * _pixelSpacingX), height: String(format: "%0.3f mm", 2.0 * abs(h) * _pixelSpacingY))
                } else {
                    setTextualBoxLine(2, area: String(format: NSLocalizedString("Area: %0.3f cm\u{00B2}", comment: ""), area / 100.0),
                                      width: String(format: "%0.3f cm", 2.0 * abs(w) * _pixelSpacingX / 10.0), height: String(format: "%0.3f cm", 2.0 * abs(h) * _pixelSpacingY / 10.0))
                }
            } else {
                setTextualBoxLine(2, area: String(format: NSLocalizedString("Area: %0.3f px²", comment: ""), Double(ellipseArea())),
                                  width: String(format: "%0.3f px", 2.0 * abs(w)), height: String(format: "%0.3f px", 2.0 * abs(h)))
            }
            setStatisticsLines(3, mean: rmean, sdev: rdev, sum: rtotal, median: self.median, min: rmin, max: rmax, skewness: rskewness, kurtosis: rkurtosis,
                               unit: ROI.pixelUnit(of: self.pix), fused: false)
            if let view, let blendingView = view.fusedViewShown, let blendedPix = blendingView.curDCM {
                fusedPolygonStatistics(view, blendingView, blendedPix)
                setStatisticsLines(5, mean: Brmean, sdev: Brdev, sum: Brtotal, median: Brmedian, min: Brmin, max: Brmax, skewness: Brskewness,
                                   kurtosis: Brkurtosis, unit: ROI.pixelUnit(of: blendedPix), fused: true)
            }
        }
        prepareTextualData(tPt)
    }

    /// Whether the label is the name alone, by the preference or for this ROI.
    private var namesOnly: Bool { ROI.settings.textNameOnly || _textNameOnly }

    func labelNameOnly() {
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        prepareTextualData(tPt)
    }

    /// The length from the point `a` to the point `b` of a ROI with several
    /// segments: each can be in a different panel or cross a boundary.
    private func segmentLength(_ a: Int, _ b: Int) -> String {
        let start = myPoint(a).point, end = myPoint(b).point
        let scale = spacing(measuring: start, end)
        let physical = ImageScaleSource.usable(scale.x, scale.y)
        let value = Double(ROIPlanarGeometry.length(from: start, to: end, spacingX: scale.x, spacingY: scale.y, inPixels: !physical))
        return physical ? LengthPresentation.string(centimetres: value) : pixelLengthValue(value)
    }

    func labelTAGT() {
        if namesOnly { labelNameOnly(); return }
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        _textualBoxLine2 = String(format: NSLocalizedString("A: %@", comment: ""), segmentLength(4, 5)) as NSString
        _textualBoxLine3 = String(format: NSLocalizedString("B: %@", comment: ""), segmentLength(0, 1)) as NSString
        _textualBoxLine4 = String(format: NSLocalizedString("C: %@", comment: ""), segmentLength(2, 3)) as NSString
        _textualBoxLine5 = String(format: NSLocalizedString("B-C: %@", comment: ""), segmentLength(0, 2)) as NSString
        prepareTextualData(tPt)
    }

    /// The Cobb's Angle ROI (type tDynAngle): the acute angle between its two
    /// lines, the other angle they make, which with it makes 180°, and the
    /// length of each line in the order they were drawn.
    func labelDynamicAngle(_ angle: Float) {
        if namesOnly { labelNameOnly(); return }
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        _textualBoxLine2 = String(format: NSLocalizedString("Angle: %0.2f%@", comment: ""), Double(angle), "\u{00B0}") as NSString
        _textualBoxLine3 = String(format: NSLocalizedString("Angle 2: %0.2f%@", comment: ""),
                                  Double(ROIPlanarGeometry.supplementaryAngle(of: angle)), "\u{00B0}") as NSString
        _textualBoxLine4 = _points.count > 1
            ? String(format: NSLocalizedString("Length 1: %@", comment: "The first line of a Cobb's Angle ROI"), segmentLength(0, 1)) as NSString : nil
        _textualBoxLine5 = _points.count > 3
            ? String(format: NSLocalizedString("Length 2: %@", comment: "The second line of a Cobb's Angle ROI"), segmentLength(2, 3)) as NSString : nil
        prepareTextualData(tPt)
    }

    /// The bounds of the outline through `splinePoints`, for the ultrasound regions.
    func ultrasoundBounds(of splinePoints: NSMutableArray) -> (NSPoint, NSPoint) {
        let first = splinePoints.object(at: 0) as! MyPoint
        var xMin = first.x, xMax = first.x, yMin = first.y, yMax = first.y
        for case let p as MyPoint in splinePoints {
            let x = p.x, y = p.y
            if x < xMin { xMin = x }
            if x > xMax { xMax = x }
            if y < yMin { yMin = y }
            if y > yMax { yMax = y }
        }
        return (NSPoint(x: CGFloat(xMin), y: CGFloat(yMin)), NSPoint(x: CGFloat(xMax), y: CGFloat(yMax)))
    }

    func labelClosedPolygon(_ splinePoints: NSMutableArray) {
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        if !ROI.settings.textNameOnly {
            if rtotal == -1 { computeStatistics(of: viewImage) }
            let bounds = hasUltrasoundRegions ? ultrasoundBounds(of: splinePoints) : (NSPoint.zero, NSPoint.zero)
            let (inside, imageSpacing) = enterUltrasoundRegion(holding: bounds.0, bounds.1)
            defer { leaveUltrasoundRegion(imageSpacing) }
            if areaIsCalibrated(insideUltrasoundRegion: inside) {
                setTextualBoxLine(2, segments: [ROI.labelSegment("Area", areaText(area()))])
            } else {
                setTextualBoxLine(2, segments: [ROI.labelSegment("Area", String(format: NSLocalizedString("Area: %0.3f px²", comment: ""), Double(area())))])
            }
            setStatisticsLines(3, mean: rmean, sdev: rdev, sum: rtotal, median: self.median, min: rmin, max: rmax, skewness: rskewness, kurtosis: rkurtosis,
                               unit: ROI.pixelUnit(of: self.pix), fused: false)
            var length: Float = 0
            if splinePoints.count < 2 {
                _textualBoxLine5 = perimeterText(length)
            } else if let view, let blendingView = view.fusedViewShown, let blendedPix = blendingView.curDCM {
                fusedPolygonStatistics(view, blendingView, blendedPix)
                setStatisticsLines(5, mean: Brmean, sdev: Brdev, sum: Brtotal, median: Brmedian, min: Brmin, max: Brmax, skewness: Brskewness,
                                   kurtosis: Brkurtosis, unit: ROI.pixelUnit(of: blendedPix), fused: true)
            } else {
                length = perimeter(ofPoints: splinePoints, closed: true)
                _textualBoxLine5 = perimeterText(length)
            }
        }
        prepareTextualData(tPt)
    }

    func labelOpenPolygon(_ splinePoints: NSMutableArray) {
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        if !ROI.settings.textNameOnly {
            if rtotal == -1 { computeStatistics(of: viewImage) }
            let bounds = hasUltrasoundRegions ? ultrasoundBounds(of: splinePoints) : (NSPoint.zero, NSPoint.zero)
            let (inside, imageSpacing) = enterUltrasoundRegion(holding: bounds.0, bounds.1)
            defer { leaveUltrasoundRegion(imageSpacing) }
            let length = perimeter(ofPoints: splinePoints, closed: false)
            // The first and the last point too far apart: no area.
            if Double(self.length((splinePoints.object(at: 0) as! MyPoint).point, (splinePoints.lastObject as! MyPoint).point)) > Double(length) / ROI.openPolygonAreaRatio {
                // No area.
            } else {
                if areaIsCalibrated(insideUltrasoundRegion: inside) {
                    setTextualBoxLine(2, segments: [ROI.labelSegment("Area", areaText(area()))])
                } else {
                    setTextualBoxLine(2, segments: [ROI.labelSegment("Area", String(format: NSLocalizedString("Area: %0.3f px²", comment: ""), Double(area())))])
                }
                setStatisticsLines(3, mean: rmean, sdev: rdev, sum: rtotal, median: self.median, min: rmin, max: rmax, skewness: 0, kurtosis: 0,
                                   unit: ROI.pixelUnit(of: self.pix), fused: false)
            }
            if let view, let blendingView = view.fusedViewShown, let blendedPix = blendingView.curDCM {
                fusedPolygonStatistics(view, blendingView, blendedPix)
                setStatisticsLines(5, mean: Brmean, sdev: Brdev, sum: Brtotal, median: Brmedian, min: Brmin, max: Brmax, skewness: 0, kurtosis: 0,
                                   unit: ROI.pixelUnit(of: blendedPix), fused: true)
            }
            _textualBoxLine5 = perimeterText(length)

            // The length in 3D, when the points lie on more than one slice: along
            // the outline as it is drawn, smoothed or not.
            if _curView != nil && _pixelSpacingX != 0 && _pixelSpacingY != 0 {
                let slices = (self.zPositions as? [NSNumber] ?? []).map(\.int32Value)
                if let distance3d = ROIPathAcrossSlices.length(of: ROI.points(of: _points), slices: slices, smoothed: self.isSpline,
                                                               scale: Double(ROI.measurementSplineScale), spacingX: _pixelSpacingX,
                                                               spacingY: _pixelSpacingY, sliceInterval: (_pix ?? view?.curDCM)?.sliceInterval ?? 0) {
                    // In millimetres: the unit is chosen by it, not by the length projected on the image.
                    _textualBoxLine6 = String(format: NSLocalizedString("3D Length: %@", comment: ""), LengthPresentation.string(millimetres: distance3d)) as NSString
                }
            }
        }
        prepareTextualData(tPt)
    }

    func labelAngle() {
        if namesOnly { labelNameOnly(); return }
        let tPt = lowerRightPoint()
        _textualBoxLine1 = labelName
        let angle = measuredAngle ?? 0
        _textualBoxLine2 = String(format: NSLocalizedString("Angle: %0.3f%@ / %0.3f%@", comment: ""), Double(angle), "\u{00B0}", Double(360 - angle), "\u{00B0}") as NSString
        prepareTextualData(tPt)
    }

    /// An open polygon shows an area when its ends are closer than its length over this.
    static let openPolygonAreaRatio = 3.0
}

/// MIN and MAX as the C macros: the first unless the second is smaller, or larger.
func roiMin<T: Comparable>(_ a: T, _ b: T) -> T { a < b ? a : b }
func roiMax<T: Comparable>(_ a: T, _ b: T) -> T { a > b ? a : b }

extension ROI {
    /// NSEqualRects: the same origin and size, not made standard.
    static func equalRects(_ a: NSRect, _ b: NSRect) -> Bool {
        a.origin.x == b.origin.x && a.origin.y == b.origin.y && a.size.width == b.size.width && a.size.height == b.size.height
    }
}
