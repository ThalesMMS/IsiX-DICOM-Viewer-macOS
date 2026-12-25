//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// How the person asked for a series to be opened: the command chosen in Open
/// Special and the Option key. The browser says the command only while it runs,
/// and the key is that of the last event. An opening that waits (for the prior
/// studies, for headers, for the studies of a workspace) takes the request
/// before it waits and carries it: what was asked then holds, whatever is
/// pressed or released meanwhile.
public struct ViewerOpeningRequest: Equatable, Sendable {
    /// Open Special > Sub-Selection.
    public var subSelection: Bool
    /// Open Special > Reparsed Series.
    public var reparsed: Bool
    /// The Option key, which asks for both.
    public var option: Bool

    public init(subSelection: Bool, reparsed: Bool, option: Bool) {
        self.subSelection = subSelection
        self.reparsed = reparsed
        self.option = option
    }

    /// Whether the images are chosen, from, to and one in how many, before they load.
    public var choosesImages: Bool { subSelection || option }
    /// Whether a single series is offered cut into its 3D or 4D sub-series.
    public var cutsSeries: Bool { reparsed || option }

    /// The request once a sheet answered the Option key. The click that closed
    /// the sheet is the last event by then, and an opening that does not wait
    /// asks nothing more for the key either.
    public var withoutOption: ViewerOpeningRequest {
        ViewerOpeningRequest(subSelection: subSelection, reparsed: reparsed, option: false)
    }
}
