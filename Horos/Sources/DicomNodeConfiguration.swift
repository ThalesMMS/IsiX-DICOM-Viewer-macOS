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

/// What a DICOM node is configured as, written so two of them can be compared.
///
/// When one workstation can retrieve and another cannot, the difference is in
/// the configuration — the calling AE title, the called one, the address, the
/// port, the retrieve method, whether TLS is on — and the failure said only the
/// called AE title, the host and the port. Everything else had to be read off
/// two screens side by side.
///
/// This writes the whole of it, always in the same order and always with every
/// field present, so the block from a working machine and the block from a
/// failing one differ only where the configurations do.
@objc(HorosDicomNodeConfiguration)
public final class DicomNodeConfiguration: NSObject {
    @objc(addressForServer:)
    public static func address(forServer server: [String: Any]) -> String {
        // A DICOMweb node, as HorosDICOMwebSources gives it: its address,
        // which is stored without credentials, has no port of its own.
        if let node = server["DICOMwebNode"] as? String, !node.isEmpty {
            return (server["Address"] as? String) ?? "DICOMweb"
        }
        return "\(server["Address"] ?? ""):\(server["Port"] ?? "")"
    }

    /// What the translators are told of the settings and their values.
    private static let comment = "a setting of a DICOM node, in the notice of a network failure"

    /// The retrieve modes, as `DICOMRetrieveMode` numbers them: the names of
    /// the services, which no language changes.
    static func retrieveMode(_ value: Int) -> String {
        switch DICOMRetrieveMode(rawValue: value) {
        case .cMove: return "C-MOVE"
        case .cGet: return "C-GET"
        case .wado: return "WADO"
        case .dicomWeb: return "DICOMweb"
        case nil: return String(format: NSLocalizedString("unknown retrieve mode %ld", value: "unknown (%ld)", comment: comment), value)
        }
    }

    /// The transfer syntax choices, as the node editor numbers them, in the
    /// user's language.
    static func transferSyntax(_ value: Int) -> String {
        switch value {
        case 0: return NSLocalizedString("explicit little endian", comment: comment)
        case 1: return NSLocalizedString("JPEG 2000 lossless", comment: comment)
        case 2: return NSLocalizedString("JPEG 2000 lossy 10:1", comment: comment)
        case 3: return NSLocalizedString("JPEG 2000 lossy 20:1", comment: comment)
        case 4: return NSLocalizedString("JPEG 2000 lossy 50:1", comment: comment)
        case 5: return NSLocalizedString("JPEG lossless", comment: comment)
        case 6: return NSLocalizedString("JPEG high quality", comment: comment)
        case 7: return NSLocalizedString("JPEG medium quality", comment: comment)
        case 8: return NSLocalizedString("JPEG low quality", comment: comment)
        case 9: return NSLocalizedString("implicit little endian", comment: comment)
        case 10: return "RLE"
        case 11: return NSLocalizedString("explicit big endian", comment: comment)
        case 12: return NSLocalizedString("deflated explicit little endian", comment: comment)
        case 13: return NSLocalizedString("JPEG-LS lossless", comment: comment)
        case 14: return NSLocalizedString("JPEG-LS high quality", comment: comment)
        case 15: return NSLocalizedString("JPEG-LS medium quality", comment: comment)
        case 16: return NSLocalizedString("JPEG-LS low quality", comment: comment)
        case 17: return NSLocalizedString("JPEG XL lossless", comment: comment)
        default: return String(format: NSLocalizedString("transfer syntax choice %ld", value: "choice %ld", comment: comment), value)
        }
    }

    /// A setting that is on or off, a node activated or not, and one left
    /// empty, in the user's language.
    static func onOff(_ on: Bool) -> String {
        on ? NSLocalizedString("on (node setting)", value: "on", comment: comment)
            : NSLocalizedString("off (node setting)", value: "off", comment: comment)
    }

    static func yesNo(_ yes: Bool) -> String {
        yes ? NSLocalizedString("yes (node setting)", value: "yes", comment: comment)
            : NSLocalizedString("no (node setting)", value: "no", comment: comment)
    }

    static var unset: String { NSLocalizedString("(none) (node setting)", value: "(none)", comment: comment) }

    /// The name of a setting as the block gives it, in the user's language;
    /// the settings themselves are kept by their fixed names.
    static func label(_ key: String) -> String {
        switch key {
        case "calling AE title": return NSLocalizedString("calling AE title", comment: comment)
        case "called AE title": return NSLocalizedString("called AE title", comment: comment)
        case "address": return NSLocalizedString("address (node setting)", value: "address", comment: comment)
        case "port": return NSLocalizedString("port (node setting)", value: "port", comment: comment)
        case "retrieve": return NSLocalizedString("retrieve (node setting)", value: "retrieve", comment: comment)
        case "transfer syntax": return NSLocalizedString("transfer syntax", comment: comment)
        case "TLS": return "TLS"
        case "activated": return NSLocalizedString("activated (node setting)", value: "activated", comment: comment)
        case "WADO url": return NSLocalizedString("WADO url", comment: comment)
        case "WADO port": return NSLocalizedString("WADO port", comment: comment)
        case "WADO https": return "WADO https"
        case "WADO transfer syntax": return NSLocalizedString("WADO transfer syntax", comment: comment)
        default: return key
        }
    }

    static func text(_ server: [String: Any], _ key: String) -> String? {
        if let value = server[key] as? String, !value.isEmpty { return value }
        if let value = server[key] as? NSNumber { return value.stringValue }
        return nil
    }

    static func number(_ server: [String: Any], _ key: String) -> Int? {
        if let value = server[key] as? NSNumber { return value.intValue }
        if let value = server[key] as? String, let parsed = Int(value) { return parsed }
        return nil
    }

    /// The settings, in a fixed order, one per line. Their values are in the
    /// user's language where they are words; AE titles, addresses, ports and
    /// the names of services stay as they are.
    @objc(settingsForServer:callingAETitle:)
    public static func settings(forServer server: [String: Any],
                                callingAETitle: String?) -> [String: String] {
        var settings: [String: String] = [:]
        settings["calling AE title"] = callingAETitle ?? unset
        settings["called AE title"] = text(server, "AETitle") ?? unset
        settings["address"] = text(server, "Address") ?? unset
        settings["port"] = text(server, "Port") ?? unset
        settings["retrieve"] = retrieveMode(number(server, "retrieveMode") ?? 0)
        settings["transfer syntax"] = transferSyntax(number(server, "TransferSyntax") ?? 0)
        settings["TLS"] = onOff((number(server, "TLSEnabled") ?? 0) != 0)
        settings["activated"] = yesNo(server["Activated"] == nil || (number(server, "Activated") ?? 1) != 0)
        if (number(server, "retrieveMode") ?? 0) == 2 {
            settings["WADO url"] = text(server, "WADOUrl") ?? unset
            settings["WADO port"] = text(server, "WADOPort") ?? unset
            settings["WADO https"] = onOff((number(server, "WADOhttps") ?? 0) != 0)
            settings["WADO transfer syntax"] = transferSyntax(number(server, "WADOTransferSyntax") ?? 0)
        }
        return settings
    }

    static let order = ["calling AE title", "called AE title", "address", "port", "retrieve",
                        "transfer syntax", "TLS", "activated",
                        "WADO url", "WADO port", "WADO https", "WADO transfer syntax"]

    /// The block that goes in a failure report and in the log.
    @objc(descriptionForServer:callingAETitle:)
    public static func description(forServer server: [String: Any],
                                   callingAETitle: String?) -> String {
        let settings = self.settings(forServer: server, callingAETitle: callingAETitle)
        // In the user's language, the heading, the names and the values that
        // are words; in a fixed order, which is what two reports are compared by.
        let present = order.filter { settings[$0] != nil }
        // Counted as the padding counts, which cuts a longer name.
        let width = max(21, (present.map { label($0).utf16.count }.max() ?? 0) + 1)
        let lines = present.map { key in
            "  \(label(key).padding(toLength: width, withPad: " ", startingAt: 0))\(settings[key] ?? "")"
        }
        let heading = NSLocalizedString("Node configuration:", comment: "heading of the node's settings in a notice of a network failure")
        return ([heading] + lines).joined(separator: "\n")
    }
}
