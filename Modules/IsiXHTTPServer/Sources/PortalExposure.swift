//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Who the web portal shows the studies to, by the three switches of its
/// settings that decide it.
public struct PortalExposure: Equatable, Sendable {
    public var isOn: Bool
    /// "Require user authentication".
    public var requiresSignIn: Bool
    /// The two-step sign-in, which asks for an account by itself.
    public var requiresSecondFactor: Bool

    public init(isOn: Bool, requiresSignIn: Bool, requiresSecondFactor: Bool) {
        self.isOn = isOn
        self.requiresSignIn = requiresSignIn
        self.requiresSecondFactor = requiresSecondFactor
    }

    /// Whoever reaches the port sees every study, without an account.
    public var isOpenToEveryone: Bool { isOn && !requiresSignIn && !requiresSecondFactor }

    /// Whether the user has to confirm a change of the switches to `next`:
    /// when it opens to everyone a portal that was not. One already open was
    /// confirmed, or is how its user has it.
    public func needsConfirmation(toBecome next: PortalExposure) -> Bool {
        next.isOpenToEveryone && !isOpenToEveryone
    }
}
