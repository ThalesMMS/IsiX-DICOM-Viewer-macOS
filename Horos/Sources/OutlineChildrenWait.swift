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

/// The wait of an outline whose data source asks a node for the children of a
/// row.
///
/// AppKit asks for a study's series in the middle of expanding its row, and
/// the data source waits for them in a modal session, which keeps delivering
/// main-queue work and the timers of the common modes. A reload or a new list
/// arriving then changes the rows under that expansion: AppKit raises "should
/// not be expanded already!" when the answer comes, asks for the children
/// again, or gives them to the row that took the study's place. So what
/// changes the rows waits with it, and runs once AppKit has finished.
@MainActor final class OutlineChildrenWait {
    private var waits = 0
    private var held: [(key: String?, work: @MainActor () -> Void)] = []

    var isWaiting: Bool { waits > 0 }

    func begin() {
        waits += 1
    }

    func end() {
        waits -= 1
        guard waits == 0, !held.isEmpty else { return }
        // Not here: AppKit is still expanding the row that asked. From the run
        // loop, not the main queue: a list made again may ask a node for
        // children, whose modal session would leave that queue unserved.
        onMainRunLoop { [self] in runHeldWork() }
    }

    /// Keeps `work` for the end of the wait; once, for work named by `key`,
    /// however many times it is asked for.
    func hold(once key: String? = nil, _ work: @escaping @MainActor () -> Void) {
        if key != nil, held.contains(where: { $0.key == key }) { return }
        held.append((key, work))
    }

    private func runHeldWork() {
        // A later expansion began first; its end runs this.
        guard waits == 0 else { return }
        let work = held
        held = []
        work.forEach { $0.work() }
    }
}
