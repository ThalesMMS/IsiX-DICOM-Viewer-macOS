//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// What a request to the web portal may do. A page hides the buttons of what
/// it may not and the route of each action refuses it, both by these answers:
/// a hidden button keeps nobody from writing the address.
public struct PortalPermissions: Equatable, Sendable {

    /// What the administrator gave an account, by the names of its attributes.
    public struct Account: Equatable, Sendable {
        public var isAdmin = false
        public var downloadZIP = false
        public var downloadReport = false
        public var sendDICOMtoSelfIP = false
        public var sendDICOMtoAnyNodes = false
        public var canSeeAlbums = false

        public init() {}
    }

    public let downloadsArchives: Bool
    public let readsReports: Bool
    /// Sending to the computer the request comes from, which every send needs.
    public let sendsImages: Bool
    /// Sending to the nodes of Locations as well. The panes of the accounts turn
    /// this switch off with the one above, and may keep its former value.
    public let sendsToNodes: Bool
    public let seesAlbums: Bool
    public let deletesImages: Bool

    init(downloadsArchives: Bool, readsReports: Bool, sendsImages: Bool, sendsToNodes: Bool, seesAlbums: Bool, deletesImages: Bool) {
        (self.downloadsArchives, self.readsReports, self.sendsImages) = (downloadsArchives, readsReports, sendsImages)
        (self.sendsToNodes, self.seesAlbums, self.deletesImages) = (sendsToNodes, seesAlbums, deletesImages)
    }

    /// - Parameters:
    ///   - account: the account that signed in; nil in a portal that asks for no
    ///     sign-in, where everything but deleting is open.
    ///   - adminsDelete: the preference that lets administrators delete.
    public init(account: Account?, adminsDelete: Bool) {
        downloadsArchives = account?.downloadZIP ?? true
        readsReports = account?.downloadReport ?? true
        sendsImages = account?.sendDICOMtoSelfIP ?? true
        sendsToNodes = account.map { $0.sendDICOMtoSelfIP && $0.sendDICOMtoAnyNodes } ?? true
        seesAlbums = account?.canSeeAlbums ?? true
        deletesImages = adminsDelete && account?.isAdmin == true
    }
}
