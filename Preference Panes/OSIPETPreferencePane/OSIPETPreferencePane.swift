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

import AppKit
import IsiXImaging
import IsiXPreferences
import PreferencePanes

/// The PET preferences pane.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// OSIPETPreferencePane.h are those of the former class. Its xib connects the
/// outlets by name.
// Main actor: a preferences pane, which the preferences window creates, shows
// and hides on the main thread. Its NSPreferencePane overrides, nonisolated in
// the SDK, run their bodies on the main actor through assumeMainActor.
@MainActor
@objc(OSIPETPreferencePane)
public final class OSIPETPreferencePane: NSPreferencePane {
    @IBOutlet var CLUTBlendingMenu: NSPopUpButton?
    @IBOutlet var DefaultCLUTMenu: NSPopUpButton?
    @IBOutlet var OpacityTableMenu: NSPopUpButton?

    @IBOutlet var CLUTMode: NSMatrix?
    @IBOutlet var WindowingModeMatrix: NSMatrix?
    @IBOutlet var minimumValueText: NSTextField?
    @IBOutlet var mainWindow: NSWindow?

    private var topLevelObjects: NSArray?

    /// The colour tables and the minimum value as the pane showed them when
    /// it read them; what differs when it is left was changed here.
    private var valuesAsShown: [String: NSObject] = [:]

    /// -[NSPreferencePane init]: no nib, as the inherited initializer did.
    public override init() {
        super.init()
    }

    public override init(bundle: Bundle) {
        // The former initializer called -[super init], not -initWithBundle:.
        super.init()
        assumeMainActor(self) { $0.finishInitOnMainActor() }
    }

    private func finishInitOnMainActor() {
        instantiatePaneNib(named: "OSIPETPreferencePanePref", topLevelObjects: &topLevelObjects)

        // mainView is declared nonnull, but a missing nib left it nil and the
        // preferences window reports that pane instead of showing it.
        perform(#selector(setter: NSPreferencePane.mainView), with: mainWindow?.contentView)
        mainViewDidLoad()
    }

    public override func willUnselect() {
        assumeMainActor(self) { $0.willUnselectOnMainActor() }
    }

    private func willUnselectOnMainActor() {
        mainView.window?.makeFirstResponder(nil)

        for (key, value) in shownValues where value != valuesAsShown[key] {
            UserDefaults.standard.set(value, forKey: key)
        }
        valuesAsShown = shownValues
    }

    /// The preferences that are stored when the pane is left, as it shows them.
    private var shownValues: [String: NSObject] {
        var values: [String: NSObject] = [:]
        values["PET Default CLUT"] = DefaultCLUTMenu.map { $0.title as NSString }
        values["PET Blending CLUT"] = CLUTBlendingMenu.map { $0.title as NSString }
        values["PET Default Opacity Table"] = OSIPETPreferencePane.opacityTableName(shownBy: OpacityTableMenu) as NSString?
        values["PETMinimumValue"] = minimumValueText.map { NSNumber(value: $0.intValue) }
        return values
    }

    deinit {
        NSLog("dealloc OSIPETPreferencePane")
    }

    @IBAction @objc(setWindowingMode:)
    public func setWindowingMode(_ sender: Any?) {
        UserDefaults.standard.set(OSIPETPreferencePane.selectedTag(of: sender), forKey: "PETWindowingMode")
    }

    @IBAction @objc(setMinimumValue:)
    public func setMinimumValue(_ sender: Any?) {
        UserDefaults.standard.set(Int(minimumValueText?.intValue ?? 0), forKey: "PETMinimumValue")
    }

    @objc(buildCLUTMenu:)
    func buildCLUTMenu(_ clutPopup: NSPopUpButton?) {
        let keys = (UserDefaults.standard.dictionary(forKey: "CLUT") as NSDictionary?)?.allKeys ?? []
        let sortedKeys = (keys as NSArray).sortedArray(using: #selector(NSString.caseInsensitiveCompare(_:)))

        clutPopup?.menu?.removeAllItems()

        for key in sortedKeys {
            clutPopup?.menu?.addItem(withTitle: key as! String, action: nil, keyEquivalent: "")
        }
    }

    @objc(buildOpacityTableMenu:)
    func buildOpacityTableMenu(_ oPopup: NSPopUpButton?) {
        let keys = (UserDefaults.standard.dictionary(forKey: "OPACITY") as NSDictionary?)?.allKeys ?? []
        let sortedKeys = (keys as NSArray).sortedArray(using: #selector(NSString.caseInsensitiveCompare(_:)))

        oPopup?.menu?.removeAllItems()

        oPopup?.menu?.addItem(withTitle: NSLocalizedString("Linear Table", comment: ""), action: nil, keyEquivalent: "")

        for key in sortedKeys {
            oPopup?.menu?.addItem(withTitle: key as! String, action: nil, keyEquivalent: "")
        }
    }

    public override func mainViewDidLoad() {
        assumeMainActor(self) { $0.mainViewDidLoadOnMainActor() }
    }

    private func mainViewDidLoadOnMainActor() {
        // Not mainView, which is nil without its nib though declared nonnull.
        if let view = mainWindow?.contentView { PETWindowNumberFormatter.install(in: view) }
        loadValues()
    }

    public override func willSelect() {
        assumeMainActor(self) { $0.loadValues() }
    }

    /// Shows the preferences and the tables there are now. The pane is made
    /// once for the whole run, so it reads them each time it is shown.
    private func loadValues() {
        let defaults = UserDefaults.standard
        minimumValueText?.intValue = Int32(truncatingIfNeeded: defaults.integer(forKey: "PETMinimumValue"))
        WindowingModeMatrix?.selectCell(withTag: defaults.integer(forKey: "PETWindowingMode"))

        if defaults.string(forKey: "PET Clut Mode") == "B/W Inverse" {
            CLUTMode?.selectCell(withTag: 0)
        } else {
            CLUTMode?.selectCell(withTag: 1)
        }

        buildCLUTMenu(DefaultCLUTMenu)
        OSIPETPreferencePane.setTitle(of: DefaultCLUTMenu, defaults.string(forKey: "PET Default CLUT"))

        buildCLUTMenu(CLUTBlendingMenu)
        OSIPETPreferencePane.setTitle(of: CLUTBlendingMenu, defaults.string(forKey: "PET Blending CLUT"))

        buildOpacityTableMenu(OpacityTableMenu)
        let opacityTable = defaults.string(forKey: "PET Default Opacity Table")
        OSIPETPreferencePane.show(opacityTable: opacityTable, in: OpacityTableMenu)

        valuesAsShown = shownValues
        // The linear table named in the words of a language is stored under the name every language reads.
        if let opacityTable { valuesAsShown["PET Default Opacity Table"] = opacityTable as NSString }
    }

    @IBAction @objc(setPETCLUTfor3DMIP:)
    public func setPETCLUTfor3DMIP(_ sender: Any?) {
        if OSIPETPreferencePane.selectedTag(of: sender) == 0 {
            UserDefaults.standard.set("B/W Inverse", forKey: "PET Clut Mode")
        } else {
            UserDefaults.standard.set("Classic Mode", forKey: "PET Clut Mode")
        }
    }

    /// -[[sender selectedCell] tag], 0 for nil.
    private static func selectedTag(of sender: Any?) -> Int {
        return (sender as? NSMatrix)?.selectedCell()?.tag ?? 0
    }

    /// The name the linear opacity table is stored under, whatever the language.
    private static let linearTable = "Linear Table"

    /// Shows the opacity table the preference names. The preference held the
    /// title of the pop-up, and the linear table, the first item, had its
    /// title from the language of the day: a preference kept then names the
    /// table in the words of that language, which no item has now, and
    /// -setTitle: would add an item of that title after the tables and select
    /// it. Such a name selects the linear table itself, as the viewer reads
    /// it. Any other name is a stored table's and is shown as it was.
    private static func show(opacityTable stored: String?, in popup: NSPopUpButton?) {
        let name = AnyLanguage.tableName(stored: stored)
        if AnyLanguage.says(name, linearTable) {
            popup?.selectItem(at: 0)
        } else {
            setTitle(of: popup, name)
        }
    }

    /// The opacity table the pop-up shows, as the preference names it: the
    /// linear table, its first item, under the name every language stores,
    /// and a stored table under its own.
    private static func opacityTableName(shownBy popup: NSPopUpButton?) -> String? {
        guard let popup else { return nil }
        return popup.indexOfSelectedItem == 0 ? linearTable : popup.title
    }

    /// -[NSPopUpButton setTitle:] with the stored title, nil included, as it was.
    private static func setTitle(of popup: NSPopUpButton?, _ title: String?) {
        _ = popup?.perform(#selector(NSPopUpButton.setTitle(_:)), with: title)
    }
}

/// The limits of the default PET window, percentages and SUV: written and read
/// in the user's region, and stored as numbers. Their fields have no formatter
/// in the nibs and stored the text typed, which was read up to its decimal
/// comma; such a text shows the number the viewers read from it.
final class PETWindowNumberFormatter: Formatter {
    /// The value bindings of the four fields.
    private static let keyPaths = Set([ViewerPreferences.petWindowFrom, ViewerPreferences.petWindowTo,
                                       ViewerPreferences.petWindowFromSUV, ViewerPreferences.petWindowToSUV].map { "values." + $0.name })

    /// Gives a formatter to the fields of `view` bound to those limits. They
    /// are bound again: a field formats what its binding gives it afterwards.
    @MainActor static func install(in view: NSView) {
        for subview in view.subviews { install(in: subview) }
        guard let field = view as? NSTextField, let binding = field.infoForBinding(.value),
              let keyPath = binding[.observedKeyPath] as? String, keyPaths.contains(keyPath),
              let observed = binding[.observedObject] else { return }
        field.unbind(.value)
        field.formatter = PETWindowNumberFormatter()
        field.bind(.value, to: observed, withKeyPath: keyPath, options: binding[.options] as? [NSBindingOption: Any])
    }

    override func string(for obj: Any?) -> String? {
        guard let obj else { return nil }
        let number = NumberFormatter()
        number.numberStyle = .decimal
        number.usesGroupingSeparator = false
        number.maximumFractionDigits = 6
        return number.string(from: TypedDecimal.reading(obj).value as NSNumber)
    }

    /// An empty field goes back to the registered value.
    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?, for string: String,
                                 errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        if string.allSatisfy(\.isWhitespace) {
            obj?.pointee = nil
            return true
        }
        guard let number = CalibrationNumber.parse(string, locale: .current) else {
            error?.pointee = NSLocalizedString("This field must contain a numeric value.", comment: "") as NSString
            return false
        }
        obj?.pointee = number as NSNumber
        return true
    }
}
