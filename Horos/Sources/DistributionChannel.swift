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

import AppKit
import IsiXPreferences

@objc(IsisDistributionChannel)
public final class DistributionChannel: NSObject {
    @objc public static var isAppStore: Bool {
        #if MACAPPSTORE
        true
        #else
        false
        #endif
    }

    @objc public static var supportsExternalPlugins: Bool { !isAppStore }
    @objc public static var supportsGitHubUpdates: Bool { !isAppStore }

    /// The Distributed Objects port other applications reach the browser
    /// through registers the Mach name "OsiriX", the one the former SDK's
    /// clients ask for. The store package is sandboxed, and the sandbox refuses
    /// a Mach name outside the application's group: the attempt only left a
    /// refusal in the system log at every launch. Only the direct channel
    /// opens the port.
    static var opensDistributedObjectsPort: Bool { !isAppStore }

    /// Writes in `preferences` the distribution the application was built
    /// for, and turns off what the App Store build does not offer.
    static func configurePreferences(in preferences: any PreferenceStore = PreferencesSource.process.preferences) {
        preferences.set(isAppStore, for: ApplicationPreferences.macAppStore)
        #if MACAPPSTORE
        preferences.set(false, for: ApplicationPreferences.authentication)
        preferences.set(false, for: ApplicationPreferences.checkHorosUpdates)
        preferences.set(false, for: ApplicationPreferences.checkForUpdatesPlugins)
        #endif
    }

    /// Takes out of `menu`, at any depth, what the App Store build does not
    /// offer: the update checks. The Plugins menu stays: it holds the commands
    /// of the plugins inside the package and the item that opens their list,
    /// where nothing is installed or removed.
    @MainActor static func configureMenu(_ menu: NSMenu?) {
        #if MACAPPSTORE
        guard let menu else { return }
        for item in menu.items {
            if item.action == NSSelectorFromString("checkForUpdates:") {
                menu.removeItem(item)
            } else {
                configureMenu(item.submenu)
            }
        }
        #endif
    }
}
