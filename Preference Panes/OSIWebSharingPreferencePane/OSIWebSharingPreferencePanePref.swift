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
import IsiXHTTPServer
import IsiXKeychain
import IsiXPreferences
import IsiXStorage
import PreferencePanes
import SecurityInterface

/// The former `[x integerValue]` on a bound value: NSNumber and NSString
/// answer it, nil gives 0.
private func integerValue(_ value: Any?) -> Int {
    if let number = value as? NSNumber { return number.intValue }
    if let string = value as? NSString { return string.integerValue }
    return 0
}

/// The former `[sender tag]`: 0 for nil.
@MainActor private func tag(of sender: Any?) -> Int {
    if let view = sender as? NSView { return view.tag }
    if let item = sender as? NSMenuItem { return item.tag }
    if let cell = sender as? NSCell { return cell.tag }
    return 0
}

/// Shows seconds as minutes: named by the xib (NSValueTransformerName).
@objc(SecondsToMinutesTransformer)
public final class SecondsToMinutesTransformer: ValueTransformer {
    public override class func allowsReverseTransformation() -> Bool {
        return true
    }

    public override class func transformedValueClass() -> AnyClass {
        return NSNumber.self
    }

    public override func transformedValue(_ number: Any?) -> Any? {
        return NSNumber(value: Int32(truncatingIfNeeded: integerValue(number) / 60))
    }

    public override func reverseTransformedValue(_ number: Any?) -> Any? {
        return NSNumber(value: Int32(truncatingIfNeeded: integerValue(number) * 60))
    }
}

/// The Web Server preference pane.
///
/// Implemented in Swift: the Objective-C name, the selectors,
/// the xib outlets and bindings and
/// <Horos/OSIWebSharingPreferencePanePref.h> are those of the former class.
// Main actor: a preferences pane, which the preferences window creates, shows
// and hides on the main thread. Its NSPreferencePane overrides, nonisolated in
// the SDK, run their bodies on the main actor through assumeMainActor.
@MainActor
@objc(OSIWebSharingPreferencePanePref)
public final class OSIWebSharingPreferencePanePref: NSPreferencePane {
    @IBOutlet var studiesArrayController: NSArrayController?
    @IBOutlet var userArrayController: NSArrayController?

    @IBOutlet var TLSChooseCertificateButton: NSButton?
    @IBOutlet var TLSCertificateButton: NSButton?

    @IBOutlet var addressTextField: NSTextField?
    @IBOutlet var portTextField: NSTextField?

    /// Retained by the former class on top of the nib's reference.
    @IBOutlet var usersPanel: NSPanel?

    @IBOutlet var mainWindow: NSWindow?

    @IBOutlet var usersTable: NSTableView?

    /// Its title, in every language, names the direct build's folder.
    @IBOutlet var customWebPagesCheckbox: NSButton?

    private var _tlos: NSArray?

    /// "Activate the built-in Web Server" and "Require user authentication",
    /// taken over from their bindings (askBeforeOpeningPortal).
    private var portalCheckbox: NSButton?
    private var signInCheckbox: NSButton?
    private weak var secondFactorCheckbox: NSButton?

    /// The mail server rows of the Emails box, made in code.
    private var mailServerSettings: WebPortalMailServerSettings?

    /// Bound by the xib (the certificate button's title). Atomic and retained
    /// in the former header.
    @objc(TLSAuthenticationCertificate)
    public dynamic var TLSAuthenticationCertificate: String?

    /// Observer of WebPortalUsernameChanged.
    @objc(usernameChanged:)
    func usernameChanged(_ notification: Notification) {
        let user = notification.object as AnyObject?

        if user === (userArrayController?.selectedObjects as NSArray?)?.lastObject as AnyObject? {
            HorosAlertPanel.runInformational(title: NSLocalizedString("User's name", comment: ""),
                                             message: String(format: NSLocalizedString("User's name changed. The password has been reset to a new password: %@", comment: ""), objectDescription((user as? WebPortalUser)?.password)),
                                             defaultButton: NSLocalizedString("OK", comment: ""),
                                             alternateButton: nil,
                                             otherButton: nil)
        }
    }

    /// -init, which the former class inherited from NSObject: a pane without
    /// its nib, as before.
    public override init() {
        super.init()
    }

    @objc(initWithBundle:)
    public override init(bundle: Bundle) {
        // The former -initWithBundle: called -[super init]: the pane keeps no bundle.
        super.init()
        assumeMainActor(self) { $0.finishInitOnMainActor() }
    }

    private func finishInitOnMainActor() {
        // The rows built in code are laid out from left to right beside those of
        // the nib: the windows are mirrored once they are there.
        instantiatePaneNib(named: "OSIWebSharingPreferencePanePref", mirrors: false, topLevelObjects: &_tlos)

        if let contentView = mainWindow?.contentView {
            self.mainView = contentView
        }
        self.mainViewDidLoad()
        PaneMirror.mirrorWindows(of: _tlos)
    }

    public override func willSelect() {
        assumeMainActor(self) {
            $0.observeUserChanges()
            $0.showPortalExposure()
        }
    }

    private func observeUserChanges() {
        NotificationCenter.default.removeObserver(self, name: NSNotification.Name("WebPortalUsernameChanged"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(usernameChanged(_:)), name: NSNotification.Name("WebPortalUsernameChanged"), object: nil)
    }

    public override func awakeFromNib() {
        assumeMainActor(self) { $0.awakeFromNibOnMainActor() }
    }

    private func awakeFromNibOnMainActor() {
        (addressTextField?.cell as? NSTextFieldCell)?.placeholderString = UserDefaults.defaultWebPortalAddress()
        (portTextField?.cell as? NSTextFieldCell)?.placeholderString = NSNumber(value: UserDefaults.webPortalPortNumber()).stringValue

        usersTable?.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:)))]

        nameTheCustomWebPagesFolderOfThisBuild()
    }

    private func nameTheCustomWebPagesFolderOfThisBuild() {
        guard let checkbox = customWebPagesCheckbox, StorageLocations.Channel.running != .direct else { return }
        checkbox.title = checkbox.title.replacingOccurrences(of: StorageLocations.customWebPagesFolderLabel(for: .direct),
                                                             with: StorageLocations.customWebPagesFolderLabel(for: .running))
        checkbox.toolTip = StorageLocations.customWebPagesPath(for: .running)
    }

    @objc(UniqueLabelForSelectedServer)
    func UniqueLabelForSelectedServer() -> String {
        return KeychainIdentities.portalPreference
    }

    @objc(getTLSCertificate)
    func getTLSCertificate() {
        let label = self.UniqueLabelForSelectedServer()
        var name = KeychainCertificatePresentation.certificateName(forLabel: label)
        let icon = KeychainCertificatePresentation.certificateIcon(forLabel: label)

        if name == nil {
            name = NSLocalizedString("No certificate selected.", comment: "No certificate selected.")
            TLSCertificateButton?.isHidden = true
            TLSChooseCertificateButton?.title = NSLocalizedString("Choose", comment: "Choose")
        } else {
            TLSCertificateButton?.isHidden = false
            TLSCertificateButton?.image = icon
            TLSChooseCertificateButton?.title = NSLocalizedString("Change", comment: "Change")
        }

        self.TLSAuthenticationCertificate = name
    }

    @objc(chooseTLSCertificate:)
    @IBAction public func chooseTLSCertificate(_ sender: Any?) {
        let certificates = (KeychainIdentities.serverIdentities() ?? []) as [Any]

        if certificates.count > 0 {
            SFChooseIdentityPanel.shared().setAlternateButtonTitle(NSLocalizedString("Cancel", comment: "Cancel"))
            let clickedButton = SFChooseIdentityPanel.shared().runModal(forIdentities: certificates, message: NSLocalizedString("Choose a certificate from the following list.", comment: "Choose a certificate from the following list."))

            if clickedButton == NSApplication.ModalResponse.OK.rawValue {
                if let identity = SFChooseIdentityPanel.shared().identity() {
                    KeychainIdentities.setPreferredIdentity(identity.takeUnretainedValue(), forName: KeychainIdentities.portalName)
                    WebPortal.default()?.server?.requestCertificateCheck()
                    self.getTLSCertificate()
                }
            } else if clickedButton == NSApplication.ModalResponse.cancel.rawValue {
                return
            }
        } else {
            let clickedButton = HorosAlertPanel.runCritical(title: NSLocalizedString("No Valid Certificate", comment: ""),
                                                            message: NSLocalizedString("Your Keychain does not contain any valid certificate.", comment: ""),
                                                            defaultButton: NSLocalizedString("Help", comment: ""),
                                                            alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                            otherButton: nil)

            if clickedButton == NSApplication.ModalResponse.OK.rawValue {
                if let url = URL(string: URL_HOROS_DOC_SECURITY) {
                    NSWorkspace.shared.open(url)
                }
            }

            return
        }
    }

    @objc(viewTLSCertificate:)
    @IBAction public func viewTLSCertificate(_ sender: Any?) {
        let label = self.UniqueLabelForSelectedServer()
        KeychainCertificatePresentation.openCertificatePanel(forLabel: label)
    }

    /// Bound by the xib (the users' array controller).
    @objc(managedObjectContext)
    public var managedObjectContext: NSManagedObjectContext? {
        return WebPortal.default()?.database?.managedObjectContext
    }

//  - (void) enableControls: (BOOL) val
//  {
//  ///	[[NSUserDefaults standardUserDefaults] setBool: val forKey: @"authorizedToEdit"];
//  }

    isolated deinit {
        NSLog("dealloc OSIWebSharingPreferencePanePref")

        studiesArrayController?.removeObserver(self, forKeyPath: "selection")

        usersPanel = nil

        _tlos = nil
    }

    public override func mainViewDidLoad() {
        assumeMainActor(self) { $0.mainViewDidLoadOnMainActor() }
    }

    private func mainViewDidLoadOnMainActor() {
        studiesArrayController?.addObserver(self, forKeyPath: "selection", options: [.new], context: nil)

        self.getTLSCertificate()

        if mailServerSettings == nil {
            mailServerSettings = WebPortalMailServerSettings.install(in: mainView)
        }
        installPortalSecurityControls()
        askBeforeOpeningPortal()
    }

    // MARK: Who the portal is open to

    /// The two checkboxes of the nib write their preference by a binding, and
    /// the server opens its port in the same instant. They ask first instead.
    private func askBeforeOpeningPortal() {
        portalCheckbox = takeOver(NetworkPreferences.webServer)
        signInCheckbox = takeOver(WebPortalPreferences.requiresAuthentication)
        showPortalExposure()
    }

    private func takeOver(_ key: PreferenceKey<Bool>) -> NSButton? {
        guard let checkbox = Self.checkbox(boundTo: NetworkPreferences.controllerKeyPath(key), in: mainView) else { return nil }
        checkbox.unbind(.value)
        checkbox.target = self
        checkbox.action = #selector(changePortalExposure(_:))
        return checkbox
    }

    private static func checkbox(boundTo keyPath: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.infoForBinding(.value)?[.observedKeyPath] as? String == keyPath { return button }
        for subview in view.subviews {
            if let found = checkbox(boundTo: keyPath, in: subview) { return found }
        }
        return nil
    }

    private var portalExposure: PortalExposure {
        let preferences = PreferencesSource.process.preferences
        return PortalExposure(isOn: preferences[NetworkPreferences.webServer],
                              requiresSignIn: preferences[WebPortalPreferences.requiresAuthentication],
                              requiresSecondFactor: preferences[WebPortalPreferences.requiresSecondFactor])
    }

    private func showPortalExposure() {
        let exposure = portalExposure
        portalCheckbox?.state = exposure.isOn ? .on : .off
        signInCheckbox?.state = exposure.requiresSignIn ? .on : .off
        secondFactorCheckbox?.state = exposure.requiresSecondFactor ? .on : .off
    }

    /// Any of the switches that decide who the portal is open to was clicked.
    /// Opening it to everyone is confirmed before the server hears of it.
    @objc private func changePortalExposure(_ sender: NSButton) {
        defer { showPortalExposure() }
        let current = portalExposure
        var next = current
        if sender === portalCheckbox { next.isOn = sender.state == .on }
        if sender === signInCheckbox { next.requiresSignIn = sender.state == .on }
        if sender === secondFactorCheckbox { next.requiresSecondFactor = sender.state == .on }

        var needsAccount = false
        if current.needsConfirmation(toBecome: next) {
            switch askWhoSeesThePortal() {
            case .alertFirstButtonReturn:
                next.requiresSignIn = true
                // Nobody could sign in.
                needsAccount = WebPortal.default()?.database?.users(with: nil)?.isEmpty ?? false
            case .alertSecondButtonReturn:
                break
            default:
                return
            }
        }

        // As the bindings write, so that the portal takes each value at once
        // and in this order: it never opens before it knows of the login.
        let settings = NSUserDefaultsController.shared
        if next.requiresSignIn != current.requiresSignIn {
            settings.setBool(next.requiresSignIn, forKey: WebPortalPreferences.requiresAuthentication.name)
        }
        if next.requiresSecondFactor != current.requiresSecondFactor {
            settings.setBool(next.requiresSecondFactor, forKey: WebPortalPreferences.requiresSecondFactor.name)
        }
        if next.isOn != current.isOn {
            settings.setBool(next.isOn, forKey: NetworkPreferences.webServer.name)
        }
        if needsAccount { editUsers(sender) }
    }

    private func askWhoSeesThePortal() -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("Open the web portal without a login?", comment: "Web Sharing pane, alert before the portal opens to everyone")
        alert.informativeText = NSLocalizedString("Any computer that can reach this Mac will see the patients, their images and their reports, and can download the studies and send files to the database.", comment: "Web Sharing pane, alert before the portal opens to everyone")
        alert.addButton(withTitle: NSLocalizedString("Require Login", comment: "Web Sharing pane, alert button: opens the portal to its accounts only"))
        alert.addButton(withTitle: NSLocalizedString("Continue Without Login", comment: "Web Sharing pane, alert button: opens the portal to everyone"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "")).keyEquivalent = "\u{1b}"
        return alert.runModal()
    }

    private func installPortalSecurityControls() {
        let pane = mainView
        guard pane.viewWithTag(85106) == nil else { return }
        let frames = pane.subviews.map { ($0, $0.frame) }
        let warning = NSTextField(wrappingLabelWithString: NSLocalizedString("Sign-in is required, but the connection is not encrypted: whoever can read the network traffic can sign in to the accounts in use. Turn on HTTPS.", comment: "Web Sharing pane, warning under the settings"))
        warning.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        warning.textColor = .systemRed
        let warningWidth = pane.frame.width - 36
        let warningHeight = ceil(warning.sizeThatFits(NSSize(width: warningWidth, height: .greatestFiniteMagnitude)).height)
        warning.frame = NSRect(x: 18, y: 9, width: warningWidth, height: warningHeight)
        // Hidden with HTTPS, and when nobody has to sign in.
        let settings = NSUserDefaultsController.shared
        warning.bind(.hidden, to: settings, withKeyPath: "values." + WebPortalPreferences.usesSSL.name, options: nil)
        warning.bind(NSBindingName("hidden2"), to: settings, withKeyPath: "values." + WebPortalPreferences.requiresAuthentication.name,
                     options: [.valueTransformerName: NSValueTransformerName.negateBooleanTransformerName])
        // In its place while the portal is on and nobody has to sign in.
        let open = NSTextField(wrappingLabelWithString: NSLocalizedString("The web portal is open to everyone: any computer that can reach this Mac sees the patients, images and reports without a login.", comment: "Web Sharing pane, warning under the settings"))
        open.font = warning.font
        open.textColor = warning.textColor
        let openHeight = ceil(open.sizeThatFits(NSSize(width: warningWidth, height: .greatestFiniteMagnitude)).height)
        open.frame = NSRect(x: 18, y: 9, width: warningWidth, height: openHeight)
        open.bind(.hidden, to: settings, withKeyPath: "values." + NetworkPreferences.webServer.name,
                  options: [.valueTransformerName: NSValueTransformerName.negateBooleanTransformerName])
        open.bind(NSBindingName("hidden2"), to: settings, withKeyPath: "values." + WebPortalPreferences.requiresAuthentication.name, options: nil)
        open.bind(NSBindingName("hidden3"), to: settings, withKeyPath: "values." + WebPortalPreferences.requiresSecondFactor.name, options: nil)
        let base = max(warningHeight, openHeight) + 6
        let height = 29 + base
        pane.setFrameSize(NSSize(width: pane.frame.width, height: pane.frame.height + height))
        for (view, frame) in frames { view.frame = frame.offsetBy(dx: 0, dy: height) }
        let toggle = NSButton(checkboxWithTitle: NSLocalizedString("Require two-step sign-in (TOTP) over HTTPS", comment: "Web Sharing pane"),
                              target: self, action: #selector(changePortalExposure(_:)))
        toggle.toolTip = NSLocalizedString("Requires HTTPS and a code from an authenticator app. Disables anonymous WADO and sign-in links.", comment: "Web Sharing pane, TOTP requirements")
        toggle.tag = 85106
        toggle.frame = NSRect(x: 18, y: base + 9, width: pane.frame.width - 130, height: 21)
        secondFactorCheckbox = toggle
        pane.addSubview(toggle)
        pane.addSubview(warning)
        pane.addSubview(open)
        let certificates = NSButton(title: "HTTPS…", target: self, action: #selector(manageCertificates))
        certificates.frame = NSRect(x: pane.frame.width - 108, y: base + 3, width: 95, height: 32)
        pane.addSubview(certificates)
    }

    @objc private func manageCertificates() {
        let preferences = PreferencesSource.process.preferences
        let label = NSTextField(string: preferences[WebPortalPreferences.managedCertificateLabel] ?? "")
        label.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        let alert = NSAlert()
        alert.messageText = "IsiX · HTTPS"
        let status = PortalCertificateManager.status
        func formatted(_ date: Date?) -> String {
            date.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? "—"
        }
        let dates = String(format: NSLocalizedString("Expires %@ · Last check %@", comment: "Portal TLS certificate"),
                           formatted(status.expiration), formatted(status.attempt))
        let explanation = NSLocalizedString("For automatic renewal, enter the Keychain label used by your issuer. Leave blank for manual selection.", comment: "Portal TLS certificate")
        alert.informativeText = [dates, status.problem?.notice, explanation].compactMap { $0 }.joined(separator: "\n\n")
        alert.accessoryView = label
        alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        // Only the application can make another of its own: one the user or an
        // issuer brought is renewed where it came from.
        if label.stringValue.isEmpty && WebServerIdentity.portalPresentsOneMadeHere {
            alert.addButton(withTitle: NSLocalizedString("Make a New Certificate", comment: "Portal TLS certificate, button"))
        }
        alert.window.initialFirstResponder = label
        switch alert.runModal() {
        case .alertFirstButtonReturn: break
        case .alertThirdButtonReturn: return makeNewCertificate()
        default: return
        }
        let value = label.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        preferences.set(value.isEmpty ? nil : value, for: WebPortalPreferences.managedCertificateLabel)
        WebPortal.default()?.server?.requestCertificateCheck()
    }

    /// Another certificate of the application's own, for the portal and XML-RPC.
    private func makeNewCertificate() {
        let expiration = WebServerIdentity.renew()
        WebPortal.default()?.server?.requestCertificateCheck()
        getTLSCertificate()
        let alert = NSAlert()
        if let expiration {
            alert.messageText = String(format: NSLocalizedString("A new certificate was made. It expires %@.", comment: "Portal TLS certificate"),
                                       DateFormatter.localizedString(from: expiration, dateStyle: .medium, timeStyle: .short))
            alert.informativeText = NSLocalizedString("Browsers and programs that accepted the previous certificate have to accept this one.", comment: "Portal TLS certificate")
        } else {
            alert.alertStyle = .warning
            alert.messageText = NSLocalizedString("The new certificate could not be made.", comment: "Portal TLS certificate")
        }
        alert.runModal()
    }

    public override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        // Off the main thread it did nothing, and still does not.
        guard Thread.isMainThread, keyPath == "selection" else { return }
        assumeMainActor(self) { $0.selectionDidChange() }
    }

    private func selectionDidChange() {
        let study = (studiesArrayController?.selectedObjects as NSArray?)?.lastObject as? DicomStudy
        // Automatically display the selected study in the main DB window
        if let study = study {
            _ = BrowserController.currentBrowser()?.display(study, object: study, command: "Select")
        }
    }

    public override func willUnselect() {
        assumeMainActor(self) { $0.willUnselectOnMainActor() }
    }

    private func willUnselectOnMainActor() {
        self.mainView.window?.makeFirstResponder(nil)

        _ = saveAccounts()

        BrowserController.currentBrowser()?.testPredicate = nil
        BrowserController.currentBrowser()?.outlineViewRefresh()

        NotificationCenter.default.removeObserver(self, name: NSNotification.Name("WebPortalUsernameChanged"), object: nil)
    }

    @objc(smartAlbumHelpButton:)
    @IBAction public func smartAlbumHelpButton(_ sender: Any?) {
        if tag(of: sender) == 0 {
            try? FileManager.default.removeItem(atPath: (NSTemporaryDirectory() as NSString).appendingPathComponent("OsiriXTables.pdf"))
            if let source = Bundle.main.path(forResource: "OsiriXTables", ofType: "pdf") {
                try? FileManager.default.copyItem(atPath: source, toPath: (NSTemporaryDirectory() as NSString).appendingPathComponent("OsiriXTables.pdf"))
            }
            NSWorkspace.shared.open(URL(fileURLWithPath: (NSTemporaryDirectory() as NSString).appendingPathComponent("OsiriXTables.pdf")))
        }

        if tag(of: sender) == 1 {
            if let url = URL(string: "http://developer.apple.com/documentation/Cocoa/Conceptual/Predicates/Articles/pSyntax.html#//apple_ref/doc/uid/TP40001795") {
                NSWorkspace.shared.open(url)
            }
        }

        if tag(of: sender) == 2 {
            self.mainView.window?.makeFirstResponder(nil)

            do {
                try HorosObjCException.perform {
                    let filter = ((self.userArrayController?.selectedObjects as NSArray?)?.lastObject as? NSObject)?.value(forKey: "studyPredicate") as? String
                    BrowserController.currentBrowser()?.testPredicate = DicomDatabase.predicate(forSmartAlbumFilter: filter)
                    BrowserController.currentBrowser()?.outlineViewRefresh()
                    BrowserController.currentBrowser()?.testPredicate = nil
                    HorosAlertPanel.runInformational(title: NSLocalizedString("Study Filter", comment: ""),
                                                     message: NSLocalizedString("The result is now displayed in the Database Window.", comment: ""),
                                                     defaultButton: NSLocalizedString("OK", comment: ""),
                                                     alternateButton: nil,
                                                     otherButton: nil)
                }
            } catch {
                let e = (error as NSError).userInfo[HorosObjCExceptionKey]
                HorosAlertPanel.runCritical(title: NSLocalizedString("Error", comment: ""),
                                            message: String(format: NSLocalizedString("This filter is NOT working: %@", comment: ""), objectDescription(e)),
                                            defaultButton: NSLocalizedString("OK", comment: ""),
                                            alternateButton: nil,
                                            otherButton: nil)
            }
        }
    }

    @objc(openKeyChainAccess:)
    @IBAction public func openKeyChainAccess(_ sender: Any?) {
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.keychainaccess")

        if let path = path {
            NSWorkspace.shared.openApplication(at: path, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { NSLog("Unable to open Keychain Access: %@", error.localizedDescription) }
            }
        }
    }

    @objc(copyMissingCustomizedFiles:)
    @IBAction public func copyMissingCustomizedFiles(_ sender: Any?) {
        let source = ((Bundle.main.resourcePath ?? "") as NSString).appendingPathComponent("WebServicesHTML")
        FileManager.default.copyItem(atPath: source, toPath: StorageLocations.customWebPagesPath(for: .running), byReplacingExisting: false, error: nil)
    }

    @objc(editUsers:)
    @IBAction public func editUsers(_ sender: Any?) {
        guard let usersPanel = usersPanel, let window = self.mainView.window else { return }
        window.beginSheet(usersPanel) { response in
            self.editUsersSheetDidEnd(usersPanel, returnCode: response.rawValue, contextInfo: nil)
        }
    }

    @objc(exitEditUsers:)
    @IBAction public func exitEditUsers(_ sender: Any?) {
        // A field that refuses what was typed says why and keeps it; so does
        // an account that is refused.
        guard let usersPanel, usersPanel.makeFirstResponder(nil), saveAccounts() else { return }
        usersPanel.sheetParent?.endSheet(usersPanel)
    }

    /// Saves the accounts of the portal. When they are not saved, says which
    /// one is refused and why, selects it, and offers to go back to the
    /// accounts as they are in the file: a full disk would otherwise keep the
    /// sheet open for good. False when what the window shows was not saved.
    private func saveAccounts() -> Bool {
        guard let database = WebPortal.default()?.database, let refusal = WebPortalAccountsRefusal(saving: database) else { return true }
        if let first = refusal.accounts.first?.account {
            userArrayController?.setSelectedObjects([first])
        }
        let answer = HorosAlertPanel.runCritical(title: NSLocalizedString("The changes to the Web Portal accounts were not saved.", comment: "Web Sharing pane, alert"),
                                                 message: refusal.explanation + "\n\n" + NSLocalizedString("None of the changes is in use yet, deleted accounts and removed rights included.", comment: "Web Sharing pane, alert: the changes to the accounts were not saved"),
                                                 defaultButton: NSLocalizedString("OK", comment: ""),
                                                 alternateButton: NSLocalizedString("Discard Changes…", comment: "Web Sharing pane, alert: gives up every change to the accounts, after a confirmation"),
                                                 otherButton: nil)
        guard answer == HorosAlertPanel.alternateResponse else { return false }
        let confirmation = HorosAlertPanel.runCritical(title: NSLocalizedString("Discard every change made to the Web Portal accounts since they were last saved?", comment: "Web Sharing pane, confirmation"),
                                                       message: "",
                                                       defaultButton: NSLocalizedString("Cancel", comment: ""),
                                                       alternateButton: NSLocalizedString("Discard", comment: ""),
                                                       otherButton: nil)
        if confirmation == HorosAlertPanel.alternateResponse {
            userArrayController?.setSelectedObjects([])
            // Read again from the file, where a connection may have changed them.
            database.managedObjectContext?.beginPortalRequest()
            // The accounts added are gone and those deleted are back.
            try? userArrayController?.fetch(with: nil, merge: false)
        }
        return false
    }

    @objc(editUsersSheetDidEnd:returnCode:contextInfo:)
    func editUsersSheetDidEnd(_ sheet: NSWindow, returnCode: Int, contextInfo: UnsafeMutableRawPointer?) {
        sheet.orderOut(nil)

        _ = saveAccounts()
    }
}

/// What the former `%@` printed for `value`: its description, "(null)" for nil.
private func objectDescription(_ value: Any?) -> String {
    guard let value = value else { return "(null)" }
    return String(format: "%@", value as AnyObject as! CVarArg)
}
