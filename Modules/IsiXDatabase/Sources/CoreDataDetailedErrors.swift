//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

public extension NSError {
    /// The errors Core Data put together in this one, which itself only says
    /// that they are several; none for an error that is a single one.
    ///
    /// They are read by the name Core Data gives them, not by
    /// `NSDetailedErrorsKey`: Foundation exports a constant of that name too,
    /// with another value ("NSDetailedErrorsKey"), and a program linked with
    /// Foundation before Core Data, as the application is, reads that one and
    /// finds nothing.
    var coreDataDetails: [NSError] {
        userInfo["NSDetailedErrors"] as? [NSError] ?? []
    }
}
