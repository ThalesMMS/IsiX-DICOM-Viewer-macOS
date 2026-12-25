//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The links that arrived while the links are turned off, until the user
/// answers whether to turn them on.
///
/// The question is asked once: a link that arrives while it is on screen joins
/// the ones it is about, and the one answer decides all of them. Accepted, they
/// are carried out in the order they came; refused, none is, and the next link
/// asks again.
public struct LinksAwaitingActivation<Link> {
    /// The links the question is about, in the order they came.
    public private(set) var links: [Link] = []

    public init() {}

    /// Keeps `link` for the answer. True when the question has to be asked,
    /// false when it is on screen already and has one more link to name.
    public mutating func hold(_ link: Link) -> Bool {
        links.append(link)
        return links.count == 1
    }

    /// The user answered: the links to carry out, in order. None is held any more.
    public mutating func decide(accepted: Bool) -> [Link] {
        defer { links = [] }
        return accepted ? links : []
    }
}
