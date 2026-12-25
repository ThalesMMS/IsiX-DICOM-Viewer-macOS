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
import OSLog
import Testing
@testable import IsiXDICOMNetwork

/// What the system log shows of the commands the listener refuses, read back
/// from the log itself.
struct ListenerLogTests {

    /// The lines of this process that hold `mark`, as the log shows them.
    private func logged(holding mark: String) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let start = store.position(date: Date(timeIntervalSinceNow: -60))
        return try store.getEntries(at: start, matching: NSPredicate(format: "composedMessage CONTAINS %@", mark))
            .compactMap { ($0 as? OSLogEntryLog)?.composedMessage }
    }

    @Test func aRefusalReadsWholeInTheSystemLog() throws {
        let mark = UUID().uuidString
        let lines = [ListenerAcceptance.turnedOffLogLine(.get, peerAddress: "192.0.2.7"),
                     ListenerAcceptance.unansweredLogLine(.find, peerAddress: "192.0.2.8", scope: .registeredNodes)]
        for line in lines { ListenerLog.notice("\(mark) \(line)") }
        // The same text without the public mark, as the argument of an NSLog is.
        let control = UUID().uuidString
        Logger(subsystem: ListenerLog.subsystem, category: ListenerLog.category).notice("\(control, privacy: .public): \(lines[1])")

        #expect(try logged(holding: mark) == lines.map { "\(mark) \($0)" })
        #expect(try logged(holding: control) == ["\(control): <private>"])
    }

    @Test func aRefusalNamesTheCommandTheAddressAndTheReason() {
        #expect(ListenerAcceptance.turnedOffLogLine(.get, peerAddress: "192.0.2.7")
            == "DICOM listener: C-GET from 192.0.2.7 refused: it is turned off in Preferences > Listener")
        #expect(ListenerAcceptance.unansweredLogLine(.find, peerAddress: "192.0.2.8", scope: .registeredNodes)
            == "DICOM listener: C-FIND from 192.0.2.8 refused: no active DICOM node of Preferences > Locations has that address "
                + "(Preferences > Listener > Answer queries from)")
        #expect(ListenerAcceptance.unansweredLogLine(.move, peerAddress: nil, scope: .localNetwork)
            == "DICOM listener: C-MOVE from an unknown address refused: the address is not on the local network "
                + "(Preferences > Listener > Answer queries from)")
    }
}
