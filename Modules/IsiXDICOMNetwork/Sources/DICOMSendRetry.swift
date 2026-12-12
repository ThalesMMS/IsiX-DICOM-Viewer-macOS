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

/// What a send does with the files that did not arrive: tries them again
/// every `interval` seconds, a number of times or for a while, as the Send
/// sheet's «If sending fails» menu chose. A destination that drops in the
/// middle of a send, and comes back, then gets the rest without the user
/// sending again. The raw values are the menu's tags, which the preferences
/// keep.
public enum DICOMSendRetry: Int, Sendable, Hashable, CaseIterable {
    case never = 0
    case fiveTimes = 1
    case forOneHour = 2
    case forTwelveHours = 3

    /// The seconds between the end of a try that failed and the next one.
    public static let interval: TimeInterval = 30

    /// The choice the preference keeps; an unknown value tries again five
    /// times, as the menu does by default.
    public init(preference: Int) {
        self = DICOMSendRetry(rawValue: preference) ?? .fiveTimes
    }

    /// The most tries after the first, when the choice counts them.
    public var mostRetries: Int? {
        self == .fiveTimes ? 5 : nil
    }

    /// The time after the first failure within which a try may still start,
    /// when the choice is a while.
    public var period: TimeInterval? {
        switch self {
        case .forOneHour: return 3600
        case .forTwelveHours: return 12 * 3600
        case .never, .fiveTimes: return nil
        }
    }

    /// Whether another try follows, the send having made `tries` of them and
    /// its first having failed at `firstFailure`, when the next would start
    /// `interval` seconds after `now`.
    public func allowsAnotherTry(after tries: Int, firstFailure: TimeInterval, now: TimeInterval) -> Bool {
        switch self {
        case .never:
            return false
        case .fiveTimes:
            return tries - 1 < (mostRetries ?? 0)
        case .forOneHour, .forTwelveHours:
            return now + Self.interval - firstFailure <= (period ?? 0)
        }
    }
}
