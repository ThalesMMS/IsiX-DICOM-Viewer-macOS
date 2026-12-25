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
import IsiXImaging
import IsiXPreferences

/// Manages the placement of the viewers, mainly through the hanging protocols
/// stored under HANGINGPROTOCOLS in the user defaults. It is a shared class.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/WindowLayoutManager.h> are those of the former class, which is part of
/// the plugin SDK.
///
/// Which of the stored protocols a study takes is HangingProtocolChoice
/// (IsiXImaging). What is stored under a modality and is no list, or in a list
/// and is no protocol, counts as absent.
///
/// The former code sent `-intValue` to the values of a protocol without
/// checking their class. They are messaged here the same way, through the
/// Objective-C runtime, so a value of an unexpected class answers or raises
/// exactly as it did.
@objc(WindowLayoutManager)
public final class WindowLayoutManager: NSObject {
    // nonisolated(unsafe): the constant is set once; the manager it holds is
    // used on the main thread only, where viewers are opened and tiled (see
    // `currentHangingProtocol`). Remove when this class and its callers,
    // Objective-C for the most part, are isolated to the main actor.
    nonisolated(unsafe) private static let sharedLayoutManager = WindowLayoutManager()

    /// Atomic and retained in the former header. It is set and read on the main
    /// thread, when viewers are opened and tiled. `dynamic` so that the setter
    /// keeps notifying key-value observers, as the synthesized one did.
    @objc public dynamic var currentHangingProtocol: NSDictionary! {
        didSet {
            IMAGEROWS = imagesTiling(tag: { ($0 / 4) + 1 }, key: "Image Rows")
            IMAGECOLUMNS = imagesTiling(tag: { ($0 % 4) + 1 }, key: "Image Columns")
        }
    }

    // Two instance variables of the former Horos and OsiriX plugin SDK that
    // only an older copy of its header declares, exported at their offsets:
    // the rows and the columns of images of the current protocol, which the
    // manager now reads from the protocol each time it is asked. They are
    // copies written when the protocol is set, and not read.
    final var IMAGEROWS: Int32 = 1
    final var IMAGECOLUMNS: Int32 = 1

    /// What -imagesRows and -imagesColumns answer for the current protocol, for
    /// the copies above: a value that is not a number or a string counts as
    /// absent here, where those two send it -intValue and may raise.
    private func imagesTiling(tag: (Int32) -> Int32, key: String) -> Int32 {
        func number(_ object: Any?) -> Int32? {
            (object as? NSNumber)?.int32Value ?? (object as? NSString)?.intValue
        }
        if let tiling = currentHangingProtocol?.object(forKey: "ImageTiling"), let value = number(tiling), value < 16 {
            return tag(value)
        }
        if let stored = number(currentHangingProtocol?.object(forKey: key)), stored > 0 {
            return stored
        }
        return 1
    }

    @objc(sharedWindowLayoutManager)
    public class func shared() -> WindowLayoutManager! {
        return sharedLayoutManager
    }

    public override init() {
        super.init()
    }

    // MARK: - Tiling of a protocol

    // The Objective-C selectors take the protocol as it is, without bridging it
    // to a Swift dictionary, so that any object an Objective-C caller passes is
    // messaged as before. Swift callers keep the dictionary signatures below,
    // those the former header imported with.

    @objc(windowsRowsForHangingProtocol:)
    public class func windowsRows(in hangingProtocol: NSDictionary!) -> Int32 {
        if let tiling = hangingProtocol?.object(forKey: "WindowsTiling") {
            let tag = intValue(tiling)

            if tag == 1000 {
                return 1000 // All windows
            }

            if tag < 16 {
                return (tag / 4) + 1 // See SetImageTiling ViewerController.m
            }
        }

        let rows = intValue(hangingProtocol?.object(forKey: "Rows"))
        if rows > 0 {
            return rows
        }

        return 1
    }

    @objc(windowsColumnsForHangingProtocol:)
    public class func windowsColumns(in hangingProtocol: NSDictionary!) -> Int32 {
        if let tiling = hangingProtocol?.object(forKey: "WindowsTiling") {
            let tag = intValue(tiling)

            if tag == 1000 {
                return 1000 // All windows
            }

            if tag < 16 {
                return (tag % 4) + 1 // See SetImageTiling ViewerController.m
            }
        }

        let columns = intValue(hangingProtocol?.object(forKey: "Columns"))
        if columns > 0 {
            return columns
        }

        return 1
    }

    @objc(imagesRowsForHangingProtocol:)
    public class func imagesRows(in hangingProtocol: NSDictionary!) -> Int32 {
        if let tiling = hangingProtocol?.object(forKey: "ImageTiling") {
            let tag = intValue(tiling)

            if tag < 16 {
                return (tag / 4) + 1 // See SetImageTiling ViewerController.m
            }
        }

        let rows = intValue(hangingProtocol?.object(forKey: "Image Rows"))
        if rows > 0 {
            return rows
        }

        return 1
    }

    @objc(imagesColumnsForHangingProtocol:)
    public class func imagesColumns(in hangingProtocol: NSDictionary!) -> Int32 {
        if let tiling = hangingProtocol?.object(forKey: "ImageTiling") {
            let tag = intValue(tiling)

            if tag < 16 {
                return (tag % 4) + 1 // See SetImageTiling ViewerController.m
            }
        }

        let columns = intValue(hangingProtocol?.object(forKey: "Image Columns"))
        if columns > 0 {
            return columns
        }

        return 1
    }

    public class func windowsRows(forHangingProtocol hangingProtocol: [AnyHashable: Any]!) -> Int32 {
        return windowsRows(in: hangingProtocol as NSDictionary?)
    }

    public class func windowsColumns(forHangingProtocol hangingProtocol: [AnyHashable: Any]!) -> Int32 {
        return windowsColumns(in: hangingProtocol as NSDictionary?)
    }

    public class func imagesRows(forHangingProtocol hangingProtocol: [AnyHashable: Any]!) -> Int32 {
        return imagesRows(in: hangingProtocol as NSDictionary?)
    }

    public class func imagesColumns(forHangingProtocol hangingProtocol: [AnyHashable: Any]!) -> Int32 {
        return imagesColumns(in: hangingProtocol as NSDictionary?)
    }

    @objc public func windowsRows() -> Int32 {
        return WindowLayoutManager.windowsRows(in: currentHangingProtocol)
    }

    @objc public func windowsColumns() -> Int32 {
        return WindowLayoutManager.windowsColumns(in: currentHangingProtocol)
    }

    @objc public func imagesRows() -> Int32 {
        return WindowLayoutManager.imagesRows(in: currentHangingProtocol)
    }

    @objc public func imagesColumns() -> Int32 {
        return WindowLayoutManager.imagesColumns(in: currentHangingProtocol)
    }

    // MARK: - Hanging protocol setters and getters

    @objc(hangingProtocolsForModality:)
    public class func hangingProtocols(forModality modality: String!) -> NSArray! {
        guard let modality else { return nil }
        let stored = storedProtocols()
        return HangingProtocolChoice(modalities: modality, description: "", protocols: stored.mapValues(names)).flatMap {
            stored[$0.modality]
        }
    }

    @objc(hangingProtocolForModality:description:)
    public class func hangingProtocol(forModality modalities: String!, description: String!) -> NSDictionary! {
        chosenProtocol(forModality: modalities, description: description)?.hangingProtocol
    }

    /// The protocol of a study, a copy marked as the default of its modality
    /// or not, and where it is stored.
    class func chosenProtocol(forModality modalities: String?, description: String?)
        -> (hangingProtocol: NSDictionary, choice: HangingProtocolChoice)? {
        // if no modalities set to 1 row and 1 column
        guard let modalities else { return nil }

        let stored = storedProtocols()
        guard let choice = HangingProtocolChoice(modalities: modalities, description: description, protocols: stored.mapValues(names)),
              let list = stored[choice.modality], let original = list.object(at: choice.index) as? NSDictionary else { return nil }
        let found = NSMutableDictionary(dictionary: original)
        found.setValue(NSNumber(value: !choice.matchesDescription), forKey: "isDefaultProtocolForModality")
        return (found, choice)
    }

    @objc(setCurrentHangingProtocolForModality:description:)
    public func setCurrentHangingProtocolForModality(_ modalities: String!, description: String!) {
        if modalities == nil {
            currentHangingProtocol = nil
        } else {
            currentHangingProtocol = WindowLayoutManager.hangingProtocol(forModality: modalities, description: description)
        }
    }

    // MARK: - Messages to values read from the defaults

    /// `[object intValue]`: 0 for nil, the object's own answer otherwise.
    private static func intValue(_ object: Any?) -> Int32 {
        guard let object = object else {
            return 0
        }
        // -intValue is sent to the object as it is (an NSNumber or an NSString
        // answers; anything else raises, as before).
        return unsafeBitCast(object as AnyObject, to: NSNumber.self).int32Value
    }

    /// The lists of HANGINGPROTOCOLS by modality, read again each time.
    private static func storedProtocols() -> [String: NSArray] {
        let stored = PreferencesSource.process.preferences.object(forKey: ViewerPreferences.hangingProtocols.name) as? [String: Any]
        return (stored ?? [:]).compactMapValues { $0 as? NSArray }
    }

    /// The study descriptions the protocols of a list are for.
    private static func names(of protocols: NSArray) -> [String?] {
        protocols.map { ($0 as? NSDictionary)?.object(forKey: "Study Description") as? String }
    }
}
