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
import ObjectiveC
import IsiXDICOMFile
import IsiXPreferences

/// The class methods of Anonymization (Anonymization.h) that the anonymization
/// interface calls, sent by their Objective-C selectors, as the interface
/// always sent them. The collections cross as objects.
enum AnonymizationSelectorCalls {
    private static var anonymization: AnyClass {
        return NSClassFromString("Anonymization")!
    }

    private static func implementation<Function>(_ name: String, as type: Function.Type) -> (Selector, Function) {
        let selector = NSSelectorFromString(name)
        let method = class_getClassMethod(anonymization, selector)!
        return (selector, unsafeBitCast(method_getImplementation(method), to: type))
    }

    /// +[Anonymization tagsValuesArrayFromDictionary:]
    static func tagsValuesArray(fromDictionary dic: AnyObject?) -> [Any]? {
        typealias Function = @convention(c) (AnyClass, Selector, AnyObject?) -> Unmanaged<AnyObject>?
        let (selector, function) = implementation("tagsValuesArrayFromDictionary:", as: Function.self)
        return function(anonymization, selector, dic)?.takeUnretainedValue() as? [Any]
    }

    /// +[Anonymization tagsValuesDictionaryFromArray:]
    static func tagsValuesDictionary(fromArray arr: [Any]?) -> [String: Any]? {
        typealias Function = @convention(c) (AnyClass, Selector, AnyObject?) -> Unmanaged<AnyObject>?
        let (selector, function) = implementation("tagsValuesDictionaryFromArray:", as: Function.self)
        return function(anonymization, selector, arr.map { $0 as AnyObject })?.takeUnretainedValue() as? [String: Any]
    }

    /// +[Anonymization tagsValues:isEqualTo:]
    static func tagsValues(_ a1: [Any]?, isEqualTo a2: [Any]?) -> Bool {
        typealias Function = @convention(c) (AnyClass, Selector, AnyObject?, AnyObject?) -> ObjCBool
        let (selector, function) = implementation("tagsValues:isEqualTo:", as: Function.self)
        return function(anonymization, selector, a1.map { $0 as AnyObject }, a2.map { $0 as AnyObject }).boolValue
    }

    /// +[Anonymization templateDicomFile]
    static func templateDicomFile() -> String? {
        typealias Function = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let (selector, function) = implementation("templateDicomFile", as: Function.self)
        return function(anonymization, selector)?.takeUnretainedValue() as? String
    }
}

/// -[NSString caseInsensitiveCompare:] as Objective-C sent it: a nil receiver
/// answered NSOrderedSame, and a nil argument sorts before any string.
func anonymizationCaseInsensitiveCompare(_ lhs: String?, _ rhs: String?) -> Int {
    guard let lhs = lhs else {
        return ComparisonResult.orderedSame.rawValue
    }
    guard let rhs = rhs else {
        return ComparisonResult.orderedDescending.rawValue
    }
    return (lhs as NSString).caseInsensitiveCompare(rhs).rawValue
}

/// The comparator of the former CompareArraysByNameOfDCMAttributeTagAtIndexZero,
/// for the same NSArray sort.
private let compareArraysByNameOfDCMAttributeTagAtIndexZero: @convention(c) (Any, Any, UnsafeMutableRawPointer?) -> Int = { arg1, arg2, _ in
    let name1 = ((arg1 as! NSArray).object(at: 0) as? DICOMAttributeTag)?.name
    let name2 = ((arg2 as! NSArray).object(at: 0) as? DICOMAttributeTag)?.name
    return anonymizationCaseInsensitiveCompare(name1, name2)
}

/// The tags an anonymization replaces, each with a check box and a value, and
/// the saved templates that fill them.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/AnonymizationViewController.h> are those of the former class.
@objc(AnonymizationViewController)
public final class AnonymizationViewController: NSViewController {
    /// Read-only in the former header. The nib sets them.
    @IBOutlet @objc public private(set) var annotationsBox: N2AdaptiveBox!
    @IBOutlet @objc public private(set) var templatesPopup: NSPopUpButton!
    @IBOutlet @objc public private(set) var tagsView: AnonymizationTagsView!
    @IBOutlet var saveTemplateButton: NSButton!
    @IBOutlet var deleteTemplateButton: NSButton!

    /// Retained and read-only in the former header. Do not add elements
    /// directly: use addTag and removeTag.
    @objc public private(set) var tags: NSMutableArray!

    private var formatsAreOkStorage = false

    /// Read-only for other classes, and bound by the nibs. The private
    /// -setFormatsAreOk: below is what KVO observes, as it observed the class
    /// extension's setter.
    @objc public var formatsAreOk: Bool {
        return formatsAreOkStorage
    }

    /// `dynamic`, so that it is sent as a message and KVO's automatic
    /// notifications wrap it. The explicit -didChangeValueForKey: is the former
    /// setter's.
    @objc(setFormatsAreOk:) private dynamic func setFormatsAreOk(_ flag: Bool) {
        if flag == formatsAreOkStorage {
            return
        }
        formatsAreOkStorage = flag
        didChangeValue(forKey: "formatsAreOk")
    }

    /// The KVO context the former class used: the tags view itself.
    private var tagsViewContext: UnsafeMutableRawPointer? {
        return tagsView.map { Unmanaged.passUnretained($0).toOpaque() }
    }

    private var tagList: [Any] {
        return (tags as? [Any]) ?? []
    }

    /// The saved templates; nil when none was ever saved.
    private static func anonymizeTemplates() -> AnonymizationTemplates? {
        return PreferencesSource.process.preferences[DatabasePreferences.anonymizationTemplates]
    }

    /// A template as the selectors of Anonymization take it: its values as objects.
    private static func templateObject(_ template: AnonymizationFieldValues?) -> AnyObject? {
        return template.map { $0.values.mapValues(\.object) as AnyObject }
    }

    /// What -[NSMutableDictionary setObject:forKey:] and -removeObjectForKey:
    /// raised for a nil key or object.
    private static func raiseNilArgument(_ selector: String) {
        NSException(name: .invalidArgumentException,
                    reason: "*** -[__NSDictionaryM \(selector)]: key or object cannot be nil", userInfo: nil).raise()
    }

    @objc class func basicTags() -> [Any] {
        var tags: [Any] = []
        for name in ["PatientsName", "PatientsSex", "PatientID", "PatientsWeight", "PatientsAge"] {
            // +arrayWithObjects: stopped at the first nil.
            guard let tag = DICOMAttributeTag.tag(withName: name) else {
                break
            }
            tags.append(tag)
        }
        return tags
    }

    @objc func refreshTemplatesList() {
        templatesPopup.removeAllItems()
        let names = AnonymizationViewController.anonymizeTemplates()?.names ?? []
        for name in names.sorted(by: { $0.caseInsensitiveCompare($1) == .orderedAscending }) {
            templatesPopup.addItem(withTitle: name)
        }
        templatesPopup.isEnabled = !names.isEmpty
    }

    /// -initWithNibName:@"AnonymizationView" bundle:NULL; the view is loaded here.
    @objc(initWithTags:values:)
    public init(tags shownDcmTags: [Any]!, values: [Any]!) {
        super.init(nibName: "AnonymizationView", bundle: nil)
        _ = view // load
        // The texts of the nib come from the catalog in a language that has no copy of it, before the
        // pop-up of templates takes the names the user gave them.
        WindowNibCatalog.read([view], ofNibNamed: "AnonymizationView", owner: self)
        AnonymizationFieldsScroll.install(in: annotationsBox, document: tagsView)
        saveTemplateButton.keyEquivalent = "s"
        saveTemplateButton.keyEquivalentModifierMask = .command

        tags = NSMutableArray()

        // templates

        let tempCell = templatesPopup.cell
        templatesPopup.cell = N2CustomTitledPopUpButtonCell()
        templatesPopup.cell?.controlSize = tempCell?.controlSize ?? .regular
        templatesPopup.cell?.font = tempCell?.font
        templatesPopup.autoenablesItems = false
        templatesPopup.target = self
        templatesPopup.action = #selector(templatesPopupAction(_:))
        refreshTemplatesList()

        // tags

        // No list shows no field; an empty one, the basic fields.
        if var dcmTagsToShow = shownDcmTags {
            if dcmTagsToShow.isEmpty {
                dcmTagsToShow = AnonymizationViewController.basicTags()
            }
            for tag in dcmTagsToShow {
                addTag(tag as? DICOMAttributeTag)
            }
        }

        setTagsValues(values)
        observeValue(forKeyPath: nil, of: nil, change: nil, context: tagsViewContext)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    @objc(adaptBoxToAnnotations)
    public func adaptBoxToAnnotations() {
        AnonymizationFieldsScroll.update(document: tagsView, height: tagsView.idealSize().height)
    }

    @objc(addTag:)
    public func addTag(_ tag: DICOMAttributeTag!) {
        guard let tag = tag else {
            return
        }

        if tags.contains(tag) {
            return
        }

        tags.add(tag)
        tagsView.addTag(tag)

        tagsView.checkBox(forObject: tag)?.cell?.addObserver(self, forKeyPath: "state", options: .initial, context: tagsViewContext)
        tagsView.textField(forObject: tag)?.addObserver(self, forKeyPath: "value", options: .initial, context: tagsViewContext)
        tagsView.textField(forObject: tag)?.addObserver(self, forKeyPath: "formatIsOk", options: .initial, context: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(observeTextDidChangeNotification(_:)),
                                               name: NSControl.textDidChangeNotification, object: tagsView.textField(forObject: tag))

        adaptBoxToAnnotations()
    }

    @objc(removeTag:)
    public func removeTag(_ tag: DICOMAttributeTag!) {
        guard let tag = tag, tags.contains(tag) else {
            return
        }

        takeOut(tag)
        // Nothing observes the field any more: what it said of the formats and
        // of the matching template goes with it.
        updateFormatsAreOk()
        showMatchingTemplate()
    }

    /// Takes the field of `tag` out of the panel, without looking again at
    /// what is left: for the caller that takes out every field.
    private func takeOut(_ tag: DICOMAttributeTag) {
        tagsView.checkBox(forObject: tag)?.cell?.removeObserver(self, forKeyPath: "state")
        tagsView.textField(forObject: tag)?.removeObserver(self, forKeyPath: "value")
        tagsView.textField(forObject: tag)?.removeObserver(self, forKeyPath: "formatIsOk")
        NotificationCenter.default.removeObserver(self, name: NSControl.textDidChangeNotification, object: tagsView.textField(forObject: tag))

        tags.remove(tag)
        tagsView.removeTag(tag)

        adaptBoxToAnnotations()
    }

    @objc func nameOfCurrentMatchingTemplate() -> String? {
        let currentTagsValues = tagsValues()

        var matchName: String?
        if let templates = AnonymizationViewController.anonymizeTemplates() {
            // The last match wins, as before; two templates that match alike
            // were and stay in no particular order.
            for (name, template) in templates.templates {
                let named = AnonymizationSelectorCalls.tagsValuesArray(fromDictionary: AnonymizationViewController.templateObject(template))
                if AnonymizationSelectorCalls.tagsValues(currentTagsValues, isEqualTo: named) {
                    matchName = name
                }
            }
        }

        return matchName
    }

    /// Whether every value that will be used is in its field's format. A field
    /// that is not checked is not used, and the tags view does not mark it.
    @objc func updateFormatsAreOk() {
        var ok = true
        for tag in tagList where tagsView.checkBox(forObject: tag)?.state != .off {
            let textField = tagsView.textField(forObject: tag)
            if !(textField?.formatIsOk ?? false) {
                ok = false
            }
        }
        setFormatsAreOk(ok)
    }

    public override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                      change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        assumeMainActor((keyPath, context)) { (keyPath, context) in
            if context == tagsViewContext {
                showMatchingTemplate()
                if keyPath == "state" {
                    updateFormatsAreOk()
                }
            } else if keyPath == "formatIsOk" {
                updateFormatsAreOk()
            }
        }
    }

    /// The pop-up shows the template the fields match, or that none does.
    private func showMatchingTemplate() {
        let matchName = nameOfCurrentMatchingTemplate()

        if let matchName = matchName {
            templatesPopup.selectItem(withTitle: matchName)
        } else {
            templatesPopup.selectedItem?.state = .off
        }

        (templatesPopup.cell as? N2CustomTitledPopUpButtonCell)?.displayedTitle = matchName ?? NSLocalizedString("Custom", comment: "")
        templatesPopup.needsDisplay = true

        deleteTemplateButton.isEnabled = matchName != nil
    }

    @objc(observeTextDidChangeNotification:)
    func observeTextDidChangeNotification(_ notif: Notification) {
        observeValue(forKeyPath: nil, of: nil, change: nil, context: tagsViewContext)
    }

    isolated deinit {
        // Not removeTag: nothing is told of the state of a panel that ends.
        for case let tag as DICOMAttributeTag in tagList.reversed() {
            takeOut(tag)
        }

        tags = nil
    }

    @objc(tagsValues)
    public func tagsValues() -> [Any]! {
        var out: [Any] = []

        for tag in tagList {
            if let checkBox = tagsView.checkBox(forObject: tag), checkBox.state.rawValue != 0 {
                let tf = tagsView.textField(forObject: tag)

                let value: Any? = ((tf?.stringValue as NSString?)?.length ?? 0) > 0 ? tf?.objectValue : nil

                // +arrayWithObjects: stopped at a nil value.
                if let value = value {
                    out.append([tag, value] as [Any])
                } else {
                    out.append([tag] as [Any])
                }
            }
        }

        return out
    }

    @objc(setTagsValues:)
    public func setTagsValues(_ tagsValues: [Any]!) {
        let tagsValues = (tagsValues as NSArray?)?.sortedArray(compareArraysByNameOfDCMAttributeTagAtIndexZero, context: nil)

        let zeroTags = tags?.mutableCopy() as? NSMutableArray


        // this removes all previous tags
        if (tagsValues?.count ?? 0) > 0 {
            for case let tag as DICOMAttributeTag in tagList {
                takeOut(tag)
            }
        }

        for case let tagValue as NSArray in tagsValues ?? [] {
            let tag = tagValue.object(at: 0) as? DICOMAttributeTag
            addTag(tag)
            let value: Any? = tagValue.count > 1 ? tagValue.object(at: 1) : nil
            let checkBox = tagsView.checkBox(forObject: tag)
            checkBox?.state = value != nil ? .on : .off
            let textField = tagsView.textField(forObject: tag)

            if let value = value, !(value is NSString) {
                do {
                    try HorosObjCException.perform {
                        textField?.objectValue = value
                    }
                } catch {
                    NSLog("Warning: invalid value type %@ for DICOM tag %@",
                          NSStringFromClass(type(of: value as AnyObject)), tag?.name ?? "(null)")
                }
            } else {
                textField?.stringValue = (value as? String) ?? ""
            }

            if let tag = tag {
                zeroTags?.remove(tag)
            }
        }

        for tag in zeroTags ?? NSMutableArray() {
            tagsView.checkBox(forObject: tag)?.state = .off
            tagsView.textField(forObject: tag)?.stringValue = ""
        }

        updateFormatsAreOk()
        showMatchingTemplate()


        /* UGLY HOTFIX / WORKAROUND UNTIL REVIEWING N2AdaptiveBox
         ------------------------------------------------------ */
        // The database window of the process, whichever window the panel is a sheet of.
        if let databaseWindow = PreferencesSource.process.processGraph.browserWindow?.browser.window {
            var frame = databaseWindow.frame
            frame.size.width -= 1
            databaseWindow.setFrame(frame, display: true)
            frame.size.width += 1
            databaseWindow.setFrame(frame, display: true)
        }
        /* ---------------------------------------------------- */
    }

    @objc(saveTemplate:withName:)
    func saveTemplate(_ templ: [Any]!, withName name: String!) {
        guard let template = AnonymizationSelectorCalls.tagsValuesDictionary(fromArray: templ), let name = name else {
            AnonymizationViewController.raiseNilArgument("setObject:forKey:")
            return
        }
        guard let fields = PropertyListValue(template).flatMap(AnonymizationFieldValues.init(propertyList:)) else {
            NSLog("Anonymization: a value of the template %@ is not one the preferences can keep; it was not saved", name)
            return
        }
        let templates = (AnonymizationViewController.anonymizeTemplates() ?? AnonymizationTemplates()).setting(fields, named: name)
        PreferencesSource.process.preferences.set(templates, for: DatabasePreferences.anonymizationTemplates)

        refreshTemplatesList()
        observeValue(forKeyPath: nil, of: nil, change: nil, context: tagsViewContext)
    }

    @objc(templatesPopupAction:)
    func templatesPopupAction(_ sender: NSPopUpButton) {
        let name = sender.selectedItem?.title
        let template = name.flatMap { AnonymizationViewController.anonymizeTemplates()?[$0] }
        let arr = AnonymizationSelectorCalls.tagsValuesArray(fromDictionary: AnonymizationViewController.templateObject(template))
        setTagsValues(arr)
        // backwards compatibility: prefs might contain NSStrings, which might not match with the corresponding objects, so if no match is found we autosave
        let match = nameOfCurrentMatchingTemplate()
        if !(name != nil && match != nil && (name! as NSString).isEqual(to: match!)) {
            saveTemplate(tagsValues(), withName: name)
        }
    }

    @IBAction @objc(saveTemplateAction:)
    public func saveTemplateAction(_ sender: Any!) {
        let panelController = AnonymizationTemplateNamePanelController(replaceValues: AnonymizationViewController.anonymizeTemplates()?.names)
        // The sheet's delegate releases the controller.
        let context = Unmanaged.passRetained(panelController).toOpaque()
        view.window!.beginSheet(panelController.window!) { response in
            self.saveTemplateNamePanelDidEnd(panelController.window! as! NSPanel, returnCode: response.rawValue, contextInfo: context)
        }
        panelController.window?.orderFront(self)
    }

    @objc(saveTemplateNamePanelDidEnd:returnCode:contextInfo:)
    func saveTemplateNamePanelDidEnd(_ panel: NSPanel, returnCode: Int, contextInfo: UnsafeMutableRawPointer?) {
        guard let contextInfo = contextInfo else {
            return
        }
        let panelController = Unmanaged<AnonymizationTemplateNamePanelController>.fromOpaque(contextInfo).takeRetainedValue()

        if returnCode == NSApplication.ModalResponse.stop.rawValue {
            saveTemplate(tagsValues(), withName: panelController.value())
        }

        panel.close()
    }

    @IBAction @objc(deleteTemplateAction:)
    public func deleteTemplateAction(_ sender: Any!) {
        let name = (templatesPopup.cell as? N2CustomTitledPopUpButtonCell)?.displayedTitle
        var templates = AnonymizationViewController.anonymizeTemplates()

        if let current = templates {
            guard let name = name else {
                AnonymizationViewController.raiseNilArgument("removeObjectForKey:")
                return
            }
            templates = current.removing(named: name)
        }
        PreferencesSource.process.preferences.set(templates, for: DatabasePreferences.anonymizationTemplates)

        refreshTemplatesList()
        observeValue(forKeyPath: nil, of: nil, change: nil, context: tagsViewContext)
    }
}
