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

NS_ASSUME_NONNULL_BEGIN

@class IsiXDCMTKAssociationParameters;
@class IsiXDCMTKPresentationContext;

/// Where the sub-operations of a C-MOVE the listener received go: the
/// destination's address, and the transfer syntaxes they offer it for each
/// storage SOP class. The application finds it (MoveDestinations.swift);
/// the move context of the DCMTK adapter (IsiXDCMTKMoveContext.hpp) asks.
@interface IsiXDCMTKMoveDestination : NSObject
- (instancetype)initWithHost:(NSString *)host port:(int)port
            transferSyntaxes:(NSArray<NSString *> *)transferSyntaxes;
/// A destination that is only spoken to over TLS: `secureTransport` holds its
/// TLS settings (nothing else of it is read), and `removeFiles` removes the
/// files they name. It is called once, when the C-MOVE no longer needs them,
/// whether the connection could be made or not.
- (instancetype)initWithHost:(NSString *)host port:(int)port
            transferSyntaxes:(NSArray<NSString *> *)transferSyntaxes
             secureTransport:(nullable IsiXDCMTKAssociationParameters *)secureTransport
                 removeFiles:(nullable void (^)(void))removeFiles NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (readonly, copy) NSString *host;
@property (readonly) int port;
@property (readonly, copy) NSArray<NSString *> *transferSyntaxes;
/// nil: a destination without TLS.
@property (readonly, nullable) IsiXDCMTKAssociationParameters *secureTransport;
/// Removes the files of secureTransport, the first time it is asked to.
- (void)removeSecureTransportFiles;
@end

/// The destination of the move destination AE title `aeTitle`; nil when no
/// node of Locations has that title. `peerAddress`, the numeric address of
/// the peer that asked for the C-MOVE (nil when unknown), chooses among nodes
/// that share the title.
typedef IsiXDCMTKMoveDestination * _Nullable (^IsiXDCMTKMoveDestinationLookup)(NSString *aeTitle,
                                                                             NSString * _Nullable peerAddress);

/// The presentation contexts to offer the destination for the instances the
/// C-MOVE is about to send, each class in `transferSyntaxes`; `sopClasses` are
/// those DCMTK lists, for the contexts the instances leave. nil: the listed
/// classes alone.
typedef NSArray<IsiXDCMTKPresentationContext *> * _Nullable (^IsiXDCMTKMoveContextPlan)(NSArray<NSString *> *transferSyntaxes,
                                                                                         NSArray<NSString *> *sopClasses);

NS_ASSUME_NONNULL_END
