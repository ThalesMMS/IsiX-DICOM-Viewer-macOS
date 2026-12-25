/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Cocoa
import IsiXDICOMNetwork
import IsiXKeychain
import IsiXPreferences
import Synchronization

/// The "Connecting to..." window of a request made on the main thread, which
/// keeps the main run loop going while the request waits. Off the main
/// thread there is none, and every call does nothing.
final class QueryProgressWindow: @unchecked Sendable {
    private var wait: WaitRendering?

    init?(message: String, showWindow: Bool = false) {
        guard Thread.isMainThread else { return nil }
        MainActor.assumeIsolated {
            let window = WaitRendering(message)
            window?.setCancel(true)
            if showWindow { window?.showWindow(nil) }
            window?.start()
            wait = window
        }
    }

    func run() {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { _ = wait?.run() }
    }

    var aborted: Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { wait?.aborted() ?? false }
    }

    func end() {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            wait?.end()
            wait = nil
        }
    }
}

/// An association and what its request sends, handed to the thread that runs
/// the request while the thread that asked waits for it.
///
/// `@unchecked Sendable`: the adapter's objects are not Sendable. The thread
/// that asked does not touch the request again, and uses the association
/// only once the request's thread has let it go, or to close the transport of
/// an association it gives up on, which the adapter allows from any thread.
private struct AssociationHandOff<Request>: @unchecked Sendable {
    let association: IsiXDCMTKAssociation
    let request: Request
}

/// A failure of an association, as the notices and the log say it.
struct AssociationFailure: Error {
    /// What failed, as the notice and the log title it. A closed set: the log
    /// writes it as it is, so it cannot take text from a peer or a request.
    enum Category: String {
        case query = "DICOM Network Failure (query)"
        case secureQuery = "DICOM Network Failure (TLS query)"
        case peerAddress = "DICOM Network Failure"
        case verification = "DICOM Verification Failed"
    }

    let category: Category
    /// The category as the notice titles it, in the user's language. The log
    /// keeps the fixed text.
    var localizedCategory: String {
        switch category {
        case .query: return NSLocalizedString("DICOM Network Failure (query)", comment: "notice of a failed DICOM association: what failed")
        case .secureQuery: return NSLocalizedString("DICOM Network Failure (TLS query)", comment: "notice of a failed DICOM association: what failed")
        case .peerAddress: return NSLocalizedString("DICOM Network Failure", comment: "notice of a failed DICOM association: what failed")
        case .verification: return category.rawValue
        }
    }
    /// The step that failed with its DCMTK condition, a status, or the
    /// diagnosis of the connection: codes, counts, the peer's address and
    /// paths of files the app named itself (the TLS set-up, a received file),
    /// never a value of the request's identifier or of a received object.
    let reason: String
    /// How far the association went and what it stopped on, for the row of a
    /// node that is being verified.
    var evidence = NodeVerificationEvidence(step: .association)
    /// The node refused the Storage contexts of a C-GET in every form: no
    /// other request of the retrieve gets around it.
    var refusedInEveryForm = false
    /// A C-GET that failed, or ended with sub-operations missing, whose
    /// failure has a notice of its own. The C-GET tells a failure of the
    /// exchange as it ends. A shortfall, in a retrieve whose listing is
    /// confirmed, the retrieve tells once it has ended, in its summary, after
    /// the level and the rounds that ask for it again; in one whose listing
    /// is not, the C-GET tells it as it ends. The association's notice, one
    /// for each request, repeated that notice as a failure of the query
    /// besides it: it is logged, and not told.
    var toldByGet = false
    /// The reason in the user's language when it is a sentence of the app,
    /// as the diagnosis of a connection is; nil for a condition of the toolkit.
    var translatedReason: String?
    /// The reason as the notice gives it: in the user's language when it is
    /// a sentence of the app, and a condition of the toolkit as it is.
    var localizedReason: String {
        refusedInEveryForm
            ? NSLocalizedString(GetStorageRoles.refusedInEveryFormReason,
                                comment: "notice of a C-GET the node refused in the three forms of role selection")
            : translatedReason ?? reason
    }
}

/// The association of a C-GET was released because the node accepted none of
/// its Storage presentation contexts, and another follows that proposes them
/// with other roles: not a failure to tell yet.
private struct StorageRolesRefused: Error {}

/// What the adapter's NSErrors say of a DCMTK condition; Swift sees them as Error.
extension Error {
    /// The DCMTK condition is good(), though not EC_Normal.
    var isGoodCondition: Bool { ((self as NSError).userInfo[IsiXDCMTKConditionGoodKey] as? NSNumber)?.boolValue ?? false }
    var conditionKind: IsiXDCMTKConditionKind { IsiXDCMTKError.kind(ofError: self as NSError) }
    /// "mmmm:cccc text", as the logs and notices give a condition.
    var conditionDescription: String { IsiXDCMTKError.conditionDescription(ofError: self as NSError) }
    var conditionText: String { (self as NSError).userInfo[IsiXDCMTKConditionTextKey] as? String ?? localizedDescription }
}

/// The DIMSE associations of a node: verification, C-FIND, C-MOVE and C-GET,
/// what to say when they fail, and the progress of a retrieve. What DCMTK
/// does for them is in Adapters/DCMTK/IsiXDCMTKQueryRetrieveSCU.
extension DCMTKQueryNode {
    private static let associationNumber = Atomic<Int32>(0)

    /// Where a query that failed with no window to show it is said.
    static let applicationNotices = ApplicationNetworkNotices.process

    /// Marks the condition of a C-GET whose failure has a notice of its own.
    /// See `AssociationFailure.toldByGet`.
    static let toldByGetKey = "IsiXGetFailureTold"

    /// Keeps `failure` for the retrieve nobody asked for by hand that is under
    /// way, which tells it once it has ended; false outside one. What the C-MOVE
    /// or C-GET answered (`ofTransfer`) says more than a listing or an
    /// association that failed, and takes its place.
    @discardableResult
    private func keepQuietly(_ failure: String, ofTransfer: Bool = false) -> Bool {
        guard let quietFailure else { return false }
        quietFailure.modify { if ofTransfer || $0 == nil { $0 = failure } }
        return true
    }

    /// `failure`, marked as told by the C-GET: the association that carried
    /// the request logs it and does not tell it again as a failed query.
    private static func toldByGet(_ failure: NSError) -> NSError {
        NSError(domain: failure.domain, code: failure.code, userInfo: failure.userInfo.merging([toldByGetKey: true]) { $1 })
    }

    /// Verbose output, as the service class users have always had it on: the
    /// progress of the association, its negotiation and the command of each
    /// response. The datasets exchanged are not part of it. The service class
    /// users printed them on every request: the identifier of each C-FIND,
    /// C-MOVE and C-GET, which holds the values of the keys asked (a patient's
    /// name, ID and birth date, an accession number), and what the peer
    /// answered. The standard output of an application started from a
    /// terminal or by a script is on screen or in a transcript, so they are
    /// printed only while the user default of
    /// `NetworkPreferences.dumpsDICOMDatasets` asks for them.
    static let verboseAssociations = true

    private static func standardError(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }

    private static func errmsg(_ text: String) {
        standardError("DCMTKQueryNode: \(text)\n")
    }

    /// The node's settings as the description of a failure gives them.
    var nodeConfigurationDescription: String {
        DicomNodeConfiguration.description(forServer: extraParameters() as? [String: Any] ?? [:], callingAETitle: callingAETitle)
    }

    // MARK: Verification

    /// Locations' Verify, which reaches it by name through a Foundation-only
    /// runtime bridge: its preference pane lives below this executable.
    @objc(verifyDICOMServer:)
    class func verifyDICOMServer(_ server: [AnyHashable: Any]?) -> Bool {
        if DICOMwebSources.isDICOMwebServer(server) {
            if Thread.isMainThread {
                let success = QueryNodeShared(false)
                let done = DispatchSemaphore(value: 0)
                // The node's settings as Locations gave them; nothing changes them.
                let parameters = UncheckedSendableBox(server)
                let wait = QueryProgressWindow(message: NSLocalizedString("Verifying DICOMweb...", comment: ""), showWindow: true)
                let worker = ActivityThread.startUnlisted(name: "DICOMweb verification") { _ in
                    autoreleasepool {
                        success.modify { $0 = verifyDICOMServer(parameters.value) }
                        done.signal()
                    }
                }
                while done.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
                    wait?.run()
                    if wait?.aborted == true { worker.cancel() }
                }
                wait?.end()
                return success.current
            }
            do {
                try DICOMwebSources.client(forServer: server, timeout: 10).verify()
                return true
            } catch {
                return false
            }
        }
        return verificationEvidence(ofServer: server) == nil
    }

    /// The C-ECHO of a DIMSE node, for the row that shows it: nil when the
    /// node answered, otherwise how far the verification went and the
    /// condition it stopped on.
    class func verificationEvidence(ofServer server: [AnyHashable: Any]?) -> NodeVerificationEvidence? {
        let address = server?["Address"] as? String ?? "", title = server?["AETitle"] as? String ?? ""
        let port = Self.int32(server?["Port"])
        guard !address.isEmpty, !title.isEmpty, port > 0, port <= 65535 else { return NodeVerificationEvidence(step: .node) }
        let node = self.init(dataset: nil, callingAET: UserDefaults.defaultAETitle(), calledAET: title, hostname: address,
                             port: port, transferSyntax: Self.int32(server?["TransferSyntax"]), compression: 0,
                             extraParameters: server)
        if node.setupNetwork(service: .verification, identifier: nil) { return nil }
        return node.verificationEvidence ?? NodeVerificationEvidence(step: .association)
    }

    /// -intValue of a property-list value: a number or a text.
    static func int32(_ value: Any?) -> Int32 {
        if let number = value as? NSNumber { return number.int32Value }
        if let text = value as? String { return (text as NSString).intValue }
        return 0
    }

    // MARK: The association

    /// The association for `service`, the service itself with `identifier`,
    /// and its release: shared by verification, query and retrieve. Says what
    /// failed in the notices panel, unless verifying or given up, and answers
    /// whether it all went through. `quietly` is for an attempt that another
    /// follows when it fails (the IMAGE level of a retrieve, before the series
    /// or study level): its failure is logged and not told, since a notice
    /// for a request the peer refused stood over a retrieve that then arrived.
    @discardableResult
    func setupNetwork(service: QueryRetrieveService, identifier: DICOMQueryIdentifier?, destination: String? = nil,
                      quietly: Bool = false) -> Bool {
        autoreleasepool {
            var succeed = true
            let completed = endedNormally(HorosObjCException.caught {
                succeed = service.isGet ? associateForGet(service: service, identifier: identifier, quietly: quietly)
                    : associate(service: service, identifier: identifier, destination: destination, quietly: quietly, storageRoles: nil).succeeded
            })
            return completed && succeed
        }
    }

    /// The node as what is remembered of the Storage contexts of a C-GET
    /// names it: where it listens and the AE title it is called by.
    var getStorageRoleNode: GetStorageRoleNode {
        GetStorageRoleNode(host: _hostname ?? "", port: Int(_port), calledAETitle: calledAETitle ?? "")
    }

    /// The association of a C-GET, which receives its images on Storage
    /// presentation contexts of its own association. A node that accepts the
    /// association and none of them, proposed in the SCP role as the standard
    /// asks, is asked again on a new association with both roles, then without
    /// role selection; the form it accepts is where the next C-GET to it starts.
    private func associateForGet(service: QueryRetrieveService, identifier: DICOMQueryIdentifier?, quietly: Bool) -> Bool {
        // A retrieve whose node refused every form asks it no other C-GET:
        // the answer is the same, at the cost of the associations and of a notice.
        if getRetrieveRefusal?.asksAgain == false {
            NSLog("---- C-GET: not asked, the node refused every form of the Storage presentation contexts earlier in this retrieve")
            return false
        }
        let node = getStorageRoleNode
        var attempts = GetStorageRoleMemory.process.attempts(for: node)
        while true {
            let proposed = attempts.current
            let attempt = associate(service: service, identifier: identifier, destination: nil, quietly: quietly, storageRoles: attempts)
            GetStorageRoleMemory.process.record(attempt.negotiation, proposing: proposed, to: node)
            guard !_abortAssociation, !Thread.current.isCancelled, HorosDICOMGlobalAbortRequested() == 0,
                  attempts.advance(after: attempt.negotiation) else { return attempt.succeeded }
            // The forms are fixed texts: nothing of the node or of the request.
            NSLog("---- C-GET: the node accepted no Storage presentation context proposed %@; asking again %@",
                  proposed.logName, attempts.current.logName)
        }
    }

    /// One association. `storageRoles` is of a C-GET: the form its Storage
    /// contexts are proposed in, and whether another follows if the node
    /// refuses them all; the answer says what the node made of them.
    private func associate(service: QueryRetrieveService, identifier: DICOMQueryIdentifier?, destination: String?, quietly: Bool,
                           storageRoles: GetStorageRoleAttempts?) -> (succeeded: Bool, negotiation: GetStorageNegotiation) {
        let verbose = Self.verboseAssociations
        let verifying = service == .verification
        var negotiation = GetStorageNegotiation.notAssociated
        verificationEvidence = nil
        _abortAssociation = false
        let preferences = PreferencesSource.process.preferences
        let wait = QueryProgressWindow(message: String(format: NSLocalizedString("Connecting to %@...", comment: ""), _hostname ?? ""))
        let uniqueStringID = "\(getpid()).\(Self.associationNumber.wrappingAdd(1, ordering: .relaxed).oldValue).\(Int32.random(in: 0...Int32.max))"
        let host = _hostname ?? "", called = calledAETitle ?? ""
        var succeed = true
        var association: IsiXDCMTKAssociation?
        // A C-GET that asks for its videos again releases this association first.
        var released = false
        do {
            let parameters = IsiXDCMTKAssociationParameters()
            parameters.callingAETitle = callingAETitle
            parameters.calledAETitle = calledAETitle
            parameters.peerHost = host
            parameters.peerPort = _port
            parameters.abstractSyntax = service.rawValue
            if service.isGet {
                parameters.preferredTransferSyntax = ListenerPreferredSyntax.transferSyntax(code: preferences[NetworkPreferences.preferredSyntaxForIncoming])
            }
            if let storageRoles { parameters.getStorageRoles = storageRoles.current.rawValue }
            if verifying {
                // A C-ECHO exchanges no dataset: its context names the
                // uncompressed transfer syntaxes only, not the list the
                // queries and retrieves propose.
                parameters.presentationContexts = [
                    IsiXDCMTKPresentationContext(identifier: UInt8(VerificationProposal.identifier),
                                                 abstractSyntax: VerificationProposal.abstractSyntax,
                                                 transferSyntaxes: VerificationProposal.transferSyntaxes),
                ]
            }
            parameters.acseTimeout = self.association.acseTimeout
            parameters.dimseTimeout = self.association.dimseTimeout
            parameters.connectionTimeout = preferences[NetworkPreferences.dicomConnectionTimeout]
            parameters.verbose = verbose
            parameters.dumpsDatasets = preferences[NetworkPreferences.dumpsDICOMDatasets]
            if self.association.secureConnection {
                prepareSecureTransport(parameters, uniqueStringID: uniqueStringID)
            }

            do {
                association = try IsiXDCMTKAssociation(parameters: parameters)
            } catch let error as NSError {
                let category: AssociationFailure.Category = (error.userInfo[IsiXDCMTKSecureTransportKey] as? NSNumber)?.boolValue == true ? .secureQuery
                    : (error.userInfo[IsiXDCMTKPeerAddressKey] as? NSNumber)?.boolValue == true ? .peerAddress : .query
                let step: NodeVerificationEvidence.Step = category == .secureQuery ? .secureSetup : category == .peerAddress ? .node : .association
                throw AssociationFailure(category: category, reason: error.localizedDescription,
                                         evidence: NodeVerificationEvidence(step: step, condition: error.localizedDescription))
            }
            guard let association else { throw AssociationFailure(category: .query, reason: "no association") }

            // Asked for on a thread of its own, so that the window can be
            // cancelled and this thread's cancellation stops waiting for it.
            var condition = waitFor(association: association, wait: wait)
            if !association.hasAssociation && condition == nil {
                // No association, and no reason given.
                condition = IsiXDCMTKError.error(for: .illegalParameter)
            }
            // Otherwise the reason the request came back with: overwriting it
            // made a closed port, an unknown host name, a refused association
            // and a blocked local network all report "Illegal parameter".
            if condition != nil { wait?.end() }

            if let failure = condition, !failure.isGoodCondition {
                // The DICOM condition is the same for a closed port, an unknown
                // name, a firewall and a denied Local Network permission:
                // the diagnosis establishes which it was.
                let what = failure.conditionKind == .associationRejected ? "Association Rejected : " : "Association Request Failed : "
                let diagnosis = NetworkDiagnosis.diagnoseFailure(
                    toHost: host, port: Int(_port), condition: what + failure.conditionDescription)
                throw AssociationFailure(category: .query, reason: diagnosis.sentence, evidence: NodeVerificationEvidence(
                    step: .association, condition: failure.conditionDescription, rejection: association.rejectionReason,
                    connectError: diagnosis.connectError), translatedReason: diagnosis.localizedSentence)
            }
            if storageRoles != nil {
                negotiation = GetStorageNegotiation(associated: true, serviceAccepted: association.acceptsAbstractSyntax(service.rawValue),
                                                    acceptedStorageContexts: Int(association.acceptedGetStorageContextCount))
            }
            if association.acceptedPresentationContextCount == 0 {
                Self.errmsg("No Acceptable Presentation Contexts")
                // The node accepted the association: it is released, not left
                // for the closing socket to end as a lost connection.
                wait?.end()
                _ = association.releaseAssociation()
                throw AssociationFailure(category: .query, reason: "No acceptable presentation contexts",
                                         evidence: NodeVerificationEvidence(step: .presentationContexts))
            }
            if negotiation == .storageRefused {
                // Nothing can arrive on this association, so the C-GET is not
                // sent on it. The node accepted it: it is released, not aborted.
                wait?.end()
                if verbose { print("Releasing Association") }
                if let failure = association.releaseAssociation(), verbose {
                    Self.errmsg("Association Release Failed:\n\(failure.conditionDescription)")
                }
                if storageRoles?.anotherFollows == true { throw StorageRolesRefused() }
                if let storageRoles { getRetrieveRefusal?.record(negotiation, endOf: storageRoles) }
                // And for the retrieve of several studies this one is part of.
                if let storageRoles { getBatchRefusal?.record(negotiation, endOf: storageRoles, by: getStorageRoleNode) }
                throw AssociationFailure(category: .query, reason: GetStorageRoles.refusedInEveryFormReason, refusedInEveryForm: true)
            }

            let dataset = identifier?.dataset()
            switch service {
            case .verification:
                var status: UInt16 = 0xffff
                condition = association.echo(withStatus: &status)
                if condition == nil && status != 0 {
                    throw AssociationFailure(category: .verification, reason: String(format: "C-ECHO returned status 0x%04x", status),
                                             evidence: NodeVerificationEvidence(step: .echo, status: status))
                }
                if let failure = condition {
                    succeed = false
                    verificationEvidence = NodeVerificationEvidence(step: .echo, condition: failure.conditionDescription)
                }
            case .findStudyRoot:
                if condition == nil {
                    if let dataset { condition = find(on: association, identifier: dataset, wait: wait) }
                    else { condition = IsiXDCMTKError.error(for: .illegalParameter) }
                    wait?.end()
                }
            case .moveStudyRoot:
                condition = dataset.map { cMove(on: association, identifier: $0, destination: destination, quietly: quietly) }
                    ?? IsiXDCMTKError.error(for: .illegalParameter)
            case .getStudyRoot, .getPatientStudyOnly:
                condition = dataset.map { cGet(on: association, parameters: parameters, identifier: $0, quietly: quietly, released: &released) } ?? IsiXDCMTKError.error(for: .illegalParameter)
            case .getPatientRoot:
                NSLog("Q/R SCU bad Abstract Sytnax: %@", service.rawValue)
            }

            // Tear down the association.
            if released {
                // Nothing is left to tear down. What the C-GET told is not told again.
                if let failure = condition {
                    throw AssociationFailure(category: .query, reason: "SCU Failed " + failure.conditionDescription,
                                             toldByGet: (failure as NSError).userInfo[Self.toldByGetKey] != nil)
                }
            } else if condition == nil {
                if _abortAssociation {
                    if verbose { print("Aborting Association") }
                    if let failure = association.closeTransportConnection() {
                        if verbose { Self.errmsg("Association Abort Failed:\n\(failure.conditionDescription)") }
                        throw AssociationFailure(category: .query, reason: "Association Abort Failed " + failure.conditionDescription)
                    }
                } else {
                    if verbose { print("Releasing Association") }
                    if let failure = association.releaseAssociation() {
                        if verbose { Self.errmsg("Association Release Failed:\n\(failure.conditionDescription)") }
                        throw AssociationFailure(category: .query, reason: "Association Release Failed " + failure.conditionDescription,
                                                 evidence: NodeVerificationEvidence(step: .release, condition: failure.conditionDescription))
                    }
                }
            } else if let failure = condition, failure.conditionKind == .peerRequestedRelease {
                Self.errmsg("Protocol Error: peer requested release (Aborting)")
                if verbose { print("Aborting Association") }
                let reason = "Protocol Error: peer requested release (Aborting) " + failure.conditionDescription
                if let abort = association.closeTransportConnection(), verbose { Self.errmsg("Association Abort Failed:\n\(abort.conditionDescription)") }
                throw AssociationFailure(category: .query, reason: reason,
                                         toldByGet: (failure as NSError).userInfo[Self.toldByGetKey] != nil)
            } else if let failure = condition, failure.conditionKind == .peerAbortedAssociation {
                if verbose { print("Peer Aborted Association") }
                // A C-MOVE or C-GET the peer aborted has no answer: it told its
                // notice itself, and its retrieve must not take it as delivered
                // and ask the same node again at once.
                if service == .moveStudyRoot || service.isGet { succeed = false }
                // A C-FIND it aborted, or whose connection it closed, has part of
                // its answers, which stay in the list: a list that says nothing
                // of it reads as all the node has.
                if service == .findStudyRoot {
                    let reason = "The peer aborted the association of a C-FIND: " + failure.conditionDescription
                    if let abort = association.closeTransportConnection(), verbose { Self.errmsg("Association Abort Failed:\n\(abort.conditionDescription)") }
                    guard listsForRetrieve else {
                        throw AssociationFailure(category: .query, reason: reason, translatedReason: "\(NetworkDiagnosis.retrieveExplanation(failure.conditionText, in: .main)) "
                            + NSLocalizedString("The list of what was found may be incomplete.", comment: "notice of a query the DICOM node aborted, after why it failed"))
                    }
                    // The retrieve tells how it ended, whatever its listing gave.
                    NSLog("---- retrieve listing: the peer aborted the association of a C-FIND: %@", failure.conditionDescription)
                    succeed = false
                }
            } else if let failure = condition {
                if verbose {
                    Self.errmsg("SCU Failed:\n\(failure.conditionDescription)")
                    print("Aborting Association")
                }
                let reason = "SCU Failed " + failure.conditionDescription
                if let abort = association.closeTransportConnection(), verbose { Self.errmsg("Association Abort Failed:\n\(abort.conditionDescription)") }
                throw AssociationFailure(category: .query, reason: reason,
                                         toldByGet: (failure as NSError).userInfo[Self.toldByGetKey] != nil)
            }
        } catch is StorageRolesRefused {
            // Another association follows: nothing is told, and nothing waits.
            succeed = false
        } catch {
            let failure = error as? AssociationFailure ?? AssociationFailure(category: .query, reason: "\(error)")
            // The whole configuration, in a fixed order, so the report from a
            // machine that works and the report from one that does not differ
            // only where the configurations do.
            // The notice is read by the user: its title line, the sentences of
            // the app and the settings are in their language. The log below
            // keeps the fixed texts.
            let response = "\(called)  /  \(host):\(_port)\r\r\(failure.localizedCategory)\r\(failure.localizedReason)\r\r\(nodeConfigurationDescription)"
            // A refusal of every form is told from a quiet attempt too: no level follows it.
            if quietly && !failure.refusedInEveryForm {
                NSLog("---- %@: %@ (another level follows)", failure.category.rawValue, failure.reason)
            } else if !verifying && !_abortAssociation && !Thread.current.isCancelled {
                if showErrorMessageValue {
                    let held = failure.refusedInEveryForm && getBatchRefusal?.hold(notice: response, of: getStorageRoleNode) == true
                    if !held && !failure.toldByGet { Self.postNotice(NSLocalizedString("Query Failed (1)", comment: ""), response) }
                    // Held: in a retrieve of several studies the refusal of every
                    // form is the batch's to tell, once it has ended, in one
                    // notice with how many of them the node did not send.
                    if failure.refusedInEveryForm { getRetrieveRefusal?.markTold() }
                } else if !keepQuietly(response) {
                    Self.applicationNotices.notify(title: NSLocalizedString("Query Failed (1)", comment: ""), description: response, name: "autoquery")
                }
            } else if failure.refusedInEveryForm && !verifying,
                      getBatchRefusal?.hold(notice: response, of: getStorageRoleNode) == true {
                // Given up meanwhile, as a turn of a queued retrieve that
                // yields is: nothing is told now, and the batch keeps the
                // notice. The turn that resumes does not ask the node again, so
                // this is the only notice of the refusal there will be; without
                // it the batch ended with these items told as incomplete and
                // nothing said of why. A batch given up for good tells nothing.
                getRetrieveRefusal?.markTold()
            }
            NSLog("---- DCMTKQueryNode failed: %@", failure.reason)
            // The evidence of the echo itself, when it has one, says more
            // than the abort that followed it.
            if verifying && verificationEvidence == nil { verificationEvidence = failure.evidence }
            succeed = false
            Thread.sleep(forTimeInterval: 0.05)
        }
        wait?.end()
        // The association's network, association and TLS layer are destroyed
        // two minutes after this, when no thread can be using them any more.
        association = nil
        if self.association.secureConnection { removeSecureTransportFiles(uniqueStringID: uniqueStringID) }
        return (succeed, negotiation)
    }

    /// Asks for the association on a thread, and waits for it while the
    /// window runs, until it answers or is given up: then DUL_NETWORKCLOSED.
    private func waitFor(association: IsiXDCMTKAssociation, wait: QueryProgressWindow?) -> (any Error)? {
        let worker = WorkerWait()
        let outcome = QueryNodeShared<(any Error)?>(nil)
        let requested = AssociationHandOff(association: association, request: ())
        // DCMTK blocks the thread that asks for the association until the
        // peer answers or the connection times out: a thread of its own.
        ActivityThread.startUnlisted(name: "DCMTKQueryNode ASC_requestAssociation") { [self] _ in
            autoreleasepool {
                if !_abortAssociation {
                    let condition = requested.association.request()
                    outcome.modify { $0 = condition }
                }
                // After cancellation, close through the public transport API.
                // DCMTK's A-ABORT handshake otherwise waits up to a minute for an
                // unresponsive peer.
                if _abortAssociation && requested.association.hasAssociation {
                    _ = requested.association.closeTransportConnection()
                }
            }
            worker.ended()
        }
        return waitFor(worker, wait: wait) ? outcome.current : IsiXDCMTKError.error(for: .networkClosed)
    }

    /// Waits for the thread of a request while the window runs, until the
    /// thread ends or the request is given up: false then, and nothing else is
    /// asked on this association.
    private func waitFor(_ worker: WorkerWait, wait: QueryProgressWindow?) -> Bool {
        func givenUp() -> Bool {
            (wait?.aborted ?? false) || _abortAssociation || Thread.current.isCancelled || HorosDICOMGlobalAbortRequested() != 0
        }
        worker.wait(turn: { wait?.run() }, givenUp: givenUp)
        guard givenUp() else { return true }
        _abortAssociation = true
        return false
    }

    /// Writes what DCMTK's TLS layer reads, under a name of this association.
    private func prepareSecureTransport(_ parameters: IsiXDCMTKAssociationParameters, uniqueStringID: String) {
        association.prepareSecureTransport(parameters, host: _hostname, port: _port, aeTitle: calledAETitle, uniqueStringID: uniqueStringID)
    }

    private func removeSecureTransportFiles(uniqueStringID: String) {
        DICOMAssociationSettings.removeSecureTransportFiles(host: _hostname, port: _port, aeTitle: calledAETitle, uniqueStringID: uniqueStringID)
    }

    // MARK: C-FIND

    /// The C-FIND on a thread of its own, waited for as the association is.
    private func find(on association: IsiXDCMTKAssociation, identifier: IsiXDCMTKDataset, wait: QueryProgressWindow?) -> (any Error)? {
        let worker = WorkerWait()
        let outcome = QueryNodeShared<(any Error)?>(nil)
        let found = AssociationHandOff(association: association, request: identifier)
        ActivityThread.startUnlisted(name: "CFind Thread") { [self] _ in
            autoreleasepool {
                _ = endedNormally(HorosObjCException.caught {
                    outcome.modify { $0 = findSCU(on: found.association, identifier: found.request) }
                })
            }
            worker.ended()
        }
        return waitFor(worker, wait: wait) ? outcome.current : IsiXDCMTKError.error(for: .networkClosed)
    }

    /// Sends the C-FIND; each match becomes a child, until the list is cut at
    /// its limit: the node is then asked to stop, and its search went through
    /// for what the list has. A failure status is said.
    private func findSCU(on association: IsiXDCMTKAssociation, identifier: IsiXDCMTKDataset) -> (any Error)? {
        let result = association.find(withIdentifier: identifier) { [self] match in
            addChild(match)
            return cutAt == nil
        }
        let stoppedAtLimit = cutAt != nil && result.status == 0xfe00
        lastQuerySucceededValue = result.conditionGood && (result.status == 0x0000 || stoppedAtLimit)
        if result.condition == nil && result.status != 0x0000 && result.status != 0xff00 && !stoppedAtLimit {
            // A status that refuses the request, as a peer that does not answer
            // this level gives, is not a failure of the moment: a retrieve can
            // go on without that listing, and is then judged by the peer's counters.
            lastQueryStatus = result.status
            lastQueryNotImplementedValue = RetrieveListing.refuses(findStatus: result.status)
            var response = "\(calledAETitle ?? "(null)")  /  \(_hostname ?? "(null)"):\(_port)\r\r" + result.statusText
            if let detail = result.statusDetail { response += "\r\r\r" + detail }
            if listsForRetrieve && lastQueryNotImplementedValue {
                // The level, the status and its name: none is a value of the request.
                NSLog("---- retrieve listing: the node refused the C-FIND at the %@ level with status %@ (%@)",
                      identifier.utf8Value(.queryRetrieveLevel) ?? "(null)", RetrieveListing.text(ofStatus: Int(result.status)),
                      result.statusText)
            } else if showErrorMessageValue && !_abortAssociation {
                Self.postNotice(NSLocalizedString("Query Failed (2)", comment: ""), response)
            } else if !keepQuietly(response) {
                Self.applicationNotices.notify(title: NSLocalizedString("Query Failed (2)", comment: ""), description: response, name: "autoquery")
            }
        }
        return result.condition
    }

    // MARK: C-MOVE and C-GET

    /// The instances a request names at the IMAGE level, nil when it names
    /// none, and the series it names.
    static func requestedInstances(_ request: IsiXDCMTKDataset?) -> (instances: [String]?, series: String) {
        guard let request else { return ([], "") }
        return QueryIdentifiers.requestedInstances(level: request.utf8Value(.queryRetrieveLevel),
                                                   series: request.utf8Value(.seriesInstanceUID),
                                                   sopInstanceUIDs: request.utf8Values(.sopInstanceUID))
    }

    /// The place in a study of a request for the instances it is missing, on
    /// the request's thread, and the thread of the retrieve whose bar shows it.
    ///
    /// @unchecked Sendable: made on the retrieve's thread and read on the
    /// request's; a thread's progress is written from other threads as it is
    /// read by Activity.
    final class RetrievePartReport: @unchecked Sendable {
        static let key = "IsiXRetrievePartReport"
        private let owner: Thread
        private let part: RetrievePartProgress

        init(owner: Thread, part: RetrievePartProgress) {
            self.owner = owner
            self.part = part
        }

        /// Shows on the retrieve's thread how much of the study is here: never
        /// less than it showed, a retrieve that resumes begins where it stopped.
        func report(accounted: UInt, finished: UInt) {
            guard let whole = part.ofWhole(accounted: accounted, finished: finished) else { return }
            let fraction = CGFloat(whole.done) / CGFloat(whole.total)
            guard fraction >= owner.progress else { return }
            owner.progress = fraction
            ActivityProgressCount.set(done: whole.done, total: whole.total, on: owner)
        }
    }

    /// The progress of a retrieval, as a fraction of the sub-operations the
    /// peer has accounted for.
    static func reportProgress(accounted: UInt, finished: UInt) {
        let thread = Thread.current
        // A request for what a study is missing runs on a thread of its own:
        // the bar is the retrieve's, and shows the study.
        if let part = thread.threadDictionary[RetrievePartReport.key] as? RetrievePartReport {
            part.report(accounted: accounted, finished: finished)
            return
        }
        thread.progress = CGFloat(RetrieveProgress.fraction(accounted: accounted, finished: finished))
        ActivityProgressCount.set(done: Int(finished), total: Int(accounted), on: thread)
    }

    /// Updates `progress` and the bar after a response or a wait.
    private func reportRetrieveProgress(_ progress: inout RetrieveProgress, requested: (instances: [String]?, series: String),
                                        counted: Bool, accounted: UInt, finished: UInt) {
        let shown = progress.update(counted: counted, accounted: accounted, finished: finished) {
            guard let inventory = currentRetrieveInventory(), inventory.inventoryConfirmed else { return nil }
            let arrivals = inventory.arrivals(requested: requested.instances ?? [], series: requested.series)
            guard let received = arrivals.first, let asked = arrivals.last else { return nil }
            return (UInt(max(0, received)), UInt(max(0, asked)))
        }
        if let shown { Self.reportProgress(accounted: shown.accounted, finished: shown.finished) }
    }

    /// The Failed SOP Instance UID List of a response: what the peer said it
    /// cannot send. `status` is the final status of the request that named
    /// them: what a request the peer failed names is not asked again by the
    /// second pass of this retrieve.
    private func recordFailedIdentifiers(_ failed: String?, status: UInt) {
        guard let failed, let inventory = currentRetrieveInventory() else { return }
        for uid in failed.components(separatedBy: "\\") where !uid.isEmpty { inventory.recordPeerFailedUID(uid, requestStatus: status) }
    }

    /// The C-MOVE and C-GET operations under way in the process, by node.
    static let retrieveOperations = RetrieveOperationsUnderWay()

    /// One C-MOVE, unless this node is already being moved. Listed among the
    /// moves while it runs, so that a new query does not let it go.
    private func cMove(on association: IsiXDCMTKAssociation, identifier: IsiXDCMTKDataset, destination: String?, quietly: Bool) -> (any Error)? {
        Self.retrieveOperations.run(for: self) { moveSCU(on: association, identifier: identifier, destination: destination, quietly: quietly) } ?? nil
    }

    private func moveSCU(on association: IsiXDCMTKAssociation, identifier: IsiXDCMTKDataset, destination: String?, quietly: Bool) -> (any Error)? {
        let showErrorMessageValue = showErrorMessageValue && !quietly
        guard association.acceptsAbstractSyntax(QueryRetrieveService.moveStudyRoot.rawValue) else {
            return IsiXDCMTKError.error(for: .noPresentationContext)
        }
        let requested = Self.requestedInstances(identifier)
        var progress = RetrieveProgress()
        // What goes to another node does not pass through this listener, whatever
        // else it is receiving.
        let arriving = destination == nil || destination == UserDefaults.defaultAETitle() ? currentRetrieveInventory() : nil
        let result = association.move(withIdentifier: identifier, destination: destination,
                                      arrivals: arriving.map { inventory in { UInt(inventory.receptionActivity) } },
                                      unseenTimeout: MoveInactivity.unseenLimit) { counted, accounted, finished in
            reportRetrieveProgress(&progress, requested: requested, counted: counted, accounted: UInt(accounted), finished: UInt(finished))
        }
        // The wait looks at the listing once a second: what arrived since its last look.
        if progress.listingShown { reportRetrieveProgress(&progress, requested: requested, counted: false, accounted: 0, finished: 0) }
        let status = UInt(result.status), completed = UInt(result.completed), failed = UInt(result.failed)
        let warnings = UInt(result.warnings), remaining = UInt(result.remaining)
        countOfSuboperations = completed + failed + warnings + remaining
        countOfSuccessfulSuboperations = completed
        let inventory = currentRetrieveInventory()
        // What the node answered, and only that: an operation that ended on a
        // condition (an aborted association, a time that ran out) has no answer,
        // and its zero counters are not those of a request that ended clean.
        if result.condition == nil {
            inventory?.record(operation: "C-MOVE", status: status, completed: completed, failed: failed, warnings: warnings, remaining: remaining)
        }
        recordFailedIdentifiers(result.failedSOPInstanceUIDs, status: status)
        if Thread.current.isCancelled { reportRetrieveCancellation("C-MOVE", confirmed: result.conditionGood && result.status == 0xfe00) }
        if let condition = result.condition {
            NSLog("---- C-MOVE failed: %@", condition.conditionText)
            if showErrorMessageValue && !Thread.current.isCancelled {
                // As for C-GET: the meaning in the user's language when it is
                // recognised, the DCMTK text in the log line above.
                let reason = NetworkDiagnosis.retrieveExplanation(condition.conditionText, in: .main)
                Self.postNotice(NSLocalizedString("Move Failed", comment: ""), "\(reason)\r\r\(nodeConfigurationDescription)")
                retrieveFailureTold = true
            }
            keepQuietly(NetworkDiagnosis.retrieveExplanation(condition.conditionText, in: .main), ofTransfer: true)
        } else {
            let completion = RetrieveCompletion(operation: "C-MOVE", status: status, statusText: result.moveStatusText,
                                                completed: completed, failed: failed, warnings: warnings, remaining: remaining)
            // A C-MOVE that could not send everything ends on a warning, not a
            // failure, and the association is released as if nothing were
            // missing. The counts are the only thing that says otherwise, so
            // they are what is reported - and the retrieval is not turned into
            // an error, because an image-level retrieve counts an error as a
            // failed request and would ask the study or the series over again.
            if !completion.everythingArrived {
                result.printResponse()
                NSLog("---- %@", completion.summary)
                // The notice in the user's language; the log above in English.
                if showErrorMessageValue && inventory?.inventoryConfirmed != true && !Thread.current.isCancelled {
                    Self.postNotice(NSLocalizedString("Move Failed", comment: ""), "\(completion.localizedSummary)\r\r\(nodeConfigurationDescription)")
                    retrieveFailureTold = true
                }
                keepQuietly(completion.localizedSummary, ofTransfer: true)
            }
        }
        return result.condition
    }

    /// One C-GET, unless this node is already being moved; listed among the
    /// moves while it runs.
    private func cGet(on association: IsiXDCMTKAssociation, parameters: IsiXDCMTKAssociationParameters, identifier: IsiXDCMTKDataset,
                      quietly: Bool, released: inout Bool) -> (any Error)? {
        Self.retrieveOperations.run(for: self) {
            getSCU(on: association, parameters: parameters, identifier: identifier, quietly: quietly, released: &released)
        } ?? nil
    }

    /// The rest of a C-GET whose node named instances it did not send: the videos
    /// among them, which had no context in their transfer syntax, come on an
    /// association that proposes one for each (GetVideoPass). `association` is
    /// released before, as the node would close it for idling. What the node
    /// answered to both, as one answer.
    private func askForVideos(after first: GetVideoPass.Answer, on association: IsiXDCMTKAssociation, parameters: IsiXDCMTKAssociationParameters,
                              identifier: IsiXDCMTKDataset, into database: DicomDatabase?, released: inout Bool) -> GetVideoPass.Answer {
        let listed = currentRetrieveInventory()?.expectedInstances ?? [:], asked = Self.requestedInstances(identifier).series
        let requests = GetVideoPass.requests(after: first, nodeTakesVideos: association.acceptsVideosOfGet) {
            listed[$0] ?? (asked.isEmpty ? nil : asked)
        }
        guard !requests.isEmpty, !_abortAssociation, !Thread.current.isCancelled, HorosDICOMGlobalAbortRequested() == 0,
              let study = identifier.utf8Value(.studyInstanceUID), association.releaseAssociation() == nil else { return first }
        released = true
        parameters.getsVideosAlone = true
        guard let videos = try? IsiXDCMTKAssociation(parameters: parameters), waitFor(association: videos, wait: nil) == nil,
              videos.hasAssociation else { return first }
        var whole = first
        if videos.acceptsAbstractSyntax(QueryRetrieveService.getStudyRoot.rawValue), videos.acceptsVideosOfGet {
            for request in requests where !Thread.current.isCancelled {
                let result = videos.get(withIdentifier: QueryIdentifiers.retrieve(instances: request.instances, series: request.series, study: study).dataset(),
                                        storage: { SCPDatabaseSession(callingAETitle: $0, receiver: database) }, progress: { _, _, _ in },
                                        incoming: { DatabaseIngest.process.requestImport(of: database) })
                guard result.condition == nil else { break }
                whole = GetVideoPass.merged(whole, with: GetVideoPass.Answer(result), to: request)
            }
        }
        NSLog("---- C-GET: %lu instance(s) the node did not send were asked for again, with a context for each video syntax; %lu came",
              UInt(requests.reduce(0) { $0 + $1.instances.count }), first.failed - whole.failed)
        if videos.releaseAssociation() != nil { _ = videos.closeTransportConnection() }
        return whole
    }

    private func getSCU(on association: IsiXDCMTKAssociation, parameters: IsiXDCMTKAssociationParameters, identifier: IsiXDCMTKDataset,
                        quietly: Bool, released: inout Bool) -> (any Error)? {
        let showErrorMessageValue = showErrorMessageValue && !quietly
        countOfSuboperations = 0
        countOfSuccessfulSuboperations = 0
        guard association.acceptsAbstractSyntax(QueryRetrieveService.getStudyRoot.rawValue) else {
            return IsiXDCMTKError.error(for: .noPresentationContext)
        }
        let requested = Self.requestedInstances(identifier)
        var progress = RetrieveProgress()
        let database = retrieveDatabase
        let result = association.get(withIdentifier: identifier, storage: { SCPDatabaseSession(callingAETitle: $0, receiver: database) },
                                     progress: { counted, accounted, finished in
            reportRetrieveProgress(&progress, requested: requested, counted: counted, accounted: UInt(accounted), finished: UInt(finished))
        }, incoming: {
            // The stores land in the incoming folder, as the listener's do.
            DatabaseIngest.process.requestImport(of: database)
        })
        var answer = GetVideoPass.Answer(result)
        if result.condition == nil {
            answer = askForVideos(after: answer, on: association, parameters: parameters, identifier: identifier, into: database, released: &released)
        }
        let status = answer.status, completed = answer.completed, failed = answer.failed
        let warnings = answer.warnings, remaining = answer.remaining
        countOfSuboperations = completed + failed + warnings + remaining
        countOfSuccessfulSuboperations = completed
        let inventory = currentRetrieveInventory()
        // What the node answered, and only that: an operation that ended on a
        // condition (an aborted association, a time that ran out) has no answer,
        // and its zero counters are not those of a request that ended clean.
        if result.condition == nil {
            inventory?.record(operation: "C-GET", status: status, completed: completed, failed: failed, warnings: warnings, remaining: remaining)
        }
        recordFailedIdentifiers(answer.failedUIDs.joined(separator: "\\"), status: status)
        // Only C-GET: its stores arrive on this association, so what did not
        // arrive is known here. What the node named is what it said failed.
        var onlyUnoffered = false
        if result.conditionGood && !Thread.current.isCancelled, let inventory, let instances = requested.instances {
            onlyUnoffered = inventory.recordUnsent(requested: instances, series: requested.series, status: status,
                                                   failed: failed, remaining: remaining, named: answer.failedUIDs)
        }
        if Thread.current.isCancelled { reportRetrieveCancellation("C-GET", confirmed: result.conditionGood && status == 0xfe00) }
        var condition = result.condition
        if let failure = result.condition {
            NSLog("---- C-GET failed: %@", failure.conditionText)
            if showErrorMessageValue && !Thread.current.isCancelled {
                // The notice says what the condition means in the user's
                // language when the diagnosis recognises it; the DCMTK text
                // itself stays in the log line above.
                let reason = NetworkDiagnosis.retrieveExplanation(failure.conditionText, in: .main)
                Self.postNotice(NSLocalizedString("Get Failed", comment: ""), "\(reason)\r\r\(nodeConfigurationDescription)")
                retrieveFailureTold = true
                // Told, with the listing confirmed or not: the association
                // that carried the request does not tell it again.
                condition = Self.toldByGet(failure as NSError)
            }
            keepQuietly(NetworkDiagnosis.retrieveExplanation(failure.conditionText, in: .main), ofTransfer: true)
        } else {
            let statusText = HorosDIMSEPolicy.cGetStatusDescription(status)
            let completion = RetrieveCompletion(operation: "C-GET", status: status, statusText: statusText,
                                                completed: completed, failed: failed, warnings: warnings, remaining: remaining)
            // Failures that are all instances of classes this retrieve does not
            // offer to receive are expected absences: nothing failed that
            // could have arrived.
            if !completion.everythingArrived && onlyUnoffered {
                NSLog("---- %@: only instances of storage classes this C-GET does not offer", completion.summary)
            } else if !completion.everythingArrived {
                NSLog("---- %@", completion.summary)
                // Sub-operations refused for want of resources may pass: the
                // bounded inventory retry asks for them again. Any other
                // ending fails the request, the warning that some
                // sub-operations failed (0xB000) as a failure does: the series
                // with something left are asked at the SERIES level, and what
                // the node named is not asked again.
                let recoverablePartial = inventory?.inventoryConfirmed == true && status == 0xa702
                // What did not arrive is told once. With a confirmed listing,
                // once the retrieve has ended, in its summary, after the level
                // and the rounds that ask for it again; without one, now, in
                // the notice below.
                let toldNow = showErrorMessageValue && inventory?.inventoryConfirmed != true && !Thread.current.isCancelled
                if !Thread.current.isCancelled && !recoverablePartial {
                    let failure = IsiXDCMTKError.receiveFailedError(withText: completion.summary) as NSError
                    // Either way the association that carried the request
                    // logs it and does not tell it again as a failed query.
                    condition = inventory?.inventoryConfirmed == true || toldNow ? Self.toldByGet(failure) : failure
                }
                // The notice in the user's language; the log above in English.
                if toldNow {
                    Self.postNotice(NSLocalizedString("Get Failed", comment: ""), "\(completion.localizedSummary)\r\r\(nodeConfigurationDescription)")
                    retrieveFailureTold = true
                }
                keepQuietly(completion.localizedSummary, ofTransfer: true)
            }
        }
        return condition
    }

    /// The storage SOP classes a C-GET offers to receive, in the Storage SCP role.
    static var storageClassesOfferedByCGET: Set<String> { Set(IsiXDCMTKAssociation.storageSOPClassesOfferedByGet) }
}

extension GetVideoPass.Answer {
    init(_ result: IsiXDCMTKRetrieveResult) {
        self.init(status: UInt(result.status), completed: UInt(result.completed), failed: UInt(result.failed), warnings: UInt(result.warnings),
                  remaining: UInt(result.remaining), failedList: result.failedSOPInstanceUIDs)
    }
}
