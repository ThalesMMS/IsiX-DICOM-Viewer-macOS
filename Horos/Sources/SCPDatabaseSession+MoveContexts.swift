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

/// What the association of a C-MOVE the listener serves offers the
/// destination, from the files the retrieve is about to send.
extension SCPDatabaseSession {
    /// How long the files are read for their classes. The peer that asked waits
    /// meanwhile, and gives up on a listener that stays silent: past it, the
    /// files not read are left to the classes DCMTK lists.
    private static let classReadingTime = 10.0

    /// The classes are read from the files: the index keeps one class for a
    /// whole series, and not the transfer syntax, which a video goes out in.
    @objc(moveContextsWithTransferSyntaxes:sopClasses:)
    func moveContexts(transferSyntaxes: [String], sopClasses: [String]) -> [IsiXDCMTKPresentationContext] {
        let paths = retrievePaths ?? []
        var classes: [String] = [], videos: [StoragePresentationPlan.Video] = []
        var seenClasses = Set<String>(), seenVideos = Set<StoragePresentationPlan.Video>()
        let limit = ProcessInfo.processInfo.systemUptime + Self.classReadingTime
        for (index, path) in paths.enumerated() {
            if Thread.current.isCancelled { break }
            if ProcessInfo.processInfo.systemUptime > limit {
                NSLog("DICOM listener: C-MOVE, the classes of %ld of %ld files were read in time", index, paths.count)
                break
            }
            autoreleasepool {
                var syntax: NSString?
                guard let sopClass = IsiXDCMTKStoreFile.sopClassOfFile(atPath: path, transferSyntax: &syntax) else { return }
                if seenClasses.insert(sopClass).inserted { classes.append(sopClass) }
                guard let syntax = syntax as String?, TransferSyntaxUID.isVideo(syntax) else { return }
                let video = StoragePresentationPlan.Video(sopClass: sopClass, transferSyntax: syntax)
                if seenVideos.insert(video).inserted { videos.append(video) }
            }
        }
        return MoveSubOperationPlan.contexts(transferSyntaxes: transferSyntaxes, required: classes, videos: videos, optional: sopClasses).map {
            IsiXDCMTKPresentationContext(identifier: UInt8($0.identifier), abstractSyntax: $0.abstractSyntax, transferSyntaxes: $0.transferSyntaxes)
        }
    }
}
