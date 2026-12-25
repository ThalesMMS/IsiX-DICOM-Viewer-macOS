//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

#import <Foundation/Foundation.h>
#import "IsiXDCMTKDataset.h"
#import "IsiXDCMTKQueryRetrieveSCP.h"

NS_ASSUME_NONNULL_BEGIN

/// One presentation context to propose: an odd identifier, an abstract
/// syntax and its transfer syntaxes in order of preference.
@interface IsiXDCMTKPresentationContext : NSObject
- (instancetype)initWithIdentifier:(uint8_t)identifier abstractSyntax:(NSString *)abstractSyntax
                  transferSyntaxes:(NSArray<NSString *> *)transferSyntaxes NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (readonly) uint8_t identifier;
@property (readonly, copy) NSString *abstractSyntax;
@property (readonly, copy) NSArray<NSString *> *transferSyntaxes;
@end

/// What an association of the query nodes or of a send is opened with: the
/// titles, the peer, the timeouts, the presentation contexts and, for TLS,
/// the files the caller has written (seed, trusted certificates, key and
/// certificate).
@interface IsiXDCMTKAssociationParameters : NSObject
/// nil: "FINDSCU" and "ANY-SCP".
@property (nullable, copy) NSString *callingAETitle;
@property (nullable, copy) NSString *calledAETitle;
@property (copy) NSString *peerHost;
@property int peerPort;
/// The service asked for, a UID such as the Study Root C-FIND model's; its
/// presentation contexts follow preferredTransferSyntax. Unused when
/// presentationContexts is set.
@property (copy) NSString *abstractSyntax;
/// The presentation contexts to propose as they are, in place of those of
/// abstractSyntax (a send's storage classes).
@property (nullable, copy) NSArray<IsiXDCMTKPresentationContext *> *presentationContexts;
/// The caller could not fit its presentation contexts in one association:
/// the association fails where they would be added, with DCMTK's
/// ASC_BADPRESENTATIONCONTEXTID.
@property BOOL presentationContextsRefused;
/// The UID of the transfer syntax the presentation contexts prefer; Explicit VR
/// Little Endian unless set.
@property (copy) NSString *preferredTransferSyntax;
/// How a C-GET proposes the storage classes it receives its sub-operations
/// on: 0, with an SCP/SCU Role Selection item naming this end the SCP (SCU 0,
/// SCP 1), as the standard asks; 1, with an item naming both roles (SCU 1,
/// SCP 1); 2, with no item, which leaves the default roles. 0 unless set;
/// other services do not read it.
@property NSInteger getStorageRoles;
/// Whether a C-GET proposes the classes videos are stored in and no other, with
/// a context for each video transfer syntax. NO unless set: the storage classes,
/// with all the video syntaxes in one context of each class, of which the peer
/// takes one before it knows what it is asked for.
@property BOOL getsVideosAlone;
@property int acseTimeout;
@property int dimseTimeout;
/// When positive, the time allowed to connect, in place of acseTimeout.
@property NSInteger connectionTimeout;
/// 0: DCMTK's default.
@property unsigned long maxReceivePDULength;
/// Prints the progress of the association, its negotiation and the command
/// of each response to the standard output: nothing of a dataset.
@property BOOL verbose;
/// Also prints the datasets exchanged to the standard output: the request
/// identifier, the response identifiers and the status details. They carry
/// the values of the keys asked (a patient's name, ID, birth date, an
/// accession number) and what the peer answered, and the standard output of
/// an application started from a terminal or by a script is on screen or in
/// a transcript. NO unless set; for a diagnosis that asks for it.
@property BOOL dumpsDatasets;
/// Prints the conditions the association fails on, and a rejection's
/// reasons, to the standard error even when not verbose, as a send does.
@property BOOL reportsFailures;
/// The name those diagnostics start with; nil: "DCMTKQueryNode".
@property (nullable, copy) NSString *consoleApplication;

@property BOOL secureConnection;
@property (nullable, copy) NSString *seedFile;
@property (copy) NSArray<NSString *> *trustedCertificateFiles;
/// 0 require, 1 verify, 2 ignore the peer's certificate (TLSCertificateVerificationType).
@property int certificateVerification;
@property (nullable, copy) NSString *dhParameterFile;
/// Set to authenticate this end: the PEM files and the key's password.
@property (nullable, copy) NSString *privateKeyFile;
@property (nullable, copy) NSString *certificateFile;
@property (nullable, copy) NSString *privateKeyPassword;
/// The cipher suites chosen in Locations; empty: the DICOM TLS profile.
@property (copy) NSArray<NSString *> *cipherSuites;
@end

/// How a C-FIND ended.
@interface IsiXDCMTKFindResult : NSObject
/// The condition it ended on, nil for EC_Normal.
@property (readonly, nullable) NSError *condition;
@property (readonly) BOOL conditionGood;
@property (readonly) uint16_t status;
/// DCMTK's name for the status.
@property (readonly, copy) NSString *statusText;
/// The status detail the peer sent, as DCMTK prints it.
@property (readonly, nullable, copy) NSString *statusDetail;
@end

/// How a C-MOVE or C-GET ended: its final response, zero where none came.
@interface IsiXDCMTKRetrieveResult : NSObject
/// The condition it ended on, nil for EC_Normal.
@property (readonly, nullable) NSError *condition;
@property (readonly) BOOL conditionGood;
@property (readonly) uint16_t status;
@property (readonly) unsigned completed;
@property (readonly) unsigned failed;
@property (readonly) unsigned warnings;
@property (readonly) unsigned remaining;
/// DCMTK's name for a C-MOVE status.
@property (readonly, copy) NSString *moveStatusText;
/// The Failed SOP Instance UID List of the response identifier, when it has one.
@property (readonly, nullable, copy) NSString *failedSOPInstanceUIDs;
/// Prints the final response as DCMTK does.
- (void)printResponse;
@end

/// One association with a peer: opened, requested, used for one C-ECHO,
/// C-FIND, C-MOVE or C-GET of a query node, or for the C-STOREs of a send,
/// then released or aborted. Its DCMTK network, association and TLS layer are
/// destroyed two minutes after it is released, or at once if the global abort
/// is asked for, as other threads may still be using them; -invalidate
/// destroys them at once.
///
/// Every method gives the DCMTK condition it ended on as an error, nil for
/// EC_Normal, and a C++ exception as an error of IsiXDCMTKErrorCodeException.
/// The errors of the set-up name the call that failed (IsiXDCMTKOperationKey).
@interface IsiXDCMTKAssociation : NSObject

/// Initializes the network, the TLS layer if asked for, and the association
/// parameters with the presentation contexts asked for.
- (nullable instancetype)initWithParameters:(IsiXDCMTKAssociationParameters *)parameters
                                      error:(NSError **)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Asks the peer for the association; blocks until it answers or times out.
- (nullable NSError *)request NS_SWIFT_NAME(request());
@property (readonly) BOOL hasAssociation;
/// The source and the reason of the A-ASSOCIATE-RJ that -request ended on,
/// (source << 8) | reason as the PDU numbers them: 0x0107 for a called AE
/// title the peer does not recognize. 0 when the peer rejected nothing.
@property (readonly) NSInteger rejectionReason;
/// Closes the connection without the A-ABORT handshake.
- (nullable NSError *)closeTransportConnection NS_SWIFT_NAME(closeTransportConnection());
- (nullable NSError *)releaseAssociation NS_SWIFT_NAME(releaseAssociation());

/// Destroys the association, the network and the TLS layer now rather than
/// two minutes after; the association is then unusable. Gives the last
/// condition DCMTK failed on (ASC_destroyAssociation, ASC_dropNetwork).
- (nullable NSError *)invalidate NS_SWIFT_NAME(invalidate());

@property (readonly) NSUInteger acceptedPresentationContextCount;
/// How many of the storage presentation contexts a C-GET proposed the peer
/// accepted, whatever role it answered for them; 0 for another service and
/// before the association. With none, no sub-operation can arrive.
@property (readonly) NSUInteger acceptedGetStorageContextCount;
/// Whether the peer accepted one of those in the transfer syntax of a video.
@property (readonly) BOOL acceptsVideosOfGet;
- (BOOL)acceptsAbstractSyntax:(NSString *)abstractSyntax NS_SWIFT_NAME(acceptsAbstractSyntax(_:));
/// The identifier of a presentation context the peer accepted for
/// `abstractSyntax`, in `transferSyntax` when given; 0 when there is none.
- (uint8_t)acceptedPresentationContextForAbstractSyntax:(NSString *)abstractSyntax
                                         transferSyntax:(nullable NSString *)transferSyntax
    NS_SWIFT_NAME(acceptedPresentationContext(forAbstractSyntax:transferSyntax:));
/// The transfer syntax the peer accepted in the presentation context
/// `identifier`; nil when it accepted none there.
- (nullable NSString *)acceptedTransferSyntaxOfPresentationContext:(uint8_t)identifier
    NS_SWIFT_NAME(acceptedTransferSyntax(ofPresentationContext:));

/// C-ECHO.
- (nullable NSError *)echoWithStatus:(uint16_t *)status NS_SWIFT_NAME(echo(withStatus:));

/// C-FIND in the Study Root model; `response` receives a copy of each match
/// and answers whether the search goes on. After a NO the peer is sent one
/// C-CANCEL and the matches that still arrive are let go: the search ends with
/// the peer's final response, 0xFE00 when it honoured the C-CANCEL.
- (IsiXDCMTKFindResult *)findWithIdentifier:(IsiXDCMTKDataset *)identifier
                                   response:(NS_NOESCAPE BOOL (^)(IsiXDCMTKDataset *match))response
    NS_SWIFT_NAME(find(withIdentifier:response:));

/// C-FIND in the information model `abstractSyntax` (Study Root, or the
/// Modality Worklist); `response` as in -findWithIdentifier:response:.
- (IsiXDCMTKFindResult *)findWithIdentifier:(IsiXDCMTKDataset *)identifier
                             abstractSyntax:(NSString *)abstractSyntax
                                   response:(NS_NOESCAPE BOOL (^)(IsiXDCMTKDataset *match))response
    NS_SWIFT_NAME(find(withIdentifier:abstractSyntax:response:));

/// C-MOVE in the Study Root model to `destination`, or to this end's title.
/// `progress` receives each pending response's counts (`counted`), and is
/// called with none (`counted` NO) when a wait brought nothing.
- (IsiXDCMTKRetrieveResult *)moveWithIdentifier:(IsiXDCMTKDataset *)identifier
                                    destination:(nullable NSString *)destination
                                       progress:(NS_NOESCAPE void (^)(BOOL counted, NSUInteger accounted, NSUInteger finished))progress
    NS_SWIFT_NAME(move(withIdentifier:destination:progress:));

/// The same, telling an active retrieve from an idle peer in the gaps between
/// responses: `arrivals` changes while instances reach this end, and is nil when
/// they go to another node. The DIMSE timeout without a response or an arrival
/// ends the C-MOVE; `unseenTimeout` stands for it, when longer, until the first
/// of either, and throughout without `arrivals`.
- (IsiXDCMTKRetrieveResult *)moveWithIdentifier:(IsiXDCMTKDataset *)identifier
                                    destination:(nullable NSString *)destination
                                       arrivals:(nullable NS_NOESCAPE NSUInteger (^)(void))arrivals
                                  unseenTimeout:(int)unseenTimeout
                                       progress:(NS_NOESCAPE void (^)(BOOL counted, NSUInteger accounted, NSUInteger finished))progress
    NS_SWIFT_NAME(move(withIdentifier:destination:arrivals:unseenTimeout:progress:));

/// C-GET in the Study Root model, its C-STORE sub-operations on this
/// association, stored as the listener stores what it receives, in the
/// database `storage` gives for the AE title this end called. `incoming` is
/// called when what arrived is worth importing: after the first
/// sub-operation is stored, and when the C-GET ends other than on an error of
/// its own messages.
- (IsiXDCMTKRetrieveResult *)getWithIdentifier:(IsiXDCMTKDataset *)identifier
                                       storage:(NS_NOESCAPE id<IsiXDCMTKSCPDatabase> (^)(NSString *calledAETitle))storage
                                      progress:(NS_NOESCAPE void (^)(BOOL counted, NSUInteger accounted, NSUInteger finished))progress
                                      incoming:(NS_NOESCAPE void (^)(void))incoming
    NS_SWIFT_NAME(get(withIdentifier:storage:progress:incoming:));

/// The storage SOP classes a C-GET offers to receive (DCMTK's long list of
/// storage SOP classes).
@property (class, readonly, copy) NSArray<NSString *> *storageSOPClassesOfferedByGet;

/// The TLS cipher suites DCMTK knows, by name.
@property (class, readonly, copy) NSArray<NSString *> *availableCipherSuites;

@end

NS_ASSUME_NONNULL_END
