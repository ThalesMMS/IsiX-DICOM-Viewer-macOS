//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation

/// What a Grayscale Softcopy Presentation State puts over the images of a 2D
/// viewer, in values: the presentation that belongs to an image and frame,
/// the shape each graphic annotation becomes, the magnification of its
/// displayed area and the lines that report what could not be applied. The
/// parsing of the file and the viewer's ROIs and views are the application's.
public enum PresentationStateOverlay {

    /// The shape a graphic annotation becomes in the viewer.
    public enum Shape: Equatable, Sendable {
        /// A text label named `name`, anchored at its first point when it has one.
        case text(name: String, anchor: CGPoint?)
        /// A point.
        case point(CGPoint)
        /// The oval ROI stores the centre in the origin and the radii in the size.
        case oval(CGRect)
        /// A tilted ellipse, which an axis-aligned oval ROI cannot represent.
        case closedContour([CGPoint])
        /// An open polyline through its points.
        case polyline([CGPoint])
    }

    /// The name of every shape but a text with its own.
    public static let shapeName = "GSPS"

    /// The shape of an annotation of graphic type `kind` (case ignored), with
    /// its text and its points in image pixels; nil for a type the viewer
    /// does not show, or one without the points it needs.
    public static func shape(kind: String, text: String?, points: [CGPoint]) -> Shape? {
        let kind = (kind as NSString).uppercased
        if same(kind, "TEXT") {
            let name = ((text as NSString?)?.length ?? 0) != 0 ? text ?? shapeName : shapeName
            return .text(name: name, anchor: points.first)
        }
        guard let first = points.first else { return nil }
        if same(kind, "POINT") {
            return .point(first)
        }
        if same(kind, "CIRCLE") {
            guard points.count == 2 else { return nil }
            let radius = hypot(points[1].x - first.x, points[1].y - first.y)
            guard radius.isFinite, radius > 0 else { return nil }
            return .oval(CGRect(origin: first, size: CGSize(width: radius, height: radius)))
        }
        if same(kind, "ELLIPSE") {
            return ellipse(points)
        }
        if same(kind, "POLYLINE") {
            return .polyline(points)
        }
        return nil
    }

    /// PS 3.3 C.10.5 gives the two ends of each axis. Keep both vectors in
    /// image pixels, even when the displayed area scales the axes differently.
    private static func ellipse(_ points: [CGPoint]) -> Shape? {
        guard points.count == 4, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let centre = CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
        let u = CGVector(dx: (points[1].x - points[0].x) / 2, dy: (points[1].y - points[0].y) / 2)
        let v = CGVector(dx: (points[3].x - points[2].x) / 2, dy: (points[3].y - points[2].y) / 2)
        guard u.dx * v.dy != u.dy * v.dx else { return nil }
        if (u.dx == 0 && v.dy == 0) || (u.dy == 0 && v.dx == 0) {
            let radii = CGSize(width: abs(u.dx) + abs(v.dx), height: abs(u.dy) + abs(v.dy))
            return .oval(CGRect(origin: centre, size: radii))
        }
        // A multiple of four includes all axis endpoints. With 512 segments
        // the inscribed polygon differs by less than 0.003% in area.
        let count = 512
        return .closedContour((0..<count).map { index in
            let angle = CGFloat(index) * (2 * .pi / CGFloat(count))
            let x = cos(angle), y = sin(angle)
            return CGPoint(x: centre.x + u.dx * x + v.dx * y, y: centre.y + u.dy * x + v.dy * y)
        })
    }

    /// The image pixel at a position in DISPLAY units: a fraction of `area`,
    /// the displayed area in image pixels, from its top left hand corner as
    /// it is shown, with the image turned `rotation` degrees clockwise and
    /// then, when `flipped`, mirrored left to right (PS 3.3 C.10.4 to C.10.6).
    /// The viewer turns and mirrors the annotations with the image, so the
    /// position is taken back to the image as it is stored.
    public static func pixel(display: CGPoint, area: CGRect, rotation: Int, flipped: Bool) -> CGPoint {
        // The image is mirrored after it is turned: that is undone first.
        let x = flipped ? 1 - display.x : display.x, y = display.y
        let across: CGFloat, down: CGFloat
        switch (rotation % 360 + 360) % 360 {
        case 90: (across, down) = (y, 1 - x)
        case 180: (across, down) = (1 - x, 1 - y)
        case 270: (across, down) = (1 - y, x)
        default: (across, down) = (x, y)
        }
        return CGPoint(x: area.minX + across * area.width, y: area.minY + down * area.height)
    }

    /// A frame has one DICOM number, independent of its position in the viewer.
    public static func frameNumber(frameInFile: Int) -> Int? {
        guard frameInFile >= 0, frameInFile < Int.max else { return nil }
        return frameInFile + 1
    }

    /// The index of the presentation of the image `sopInstanceUID` among
    /// `presentations` (their SOP Instance UID and frame), trying each of
    /// `frames` in turn; nil when none matches. UIDs are compared exactly.
    public static func presentationIndex(sopInstanceUID: String, frames: [Int],
                                         in presentations: [(sopInstanceUID: String, frameNumber: Int)]) -> Int? {
        for frame in frames {
            if let index = presentations.firstIndex(where: { same($0.sopInstanceUID, sopInstanceUID) && $0.frameNumber == frame }) {
                return index
            }
        }
        return nil
    }

    /// Which of the presentation states of one series each of `imageCount`
    /// images gets: the most recent of those that refer to it, the later in
    /// the series between two of one time, since two are never put one over
    /// the other. `created` is the creation date and time of each state
    /// (`creationStamp`), and `refers` whether a state refers to an image.
    /// `passedOver` are the states another was preferred to on some image.
    public static func newestStates(imageCount: Int, created: [String],
                                    refers: (_ state: Int, _ image: Int) -> Bool) -> (states: [Int?], passedOver: [Int]) {
        var passedOver: Set<Int> = []
        let states = (0..<max(imageCount, 0)).map { image -> Int? in
            let referring = created.indices.filter { refers($0, image) }
            guard let newest = referring.max(by: { (created[$0], $0) < (created[$1], $1) }) else { return nil }
            passedOver.formUnion(referring.filter { $0 != newest })
            return newest
        }
        return (states, passedOver.sorted())
    }

    /// A DICOM date and time as one text that sorts by time; empty, before any
    /// other, without a date.
    public static func creationStamp(date: String, time: String) -> String {
        let day = date.filter { $0.isASCII && $0.isNumber }
        return day.isEmpty ? "" : day + time.filter { $0.isASCII && ($0.isNumber || $0 == ".") }
    }

    /// A presentation state as a notice names it: its Content Label, or its
    /// SOP Instance UID without one, and when it was made, since the states of
    /// a series often share the label.
    public static func stateName(label: String, sopInstanceUID: String, created: String) -> String {
        let label = label.trimmingCharacters(in: .whitespaces)
        let name = label.isEmpty ? sopInstanceUID : label
        let digits = Array(created.prefix { $0 != "." })
        guard digits.count >= 8 else { return name }
        var when = String(digits[0..<4]) + "-" + String(digits[4..<6]) + "-" + String(digits[6..<8])
        if digits.count >= 12 { when += " " + String(digits[8..<10]) + ":" + String(digits[10..<12]) }
        if digits.count >= 14 { when += ":" + String(digits[12..<14]) }
        return name + " (" + when + ")"
    }

    /// The scale a displayed area sets: its magnification in MAGNIFY mode
    /// when it is positive, nil otherwise.
    public static func magnification(sizeMode: String, magnification: Double) -> Double? {
        same(sizeMode, "MAGNIFY") && magnification > 0 ? magnification : nil
    }

    /// Whether a displayed area is shown as large as the view allows, none of
    /// it left out (PS 3.3 C.10.4).
    public static func fitsView(sizeMode: String) -> Bool {
        same(sizeMode, "SCALE TO FIT")
    }

    /// The frames of a missing reference as the log names them: joined by
    /// commas, or "all" when it names none.
    public static func framesDescription(_ frames: [Int]) -> String {
        frames.isEmpty ? "all" : frames.map(String.init).joined(separator: ",")
    }

    /// An exact UTF-16 comparison, as -isEqualToString: compares.
    private static func same(_ a: String, _ b: String) -> Bool {
        (a as NSString).isEqual(to: b)
    }
}
