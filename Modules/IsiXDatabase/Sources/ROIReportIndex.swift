//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The ROI reports of a study by what each is filed under, its comment:
/// "<SOP Instance UID>-<frame>". Each report is read once, when the index is
/// made, however many images are asked for afterwards.
public struct ROIReportIndex<Report> {
    private let filed: [String?: [Report]]

    public init(_ reports: [Report], name: (Report) -> String?) {
        filed = Dictionary(grouping: reports, by: name)
    }

    /// The reports filed under `name`, in the order they were given: more than
    /// one when several were made of the image. Those without a comment are
    /// filed under nil, the name of an image without a UID.
    public func reports(filedUnder name: String?) -> [Report] {
        filed[name] ?? []
    }
}
