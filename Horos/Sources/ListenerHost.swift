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

/// What the listener of the DCMTK adapter asks the application, on the threads
/// of its connections and associations: the database of each association,
/// where a C-MOVE goes, which commands are answered, how many associations at
/// once, and the threads, activity and notices the user sees.
final class ListenerHost: NSObject, IsiXDCMTKListenerHost, @unchecked Sendable {

    /// The listener's AE title, as configured and trimmed.
    private let aeTitle: [UInt8]

    init(aeTitle: String) {
        self.aeTitle = Array(aeTitle.utf8)
        super.init()
    }

    func database(forCallingAETitle callingAETitle: String) -> any IsiXDCMTKSCPDatabase {
        SCPDatabaseSession(callingAETitle: callingAETitle)
    }

    func moveDestination(forAETitle aeTitle: String, peerAddress: String?) -> IsiXDCMTKMoveDestination? {
        MoveDestinations.destination(forAETitle: aeTitle, peerAddress: peerAddress)
    }

    /// Read from the preferences and the nodes of Locations at each command:
    /// a change in either applies to the next one.
    func answersCommand(_ command: IsiXDCMTKListenerCommand, fromAddress peerAddress: String?) -> Bool {
        let preferences = PreferencesSource.process.preferences
        let command = Self.command(command)
        guard ListenerAcceptance.answers(command, findEnabled: preferences[NetworkPreferences.activateCFINDSCP],
                                         getEnabled: preferences[NetworkPreferences.activateCGETSCP]) else {
            ListenerLog.notice(ListenerAcceptance.turnedOffLogLine(command, peerAddress: peerAddress))
            return false
        }
        let scope = ListenerQueryScope(stored: preferences[NetworkPreferences.listenerQueryScope])
        guard ListenerAcceptance.answers(command, peerAddress: peerAddress, scope: scope,
                                         isOnLocalNetwork: XMLRPCServerAccess.isPrivateNetworkAddress,
                                         nodeAddresses: Self.registeredNodeAddresses) else {
            ListenerLog.notice(ListenerAcceptance.unansweredLogLine(command, peerAddress: peerAddress, scope: scope))
            return false
        }
        return true
    }

    /// The addresses of the active DICOM nodes of Locations. Those only found
    /// through Bonjour are left out: any computer may announce itself.
    private static func registeredNodeAddresses() -> [String] {
        DICOMNodeService.dicomNodes(sendOnly: false, queryRetrieveOnly: false, includesBonjour: false).compactMap(\.address)
    }

    var maximumConcurrentAssociations: UInt {
        UInt(ListenerLimits.maximumAssociations(configured: PreferencesSource.process.preferences[NetworkPreferences.maximumNumberOfConcurrentDICOMAssociations]))
    }

    func isListenerAETitle(_ calledAETitle: Data) -> Bool {
        ListenerAETitleRules.matches(called: Array(calledAETitle), configured: aeTitle)
    }

    func finalStatus(ofGet proposed: UInt16, completed: UInt, failed: UInt, warnings: UInt) -> UInt16 {
        UInt16(truncatingIfNeeded: HorosDIMSEPolicy.finalGetStatus(proposed: UInt(proposed), completed: completed, failed: failed,
                                                                   warnings: warnings, cancelled: false))
    }

    func associationEndedWithError(_ error: any Error, message: String) {
        // A remote abort, or a peer that stopped sending in the middle of a
        // message, ends only this association: its diagnostic stays in the
        // log, without a notice on the receiving Mac. The command of the cut
        // message is not handed to the host, and the rule does not ask for it.
        // The log has every end: a notice may be hidden, or already dismissed.
        ListenerLog.notice(message)
        guard ListenerAssociationEndRules.showsNotice(Self.endCondition(of: error), command: nil) else { return }
        DCMTKQueryRetrieveSCP.displayListenerError(message)
    }

    private static func endCondition(of error: any Error) -> ListenerEndCondition {
        switch IsiXDCMTKError.kind(ofError: error) {
        case .peerAbortedAssociation: return .peerAbort
        case .noDataAvailable: return .noDataAvailable
        default: return .other
        }
    }

    func startAssociationThread(_ thread: Thread, peer: String) {
        thread.name = NSLocalizedString("DICOM Services...", comment: "")
        thread.status = peer
        thread.supportsCancel = true
        ThreadsManager.default()?.addThreadAndStart(thread)
    }

    func association(_ peer: String, willServe command: IsiXDCMTKListenerCommand, secure: Bool) {
        Thread.current.status = "\(peer) \(Self.command(command).name)\(secure ? " TLS" : "") SCP..."
    }

    func associationDidEnd() {
        DatabaseIngest.process.requestImport()
    }

    private static func command(_ command: IsiXDCMTKListenerCommand) -> ListenerCommand {
        switch command {
        case .store: return .store
        case .find: return .find
        case .move: return .move
        case .get: return .get
        default: return .echo
        }
    }
}
