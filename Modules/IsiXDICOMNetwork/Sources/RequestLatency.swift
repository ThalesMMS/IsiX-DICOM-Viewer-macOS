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

extension URLSessionTaskMetrics {
    /// How long the server took to begin its answer, from the request to the
    /// first byte of the response the task ended with: what tells how busy it
    /// is. The time to the end of the transfer tells the size of the object,
    /// and the time since the task began also counts the wait for a connection.
    /// Nil when the system did not measure it.
    public var timeToFirstByte: TimeInterval? {
        guard let last = transactionMetrics.last(where: { $0.resourceFetchType == .networkLoad }),
              let asked = last.requestStartDate, let answered = last.responseStartDate, answered > asked else { return nil }
        return answered.timeIntervalSince(asked)
    }
}
