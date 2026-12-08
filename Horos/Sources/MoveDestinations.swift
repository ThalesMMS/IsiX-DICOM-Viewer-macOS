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
import IsiXDICOMNetwork
import IsiXPreferences

/// Where the listener sends what a C-MOVE asks for: the node of Locations (or
/// of Bonjour) whose AE title, or failing that whose name, is the move
/// destination. Asked by the move context of the DCMTK adapter, on the
/// association's thread, when the C-MOVE starts.
@objc(HorosMoveDestinations)
final class MoveDestinations: NSObject {
    /// `peerAddress`, the numeric address of the peer that asked for the
    /// C-MOVE, chooses among nodes that share the title (MoveDestinationRule);
    /// the log says when the title is shared and which node was used.
    @objc(destinationForAETitle:peerAddress:)
    static func destination(forAETitle title: String, peerAddress: String?) -> IsiXDCMTKMoveDestination? {
        let nodes = DICOMNodeService.dicomNodes(sendOnly: false, queryRetrieveOnly: false)
        guard let choice = MoveDestinationRule.choice(of: title, aeTitles: nodes.map(\.aeTitle),
                                                      names: nodes.map { $0["name"]?.stringValue },
                                                      addresses: nodes.map(\.address), peerAddress: peerAddress),
              let host = nodes[choice.index].address else { return nil }
        let node = nodes[choice.index]
        if let line = MoveDestinationRule.ambiguityLogLine(title: title, choice: choice, peerAddress: peerAddress,
                                                           nodeName: node.nodeDescription, host: host, port: node.port) {
            NSLog("%@", line)
        }
        let syntaxes = MoveSubOperationSyntaxes.proposed(withoutJPEG: PreferencesSource.process.preferences[NetworkPreferences.moveWithoutJPEG])
        return IsiXDCMTKMoveDestination(host: host, port: Int32(truncatingIfNeeded: node.port), transferSyntaxes: syntaxes)
    }
}
