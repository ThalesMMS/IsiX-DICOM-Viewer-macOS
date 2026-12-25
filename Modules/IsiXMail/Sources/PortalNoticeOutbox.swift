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

/// One email that tells an account of the portal of studies: what is needed
/// to write it again, not the email itself.
public struct PortalNotice: Codable, Equatable, Sendable {
    /// The account, as its database names it.
    public let account: String
    /// The Study Instance UIDs, each once, in order.
    public let studies: [String]
    public let firstAttempt: Date
    /// What the address of the list of new studies asks for; nil for a notice
    /// a person sent.
    public let listing: String?
    /// What the person who sent it wrote, and the account that shared the
    /// studies, when there is one.
    public let text: String?
    public let sender: String?

    public init(account: String, studies: some Sequence<String>, firstAttempt: Date, listing: String? = nil,
                text: String? = nil, sender: String? = nil) {
        self.account = account
        self.studies = Set(studies).sorted()
        self.firstAttempt = firstAttempt
        self.listing = listing
        self.text = text
        self.sender = sender
    }

    /// The same studies told to the same account, whatever the email says.
    fileprivate struct Subject: Hashable {
        let account: String
        let studies: [String]
    }
    fileprivate var subject: Subject { Subject(account: account, studies: studies) }
}

extension PortalMailFailure {
    /// The same email would meet the same answer: a refusal of the server, an
    /// address no server takes, or settings that wait for a person. Anything
    /// else may pass by itself: no connection, or a server that is busy.
    public var isFinal: Bool {
        switch self {
        case .noServer, .noPassword:
            return true
        case .connection, .mailApplication:
            return false
        case let .smtp(error):
            switch error {
            case .serverError, .startTLSUnsupported, .noSupportedAuthentication:
                return true
            default:
                return error.isInvalidArgument
            }
        }
    }
}

extension PortalMailReport {
    /// The line of a study told of, in the portal's log. `isKept`: the notice
    /// waits to be sent again.
    public func noticeLogMessage(isKept: Bool) -> String {
        if let failure {
            return "notification email not sent: \(failure.logText)" + (isKept ? "; it will be sent again" : "")
        }
        switch route {
        case .server: return "notification email sent"
        case .mailApplication, .none: return "notification email handed to the Mail application"
        }
    }
}

/// The notices that have not left yet, in a file that outlives the application.
///
/// A notice is written before it is sent and leaves the list when the email is
/// accepted or refused for good, so one that was on its way when the
/// application quit is sent by the next launch. The others are sent again until
/// they are `ageLimit` old: a study told of later than that is no news.
public final class PortalNoticeOutbox: Sendable {
    public static let ageLimit: TimeInterval = 48 * 60 * 60

    private struct State {
        /// Nil until the file is read.
        var notices: [PortalNotice]?
        var onTheirWay: Set<PortalNotice.Subject> = []
    }

    private let file: URL?
    private let state = Mutex(State())

    /// `file` need not exist. Without one the notices last as long as the process.
    public init(file: URL?) {
        self.file = file
    }

    /// `notice` is about to be sent, for the first time or again. It takes the
    /// place of the one that told the same studies to the same account.
    public func begin(_ notice: PortalNotice) {
        change { state, notices in
            state.onTheirWay.insert(notice.subject)
            notices.removeAll { $0.subject == notice.subject }
            // Studies without an identity cannot be found to be told of again.
            if !notice.studies.isEmpty { notices.append(notice) }
        }
    }

    /// The email of `notice` ended, with `failure` or accepted. Whether the
    /// notice is kept to be sent again.
    public func end(_ notice: PortalNotice, failure: PortalMailFailure?) -> Bool {
        change { state, notices in
            state.onTheirWay.remove(notice.subject)
            if failure?.isFinal ?? true { notices.removeAll { $0.subject == notice.subject } }
            return notices.contains { $0.subject == notice.subject }
        }
    }

    /// The notices to send again at `date`, the oldest first, without those
    /// still on their way. Those too old are forgotten.
    public func due(at date: Date) -> [PortalNotice] {
        change { state, notices in
            // Either way, should the clock have been set back.
            notices.removeAll { abs(date.timeIntervalSince($0.firstAttempt)) >= Self.ageLimit && !state.onTheirWay.contains($0.subject) }
            return notices.filter { !state.onTheirWay.contains($0.subject) }.sorted { $0.firstAttempt < $1.firstAttempt }
        }
    }

    private func change<Answer: Sendable>(_ body: (inout State, inout [PortalNotice]) -> Answer) -> Answer {
        state.withLock { state in
            let before = state.notices ?? read()
            var notices = before
            let answer = body(&state, &notices)
            state.notices = notices
            if notices != before { write(notices) }
            return answer
        }
    }

    private func read() -> [PortalNotice] {
        guard let file, let data = try? Data(contentsOf: file) else { return [] }
        do {
            return try JSONDecoder().decode([PortalNotice].self, from: data)
        } catch {
            NSLog("Web portal: the notices to send again could not be read: %@", error.localizedDescription)
            return []
        }
    }

    private func write(_ notices: [PortalNotice]) {
        guard let file else { return }
        do {
            if notices.isEmpty {
                try FileManager.default.removeItem(at: file)
            } else {
                try JSONEncoder().encode(notices).write(to: file, options: .atomic)
                // It names accounts and studies: for this user alone.
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        } catch CocoaError.fileNoSuchFile where notices.isEmpty {
        } catch {
            NSLog("Web portal: the notices to send again could not be kept: %@", error.localizedDescription)
        }
    }
}
