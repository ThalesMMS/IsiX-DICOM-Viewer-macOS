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
import Synchronization

/// Keeps the Mac from sleeping for inactivity while the app works for a user
/// who may have gone: a retrieve, a send, a reception, an import, the writing
/// of a disc, the rebuild of a database. The connections of a transfer fall
/// when the Mac sleeps, and nothing takes them up again.
///
/// One activity of the system for all the work: it begins with the first and
/// ends some seconds after the last, so that the tasks of one transfer, which
/// follow each other, do not end and begin it each time. The display still
/// goes off, and the user's own Sleep and the lid still put the Mac to sleep.
public final class IdleSleepHold: Sendable {

    /// What says for itself, as often as it likes, whether it has work running.
    public enum Source: Sendable {
        /// The threads the Activity window lists.
        case activity
        /// The receptions the Dock icon shows.
        case reception
    }

    /// Begins the activity of the system and answers what ends it.
    public typealias Begin = @Sendable () -> @Sendable () -> Void
    /// Runs a body once some seconds have passed.
    public typealias Later = @Sendable (_ seconds: TimeInterval, _ body: @escaping @Sendable () -> Void) -> Void

    private struct State: Sendable {
        var sources: Set<Source> = []
        var bodies = 0
        /// Ends the activity of the system; nil while there is none.
        var finish: (@Sendable () -> Void)?
        /// Changes when work begins or the last ends: an end arranged before
        /// that does nothing.
        var turn = 0

        var isWorking: Bool { !sources.isEmpty || bodies > 0 }
    }

    /// The seconds between the end of the last work and that of the activity:
    /// longer than the pause of the automatic routing after a failed send.
    public static let settleSeconds: TimeInterval = 5

    /// The one of the app.
    public static let process = IdleSleepHold(begin: {
        let activity = SystemActivity(reason: "Transferring, importing or writing studies")
        return { activity.end() }
    }, later: { seconds, body in
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            body()
        }
    })

    private let state = Mutex(State())
    private let begin: Begin
    private let later: Later

    init(begin: @escaping Begin, later: @escaping Later) {
        self.begin = begin
        self.later = later
    }

    /// Whether the Mac is kept awake now.
    public var isHeld: Bool { state.withLock { $0.finish != nil } }

    /// `source` has work running, or none any more. Any thread.
    public func set(_ source: Source, isWorking: Bool) {
        change { state in
            if isWorking { state.sources.insert(source) } else { state.sources.remove(source) }
        }
    }

    /// Runs `body` with the Mac kept awake, for work no source tells of,
    /// however it ends.
    public func during<T>(_ body: () throws -> T) rethrows -> T {
        change { $0.bodies += 1 }
        defer { change { $0.bodies -= 1 } }
        return try body()
    }

    private func change(_ change: (inout State) -> Void) {
        let ending: Int? = state.withLock { state in
            let wasWorking = state.isWorking
            change(&state)
            guard state.isWorking != wasWorking else { return nil }
            state.turn += 1
            if state.isWorking {
                if state.finish == nil { state.finish = begin() }
                return nil
            }
            return state.turn
        }
        guard let ending else { return }
        later(Self.settleSeconds) { [self] in settle(ending) }
    }

    private func settle(_ turn: Int) {
        state.withLock { state in
            guard state.turn == turn else { return }
            state.finish?()
            state.finish = nil
        }
    }

    /// The activity as the system knows it. Nothing reads the token, and
    /// ProcessInfo takes it back on any thread, although its type does not say
    /// it is Sendable.
    private final class SystemActivity: @unchecked Sendable {
        private let token: any NSObjectProtocol

        init(reason: String) {
            token = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
        }

        func end() { ProcessInfo.processInfo.endActivity(token) }
    }
}
