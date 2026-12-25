/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import IsiXContracts
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXDatabase
import IsiXImaging
import IsiXPreferences

/// "Import Raw Data": a file of raw pixels, whose layout the user gives in the
/// accessory of the open panel, becomes one secondary capture per slice in
/// the import folder of the database the browser shows, published through
/// DatabaseIngest, which imports it as every file of that folder. The layout
/// of the pixels is IsiXDatabase's RawDataLayout; the files are written by
/// DCMTK (HorosDICOMWriter).
///
/// The forms and the panel are the browser's (MainMenu.xib), on the main
/// thread; the study number goes on from one import to the next in the
/// preferences.
@MainActor final class RawDataImport {
    private unowned let browser: BrowserController
    private let preferences: any PreferenceStore

    /// The StudyID of the last raw data imported, which the next one follows.
    private static let lastStudyID = PreferenceKey<Int>("SCStudyID")

    init(browser: BrowserController, preferences: any PreferenceStore) {
        self.browser = browser
        self.preferences = preferences
    }

    /// Asks for a file of raw pixels and its layout, and writes one secondary
    /// capture per slice into the import folder.
    func chooseAndImport() {
        guard let patientForm = browser.horos_rdPatientForm as? HorosFormView, let pixelForm = browser.horos_rdPixelForm as? HorosFormView,
              let voxelForm = browser.horos_rdVoxelForm as? HorosFormView, let offsetForm = browser.horos_rdOffsetForm as? HorosFormView else { return }
        patientForm.cell(withTag: 0)?.stringValue = "Raw Data"                       // patient name
        patientForm.cell(withTag: 1)?.stringValue = "RD0001"                         // patient ID
        patientForm.cell(withTag: 2)?.stringValue = "Raw Data Secondary Capture"     // study description
        pixelForm.cell(withTag: 0)?.objectValue = NSNumber(value: 512)               // rows
        pixelForm.cell(withTag: 1)?.objectValue = NSNumber(value: 512)               // columns
        pixelForm.cell(withTag: 2)?.objectValue = NSNumber(value: 1)                 // slices
        for field in VoxelSizeEntry.Field.allCases {
            voxelForm.cell(withTag: field.rawValue)?.stringValue = "1"               // mm
        }
        offsetForm.cell(withTag: 0)?.objectValue = NSNumber(value: 0)                // offset

        let panel = NSOpenPanel()
        panel.accessoryView = browser.horos_rdAccessory
        panel.prompt = NSLocalizedString("Import", comment: "")
        panel.title = NSLocalizedString("Import Raw Data", comment: "")
        panel.message = NSLocalizedString("Choose file containing raw data:", comment: "")

        func number(_ form: HorosFormView, _ tag: Int) -> NSNumber {
            return (form.cell(withTag: tag)?.objectValue as? NSNumber) ?? NSNumber(value: 0)
        }
        // Before the panel closes: it says what is wrong and stays, with the
        // file chosen and the values typed.
        let check = RawDataFileCheck { [browser] url in
            // The field still being edited gives its value.
            browser.horos_rdAccessory?.window?.makeFirstResponder(nil)
            guard let length = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize else { return }
            let layout = RawDataLayout(pixelType: browser.horos_rdPixelTypeMatrix?.selectedCell()?.tag ?? 0)
            if let refusal = layout.refusal(rows: number(pixelForm, 0).uintValue, columns: number(pixelForm, 1).uintValue,
                                            slices: number(pixelForm, 2).uintValue, offset: number(offsetForm, 0).uintValue,
                                            available: UInt(length)) { throw refusal }
        }
        panel.delegate = check
        // The panel does not keep its delegate.
        let answer = withExtendedLifetime(check) { panel.runModal() }
        guard answer == .OK, let url = panel.url, let voxel = voxelSize(of: voxelForm) else { return }

        do {
            try write(Data(contentsOf: url),
                      patientName: patientForm.cell(withTag: 0)?.stringValue ?? "",
                      patientID: patientForm.cell(withTag: 1)?.stringValue ?? "",
                      studyDescription: patientForm.cell(withTag: 2)?.stringValue ?? "",
                      rows: number(pixelForm, 0), columns: number(pixelForm, 1), slices: number(pixelForm, 2),
                      voxel: voxel,
                      offset: number(offsetForm, 0),
                      pixelType: browser.horos_rdPixelTypeMatrix?.selectedCell()?.tag ?? 0,
                      into: DatabaseIngest.process.admissionFolder(of: browser.database))
        } catch {
            // What the system says of a file it cannot read, or one of the
            // refusals of the module, each with what to do when there is something.
            let suggestion = (error as? any LocalizedError)?.recoverySuggestion
            HorosAlertPanel.run(title: NSLocalizedString("Import Raw Data", comment: ""),
                                message: [error.localizedDescription, suggestion].compactMap { $0 }.joined(separator: "\n\n"),
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
        }
    }

    /// The size of the voxels as the user typed it, in their region or with a
    /// decimal point; nil, once the user is told which field, when one of the
    /// three is not a size.
    private func voxelSize(of form: HorosFormView) -> VoxelSizeEntry? {
        do {
            return try VoxelSizeEntry(locale: .current) { form.cell(withTag: $0.rawValue)?.stringValue ?? "" }
        } catch {
            let refused = (error as? VoxelSizeEntry.Refused).flatMap { form.cell(withTag: $0.field.rawValue)?.title } ?? ""
            HorosAlertPanel.run(title: NSLocalizedString("Import Raw Data", comment: ""),
                                message: String(format: NSLocalizedString("%@ must be a number greater than zero, such as %@. Nothing was imported.", comment: "Raw data import; followed by the name of a field, such as Pixel Width, and by a number in the format of the region, such as 0.5"),
                                                refused.trimmingCharacters(in: CharacterSet(charactersIn: ": \u{00A0}\u{202F}")) as NSString,
                                                0.5.formatted() as NSString),
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return nil
        }
    }

    /// One secondary capture per slice of the raw data, named N.dcm in the
    /// folder and published whole: the attributes the DCM Framework's secondary
    /// capture factory set, in implicit VR little endian (1.2.840.10008.1.2).
    /// Nothing is written when the data is shorter than its slices, as when
    /// the file changed after the panel compared its length; a slice that
    /// cannot be written is the last one tried. Throws either.
    private func write(_ data: Data, patientName: String, patientID: String, studyDescription: String,
                       rows: NSNumber, columns: NSNumber, slices: NSNumber, voxel: VoxelSizeEntry,
                       offset: NSNumber, pixelType: Int, into folder: IngestFolder) throws {
        let layout = RawDataLayout(pixelType: pixelType)
        if let refusal = layout.refusal(rows: rows.uintValue, columns: columns.uintValue, slices: slices.uintValue,
                                        offset: offset.uintValue, available: UInt(data.count)) { throw refusal }
        let studyUID = HorosDICOMWriter.newStudyInstanceUID()
        let seriesUID = HorosDICOMWriter.newSeriesInstanceUID()
        var studyID = preferences[Self.lastStudyID]
        let studyDate = DICOMCalendarDate()
        let seriesDate = DICOMCalendarDate()
        studyID += 1
        preferences.set(studyID, for: Self.lastStudyID)

        let stopped = RawDataImportIncomplete(slices: slices.uintValue) { index in
            let object = HorosDICOMWriter()
            func set(_ values: [Any], _ name: String) { _ = object.setValues(values, forName: name) }
            set([DICOMSOPClass.secondaryCaptureImageStorage() as Any], "SOPClassUID")
            set([HorosDICOMWriter.newSOPInstanceUID()], "SOPInstanceUID")
            set(["IsiX DICOM Viewer"], "Manufacturer")
            set([DCMObject.macAddress() as Any], "SecondaryCaptureDeviceID")
            set(["IsiX DICOM Viewer"], "SecondaryCaptureDeviceManufacturer")
            set(["IsiX DICOM Viewer"], "SecondaryCaptureDeviceManufacturersModelName")
            set(["3.8"], "SecondaryCaptureDeviceSoftwareVersions")
            set([DICOMCalendarDate() as Any], "DateofSecondaryCapture")
            set([DICOMCalendarDate() as Any], "TimeofSecondaryCapture")
            set(["SC"], "Modality")
            set([], "SeriesDescription")
            // Type 2C in General Series and General Image: present, empty.
            set([], "Laterality")
            set([], "PatientOrientation")
            let acquisitionDate = DICOMCalendarDate()
            set([studyUID], "StudyInstanceUID")
            set([seriesUID], "SeriesInstanceUID")
            set([patientName], "PatientsName")
            set([patientID], "PatientID")
            set([studyDescription], "StudyDescription")
            set([String(format: "%d", Int32(truncatingIfNeeded: index))], "InstanceNumber")
            set([String(format: "%d", Int32(truncatingIfNeeded: studyID))], "StudyID")
            set([studyDate as Any], "StudyDate")
            set([studyDate as Any], "StudyTime")
            set([seriesDate as Any], "SeriesDate")
            set([seriesDate as Any], "SeriesTime")
            set([acquisitionDate as Any], "AcquisitionDate")
            set([acquisitionDate as Any], "AcquisitionTime")
            set(["101"], "SeriesNumber")
            set([rows], "Rows")
            set([columns], "Columns")
            set([NSNumber(value: Int32(layout.samplesPerPixel))], "SamplesperPixel")
            set([String(format: "%f", voxel.pixelHeight), String(format: "%f", voxel.pixelWidth)], "PixelSpacing")
            set([String(format: "%f", voxel.sliceThickness)], "SliceThickness")
            set([layout.photometricInterpretation], "PhotometricInterpretation")
            let slicePosition = Float(index) * voxel.sliceThickness
            set([String(format: "%f", 0.0), String(format: "%f", 0.0), String(format: "%f", slicePosition)], "ImagePositionPatient")
            set([String(format: "%f", 1.0), String(format: "%f", 0.0), String(format: "%f", 0.0),
                 String(format: "%f", 0.0), String(format: "%f", 1.0), String(format: "%f", 0.0)], "ImageOrientationPatient")
            set([NSNumber(value: layout.isSigned)], "PixelRepresentation")
            set([NSNumber(value: Int32(layout.highBit))], "HighBit")
            set([NSNumber(value: Int32(layout.bitsAllocated))], "BitsAllocated")
            set([NSNumber(value: Int32(layout.bitsAllocated))], "BitsStored")
            let pixels = layout.slice(index, of: data, rows: rows.uintValue, columns: columns.uintValue, offset: offset.uintValue)
            _ = object.setData(pixels, forName: "PixelData", vr: layout.pixelDataVR)
            let draft = IngestDraft(folder: folder, name: String(format: "%d.dcm", Int32(truncatingIfNeeded: index)))
            guard object.write(toFile: draft.path, transferSyntax: "1.2.840.10008.1.2"),
                  DatabaseIngest.process.publish(draft, preset: .incoming).succeeded else {
                DatabaseIngest.process.discard(draft)
                return false
            }
            return true
        }
        if let stopped {
            NSLog("Raw data import: %lu of %lu slices written", stopped.imported, stopped.requested)
            throw stopped
        }
    }
}

/// Asks `check` about the file chosen when Import is pressed: the panel shows
/// the error it throws and stays open.
@MainActor private final class RawDataFileCheck: NSObject, NSOpenSavePanelDelegate {
    private let check: (URL) throws -> Void

    init(_ check: @escaping (URL) throws -> Void) {
        self.check = check
    }

    func panel(_ sender: Any, validate url: URL) throws {
        try check(url)
    }
}
