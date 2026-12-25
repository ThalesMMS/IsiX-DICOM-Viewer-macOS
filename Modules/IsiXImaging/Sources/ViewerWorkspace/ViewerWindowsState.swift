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

import Foundation
import CoreGraphics

/// The rules of a saved layout of the 2D viewers ("windows state"), stored in
/// each study as an XML property list of one dictionary per viewer.
public enum ViewerWindowsState {

    /// The keys that describe the whole layout rather than one viewer: a part
    /// of a layout keeps none of them, and its viewers are tiled when it is
    /// restored.
    public static let layoutKeys = ["window position", "screen", "screenIndex", "LastWindowsTilingRowsColumns"]

    /// Why a layout is saved.
    public enum SaveReason: Sendable, Equatable {
        /// The viewers are about to close.
        case automatic
        /// The user, or a plugin, asked for it.
        case requested
    }

    /// Whether a layout saved for `reason` replaces the one a study has.
    ///
    /// A layout saved on request always does. One saved because the viewers
    /// close does with the preference `automaticSave` only, and not in a study
    /// whose layout is `isProtected`: it opened without some of its images,
    /// and what is on screen is the part of it that was found.
    public static func replacesLayout(savedFor reason: SaveReason, automaticSave: Bool, isProtected: Bool) -> Bool {
        reason == .requested || (automaticSave && !isProtected)
    }

    /// How much of a viewer a saved layout keeps.
    public enum Kept: Sendable, Equatable {
        /// The series, the window and how the image is shown.
        case whole
        /// The series and the window only.
        case seriesOnly
        case nothing
    }

    /// What a layout keeps of each of the `viewers` on screen, each with the
    /// series it shows and whether its slices are derived from them (a mask, a
    /// map, another plane) instead of being those of the files.
    ///
    /// A layout opens the series of the files again, never the derived slices:
    /// the window level, the zoom and the image of these say nothing about
    /// that series. A derived viewer is left out when its series is in the
    /// layout by another viewer, which would open twice, and otherwise keeps
    /// the place of its window for the series.
    public static func kept<Series: Hashable>(_ viewers: [(derived: Bool, series: Set<Series>)]) -> [Kept] {
        var saved = viewers.filter { !$0.derived }.reduce(into: Set<Series>()) { $0.formUnion($1.series) }
        return viewers.map { viewer in
            guard viewer.derived else { return .whole }
            guard saved.isDisjoint(with: viewer.series) else { return .nothing }
            saved.formUnion(viewer.series)
            return .seriesOnly
        }
    }

    /// The value of "seriesInstanceUID" for a viewer whose movie frames show
    /// the series `uids`: the one series, or all of them joined by `\**\`
    /// when the frames come from different series; nil without any.
    public static func seriesInstanceUID(of uids: [String]) -> String? {
        guard let last = uids.last else { return nil }
        if uids.allSatisfy({ $0 == last }) { return last }
        return uids.joined(separator: "\\**\\")
    }

    /// "x y width height" of a window frame, as "%f %f %f %f".
    public static func windowPosition(_ frame: CGRect) -> String {
        String(format: "%f %f %f %f", Double(frame.origin.x), Double(frame.origin.y), Double(frame.size.width), Double(frame.size.height))
    }

    /// The window frame `windowPosition` wrote; nil for anything that is not one.
    static func frame(ofPosition position: String?) -> CGRect? {
        guard let values = position?.split(whereSeparator: { $0.isWhitespace }), values.count == 4 else { return nil }
        let numbers = values.compactMap { Double($0) }
        guard numbers.count == 4, numbers.allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }),
              numbers[2] >= 1, numbers[3] >= 1 else { return nil }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }

    /// The frame of a viewer saved at `position` on a screen whose usable
    /// rect was `screen` (as NSStringFromRect writes it), where the usable
    /// rect is now `usable`: the same part of it. Nil when the entry does not
    /// say where the viewer was.
    public static func restoredFrame(position: String?, screen: String?, usable: CGRect) -> CGRect? {
        let saved = NSRectFromString(screen ?? "")
        guard let frame = frame(ofPosition: position), saved.width > 0, saved.height > 0 else { return nil }
        let widthRatio = usable.width / saved.width, heightRatio = usable.height / saved.height
        return CGRect(x: (frame.minX - saved.minX) * widthRatio + usable.minX, y: (frame.minY - saved.minY) * heightRatio + usable.minY,
                      width: frame.width * widthRatio, height: frame.height * heightRatio)
    }

    /// Whether a window is within `area`, but for the point that rounding its
    /// frame to whole points may take it out.
    public static func fits(_ frame: CGRect, in area: CGRect) -> Bool {
        area.insetBy(dx: -1, dy: -1).contains(frame)
    }

    /// What the zoom and the pan saved with a viewer at `position` are
    /// multiplied by when its window has `size`, to keep the framing: what
    /// resizing the window would do to them, once. 1 for an entry that does
    /// not say the size the window had.
    public static func presentationFactor(position: String?, size: CGSize) -> Float {
        frame(ofPosition: position).map { ViewTransform.resizeFactor(from: $0.size, to: size) } ?? 1
    }

    /// Fit the entire saved desktop into a layout card. Preserve gaps and
    /// negative origins across displays. Partial archives have no desktop
    /// coordinates, so show their surviving viewers in reading order.
    public static func miniature(_ positions: [String?], in bounds: CGRect) -> [CGRect] {
        guard !positions.isEmpty, !bounds.isEmpty else { return [] }
        let frames = positions.compactMap(frame(ofPosition:))
        if frames.count != positions.count {
            let columns = Int(ceil(sqrt(Double(positions.count))))
            let rows = (positions.count + columns - 1) / columns
            let width = bounds.width / CGFloat(columns), height = bounds.height / CGFloat(rows)
            return positions.indices.map {
                CGRect(x: bounds.minX + CGFloat($0 % columns) * width,
                       y: bounds.maxY - CGFloat($0 / columns + 1) * height, width: width, height: height)
            }
        }
        let desktop = frames.reduce(CGRect.null) { $0.union($1) }
        let scale = min(bounds.width / desktop.width, bounds.height / desktop.height)
        return frames.map {
            CGRect(x: bounds.midX + ($0.minX - desktop.midX) * scale, y: bounds.midY + ($0.minY - desktop.midY) * scale,
                   width: $0.width * scale, height: $0.height * scale)
        }
    }

    /// Saved indices refer to all screens in system order. Check the whole
    /// layout before placing any window so a missing or excluded destination
    /// sends all viewers through the normal tiling path together.
    public static func restorationScreens<Screen: Equatable>(for viewers: [[String: Any]], screens: [Screen],
                                                            viewerScreens: [Screen]) -> [Screen]? {
        var destinations: [Screen] = []
        for viewer in viewers {
            let index = (viewer["screenIndex"] as? NSNumber)?.uintValue ?? 0
            guard index < UInt(screens.count) else { return nil }
            let screen = screens[Int(index)]
            guard viewerScreens.contains(screen) else { return nil }
            destinations.append(screen)
        }
        return destinations
    }

    /// The viewers of a saved layout that a study of `patientUID` keeps.
    ///
    /// `patients[i]` is the patient of `state[i]`, compared as
    /// -databaseOpenStudy: compares them (case, diacritics and width
    /// ignored): the whole layout would put another patient's series, window
    /// and zoom into the study's state. When the patient keeps only part of
    /// the layout, each of its entries loses the `layoutKeys`.
    public static func entries(of state: [NSDictionary], patients: [String], patientUID: String?) -> [NSDictionary] {
        var own: [NSDictionary] = []
        for i in 0..<min(state.count, patients.count)
        where (patients[i] as NSString).compare(patientUID ?? "", options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame {
            own.append(state[i])
        }
        if own.count == state.count { return own }

        return own.map { entry in
            let part = entry.mutableCopy() as! NSMutableDictionary
            part.removeObjects(forKeys: layoutKeys)
            return part
        }
    }
}
