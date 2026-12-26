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
import IsiXDatabase

/// Adds field choices to the existing export accessory without duplicating its controls.
@objc(HorosExportFolderOptions)
public final class ExportFolderOptions: NSView {
    private let patient = NSPopUpButton()
    private let study = NSPopUpButton()
    private let series = NSPopUpButton()
    private let custom = NSButton(checkboxWithTitle: NSLocalizedString("Customize folder names", comment: ""), target: nil, action: nil)
    private let viewer = NSButton(checkboxWithTitle: NSLocalizedString("Include portable viewer (Windows/Linux, Java, DICOMDIR)", comment: "DICOM export"), target: nil, action: nil)
    private let separateArchives = NSButton(checkboxWithTitle: NSLocalizedString("One ZIP file per patient", comment: "DICOM export"), target: nil, action: nil)
    var oneZIPPerPatient: Bool { separateArchives.state == .on }
    /// Below the password of the ZIP file, the last of the former controls.
    private let encryption: ZIPEncryptionChoice
    private let legacyView: NSView
    var includesViewer: Bool { viewer.isEnabled && viewer.state == .on }
    private var observer: NSObjectProtocol?
    /// Where the folder names and the DICOMDIR switch are read, and the
    /// accepted names kept: the preferences of the process.
    private let preferences: any PreferenceStore = PreferencesSource.process.preferences

    @objc(initWithLegacyView:)
    public init(legacyView: NSView) {
        self.legacyView = legacyView
        let width = max(540, legacyView.frame.width)
        encryption = ZIPEncryptionChoice(width: width)
        let legacyY = encryption.frame.height + 24
        let height = legacyY + legacyView.frame.height
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height + 185))
        addSubview(encryption)
        separateArchives.frame = NSRect(x: 20, y: encryption.frame.height, width: width - 40, height: 22)
        separateArchives.state = .on
        addSubview(separateArchives)
        legacyView.setFrameOrigin(NSPoint(x: 0, y: legacyY))
        addSubview(legacyView)
        custom.frame = NSRect(x: 16, y: height + 130, width: 500, height: 22)
        custom.target = self
        custom.action = #selector(updateControls)
        addSubview(custom)
        viewer.frame = NSRect(x: 16, y: height + 157, width: frame.width - 32, height: 22)
        viewer.isEnabled = PortableMedia.available(in: Bundle.main.resourceURL)
        viewer.toolTip = NSLocalizedString("Extract a protected ZIP before starting the viewer. The viewer requires Java.", comment: "Portable viewer")
        viewer.target = self
        viewer.action = #selector(updateControls)
        addSubview(viewer)
        // Each key is a literal argument, so the catalog check that reads
        // NSLocalizedString calls finds these labels like any other.
        let fields: [(String, NSPopUpButton, [String])] = [
            (NSLocalizedString("Patient folder:", comment: ""), patient,
             [NSLocalizedString("Patient name", comment: ""), NSLocalizedString("Patient ID", comment: "")]),
            (NSLocalizedString("Study folder:", comment: ""), study,
             [NSLocalizedString("Description and Study ID", comment: ""), NSLocalizedString("Study description", comment: ""),
              NSLocalizedString("Study Instance UID", comment: "")]),
            (NSLocalizedString("Series folder:", comment: ""), series,
             [NSLocalizedString("Description and number", comment: ""), NSLocalizedString("Series description", comment: ""),
              NSLocalizedString("Series number", comment: ""), NSLocalizedString("Series Instance UID", comment: "")])
        ]
        for (index, field) in fields.enumerated() {
            let y = height + 100 - CGFloat(index * 29)
            let label = NSTextField(labelWithString: field.0)
            label.frame = NSRect(x: 18, y: y + 3, width: 135, height: 20)
            addSubview(label)
            field.1.frame = NSRect(x: 155, y: y, width: frame.width - 175, height: 26)
            field.1.autoresizingMask = [.width]
            field.1.addItems(withTitles: field.2)
            field.1.setAccessibilityLabel(field.0)
            addSubview(field.1)
        }
        let note = NSTextField(labelWithString: NSLocalizedString("DICOMDIR uses standard names. Custom names include a stable reference.", comment: ""))
        note.frame = NSRect(x: 18, y: height + 10, width: frame.width - 36, height: 20)
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        addSubview(note)
        if let saved = preferences[ApplicationPreferences.exportFolderFields] {
            custom.state = saved.customized ? .on : .off
            for (field, popup) in [(saved.patient, patient), (saved.study, study), (saved.series, series)] {
                if let index = field, (0..<popup.numberOfItems).contains(index) { popup.selectItem(at: index) }
            }
        }
        // Without the thread that wrote the preference waiting for this one.
        observer = PreferenceChangeNotice.observe { [weak self] in self?.updateControls() }
        NotificationCenter.default.addObserver(self, selector: #selector(passwordChanged(_:)),
                                               name: NSControl.textDidChangeNotification, object: nil)
        updateControls()
    }

    required init?(coder: NSCoder) { fatalError("Use init(legacyView:)") }
    isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    @objc private func updateControls() {
        let ordinary = !includesViewer && !preferences[ApplicationPreferences.addDICOMDIRForExport]
        custom.isEnabled = ordinary
        let zip = preferences[ApplicationPreferences.encryptsExport]
        separateArchives.isEnabled = zip
        encryption.updateForExport(zip: zip, hasPassword: password?.isEmpty == false)
        for popup in [patient, study, series] { popup.isEnabled = ordinary && custom.state == .on }
    }

    /// The reveal button swaps the secure field for a plain one with the same
    /// binding. While editing, the binding can still hold the previous value.
    private var password: String? {
        for case let field as NSTextField in legacyView.subviews where !field.isHidden {
            if field.infoForBinding(.value)?[.observedKeyPath] as? String == "passwordForExportEncryption" {
                return field.currentEditor()?.string ?? field.stringValue
            }
        }
        return nil
    }

    @objc private func passwordChanged(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field.superview === legacyView else { return }
        updateControls()
    }

    var packaging: DICOMExportPackage? {
        DICOMExportPackage.fromPanel(zip: preferences[ApplicationPreferences.encryptsExport], password: password,
                                     strongEncryption: preferences[ApplicationPreferences.strongZIPEncryption])
    }

    /// Persist only after the export panel is accepted. Other export flows never read this preference.
    @objc public func acceptedOptions() -> [String: Any]? {
        let fields = ExportFolderFields(customized: custom.state == .on, patient: patient.indexOfSelectedItem,
                                        study: study.indexOfSelectedItem, series: series.indexOfSelectedItem)
        preferences.set(fields, for: ApplicationPreferences.exportFolderFields)
        return fields.customized && !includesViewer && !preferences[ApplicationPreferences.addDICOMDIRForExport] ? fields.namingOptions : nil
    }
}
