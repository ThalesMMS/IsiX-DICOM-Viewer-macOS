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

// A request of the 2D viewer's Set Pixels sheet, as values: which pixels get
// which value, and the fills it makes, one per image. The app runs
// the fills on its images side by side and waits for them.

/// What the Set Pixels sheet asks, and the fills it takes.
public struct ROISetPixelsJob: Sendable, Equatable {
    /// Which ROIs the pixels are set in.
    public enum Scope: Sendable, Equatable {
        /// The ROIs called as the selected one.
        case sameNameAsSelected
        /// Every ROI.
        case everyROI
        /// The whole of every image, ROIs or not.
        case everyPixel

        /// The choice of the sheet's radio buttons by tag: 1 every ROI, 2 every
        /// pixel, anything else the ROIs with the selected one's name.
        public init(tag: Int) {
            switch tag {
            case 1: self = .everyROI
            case 2: self = .everyPixel
            default: self = .sameNameAsSelected
            }
        }
    }

    public var scope: Scope
    /// Whether the ROIs of the current time point also fill the same image
    /// of every time point.
    public var propagateIn4D: Bool
    /// Whether the pixels outside the ROIs are set, rather than those inside.
    public var outside: Bool
    /// Only the pixels between these values are set.
    public var minValue: Float
    public var maxValue: Float
    /// The value they get.
    public var newValue: Float
    /// Whether they get back the value read from disk instead.
    public var revert: Bool

    public init(scope: Scope, propagateIn4D: Bool, outside: Bool, minValue: Float, maxValue: Float,
                newValue: Float, revert: Bool) {
        self.scope = scope
        self.propagateIn4D = propagateIn4D
        self.outside = outside
        self.minValue = minValue
        self.maxValue = maxValue
        self.newValue = newValue
        self.revert = revert
    }

    /// One writer per image. The indexes refer to the ROI list of the same
    /// slice in the source time point. An empty list means the whole image.
    public struct Fill: Sendable, Equatable {
        public let movie: Int
        public let slice: Int
        public let rois: [Int]

        public init(movie: Int, slice: Int, rois: [Int]) {
            self.movie = movie
            self.slice = slice
            self.rois = rois
        }
    }

    /// Whole images use the outside of an empty region, regardless of the
    /// inside/outside button left selected on the sheet.
    public var fillsOutside: Bool { scope == .everyPixel || outside }

    /// A region may be absent on individual slices, but there must be a
    /// matching target somewhere before an outside fill can change anything.
    /// Propagated ROIs use corresponding slices. Whole images use each time
    /// point's own length, including slices absent from the source.
    public func fills(movie: Int, sliceCounts: [Int], roiNames: [[String?]], selectedName: String?) -> [Fill] {
        guard sliceCounts.indices.contains(movie) else { return [] }
        let movies = propagateIn4D ? sliceCounts.indices : movie..<(movie + 1)
        if scope == .everyPixel {
            return movies.flatMap { index in
                (0..<max(0, sliceCounts[index])).map { Fill(movie: index, slice: $0, rois: []) }
            }
        }
        let targets = roiNames.prefix(max(0, sliceCounts[movie])).map { names in
            names.indices.filter { scope == .everyROI || Self.sameName(names[$0], selectedName) }
        }
        guard targets.contains(where: { !$0.isEmpty }) else { return [] }
        var fills: [Fill] = []
        for (slice, rois) in targets.enumerated() where outside || !rois.isEmpty {
            for index in movies where slice < sliceCounts[index] {
                fills.append(Fill(movie: index, slice: slice, rois: rois))
            }
        }
        return fills
    }

    /// Two names written the same, code unit by code unit; false when either
    /// is missing.
    static func sameName(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a.utf16.elementsEqual(b.utf16)
    }
}
