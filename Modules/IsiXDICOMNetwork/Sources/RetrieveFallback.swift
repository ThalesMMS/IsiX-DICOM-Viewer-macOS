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

/// What a retrieve asks at the study or series level after its IMAGE level,
/// which asks only for what is not here, left something out.
///
/// The request of the node itself, the whole study, sends again everything
/// the IMAGE level had just brought and everything that was here before it.
/// With a confirmed listing the retrieve knows what is left, series by series:
///
/// - nothing the node can still send is left (what is missing arrived in
///   this retrieve, or the node declared it cannot send it): nothing is asked;
/// - part of the study is here or arrived: each series with something left
///   is asked by itself, at the SERIES level. A series none of which is here
///   brings nothing twice; one partly here, whose IMAGE level request
///   failed, has no other level to come by, and repeats its own instances only;
/// - nothing of the study is here, or the listing is not confirmed, or the
///   retrieve is of one series: the request of the node, as it always was.
public enum RetrieveFallback: Sendable, Equatable {
    /// The request of the node: its study, or its series.
    case whole
    /// These series of the study, each by a request of its own, in this order.
    case series([String])
    /// Nothing: no request can bring what is missing.
    case nothing
}
