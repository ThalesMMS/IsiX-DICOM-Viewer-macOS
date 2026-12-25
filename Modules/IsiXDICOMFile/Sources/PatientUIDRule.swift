/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, Êversion 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ÊSee the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ÊIf not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: Ê OsiriX
 ÊCopyright (c) OsiriX Team
 ÊAll rights reserved.
 ÊDistributed under GNU - LGPL
 Ê
 ÊSee http://www.osirix-viewer.com/copyright.html for details.
 Ê Ê This software is distributed WITHOUT ANY WARRANTY; without even
 Ê Ê the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 Ê Ê PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

/// The identifier the database groups a patient's studies by: the name, the
/// patient ID and the date of birth, those the preferences name, joined by
/// hyphens, cleaned and in capitals.
public enum PatientUIDRule {

    /// The identifier of a record (a file's elements, a study) whose name,
    /// patient ID and formatted date of birth are these. A part the settings
    /// leave out is empty; a part that is wanted and missing reads "(null)",
    /// as the format string wrote it.
    ///
    /// - Parameters:
    ///   - name: the patient's name, which loses its hyphens and every
    ///     representation after the first (`=`).
    ///   - patientID: the patient ID, written as `%@` writes it.
    ///   - birthDate: the date of birth as YYYYMMDD, nil for none; a record
    ///     without one has an empty date, not an invented one.
    public static func uid(name: NSString?, patientID: Any?, birthDate: String?, settings: ImportSettings) -> String {
        var namePart: String? = ""
        if settings.usePatientNameForUID {
            if let name, let cleaned = ImportedText.cleaned(name) {
                let unhyphenated = cleaned.replacingOccurrences(of: "-", with: " ") as NSString
                let first = unhyphenated.components(separatedBy: "=")[0]
                namePart = first.isEmpty ? unhyphenated as String : first
            } else {
                namePart = nil
            }
        }
        var datePart: String? = ""
        if settings.usePatientBirthDateForUID, let birthDate {
            datePart = birthDate
        }
        var idPart: String? = ""
        if settings.usePatientIDForUID {
            idPart = (patientID as? NSObject)?.description
        }
        let joined = NSMutableString(string: "\(namePart ?? "(null)")-\(idPart ?? "(null)")-\(datePart ?? "(null)")")
        ImportedText.clean(joined)
        return joined.uppercased
    }

    /// The date of birth an identifier ends with, as YYYYMMDD: its last part,
    /// when the date is one of the parts and the record had one. An
    /// identifier without a date ends with the hyphen before it.
    public static func birthDate(inUID uid: String?) -> String? {
        guard let uid, let hyphen = uid.lastIndex(of: "-") else { return nil }
        let last = uid[uid.index(after: hyphen)...]
        return isCalendarDay(last) ? String(last) : nil
    }

    /// The date of birth, as YYYYMMDD, of a document the application writes
    /// for a study: a report, annotations or windows state archived as DICOM.
    ///
    /// A study keeps the date as the instant of midnight where the computer
    /// was at the import, and that instant read where the computer is now can
    /// be the day before. A document written with that day has another
    /// patient identifier than its study, and the import, which files by
    /// Study Instance UID and patient identifier, makes it a study of its own.
    /// So the day is the one a file of the study states, then the one the
    /// study's patient identifier keeps, and the stored instant last.
    ///
    /// - Parameters:
    ///   - file: the Patient's Birth Date of a file of the study, as written.
    ///   - studyUID: the study's patient identifier.
    ///   - stored: the stored date read where the computer is now.
    public static func documentBirthDate(inFile file: String?, studyUID: String?, stored: () -> String?) -> String? {
        if let stated = file?.trimmingCharacters(in: .whitespaces), isCalendarDay(stated[...]) { return stated }
        return birthDate(inUID: studyUID) ?? stored()
    }

    /// A patient as a file or a study of the database names them.
    public struct Patient: Equatable, Sendable {
        public var name: String?, patientID: String?
        /// YYYYMMDD.
        public var birthDate: String?

        public init(name: String?, patientID: String?, birthDate: String?) {
            self.name = name
            self.patientID = patientID
            self.birthDate = birthDate
        }

        /// The identifier the import gives a file that says this: a file
        /// without a name is of the patient "No name", and one whose date
        /// cannot be read has none.
        func uid(settings: ImportSettings) -> String {
            func stated(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
            let day = birthDate.flatMap { DICOMCalendarDate.date(with: $0, calendarFormat: "%Y%m%d") }
                .flatMap { DICOMCalendarDate.string(from: $0, calendarFormat: "%Y%m%d") }
            return PatientUIDRule.uid(name: (stated(name) ?? "No name") as NSString, patientID: stated(patientID), birthDate: day, settings: settings)
        }

        /// Whether both name one patient by the name, the ID and the day of
        /// birth together, whichever of them the preferences leave out of the
        /// identifier. Capitals and what the import cleans do not tell.
        public func isSame(as other: Patient) -> Bool {
            let everyPart = ImportSettings()
            return uid(settings: everyPart) == other.uid(settings: everyPart)
        }
    }

    /// The patient a document the application makes from a file of a study is
    /// to say in place of the file's, nil when it says what the file does.
    ///
    /// The import files a document by its patient identifier. That of the file
    /// is the study's, and the file has the name as it was written, with its
    /// components. After patients were unified, or studies merged, in the
    /// database alone, the files keep the patient they had: a document that
    /// repeated it would be filed apart from its study. It takes the name and
    /// the ID of the study's record, and the day of birth the study's patient
    /// identifier keeps. A study identified under other preferences, which
    /// neither the file nor the record match, keeps the file's patient while
    /// both say the same.
    ///
    /// - Parameters:
    ///   - file: what the file says, its text decoded.
    ///   - study: what the study's record says.
    ///   - studyUID: the study's patient identifier.
    public static func documentPatient(inFile file: Patient, ofStudy study: Patient, studyUID: String?, settings: ImportSettings) -> Patient? {
        // As the import compares them (IsiXDatabase's ImportMatching).
        func same(_ one: String, _ other: String) -> Bool {
            (one as NSString).compare(other, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
        }
        let ownUID = file.uid(settings: settings)
        guard let studyUID, !studyUID.isEmpty, !same(ownUID, studyUID) else { return nil }
        var patient = study
        if settings.usePatientBirthDateForUID { patient.birthDate = birthDate(inUID: studyUID) }
        return !same(patient.uid(settings: settings), studyUID) && same(study.uid(settings: settings), ownUID) ? nil : patient
    }

    /// The patient the files of a study are to say once a merge writes them,
    /// nil when it is the one `file` says. As `documentPatient`, and also when
    /// what the record says otherwise is a part the preferences leave out of
    /// the identifier, which files a document in its study all the same.
    public static func mergedPatient(inFile file: Patient, ofStudy study: Patient, studyUID: String?, settings: ImportSettings) -> Patient? {
        if let patient = documentPatient(inFile: file, ofStudy: study, studyUID: studyUID, settings: settings) { return patient }
        var patient = study
        patient.birthDate = birthDate(inUID: studyUID) ?? study.birthDate
        return file.isSame(as: patient) ? nil : patient
    }

    private static func isCalendarDay(_ text: Substring) -> Bool {
        text.utf8.count == 8 && text.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }
}
