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
import IsiXDICOMNetwork
import PreferencePanes

/// The date matrix of the pane's nib, read by DateEnumTransformer. Retained,
/// as the former static was.
// Main actor: set and cleared by the pane and read by the value transformer its
// bindings use, on the main thread.
@MainActor private var gDateMatrix: NSMatrix? = nil

/// The former `[x intValue]` on a value of the smart albums' dictionaries,
/// which hold the date as NSString or NSNumber: nil gives 0.
private func intValue(_ value: Any?) -> Int32 {
    if let number = value as? NSNumber { return number.int32Value }
    if let string = value as? NSString { return string.intValue }
    return 0
}

/// The former `[x boolValue]`: nil gives NO.
private func boolValue(_ value: Any?) -> Bool {
    if let number = value as? NSNumber { return number.boolValue }
    if let string = value as? NSString { return string.boolValue }
    return false
}

/// The former `[x tag]` on the sender: 0 for nil.
@MainActor private func tag(of sender: Any?) -> Int {
    if let view = sender as? NSView { return view.tag }
    if let item = sender as? NSMenuItem { return item.tag }
    if let cell = sender as? NSCell { return cell.tag }
    return 0
}

/// The former `[a isEqualToString: b]`: NO when either is nil or not a string.
private func isEqualString(_ a: Any?, _ b: Any?) -> Bool {
    guard let a = a as? NSString, let b = b as? NSString else { return false }
    return a.isEqual(to: b as String)
}

/// What the former `%@` printed for `value`: its description, "(null)" for nil.
private func objectDescription(_ value: Any?) -> String {
    guard let value = value else { return "(null)" }
    return String(format: "%@", value as AnyObject as! CVarArg)
}

/// The former `+[NSMutableDictionary dictionaryWithObjectsAndKeys:]`, which
/// stops at the first nil object.
private func dictionaryWithObjectsAndKeys(_ pairs: [(Any?, String)]) -> NSMutableDictionary {
    let dictionary = NSMutableDictionary()
    for (object, key) in pairs {
        guard let object = object else { break }
        dictionary.setObject(object, forKey: key as NSString)
    }
    return dictionary
}

/// The former `[array containsObject: object]`: NO for a nil object.
private func containsObject(_ array: Any?, _ object: Any?) -> Bool {
    guard let array = array as? NSArray, let object = object else { return false }
    return array.contains(object)
}

/// Lists the modalities of a smart album: named by the xib (NSValueTransformerName).
@objc(ArrayToListTransformer)
public final class ArrayToListTransformer: ValueTransformer {
    public override class func allowsReverseTransformation() -> Bool {
        return false
    }

    public override class func transformedValueClass() -> AnyClass {
        return NSString.self
    }

    public override func transformedValue(_ array: Any?) -> Any? {
        let string = NSMutableString()
        let array = array as? NSArray
        for case let modality as NSString in array ?? NSArray() {
            string.append(modality as String)
            if modality !== (array?.lastObject as AnyObject?) {
                string.append(", ")
            }
        }
        return string
    }
}

/// Names the date of a smart album by the date matrix's cell of that tag:
/// named by the xib (NSValueTransformerName).
@objc(DateEnumTransformer)
public final class DateEnumTransformer: ValueTransformer {
    public override class func allowsReverseTransformation() -> Bool {
        return false
    }

    public override class func transformedValueClass() -> AnyClass {
        return NSNumber.self
    }

    public override func transformedValue(_ number: Any?) -> Any? {
        // The pane's bindings ask for it on the main thread, where the matrix is.
        let tag = Int(intValue(number))
        let title: String? = MainActor.assumeIsolated { gDateMatrix?.cell(withTag: tag)?.title }
        return title
    }
}

/// The On-Demand preference pane.
///
/// Implemented in Swift: the Objective-C name, the selectors,
/// the xib outlets and bindings and
/// <Horos/OSIPACSOnDemandPreferencePane.h> are those of the former class.
// Main actor: a preferences pane, which the preferences window creates, shows
// and hides on the main thread. Its NSPreferencePane overrides, nonisolated in
// the SDK, run their bodies on the main actor through assumeMainActor.
@MainActor
@objc(OSIPACSOnDemandPreferencePane)
public final class OSIPACSOnDemandPreferencePane: NSPreferencePane {
    @IBOutlet var mainWindow: NSWindow?

    /// An instance variable in the former class, bound by the xib as
    /// `self.sourcesArray` and announced with will/didChangeValueForKey:.
    @objc var sourcesArray: NSMutableArray?
    @IBOutlet var sourcesTable: sourcesTableView?

    @IBOutlet var smartAlbumsTable: NSTableView?

    private var albumDBArray: NSArray?

    /// The saved filters of smart albums the open database does not have, each
    /// with the position it was read at. The table does not show them, and
    /// leaving the pane saves them again as they are.
    private var keptSmartAlbums: [(position: Int, entry: NSDictionary)] = []

    /// Retained by the former class on top of the nib's reference.
    @IBOutlet var smartAlbumsEditWindow: NSWindow?
    @IBOutlet var dateMatrix: NSMatrix?

    private var _tlos: NSArray?

    /// Bound by the xib. Retained and atomic in the former header; like it,
    /// it holds whatever array it is given, mutable or not (bindings and
    /// -editSmartAlbumFilter: set immutable ones).
    @objc(smartAlbumsArray)
    public dynamic var smartAlbumsArray: NSMutableArray?
    @objc(smartAlbumModality)
    public dynamic var smartAlbumModality: NSMutableArray?
    @objc(smartAlbumFilter)
    public dynamic var smartAlbumFilter: String?
    @objc(smartAlbumDate)
    public dynamic var smartAlbumDate: CInt = 0

    // The array controller of the sources table edits `self.sourcesArray`
    // (drag and drop, delete) through -mutableArrayValueForKey:. The former
    // instance variable had no setter, so the proxy changed the array in
    // place; these indexed accessors keep it so, with the same KVO changes.
    @objc(insertObject:inSourcesArrayAtIndex:)
    func insertObject(_ object: Any, inSourcesArrayAt index: Int) {
        sourcesArray?.insert(object, at: index)
    }

    @objc(removeObjectFromSourcesArrayAtIndex:)
    func removeObjectFromSourcesArray(at index: Int) {
        sourcesArray?.removeObject(at: index)
    }

    @objc(selectUniqueSource:)
    func selectUniqueSource(_ sender: Any?) {
        self.willChangeValue(forKey: "sourcesArray")

        let selectedRow = (sender as? NSTableView)?.selectedRow ?? 0
        var i = 0
        while i < (sourcesArray?.count ?? 0) {
            let source = (sourcesArray!.object(at: i) as! NSDictionary).mutableCopy() as! NSMutableDictionary

            if selectedRow == i { source.setObject(NSNumber(value: true), forKey: "activated" as NSString) }
            else { source.setObject(NSNumber(value: false), forKey: "activated" as NSString) }

            sourcesArray!.replaceObject(at: i, with: source)
            i += 1
        }

        self.didChangeValue(forKey: "sourcesArray")
    }

    @objc(findCorrespondingServer:inServers:)
    func findCorrespondingServer(_ savedServer: NSDictionary?, inServers servers: NSArray?) -> NSDictionary? {
        for i in 0..<(servers?.count ?? 0) {
            var found: NSDictionary? = nil
            do {
                try HorosObjCException.perform {
                    let server = servers!.object(at: i) as! NSObject
                    // A DIMSE node by AE title, name, address and port; a
                    // DICOMweb node by its identifier.
                    if RISRequestServers.matches(saved: savedServer as? [AnyHashable: Any], server: server as? [AnyHashable: Any]) {
                        found = server as? NSDictionary
                    }
                }
            } catch {
            }
            if let found = found {
                return found
            }
        }

        return nil
    }

    /// Lays the saved choice, which `sourcesArray` holds as it was read, over
    /// the nodes Locations lists now. Nothing is written here: the pane saves
    /// its choice when it is left.
    @objc(refreshSources)
    func refreshSources() {
        // DICOMweb nodes with Q&R on are offered after the DIMSE nodes.
        let servers = RISRequestServers.candidates()
        let saved = (sourcesArray ?? NSMutableArray()).compactMap { $0 as? [String: Any] }
        let rows = PACSOnDemandNodeTable.rows(saved: saved, servers: servers) { entry, server in
            RISRequestServers.matches(saved: entry, server: server)
        }

        self.willChangeValue(forKey: "sourcesArray")

        sourcesArray?.removeAllObjects()

        for row in rows {
            switch row {
            case .listed(let entry, let server):
                sourcesArray?.add(sourceRow(activated: saved[entry]["activated"], server: servers[server]))
            case .unlisted(let entry):
                // Its node is not listed now: deleted or turned off in
                // Locations, or found on the network and away. The row stays,
                // says so, and is saved as it was, so that leaving the pane
                // does not forget a node the user chose; unticking it is what
                // removes it.
                sourcesArray?.add(NSMutableDictionary(dictionary: PACSOnDemandNodeTable.unlistedRow(saved[entry]) { name in
                    String(format: NSLocalizedString("Not in Locations: %@", comment: "a DICOM node chosen for PACS On-Demand that Locations does not list, or lists turned off; %@ is its name"), name)
                }))
            case .offered(let server):
                sourcesArray?.add(sourceRow(activated: NSNumber(value: false), server: servers[server]))
            }
        }

        sourcesTable?.reloadData()

        self.didChangeValue(forKey: "sourcesArray")
    }

    /// The row of a listed node, which is also what is saved for it.
    private func sourceRow(activated: Any?, server: [String: Any]) -> NSMutableDictionary {
        return dictionaryWithObjectsAndKeys([
            (activated, "activated"),
            (server["Description"], "name"),
            (server["AETitle"], "AETitle"),
            (RISRequestServers.addressAndPort(for: server), "AddressAndPort"),
            (server as NSDictionary, "server"),
        ])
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
        instantiatePaneNib(named: "OSIPACSOnDemand", topLevelObjects: &_tlos)

        if let contentView = mainWindow?.contentView {
            self.mainView = contentView
        }

        gDateMatrix = dateMatrix

        self.mainViewDidLoad()
    }

    @objc(setActivated:)
    @IBAction func setActivated(_ sender: Any?) {
        // Check that activated smart albums have at least date or modality filters
        for case let d as NSDictionary in smartAlbumsArray ?? NSMutableArray() {
            if boolValue(d.object(forKey: "activated")) {
                if intValue(d.object(forKey: "date")) == 0 && ((d.object(forKey: "modality") as? NSArray)?.count ?? 0) == 0 {
                    HorosAlertPanel.runInformational(title: NSLocalizedString("Filter", comment: ""),
                                                     message: String(format: NSLocalizedString("The Smart Album filter (%@) needs to have at least one parameter defined to be activated: date or modality.", comment: ""), objectDescription(d.object(forKey: "name"))),
                                                     defaultButton: NSLocalizedString("OK", comment: ""),
                                                     alternateButton: nil,
                                                     otherButton: nil)

                    self.willChangeValue(forKey: "smartAlbumsArray")
                    d.setValue(NSNumber(value: false), forKey: "activated")
                    self.didChangeValue(forKey: "smartAlbumsArray")
                }
            }
        }
    }

    public override func willUnselect() {
        assumeMainActor(self) { $0.willUnselectOnMainActor() }
    }

    private func willUnselectOnMainActor() {
        followsSmartAlbums(false)
        self.mainView.window?.makeFirstResponder(nil)

        // Save DICOM Nodes

        let srcArray = NSMutableArray()
        for src in sourcesArray ?? NSMutableArray() {
            if boolValue((src as? NSObject)?.value(forKey: "activated")) == true {
                if let row = src as? [String: Any] {
                    srcArray.add(PACSOnDemandNodeTable.saving(row))
                } else {
                    srcArray.add(src)
                }
            }
        }
        if srcArray.count == 0 {
            UserDefaults.standard.set(false, forKey: "searchForComparativeStudiesOnDICOMNodes")
        }

        UserDefaults.standard.setValue(srcArray, forKey: "comparativeSearchDICOMNodes")

        // Save Smart Albums
        self.setActivated(self)
        UserDefaults.standard.set(smartAlbumsToSave(), forKey: "smartAlbumStudiesDICOMNodes")

        // Refresh Smart Albums
        BrowserController.currentBrowser()?.refreshAlbums()
        BrowserController.currentBrowser()?.refreshComparativeStudiesIfNeeded(nil)
        BrowserController.currentBrowser()?.outlineViewRefresh()
    }

    isolated deinit {
        NSLog("dealloc OSIPACSOnDemandPreferencePane")

        gDateMatrix = nil

        _tlos = nil
    }

    public override func willSelect() {
        assumeMainActor(self) { $0.willSelectOnMainActor() }
    }

    private func willSelectOnMainActor() {
        showSmartAlbums()
        followsSmartAlbums(true)

        // History
        sourcesArray = (UserDefaults.standard.object(forKey: "comparativeSearchDICOMNodes") as AnyObject?)?.mutableCopy() as? NSMutableArray
        if sourcesArray == nil {
            sourcesArray = NSMutableArray()
        }

        self.refreshSources()
    }

    /// Whether the pane hears that the saved filters follow a smart album the
    /// database window deleted or renamed: while it is shown. The rows hold
    /// the filters as they were read, and leaving the pane saves the rows, so
    /// a change made meanwhile to what is saved would be undone.
    private func followsSmartAlbums(_ follows: Bool) {
        let center = NotificationCenter.default
        center.removeObserver(self, name: PACSOnDemandAlbumFilters.willFollowAlbum, object: nil)
        center.removeObserver(self, name: PACSOnDemandAlbumFilters.didFollowAlbum, object: nil)
        guard follows else { return }
        center.addObserver(self, selector: #selector(smartAlbumFiltersWillFollowAlbum(_:)),
                           name: PACSOnDemandAlbumFilters.willFollowAlbum, object: nil)
        center.addObserver(self, selector: #selector(smartAlbumFiltersDidFollowAlbum(_:)),
                           name: PACSOnDemandAlbumFilters.didFollowAlbum, object: nil)
    }

    /// The saved filters are about to follow an album: the rows are saved
    /// first, as leaving the pane saves them, so that they follow it too.
    @objc private func smartAlbumFiltersWillFollowAlbum(_ notification: Notification) {
        UserDefaults.standard.set(smartAlbumsToSave(), forKey: "smartAlbumStudiesDICOMNodes")
    }

    /// The saved filters followed an album: the rows are read again, over the
    /// albums the open database has now.
    @objc private func smartAlbumFiltersDidFollowAlbum(_ notification: Notification) {
        showSmartAlbums()
    }

    /// Reads the saved filters into the rows of the smart album table.
    private func showSmartAlbums() {
        // Create mutable version...
        var savedSmartAlbums: [NSMutableDictionary] = []
        for case let d as NSDictionary in (UserDefaults.standard.object(forKey: "smartAlbumStudiesDICOMNodes") as? NSArray) ?? NSArray() {
            savedSmartAlbums.append(NSMutableDictionary(dictionary: d))
        }

        // The smart albums of the open database. When they cannot be read
        // there is none to show, and every saved filter is kept aside.
        var albumNames: [String?] = []
        self.albumDBArray = nil

        do {
            try HorosObjCException.perform {
                let dbRequest = NSFetchRequest<NSFetchRequestResult>()
                dbRequest.entity = DicomDatabase.activeLocal()?.entity(forName: "Album")
                dbRequest.predicate = NSPredicate(format: "smartAlbum == YES")

                self.albumDBArray = (try? DicomDatabase.activeLocal()?.managedObjectContext?.fetch(dbRequest)) as NSArray?
                self.albumDBArray = self.albumDBArray?.sortedArray(using: [NSSortDescriptor(key: "name", ascending: true)]) as NSArray?

                albumNames = (self.albumDBArray ?? NSArray()).map { ($0 as? DicomAlbum)?.name }
            }
        } catch {
            self.albumDBArray = nil
            albumNames = []
            if let e = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException {
                _N2LogExceptionImpl(e, true, "-[OSIPACSOnDemandPreferencePane willSelect]")
            }
        }

        // The table shows the filters of the albums this database has, then
        // its albums that have none yet. A saved filter names its album and
        // not the database the album is in, so the filter of an album that is
        // not here may be that of another local database: it is kept as it is
        // and saved again when the pane is left, never removed for not being
        // shown.
        let layout = PACSOnDemandAlbumTable.layout(saved: savedSmartAlbums.map { $0.object(forKey: "name") as? String },
                                                   albums: albumNames)
        let shownSmartAlbums = NSMutableArray()
        for row in layout.rows {
            switch row {
            case .saved(let entry):
                shownSmartAlbums.add(savedSmartAlbums[entry])
            case .offered(let album):
                shownSmartAlbums.add(firstSmartAlbumFilter(forAlbumNamed: albumNames[album]))
            }
        }
        keptSmartAlbums = layout.kept.map { (position: $0, entry: savedSmartAlbums[$0]) }

        self.willChangeValue(forKey: "smartAlbumsArray")
        self.smartAlbumsArray = shownSmartAlbums
        self.didChangeValue(forKey: "smartAlbumsArray")
    }

    /// The filter a smart album is first shown with: the one of an album a new
    /// database comes with, known by its name in any language, and for any
    /// other album no filter, not activated.
    private func firstSmartAlbumFilter(forAlbumNamed name: String?) -> NSMutableDictionary {
        // Is it a 'known' album : pre-fill it

        if AnyLanguage.says(name, "Just Acquired (last hour)") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("101", "date"), (NSArray(), "modality")])
        }

        else if AnyLanguage.says(name, "Today MR") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("1", "date"), (NSArray(object: "MR"), "modality")])
        } else if AnyLanguage.says(name, "Today CT") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("1", "date"), (NSArray(object: "CT"), "modality")])
        } else if AnyLanguage.says(name, "Today US") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("1", "date"), (NSArray(object: "US"), "modality")])
        } else if AnyLanguage.says(name, "Today MG") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("1", "date"), (NSArray(object: "MG"), "modality")])
        } else if AnyLanguage.says(name, "Today CR") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("1", "date"), (NSArray(object: "CR"), "modality")])
        } else if AnyLanguage.says(name, "Today XA") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("1", "date"), (NSArray(object: "XA"), "modality")])
        } else if AnyLanguage.says(name, "Today RF") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("1", "date"), (NSArray(object: "RF"), "modality")])
        }

        else if AnyLanguage.says(name, "Yesterday MR") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("2", "date"), (NSArray(object: "MR"), "modality")])
        } else if AnyLanguage.says(name, "Yesterday CT") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("2", "date"), (NSArray(object: "CT"), "modality")])
        } else if AnyLanguage.says(name, "Yesterday US") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("2", "date"), (NSArray(object: "US"), "modality")])
        } else if AnyLanguage.says(name, "Yesterday MG") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("2", "date"), (NSArray(object: "MG"), "modality")])
        } else if AnyLanguage.says(name, "Yesterday CR") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("2", "date"), (NSArray(object: "CR"), "modality")])
        } else if AnyLanguage.says(name, "Yesterday XA") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("2", "date"), (NSArray(object: "XA"), "modality")])
        } else if AnyLanguage.says(name, "Yesterday RF") {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: true), "activated"), (name, "name"), ("2", "date"), (NSArray(object: "RF"), "modality")])
        }

        else {
            return dictionaryWithObjectsAndKeys([(NSNumber(value: false), "activated"), (name, "name"), ("0", "date"), (NSArray(), "modality")])
        }
    }

    /// What is saved for the smart albums: the rows of the table, with the
    /// filters kept aside back at the positions they were read at.
    private func smartAlbumsToSave() -> [Any]? {
        guard let shown = smartAlbumsArray else {
            return keptSmartAlbums.isEmpty ? nil : keptSmartAlbums.map { $0.entry }
        }
        return PACSOnDemandAlbumTable.saving(shown: Array(shown),
                                             kept: keptSmartAlbums.map { (position: $0.position, entry: $0.entry as Any) })
    }

    public override func mainViewDidLoad() {
        assumeMainActor(self) { $0.mainViewDidLoadOnMainActor() }
    }

    private func mainViewDidLoadOnMainActor() {
        smartAlbumsTable?.doubleAction = #selector(editSmartAlbumFilter(_:))
        smartAlbumsTable?.target = self

        sourcesTable?.doubleAction = #selector(selectUniqueSource(_:))

        for i in 0..<(sourcesArray?.count ?? 0) {
            if boolValue((sourcesArray!.object(at: i) as? NSObject)?.value(forKey: "activated")) == true {
                sourcesTable?.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
                sourcesTable?.scrollRowToVisible(i)
                break
            }
        }
    }

    @objc(endEditSmartAlbumFilter:)
    @IBAction func endEditSmartAlbumFilter(_ sender: Any?) {
        if tag(of: sender) == 1 { // OK
            self.willChangeValue(forKey: "smartAlbumsArray")

            let dict = smartAlbumsArray?.object(at: smartAlbumsTable?.selectedRow ?? 0) as? NSMutableDictionary

            dict?.setObject(NSNumber(value: self.smartAlbumDate), forKey: "date" as NSString)

            if let modality = self.smartAlbumModality {
                dict?.setObject(modality, forKey: "modality" as NSString)
            } else {
                dict?.setObject(NSArray(), forKey: "modality" as NSString)
            }

            self.didChangeValue(forKey: "smartAlbumsArray")
        } else { // Cancel
        }

        smartAlbumsEditWindow?.orderOutAndEndSheet(returnCode: NSApplication.ModalResponse(rawValue: tag(of: sender)))
    }

    @objc(editSmartAlbumFilter:)
    @IBAction func editSmartAlbumFilter(_ sender: Any?) {
        if (smartAlbumsArray?.count ?? 0) == 0 {
            HorosAlertPanel.runCritical(title: NSLocalizedString("New Route", comment: ""),
                                        message: NSLocalizedString("No smart album exists.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""),
                                        alternateButton: nil,
                                        otherButton: nil)
        } else {
            let selectedAlbum = smartAlbumsArray!.object(at: smartAlbumsTable?.selectedRow ?? 0) as? NSDictionary

            if let selectedAlbum = selectedAlbum {
                // The former property held the dictionary's array as it was, immutable or not.
                self.smartAlbumModality = (selectedAlbum.object(forKey: "modality") as AnyObject?).map { unsafeDowncast($0, to: NSMutableArray.self) }
                self.smartAlbumDate = intValue(selectedAlbum.object(forKey: "date"))

                if let albumDBArray = albumDBArray {
                    let name = selectedAlbum.object(forKey: "name")
                    let index = name.map { (albumDBArray.value(forKey: "name") as! NSArray).index(of: $0) } ?? NSNotFound
                    self.smartAlbumFilter = (albumDBArray.object(at: index) as? NSObject)?.value(forKey: "predicateString") as? String
                } else {
                    self.smartAlbumFilter = nil
                }

                if let smartAlbumsEditWindow = smartAlbumsEditWindow, let window = self.mainView.window {
                    window.beginSheet(smartAlbumsEditWindow, completionHandler: nil)
                }
            }
        }
    }
}
