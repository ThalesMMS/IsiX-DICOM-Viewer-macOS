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

/// Whose queries and retrieves the DICOM listener answers. This Mac is always
/// answered, and what is sent here (C-ECHO, C-STORE) is taken from any
/// address, whatever the choice. The numbers are the stored ones, and the tags
/// of the pop-up of the Listener pane.
public enum ListenerQueryScope: Int, CaseIterable, Sendable {
    /// The nodes of Locations, by their addresses. A node only found through
    /// Bonjour is not one: any computer may announce itself.
    case registeredNodes = 0
    /// The private and link-local addresses.
    case localNetwork = 1
    /// Any computer that reaches this Mac.
    case anyAddress = 2

    /// The choice a stored number is: the nodes of Locations for a number no
    /// choice has.
    public init(stored: Int) {
        self = ListenerQueryScope(rawValue: stored) ?? .registeredNodes
    }
}

/// What the first launch that has the choice of whose queries the listener
/// answers stores.
///
/// The listener used to answer the queries of any address. A new installation
/// starts with the nodes of Locations; one from before, of an earlier version
/// or carried over from Horos, keeps answering any address, so that the
/// computers that query it today still can, and the Listener pane says so.
///
/// It is told what the user's own preferences hold before the launch writes
/// anything there. Something always is stored: the launch after this one finds
/// preferences too, and could not tell a new installation by them.
public enum ListenerQueryScopeMigration {
    /// The keys every launch stores, of any version and of Horos. Other keys
    /// may be there before the first launch, set by an administrator.
    static let launchMarks = [ReconstructionPreferences.undoQueueSize.name, ApplicationPreferences.startCount.name]

    /// The choice to store, given the user's own preferences by key; nil once
    /// one is stored.
    public static func scope(toStoreIn stored: [String: Any]) -> ListenerQueryScope? {
        guard stored[NetworkPreferences.listenerQueryScope.name] == nil else { return nil }
        return launchMarks.contains { stored[$0] != nil } ? .anyAddress : .registeredNodes
    }
}
