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
import IsiXSegmentation

/// Screen feedback for one press. Neither the preview nor its sampled path
/// enters the ROI lists, so the entire volume is a single undoable edit.
@MainActor final class ViewerStructureBrush: NSView {
    private weak var imageView: DCMView?
    private let image: DCMPix
    private let slice: Int
    private let button: Int
    private var stroke: StructureBrushStroke
    private let path = NSBezierPath()
    private let start: CGPoint

    static func begin(in view: DCMView, event: NSEvent) -> Bool {
        guard (event.type == .leftMouseDown && view.horos_currentTool == .tStructureBrush) ||
              (event.type == .otherMouseDown && event.buttonNumber == 2 && view.currentToolMiddle == .tStructureBrush),
              view.getTool(event) == .tStructureBrush, view.is2DViewer(),
              let viewer = view.windowController() as? ViewerController,
              let content = view.window?.contentView else { return false }
        view.horos_currentMouseEventTool = .tStructureBrush
        view.window?.makeFirstResponder(view)
        guard viewer.imageView() === view, ViewerStructureCommand.canUseBrush(in: viewer),
              let brush = ViewerStructureBrush(view: view, event: event, content: content) else { return true }
        ViewerStructureTrace.cancel(in: view.window)
        content.addSubview(brush)
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(brush, selector: #selector(interrupted(_:)), name: name, object: view.window)
        }
        center.addObserver(brush, selector: #selector(interrupted(_:)), name: .OsirixViewerWillChange, object: viewer)
        return true
    }

    private init?(view: DCMView, event: NSEvent, content: NSView) {
        let location = view.convert(event.locationInWindow, from: nil)
        let point = view.convert(fromNSView2GL: location)
        guard let image = view.curDCM,
              let stroke = StructureBrushStroke(start: point, columns: image.pwidth, rows: image.pheight) else { return nil }
        self.image = image
        self.stroke = stroke
        imageView = view
        slice = Int(view.curImage)
        button = event.buttonNumber
        let rect = content.convert(view.visibleRect, from: view)
        let press = content.convert(event.locationInWindow, from: nil)
        start = CGPoint(x: press.x - rect.minX, y: press.y - rect.minY)
        super.init(frame: rect)
        wantsLayer = true
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let unit = view.convert(fromNSView2GL: CGPoint(x: location.x + 1, y: location.y))
        let pixelsPerPoint = hypot(unit.x - point.x, unit.y - point.y)
        path.lineWidth = max(2, StructureBrushStroke.diameter / max(pixelsPerPoint, 0.01))
        path.move(to: start)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius = path.lineWidth / 2
        NSColor.systemYellow.withAlphaComponent(0.85).set()
        NSBezierPath(ovalIn: CGRect(x: start.x - radius, y: start.y - radius,
                                    width: path.lineWidth, height: path.lineWidth)).fill()
        path.stroke()
    }

    static func track(in view: DCMView, event: NSEvent, finished: Bool) -> Bool {
        guard view.horos_currentMouseEventTool == .tStructureBrush else { return false }
        guard let content = view.window?.contentView, let brush = active(in: content),
              brush.imageView === view, brush.button == event.buttonNumber else { return true }
        guard let viewer = view.windowController() as? ViewerController, viewer.imageView() === view,
              view.curDCM === brush.image, Int(view.curImage) == brush.slice,
              (brush.button == 0 ? view.horos_currentTool : view.currentToolMiddle) == .tStructureBrush,
              brush.stroke.append(view.convert(fromNSView2GL: view.convert(event.locationInWindow, from: nil)))
        else {
            brush.removeFromSuperview()
            return true
        }
        if finished {
            brush.removeFromSuperview()
            ViewerStructureTrace.segment(brush.stroke, in: viewer)
        } else {
            brush.path.line(to: brush.convert(event.locationInWindow, from: nil))
            brush.needsDisplay = true
        }
        return true
    }

    @objc private func interrupted(_ notification: Notification) { removeFromSuperview() }

    private static func active(in content: NSView) -> ViewerStructureBrush? {
        content.subviews.first { $0 is ViewerStructureBrush } as? ViewerStructureBrush
    }

    static func cancel(in content: NSView) -> Bool {
        guard let brush = active(in: content) else { return false }
        brush.removeFromSuperview()
        return true
    }
}
