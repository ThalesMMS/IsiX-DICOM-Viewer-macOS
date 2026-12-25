//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit

extension ViewerController {
    // Protect publication of the reference, never the processing operation
    // itself. Its owner may be waiting on the condition on another thread.
    private nonisolated static let processorsLockAccess = NSLock()

    nonisolated var horos_processorsLock: NSConditionLock? {
        get { Self.processorsLockAccess.withLock { _processorsLock } }
        set {
            var previous = newValue
            Self.processorsLockAccess.withLock { swap(&_processorsLock, &previous) }
            // A plugin may have provided a subclass with a reentrant deinit.
            withExtendedLifetime(previous) {}
        }
    }
    var horos_thickSlab: ThickSlabController? {
        get { _thickSlab.wrappedValue }
        set { _thickSlab.wrappedValue = newValue }
    }
}
