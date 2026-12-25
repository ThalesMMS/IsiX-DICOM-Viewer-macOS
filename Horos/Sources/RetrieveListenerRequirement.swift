//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXDICOMNetwork

/// Whether a retrieval needs the DICOM listener to be running.
///
/// A C-MOVE asks the remote node to send the study to a separate application
/// entity, so something has to be listening for it: our own DICOM listener, or
/// an explicit move destination that is somebody else's.
///
/// A WADO retrieval is a C-FIND followed by plain HTTP GETs. Nothing listens for
/// those, and refusing them when the listener is off left a user who runs no SCP
/// unable to retrieve at all.
///
/// C-GET stores sub-operations on its existing association with a request-owned
/// storage context, independently of either plaintext or TLS listeners.
@objc(HorosRetrieveListenerRequirement)
public final class RetrieveListenerRequirement: NSObject {
    static let cMove = DICOMRetrieveMode.cMove.rawValue
    static let cGet = DICOMRetrieveMode.cGet.rawValue
    static let wado = DICOMRetrieveMode.wado.rawValue
    static let dicomweb = DICOMRetrieveMode.dicomWeb.rawValue

    /// Whether one retrieval, in this mode and with this destination, needs it.
    @objc(listenerRequiredForRetrieveMode:moveDestination:)
    public static func listenerRequired(forRetrieveMode mode: Int,
                                        moveDestination: String?) -> Bool {
        switch mode {
        case wado, dicomweb:
            return false
        case cGet:
            return false
        default:
            // A move destination names some other application entity to receive
            // the study, so our own listener is not the one that has to be up.
            return (moveDestination ?? "").isEmpty
        }
    }

    /// Whether every retrieval in a batch needs it, so a caller can refuse a
    /// batch that cannot produce anything without also refusing the nodes in it
    /// that could have.
    @objc(listenerRequiredForEveryRetrieveMode:)
    public static func listenerRequired(forEveryRetrieveMode modes: [NSNumber]) -> Bool {
        listenerRequired(forEveryRetrieveMode: modes, moveDestination: nil)
    }

    /// The same for a batch sent to `moveDestination`, nil or empty when that
    /// is this computer: another node receives it on a listener of its own.
    static func listenerRequired(forEveryRetrieveMode modes: [NSNumber], moveDestination: String?) -> Bool {
        guard !modes.isEmpty else { return false }
        return modes.allSatisfy {
            listenerRequired(forRetrieveMode: $0.intValue, moveDestination: moveDestination)
        }
    }

    /// The retrieve mode of a stored node, with the defaults
    /// `DICOMNodeService` applies when it normalises one: a missing
    /// `retrieveMode` means C-MOVE unless the legacy `CGET` flag is set.
    @objc(retrieveModeForServer:)
    public static func retrieveMode(forServer server: [String: Any]) -> Int {
        if let stored = server["retrieveMode"] as? NSNumber {
            return stored.intValue
        }
        if let stored = server["retrieveMode"] as? String, !stored.isEmpty {
            return (stored as NSString).integerValue
        }
        if let legacy = server["CGET"] as? NSNumber, legacy.boolValue {
            return cGet
        }
        if let legacy = server["CGET"] as? String, (legacy as NSString).boolValue {
            return cGet
        }
        return cMove
    }

    /// Whether any node the user has configured would need it, so the query
    /// window can warn about the nodes that are actually affected rather than
    /// whenever the listener happens to be off. A missing `Activated` means
    /// activated, again following `DICOMNodeService`. A node with Query &
    /// Retrieve off (`QR`, missing means on) only receives sends or answers the
    /// worklist: the window never retrieves from it.
    @objc(listenerRequiredForServers:)
    public static func listenerRequired(forServers servers: [[String: Any]]?) -> Bool {
        guard let servers else { return false }
        func flag(_ value: Any?) -> Bool {
            (value as? NSNumber)?.boolValue ?? (value as? String).map { ($0 as NSString).boolValue } ?? true
        }
        return servers.contains { server in
            guard flag(server["Activated"]), flag(server["QR"]) else { return false }
            return listenerRequired(forRetrieveMode: retrieveMode(forServer: server),
                                    moveDestination: nil)
        }
    }
}
