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
import Darwin
import IsiXDICOMNetwork
import IsiXKeychain
import IsiXPreferences
import PreferencePanes
import SecurityInterface

//char *GetPrivateIP()
//{
//	struct			hostent *h;
//	char			hostname[100];
//	gethostname(hostname, 99);
//	if ((h=gethostbyname(hostname)) == NULL)
//	{
//        perror("Error: ");
//        return (char*)"(Error locating Private IP Address)";
//    }
//
//    return (char*) inet_ntoa(*((struct in_addr *)h->h_addr));
//}

/// The Listener preference pane: the DICOM listener and its TLS sheet.
///
/// Implemented in Swift: the Objective-C name, the selectors, the
/// outlets and the bindings of OSIListenerPreferencePanePref.xib are those
/// of the former class. The user defaults it reads and writes (AETITLE,
/// AEPORT, DICOMTimeout and the TLSStoreSCP* keys) keep their names and
/// stored types.
// Main actor: a preferences pane, which the preferences window creates, shows
// and hides on the main thread. Its NSPreferencePane overrides, nonisolated in
// the SDK, run their bodies on the main actor through assumeMainActor.
@MainActor
@objc(OSIListenerPreferencePanePref)
public final class OSIListenerPreferencePanePref: NSPreferencePane {
    @IBOutlet var ipField: NSTextField?
    @IBOutlet var nameField: NSTextField?

    @IBOutlet var sharingNameField: NSTextField?

    @IBOutlet var preferredSyntaxPopUpButton: NSPopUpButton?

    /// Retained by the former -initWithBundle:, released in -dealloc: a strong outlet.
    @IBOutlet var TLSSettingsWindow: NSWindow?
    @objc public dynamic var TLSAuthenticationCertificate: String?
    @IBOutlet var TLSChooseCertificateButton: NSButton?
    @IBOutlet var TLSCertificateButton: NSButton?
    /// The rows of the cipher suite table: mutable dictionaries that
    /// -selectAllSuites: and -deselectAllSuites: change in place.
    @objc public dynamic var TLSSupportedCipherSuite: NSArray?
    @objc public dynamic var TLSUseDHParameterFileURL: Bool = false
    @objc public dynamic var TLSDHParameterFileURL: URL?

    @objc public dynamic var TLSCertificateVerification: TLSCertificateVerificationType = RequirePeerCertificate

    @objc public dynamic var TLSUseSameAETITLE: Bool = false
    @objc public dynamic var TLSStoreSCPAETITLE: String?
    @IBOutlet var TLSStoreSCPAETITLEIsDefaultAETButton: NSButton?
    @objc public dynamic var TLSStoreSCPAETITLEIsDefaultAET: Bool = false

    @IBOutlet var TLSAETitleTextField: NSTextField?
    @IBOutlet var TLSPortTextField: NSTextField?
    @IBOutlet var TLSPreferredSyntaxTextField: NSTextField?

    @IBOutlet var mainWindow: NSWindow?

    /// The line saying whose queries and retrieves the DICOM listener answers.
    @IBOutlet var listenerQueryStatusField: NSTextField?

    /// The XML-RPC box: the line saying who can send messages, and the password
    /// controls, which only apply while other computers are answered.
    @IBOutlet var xmlrpcStatusField: NSTextField?
    @IBOutlet var xmlrpcPasswordCheckbox: NSButton?
    @IBOutlet var xmlrpcPasswordButton: NSButton?
    /// Whether the settings shown last let other computers in without a
    /// password, so the warning is asked once, on the change that does it.
    private var xmlrpcWasOpen = false
    private var xmlrpcPaneSelected = false
    private var xmlrpcConfigured: Bool?
    private var xmlrpcStatusRead: Task<Void, Never>?
    private var addressRead: Task<Void, Never>?

    /// The nib's top-level objects, kept for the pane's lifetime.
    private var _tlos: NSArray?

    /// -init as the former class inherited it: a pane without its nib.
    public override init() {
        super.init()
    }

    @objc(initWithBundle:)
    public override init(bundle: Bundle) {
        // The former -initWithBundle: called [super init], not [super initWithBundle:].
        super.init()
        assumeMainActor(self) { $0.finishInitOnMainActor() }
    }

    private func finishInitOnMainActor() {
        var topLevelObjects: NSArray?
        instantiatePaneNib(named: "OSIListenerPreferencePanePref", mirrors: false, topLevelObjects: &topLevelObjects)
        _tlos = topLevelObjects

        if let view = mainWindow?.contentView {
            self.mainView = view
            // Whether the listener is listening, and why not: ticking its box used
            // to show nothing either way. The line looks for the room to the right
            // of the time-outs, where it is before the pane is mirrored.
            ListenerStatusLine.install(in: view)
        }
        PaneMirror.mirrorWindows(of: topLevelObjects)
        self.mainViewDidLoad()
    }

    @objc(IPv4Address)
    func IPv4Address() -> NSArray {
        Self.hostAddresses() as NSArray
    }

    nonisolated private static func hostAddresses() -> [String] {
        let addresses = DefaultPreferences.currentHost().addresses.filter {
            $0.components(separatedBy: ".").count == 4 && $0 != "127.0.0.1"
        }
        return addresses.isEmpty ? ["127.0.0.1"] : addresses
    }

    private func displayHostAddresses() {
        // Host resolution can block until the system's DNS timeout. Search
        // indexes the nib without opening this pane or requesting addresses.
        addressRead = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let addresses = await Task.detached(priority: .utility) { Self.hostAddresses() }.value
            guard !Task.isCancelled, let self else { return }
            self.ipField?.stringValue = addresses.joined(separator: ", ")
            self.addressRead = nil
        }
    }

    /// The nib sends -awakeFromNib to its owner too. The former method did not call super.
    public override func awakeFromNib() {
        assumeMainActor(self) { $0.awakeFromNibOnMainActor() }
    }

    private func awakeFromNibOnMainActor() {
        (sharingNameField?.cell as? NSTextFieldCell)?.placeholderString = UserDefaults.defaultBonjourSharingName()
    }

    deinit {
        NSLog("dealloc OSIListenerPreferencePanePref")
    }

    @objc(installPortFormattersInView:)
    func installPortFormattersInView(_ view: NSView) {
        if let textField = view as? NSTextField {
            let key = textField.infoForBinding(.value)?[.observedKeyPath] as? String
            if let key, ["values.AEPORT", "values.TLSStoreSCPAEPORT", "values.httpXMLRPCServerPort"].contains(key) {
                let formatter = DICOMNodeFormatter(field: "Port")
                textField.formatter = formatter
            }
        }
        for child in view.subviews { installPortFormattersInView(child) }
    }

    public override func mainViewDidLoad() {
        assumeMainActor(self) { $0.mainViewDidLoadOnMainActor() }
    }

    private func mainViewDidLoadOnMainActor() {
        if let view = mainWindow?.contentView { installPortFormattersInView(view) }
        if let view = TLSSettingsWindow?.contentView { installPortFormattersInView(view) }
        // Which application opens the links, and the choice of it: a sheet
        // built in code, behind a button on the title line of the XML-RPC box,
        // which places itself by the direction of the pane, mirrored by now.
        if let view = mainWindow?.contentView { LinkSchemeSettings.installButton(in: view) }
        let defaults = UserDefaults.standard

        if defaults.integer(forKey: "DICOMTimeout") < 1 {
            defaults.set("1", forKey: "DICOMTimeout")
        }

        if defaults.integer(forKey: "DICOMTimeout") > 480 {
            defaults.set("480", forKey: "DICOMTimeout")
        }

        //setup GUI

        var hostname = [CChar](repeating: 0, count: Int(_POSIX_HOST_NAME_MAX) + 1)
        gethostname(&hostname, Int(_POSIX_HOST_NAME_MAX))
        let name = NSString(utf8String: hostname)

        ipField?.stringValue = ""
        setObjCStringValue(nameField, name)

        getTLSCertificate()
    }

    public override func willSelect() {
        assumeMainActor(self) { $0.willSelectOnMainActor() }
    }

    private func willSelectOnMainActor() {
        // Searching preferences loads every pane. Only a displayed Listener
        // pane needs to observe changes or request the remote-access status.
        guard !xmlrpcPaneSelected else { return }
        xmlrpcPaneSelected = true
        displayHostAddresses()
        NotificationCenter.default.addObserver(self, selector: #selector(xmlrpcDefaultsChanged(_:)),
                                               name: UserDefaults.didChangeNotification, object: nil)
        xmlrpcWasOpen = XMLRPCAccessPolicy.policy(from: .standard).answersOtherComputersWithoutPassword
        refreshXMLRPCAccess()
        refreshListenerQueryScope()
    }

    public override func willUnselect() {
        assumeMainActor(self) { $0.willUnselectOnMainActor() }
    }

    private func willUnselectOnMainActor() {
        xmlrpcPaneSelected = false
        addressRead?.cancel()
        addressRead = nil
        NotificationCenter.default.removeObserver(self, name: UserDefaults.didChangeNotification, object: nil)
        invalidateXMLRPCStatus()
        mainView.window?.makeFirstResponder(nil)

        if UserDefaults.standard.integer(forKey: "DICOMTimeout") < 1 {
            UserDefaults.standard.set("1", forKey: "DICOMTimeout")
        }

        if UserDefaults.standard.integer(forKey: "DICOMTimeout") > 480 {
            UserDefaults.standard.set("480", forKey: "DICOMTimeout")
        }
    }

    // MARK: - DICOM queries

    /// Says who can list the patients and take the studies through the DICOM
    /// listener, in the colour of the risk; dimmed while no listener is on.
    private func refreshListenerQueryScope() {
        let preferences = PreferencesSource.process.preferences
        let text: String, color: NSColor
        switch ListenerQueryScope(stored: preferences[NetworkPreferences.listenerQueryScope]) {
        case .registeredNodes:
            text = NSLocalizedString("Only this Mac and the active DICOM nodes listed in Locations can query the database and retrieve its studies.", comment: "Listener preferences: whose DICOM queries are answered")
            color = .secondaryLabelColor
        case .localNetwork:
            text = NSLocalizedString("Any computer on the local network can list the patients in the database and retrieve their studies.", comment: "Listener preferences: whose DICOM queries are answered")
            color = .systemOrange
        case .anyAddress:
            text = NSLocalizedString("Any computer that can reach this Mac can list the patients in the database and retrieve their studies.", comment: "Listener preferences: whose DICOM queries are answered")
            color = .systemRed
        }
        let listens = preferences[NetworkPreferences.storeSCP] || preferences[NetworkPreferences.tlsListener]
        listenerQueryStatusField?.stringValue = text
        listenerQueryStatusField?.textColor = listens ? color : .disabledControlTextColor
    }

    // MARK: - XML-RPC

    // Nonisolated: the defaults post their change on the thread that wrote
    // them, such as a database saving on its own queue, and a main-actor
    // method called there stops the application in its isolation check.
    @objc nonisolated func xmlrpcDefaultsChanged(_ notification: Notification) {
        // Unsafe only for the compiler: the pane is used only on the main
        // queue, where this block runs.
        nonisolated(unsafe) weak let pane = self
        DispatchQueue.main.async {
            pane?.refreshXMLRPCAccess()
            pane?.refreshListenerQueryScope()
        }
    }

    /// The options a link's request reads as a call of the server does:
    /// whether it also asks the PACS On-Demand nodes, closes the viewers,
    /// brings the application to the front, waits for a study and tells of a
    /// failure. Each is the key its control is bound to.
    static let requestOptionKeyPaths: Set<String> = [
        NetworkPreferences.controllerKeyPath(NetworkPreferences.xmlrpcWithPACSOnDemand),
        NetworkPreferences.controllerKeyPath(NetworkPreferences.closeAllWindowsBeforeXMLRPCOpen),
        NetworkPreferences.controllerKeyPath(NetworkPreferences.bringOsiriXToFrontAfterReceivingMessage),
        NetworkPreferences.controllerKeyPath(NetworkPreferences.xmlrpcServerWaitForStudy),
        NetworkPreferences.controllerKeyPath(NetworkPreferences.xmlrpcServerShowsFailureAlerts),
    ]

    /// Enables the controls of `view` bound to an option of the requests, or dims them.
    private func setRequestOptions(enabled: Bool, in view: NSView) {
        if let control = view as? NSControl,
           let key = control.infoForBinding(.value)?[.observedKeyPath] as? String, Self.requestOptionKeyPaths.contains(key) {
            control.isEnabled = enabled
        }
        for child in view.subviews { setRequestOptions(enabled: enabled, in: child) }
    }

    private func invalidateXMLRPCStatus() {
        xmlrpcStatusRead?.cancel()
        xmlrpcStatusRead = nil
        xmlrpcConfigured = nil
    }

    /// Says who can send messages, in the colour of the risk, and enables the
    /// password controls only where they apply. The links and the server are
    /// two switches: what only the server reads follows the server, in the
    /// nib; what a link's request reads too is enabled here, with either.
    func refreshXMLRPCAccess() {
        // A defaults notification may already be queued when the pane closes.
        guard xmlrpcPaneSelected else { return }
        let defaults = UserDefaults.standard
        let policy = XMLRPCAccessPolicy.policy(from: defaults)
        let serverOn = defaults.bool(forKey: NetworkPreferences.xmlrpcServer.name)
        if let view = mainWindow?.contentView {
            setRequestOptions(enabled: serverOn || defaults.bool(forKey: NetworkPreferences.linkSchemeSupport.name), in: view)
        }
        let othersAnswered = policy.scope != .thisMac
        xmlrpcPasswordCheckbox?.isEnabled = serverOn && othersAnswered
        xmlrpcPasswordButton?.isEnabled = serverOn && othersAnswered && policy.requirePassword

        if othersAnswered && policy.requirePassword && xmlrpcConfigured == nil {
            // The helper's wait can spin a nested run loop. Never run it on
            // the main thread, including while AppKit tears down a window.
            xmlrpcStatusField?.stringValue = ""
            guard xmlrpcStatusRead == nil else { return }
            xmlrpcStatusRead = Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                let configured = await Task.detached(priority: .utility) { XMLRPCServerCredential.isConfigured }.value
                guard !Task.isCancelled, let self else { return }
                self.xmlrpcStatusRead = nil
                self.xmlrpcConfigured = configured
                self.refreshXMLRPCAccess()
            }
            return
        }
        let summary = policy.summary(hasCredential: xmlrpcConfigured ?? false)
        xmlrpcStatusField?.stringValue = summary.text
        switch (serverOn, summary.severity) {
        case (false, _): xmlrpcStatusField?.textColor = .disabledControlTextColor
        case (_, .normal): xmlrpcStatusField?.textColor = .secondaryLabelColor
        case (_, .caution): xmlrpcStatusField?.textColor = .systemOrange
        case (_, .danger): xmlrpcStatusField?.textColor = .systemRed
        }
    }

    /// The scope menu and the password checkbox. Letting other computers in
    /// without a password is confirmed first, because it exposes patient data to
    /// the network, and undone if the user does not confirm it.
    @IBAction public func xmlrpcAccessChanged(_ sender: Any?) {
        let defaults = UserDefaults.standard
        let open = XMLRPCAccessPolicy.policy(from: defaults).answersOtherComputersWithoutPassword
        if open && !xmlrpcWasOpen {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = NSLocalizedString("Accept XML-RPC messages without authentication?", comment: "XML-RPC security alert")
            alert.informativeText = XMLRPCServerAccess.unauthenticatedExposureWarning
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Continue", comment: ""))
            if alert.runModal() != .alertSecondButtonReturn {
                defaults.set(true, forKey: XMLRPCServerAccess.requirePasswordKey)
            }
        }
        xmlrpcWasOpen = XMLRPCAccessPolicy.policy(from: defaults).answersOtherComputersWithoutPassword
        refreshXMLRPCAccess()
    }

    @IBAction public func setXMLRPCPassword(_ sender: Any?) {
        guard let window = mainView.window else { return }
        XMLRPCRemoteAccessPanel.editCredential(attachedTo: window) { [weak self] in
            self?.invalidateXMLRPCStatus()
            self?.refreshXMLRPCAccess()
        }
    }

    @IBAction func smartAlbumHelpButton(_ sender: Any?) {
        if objcTag(sender) == 0 {
            try? FileManager.default.removeItem(atPath: (NSTemporaryDirectory() as NSString).appendingPathComponent("OsiriXTables.pdf"))
            if let source = Bundle.main.path(forResource: "OsiriXTables", ofType: "pdf") {
                try? FileManager.default.copyItem(atPath: source, toPath: (NSTemporaryDirectory() as NSString).appendingPathComponent("OsiriXTables.pdf"))
            }
            NSWorkspace.shared.open(URL(fileURLWithPath: (NSTemporaryDirectory() as NSString).appendingPathComponent("OsiriXTables.pdf")))
        }

        if objcTag(sender) == 1 {
            if let url = NSURL(string: "http://developer.apple.com/documentation/Cocoa/Conceptual/Predicates/Articles/pSyntax.html#//apple_ref/doc/uid/TP40001795") as URL? {
                NSWorkspace.shared.open(url)
            }
        }
    }

    @IBAction func openKeyChainAccess(_ sender: Any?) {
        if let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.keychainaccess") {
            NSWorkspace.shared.openApplication(at: path, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { NSLog("Unable to open Keychain Access: %@", error.localizedDescription) }
            }
        }
    }

    /// Opens a pane of System Settings by its address: the scheme System
    /// Settings registers, then the identifier of the settings extension that
    /// shows the pane. Opening an address sends no Apple Event, so a sandbox
    /// allows it. Tells the user where the pane is when System Settings did
    /// not take the address.
    private func openSystemSettings(pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane), NSWorkspace.shared.open(url) { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("System Settings could not be opened.", comment: "")
        alert.informativeText = NSLocalizedString("To change the network addresses or the name of this Mac, open System Settings and choose Network or General > Sharing.", comment: "")
        alert.runModal()
    }

    @IBAction public func editAddresses(_ sender: Any?) {
        openSystemSettings(pane: "com.apple.Network-Settings.extension")
    }

    @IBAction public func editHostname(_ sender: Any?) {
        openSystemSettings(pane: "com.apple.Sharing-Settings.extension")
    }

    // MARK: TLS

    /// The preferences that controls of the TLS sheet are bound to, as they are
    /// before it opens: the others change with OK only, and these with each edit.
    private struct TLSSheetPreferences {
        private static let keys = [NetworkPreferences.tlsListener.name, NetworkPreferences.tlsListenerPort.name]
        private let values: [String: Any?]

        init(in preferences: UserDefaults) {
            values = Dictionary(uniqueKeysWithValues: Self.keys.map { ($0, preferences.object(forKey: $0)) })
        }

        /// Puts back those that changed; one that was not stored is removed again.
        func restore(in preferences: UserDefaults) {
            for (key, value) in values where preferences.object(forKey: key) as? NSObject != value as? NSObject {
                if let value { preferences.set(value, forKey: key) } else { preferences.removeObject(forKey: key) }
            }
        }
    }

    /// The user chose another certificate in the TLS sheet, which the running
    /// listener does not present yet.
    private var choseTLSIdentity = false

    @IBAction public func editTLS(_ sender: Any?) {
        // The Keychain has the choice whatever closes the sheet. Asked for at the
        // end, the listeners take it with the settings that OK stores, and never
        // with those that Cancel puts back.
        choseTLSIdentity = false
        defer { if choseTLSIdentity { PreferencesSource.process.processGraph.dicomListener.applyTLSIdentity() } }
        let preferences = PreferencesSource.process.preferences
        let before = TLSSheetPreferences(in: preferences)

        self.TLSSupportedCipherSuite = DICOMTLS.cipherSuiteRows(saved: UserDefaults.standard.value(forKey: "TLSStoreSCPCipherSuites")) as NSArray

        self.TLSUseDHParameterFileURL = objcBoolValue(UserDefaults.standard.value(forKey: "TLSStoreSCPUseDHParameterFileURL"))
        var dhParameterFileURL = UserDefaults.standard.value(forKey: "TLSStoreSCPDHParameterFileURL") as? String
        if dhParameterFileURL == nil {
            dhParameterFileURL = NSHomeDirectory()
        }
        self.TLSDHParameterFileURL = NSURL(fileURLWithPath: dhParameterFileURL!) as URL

        if UserDefaults.standard.value(forKey: "TLSStoreSCPCertificateVerification") != nil {
            self.TLSCertificateVerification = TLSCertificateVerificationType(rawValue: UInt32(bitPattern: objcIntValue(UserDefaults.standard.value(forKey: "TLSStoreSCPCertificateVerification"))))
        } else {
            self.TLSCertificateVerification = IgnorePeerCertificate
        }

        self.TLSUseSameAETITLE = objcBoolValue(UserDefaults.standard.value(forKey: "TLSUseSameAETITLE"))
        self.TLSStoreSCPAETITLE = UserDefaults.standard.value(forKey: "TLSStoreSCPAETITLE") as? String
        self.TLSStoreSCPAETITLEIsDefaultAET = preferences.bool(forKey: "TLSStoreSCPAETITLEIsDefaultAET")
        if self.TLSUseSameAETITLE || (self.TLSStoreSCPAETITLE?.utf16.count ?? 0) <= 0 {
            self.TLSUseSameAETITLE = true
            self.TLSStoreSCPAETITLE = UserDefaults.standard.object(forKey: "AETITLE") as? String
        }

        updateTLSStoreSCPAETITLEIsDefaultAETButton()

        setObjCStringValue(TLSPreferredSyntaxTextField, preferredSyntaxPopUpButton?.selectedItem?.title)

        if UserDefaults.standard.integer(forKey: "TLSStoreSCPAEPORT") <= 0 {
            UserDefaults.standard.set(DICOMNodeFormatter.alternativePort(to: UserDefaults.standard.integer(forKey: "AEPORT")), forKey: "TLSStoreSCPAEPORT")
        }

        guard let sheet = TLSSettingsWindow else { return }
        if let window = mainView.window {
            window.beginSheet(sheet, completionHandler: nil)
        }

        let result = NSApp.runModal(for: sheet)
        if result != .stop {
            // Ended as usual, the edit under way would store its text, and warn about its port.
            ((sheet.firstResponder as? NSText)?.delegate as? NSControl)?.abortEditing()
        }
        sheet.makeFirstResponder(nil)
        // Before the run loop goes on, where the listeners take changed settings.
        if result != .stop { before.restore(in: preferences) }

        sheet.sheetParent?.endSheet(sheet)
        sheet.orderOut(self)

        if result == .stop {
            if (self.TLSStoreSCPAETITLE?.utf16.count ?? 0) <= 0 {
                self.TLSUseSameAETITLE = true
                self.TLSStoreSCPAETITLE = UserDefaults.standard.object(forKey: "AETITLE") as? String
            }

            if UserDefaults.standard.integer(forKey: "TLSStoreSCPAEPORT") <= 0 {
                UserDefaults.standard.set(DICOMNodeFormatter.alternativePort(to: UserDefaults.standard.integer(forKey: "AEPORT")), forKey: "TLSStoreSCPAEPORT")
            }

            UserDefaults.standard.set(self.TLSSupportedCipherSuite, forKey: "TLSStoreSCPCipherSuites")
            UserDefaults.standard.set(NSNumber(value: self.TLSUseDHParameterFileURL), forKey: "TLSStoreSCPUseDHParameterFileURL")
            UserDefaults.standard.set((self.TLSDHParameterFileURL as NSURL?)?.path, forKey: "TLSStoreSCPDHParameterFileURL")
            UserDefaults.standard.set(NSNumber(value: Int32(bitPattern: self.TLSCertificateVerification.rawValue)), forKey: "TLSStoreSCPCertificateVerification")
            UserDefaults.standard.set(NSNumber(value: self.TLSUseSameAETITLE), forKey: "TLSUseSameAETITLE")
            UserDefaults.standard.set(self.TLSStoreSCPAETITLE, forKey: "TLSStoreSCPAETITLE")
            UserDefaults.standard.set(NSNumber(value: self.TLSStoreSCPAETITLEIsDefaultAET), forKey: "TLSStoreSCPAETITLEIsDefaultAET")
        }
    }

    @IBAction public func cancel(_ sender: Any?) {
        NSApp.abortModal()
    }

    @IBAction public func ok(_ sender: Any?) {
        NSApp.stopModal()
    }

    @IBAction public func selectAllSuites(_ sender: Any?) {
        for suite in self.TLSSupportedCipherSuite ?? [] {
            let row = objcMutableDictionary(suite)
            row.setObject(NSNumber(value: TLSNodeSettings.selectAllMarks(row["Cipher"] as? String ?? "")), forKey: "Supported" as NSString)
        }
    }

    @IBAction public func deselectAllSuites(_ sender: Any?) {
        for suite in self.TLSSupportedCipherSuite ?? [] {
            objcMutableDictionary(suite).setObject(NSNumber(value: false), forKey: "Supported" as NSString)
        }
    }

    @IBAction public func chooseTLSCertificate(_ sender: Any?) {
        let certificates = KeychainIdentities.serverIdentities().map { $0 as [Any] }

        if (certificates?.count ?? 0) > 0 {
            SFChooseIdentityPanel.shared().setAlternateButtonTitle(NSLocalizedString("Cancel", comment: ""))
            let clickedButton = SFChooseIdentityPanel.shared().runModal(forIdentities: certificates, message: NSLocalizedString("Choose a certificate from the following list.", comment: ""))

            if clickedButton == NSApplication.ModalResponse.OK.rawValue {
                if let identity = SFChooseIdentityPanel.shared().identity() {
                    if KeychainIdentities.setPreferredIdentity(identity.takeUnretainedValue(), forName: TLS_KEYCHAIN_IDENTITY_NAME_SERVER) == errSecSuccess {
                        choseTLSIdentity = true
                    }
                    getTLSCertificate()
                }
            } else if clickedButton == NSApplication.ModalResponse.cancel.rawValue {
                return
            }
        } else {
            let clickedButton = HorosAlertPanel.runCritical(title: NSLocalizedString("No Valid Certificate", comment: ""), message: NSLocalizedString("Your Keychain does not contain any valid certificate.", comment: ""), defaultButton: NSLocalizedString("Help", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil)

            if clickedButton == NSApplication.ModalResponse.OK.rawValue {
                if let url = NSURL(string: URL_HOROS_DOC_SECURITY) as URL? {
                    NSWorkspace.shared.open(url)
                }
            }

            return
        }
    }

    @IBAction public func viewTLSCertificate(_ sender: Any?) {
        KeychainCertificatePresentation.openCertificatePanel(forLabel: TLS_KEYCHAIN_IDENTITY_NAME_SERVER)
    }

    @objc public func getTLSCertificate() {
        var name = KeychainCertificatePresentation.certificateName(forLabel: TLS_KEYCHAIN_IDENTITY_NAME_SERVER)
        let icon = KeychainCertificatePresentation.certificateIcon(forLabel: TLS_KEYCHAIN_IDENTITY_NAME_SERVER)

        if name == nil {
            name = NSLocalizedString("No certificate selected.", comment: "")
            TLSCertificateButton?.isHidden = true
            TLSChooseCertificateButton?.title = NSLocalizedString("Choose", comment: "")
        } else {
            TLSCertificateButton?.isHidden = false
            TLSCertificateButton?.image = icon
            TLSChooseCertificateButton?.title = NSLocalizedString("Change", comment: "")
        }

        self.TLSAuthenticationCertificate = name
    }

    @IBAction public func useSameAETitleForTLSListener(_ sender: Any?) {
        let aet: String?
        if (sender as? NSButton)?.state == .on {
            aet = UserDefaults.standard.object(forKey: "AETITLE") as? String
            self.TLSStoreSCPAETITLE = aet
            updateTLSStoreSCPAETITLEIsDefaultAETButton()
        }
    }

    @IBAction public func activateDICOMTLSListenerAction(_ sender: Any?) {
        updateTLSStoreSCPAETITLEIsDefaultAETButton()
    }

    /// Enables the box that makes the TLS title the default one, which has a
    /// meaning only with two listeners and two titles. Its mark is the bound
    /// property's, and stays while the box is dimmed: a state set here would show
    /// what the property, which OK stores, does not have.
    @objc public func updateTLSStoreSCPAETITLEIsDefaultAETButton() {
        TLSStoreSCPAETITLEIsDefaultAETButton?.isEnabled = UserDefaults.standard.bool(forKey: "STORESCP")
            && UserDefaults.standard.bool(forKey: "STORESCPTLS")
            && !objcStringEquals(TLSAETitleTextField?.stringValue, UserDefaults.standard.object(forKey: "AETITLE"))
    }

    // MARK: NSControl Delegate Methods

    @objc(controlTextDidEndEditing:)
    public func controlTextDidEndEditing(_ aNotification: Notification) {
        let textField = aNotification.object as AnyObject?
        if let textField = textField as? NSTextField, textField === TLSPortTextField {
            let submittedPortString = textField.stringValue
            let portString = UserDefaults.standard.object(forKey: "AEPORT")
            let submittedPort = (submittedPortString as NSString).intValue
            let port = objcIntValue(portString)

            if submittedPort == port {
                let newPort = Int32(truncatingIfNeeded: DICOMNodeFormatter.alternativePort(to: Int(submittedPort)))

                let newStr = String(format: "%d", newPort)

                textField.stringValue = newStr
                UserDefaults.standard.set(NSNumber(value: newPort), forKey: "TLSStoreSCPAEPORT")

                let msg = String(format: NSLocalizedString("The port %d is already use by the standard DICOM Listener. The port %d was automatically chosen instead.", comment: ""), submittedPort, newPort)
                _ = HorosAlertPanel.run(title: NSLocalizedString("Port already in use", comment: ""), message: msg, defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
        }
    }

    @objc(controlTextDidChange:)
    public func controlTextDidChange(_ aNotification: Notification) {
        let textField = aNotification.object as AnyObject?
        if let textField, textField === TLSAETitleTextField {
            updateTLSStoreSCPAETITLEIsDefaultAETButton()
        }
    }
}

/// An element the former code typed NSMutableDictionary*: a static cast, with
/// no runtime check, so a message to it does what the Objective-C message did.
fileprivate func objcMutableDictionary(_ object: Any) -> NSMutableDictionary {
    return unsafeBitCast(object as AnyObject, to: NSMutableDictionary.self)
}

/// -setStringValue: with the id the former code passed, nil included.
fileprivate func setObjCStringValue(_ control: NSControl?, _ value: Any?) {
    _ = control?.perform(#selector(setter: NSControl.stringValue), with: value)
}

/// [value intValue] on an id: 0 for nil.
fileprivate func objcIntValue(_ value: Any?) -> Int32 {
    guard let value = value as AnyObject? else { return 0 }
    return value.intValue ?? 0
}

/// [value boolValue] on an id: NO for nil.
fileprivate func objcBoolValue(_ value: Any?) -> Bool {
    guard let value = value as AnyObject? else { return false }
    return value.boolValue ?? false
}

/// [sender tag] on an id: 0 for nil.
@MainActor fileprivate func objcTag(_ sender: Any?) -> Int {
    return (sender as AnyObject?)?.tag ?? 0
}

/// [a isEqualToString: b]: NO when a is nil or either is not a string.
fileprivate func objcStringEquals(_ a: Any?, _ b: Any?) -> Bool {
    guard let a = a as? NSString, let b = b as? String else { return false }
    return a.isEqual(to: b)
}
