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

import Foundation
import IsiXDatabase

/// What the server is asked to do by itself: send files it keeps to a DICOM
/// node, without their coming here, mark the images sent to it as key images,
/// and take a message.
extension RemoteDicomDatabase {
    @objc(sendMessage:)
    func sendMessage(_ message: NSDictionary?) -> NSData? { // ------------------------------------ this seems to be unused
        let request = NSMutableData(bytes: "NEWMS", length: 6)

        let data = message.flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) }
        RemoteDicomDatabase._data(request, appendInt: UInt32(truncatingIfNeeded: data?.count ?? 0))
        if let data { request.append(data) }

        return self.synchronousRequest(request, urgent: true)
    }

    /// Marks on the server, as key images, `images` this database has just
    /// added, which are marked here already. They are records of the local copy
    /// of the index, which the server does not know: `object(_:setValue:forKey:)`
    /// names an object by its identifier in the index, and theirs would name no
    /// image of the server's, or another one it numbered the same. The marks
    /// wait for the update whose index has the images, after their upload. On
    /// the main thread.
    @objc(markAddedImagesAsKeyImages:)
    public func markAddedImagesAsKeyImages(_ images: [DicomImage]) {
        for image in images { server.wait(toSet: .number(true), forKey: "isKeyImage", of: image) }
    }

    @objc(storeScuImages:toDestinationAETitle:address:port:transferSyntax:)
    public func storeScuImages(_ dicomImages: [Any]?, toDestinationAETitle aet: String?, address: String?, port: Int, transferSyntax exsTransferSyntax: Int32) {
        _ = self.requestStoreSCU(dicomImages, toDestinationAETitle: aet, address: address, port: port, transferSyntax: exsTransferSyntax)
    }

    /// Asks the server to send images on, and answers whether it was there to
    /// be asked; how the sending goes, the server does not say. Nil without a
    /// file it can be asked for, which the person was told. Raises as the
    /// Objective-C method does.
    func requestStoreSCU(_ dicomImages: [Any]?, toDestinationAETitle aet: String?, address: String?, port: Int, transferSyntax exsTransferSyntax: Int32) -> Bool? {
        // Each path once, in order.
        var imagePaths: [String] = [], listed = Set<String>()
        // The files the server has not named: it cannot be asked for them.
        var unnamed = Set<String>()
        for case let image as DicomImage in dicomImages ?? [] {
            if let path = self.serverPath(of: image) {
                if listed.insert(path).inserted { imagePaths.append(path) }
            } else {
                unnamed.insert(self.localPath(for: image) ?? "")
            }
        }
        if !unnamed.isEmpty { self.tellNotSent(unnamed.count) }
        guard !imagePaths.isEmpty else { return nil }

        let request = NSMutableData(bytes: "DCMSE", length: 6)

        RemoteDicomDatabase._data(request, appendStringUTF8: aet)
        RemoteDicomDatabase._data(request, appendStringUTF8: address)
        RemoteDicomDatabase._data(request, appendStringUTF8: NSNumber(value: Int32(truncatingIfNeeded: port)).stringValue)
        RemoteDicomDatabase._data(request, appendStringUTF8: NSNumber(value: DCMTKStoreSCU.sendSyntax(forListenerSyntax: exsTransferSyntax)).stringValue)

        RemoteDicomDatabase._data(request, appendInt: UInt32(truncatingIfNeeded: imagePaths.count))
        for path in imagePaths {
            RemoteDicomDatabase._data(request, appendStringUTF8: path)
        }

        return self.synchronousRequest(request, urgent: true) != nil
    }

    /// The person learns that `count` files of a sending the server makes stayed out of it.
    private func tellNotSent(_ count: Int) {
        let title = server.name ?? ""
        let message = String(format: NSLocalizedString("Files created here that were not sent: %ld. The computer that shares the database has not listed them yet. Send them again after the next update of the database.", comment: "a sending to a DICOM node that the computer sharing the database makes; the number of files left out of it"), count)
        NSLog("---- shared database: %ld file(s) the server has not named were left out of a sending", count)
        onMainRunLoop {
            _ = HorosAlertPanel.run(title: title, message: message, defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// Takes the first integer of `data` out of it.
    @objc(data:readInteger:)
    class func data(_ data: NSMutableData, readInteger valp: UnsafeMutablePointer<UInt32>) -> Bool {
        if data.length < 4 {
            return false
        }
        var big: UInt32 = 0
        data.getBytes(&big, range: NSRange(location: 0, length: 4))
        data.replaceBytes(in: NSRange(location: 0, length: 4), withBytes: nil, length: 0)
        valp.pointee = UInt32(bigEndian: big)
        return true
    }
}
