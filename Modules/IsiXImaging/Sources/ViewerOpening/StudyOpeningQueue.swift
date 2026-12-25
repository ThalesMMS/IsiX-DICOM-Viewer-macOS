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

/// Studies chosen together, opened one after the other in their order.
///
/// Some open at once; others wait, for their prior studies or for the headers
/// of their series, and open later. A window has one opening that waits, which
/// the next would replace: so a study that waits holds those after it, and
/// whoever ends the wait, by opening the study or by giving it up, does it in
/// `goOn(after:)`, which opens the next ones.
///
/// The rest stays closed when the person goes on to something else: another
/// opening is asked for (`givingWay`), or the study that waited no longer
/// stands when its wait ends, another row being selected. Only the end of a
/// wait asks: a study that opens selects the studies it shows in the list, its
/// prior one last, and that is no choice of the person.
@MainActor public final class StudyOpeningQueue<Study> {
    private var next: ArraySlice<Study>
    private var last: Study?
    private var isOpening = false
    private let open: (Study) -> Void
    private let waits: () -> Bool
    private let stands: (Study) -> Bool

    /// `open` opens a study or leaves it waiting, `waits` says whether an
    /// opening waits, and `stands` whether the study that waited is still the
    /// one the person is at.
    public init(_ studies: [Study], open: @escaping (Study) -> Void, waits: @escaping () -> Bool, stands: @escaping (Study) -> Bool) {
        next = studies[...]
        self.open = open
        self.waits = waits
        self.stands = stands
    }

    /// Whether no study is left to open and none waits.
    public var isOver: Bool { next.isEmpty && !waits() }

    /// Runs `ending`, the end of a wait, then opens the studies that follow, up
    /// to one that waits. The first opens whatever waits, and takes its place.
    public func goOn(after ending: () -> Void = {}) {
        isOpening = true
        defer { isOpening = false }
        // Before the end of the wait, which opens windows.
        if let last, !stands(last) { next = [] }
        ending()
        while last == nil || !waits(), let study = next.first {
            next.removeFirst()
            last = study
            open(study)
        }
    }

    /// Another opening is asked for: nil, the rest being given up, unless it
    /// is the queue itself that is opening a study.
    public func givingWay() -> StudyOpeningQueue? {
        if isOpening { return self }
        next = []
        return nil
    }
}
