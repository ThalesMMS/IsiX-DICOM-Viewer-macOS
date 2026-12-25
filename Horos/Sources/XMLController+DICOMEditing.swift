/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:  OsiriX
 Copyright (c) OsiriX Team
 All rights reserved.
 Distributed under GNU - LGPL
 
 See http://www.osirix-viewer.com/copyright.html for details.
   This software is distributed WITHOUT ANY WARRANTY; without even
   the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
   PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IsiXDICOMFile

// XMLController (DICOM editing): writing tag edits into DICOM files, which the
// metadata editor, the database's entities and the merge ask for, through
// Adapters/DCMTK/IsiXDCMTKTagEditor; the dcmodify-style command line of
// +modifyDicom:encoding: (Adapters/DCMTK/IsiXDCMTKModifyCLI); and the DICOM
// dictionary the editor offers names from (IsiXDCMTKDictionary).

extension XMLController {

    /// Writes the edits into the files, on the calling thread: the entities
    /// call it from any thread. NO may mean partial success.
    @objc(modifyDicom:dicomFiles:) @discardableResult
    public nonisolated class func modifyDicom(_ tagAndValues: [Any]!, dicomFiles: [Any]!) -> Bool {
        return modifyDicom(tagAndValues, dicomFiles: dicomFiles, reasons: nil)
    }

    /// As above, and reports why each refused field could not be written.
    /// An entry of one element removes that tag; two replaces it, and an empty
    /// string is a value rather than a removal. Accepted edits are published per
    /// file atomically; NO may mean partial success. Reasons include saved counts,
    /// full refused addresses and files whose originals were preserved.
    @objc(modifyDicom:dicomFiles:reasons:) @discardableResult
    public nonisolated class func modifyDicom(_ tagAndValues: [Any]!, dicomFiles: [Any]!,
                                              reasons: AutoreleasingUnsafeMutablePointer<NSArray?>?) -> Bool {
        return IsiXDCMTKTagEditor.modifyFiles(dicomFiles ?? [], withEntries: tagAndValues ?? [], reasons: reasons)
    }

    /// As above, for the text a person typed: a file without a character set, all
    /// of ASCII text, declares ISO_IR 192 when the edits need it. What another
    /// character set cannot write is refused.
    nonisolated static func modifyDicom(_ tagAndValues: [Any]?, dicomFiles: [Any]?, declaresCharacterSet: Bool,
                                        reasons: AutoreleasingUnsafeMutablePointer<NSArray?>?) -> Bool {
        return IsiXDCMTKTagEditor.modifyFiles(dicomFiles ?? [], withEntries: tagAndValues ?? [], declaresCharacterSet: declaresCharacterSet, reasons: reasons)
    }

    /// As modifyDicom: nil when every edit was written, or else its reasons, what
    /// was saved first.
    nonisolated static func refusals(writing tagAndValues: [Any]?, inDicomFiles files: [Any]) -> [String]? {
        var reasons: NSArray?
        return modifyDicom(tagAndValues, dicomFiles: files, reasons: &reasons) ? nil : reasons as? [String] ?? []
    }

    /// The fields the database copies into the files of its images: the frames
    /// of interest (a key image), the image comments, the study comments and
    /// the interpretation status. None says anything of the pixels.
    private nonisolated static let annotationFields: Set<String> = ["0028,6022", "0020,4000", "0032,4000", "4008,0212"]

    /// As modifyDicom, for what the entities write of a mark, a comment or a
    /// state: what a viewer loaded from the files before stands for them still.
    /// A plugin can send the entities any other field, which can change what
    /// was loaded: that write is not recorded as an annotation. The files that
    /// did not take it, which have the former value, are told once for all.
    nonisolated static func annotateDicom(_ tagAndValues: [Any]?, dicomFiles: [Any]) {
        let fields = (tagAndValues ?? []).map { (($0 as? [Any])?.first as? DICOMAttributeTag)?.stringValue ?? "" }
        let annotates = fields.allSatisfy { annotationFields.contains($0) }
        var refused = 0, why: [String] = []
        for file in dicomFiles {
            var reasons: [String]?
            if annotates, let path = file as? String {
                OwnFileRewrites.shared.record(path: path) {
                    reasons = refusals(writing: tagAndValues, inDicomFiles: [path])
                    return reasons == nil
                }
            } else {
                reasons = refusals(writing: tagAndValues, inDicomFiles: [file])
            }
            // A file deleted since then has no value to keep.
            guard let reasons, let path = file as? String, FileManager.default.fileExists(atPath: path) else { continue }
            refused += 1
            for reason in AnnotationWriteFailures.reasons(reasons, ofFileAt: path) where !why.contains(reason) { why.append(reason) }
        }
        if refused > 0 { AnnotationWriteNotice.tell(of: fields, refusedBy: refused, of: dicomFiles.count, reasons: why) }
    }

    /// As +characterSetToDeclareForValues:inDicomFile:refused:, and says to the
    /// user why the file cannot take the values.
    nonisolated static func characterSetToDeclare(forValues values: [Any], inDicomFile path: String, refused: inout ObjCBool,
                                                  reason: inout String?) -> String? {
        var why: NSString?
        defer { reason = why as String? }
        return IsiXDCMTKTagEditor.characterSetToDeclare(forValues: values, inFileAtPath: path, refused: &refused, reason: &why)
    }

    /// The Specific Character Set a file has to declare before these text values
    /// are written into it: nil when its own encodes them, ISO_IR 192 when it
    /// declares none and all its text is ASCII. *refused is YES, with nil, when the
    /// file cannot take them without re-encoding its other text, or cannot be read.
    @objc(characterSetToDeclareForValues:inDicomFile:refused:)
    public nonisolated class func characterSetToDeclare(forValues values: [Any]!, inDicomFile path: String!,
                                                        refused: UnsafeMutablePointer<ObjCBool>?) -> String? {
        return IsiXDCMTKTagEditor.characterSetToDeclare(forValues: values ?? [], inFileAtPath: path ?? "", refused: refused)
    }

    /// dcmodify's command line: params[0] is the program's name, then options
    /// and values, then one or more files. The number of errors.
    @objc(modifyDicom:encoding:)
    public nonisolated class func modifyDicom(_ params: [Any]!, encoding: UInt) -> Int32 {
        return HorosModifyDICOMCLI(params, encoding)
    }

    // MARK: The values typed

    /// Whether a value typed for an element of this value representation can be
    /// written: a number, a date or a time is of the DICOM format. One in the
    /// format of the person's country is not changed for them, as a comma can be
    /// of thousands: they are told the format, and the field keeps its value.
    func takesValue(_ text: String?, valueRepresentation: String?) -> Bool {
        guard let text, let format = EditedValueFormat(valueRepresentation: valueRepresentation), !format.accepts(text) else { return true }
        var message = [String(format: NSLocalizedString("“%@” cannot be written in this field.", comment: "Metadata window: a value typed for a number, a date or a time; the format expected follows"), text as NSString),
                       XMLController.explanation(of: format)]
        if let points = format.withPoints(text) {
            message.append(String(format: NSLocalizedString("If this is the number you mean, type %@", comment: "Metadata window: a number was typed with a comma; %@ is the same with a point, and ends the text"), points as NSString))
        }
        HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Editing", comment: ""), message: message.joined(separator: "\n\n"),
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        return false
    }

    private static func explanation(of format: EditedValueFormat) -> String {
        switch format {
        case .decimal:
            NSLocalizedString("It takes decimal numbers with a point, such as 72.5, of up to 16 characters each. A backslash separates several values.", comment: "Metadata window: the format of a field")
        case .integer:
            NSLocalizedString("It takes whole numbers, such as 12, of up to 12 characters each. A backslash separates several values.", comment: "Metadata window: the format of a field")
        case .date:
            NSLocalizedString("It takes a date as year, month and day, YYYYMMDD, such as 19851231.", comment: "Metadata window: the format of a field")
        case .time:
            NSLocalizedString("It takes a time as hours, minutes and seconds, HHMMSS, such as 101530 or 101530.5.", comment: "Metadata window: the format of a field")
        case .dateTime:
            NSLocalizedString("It takes a date and a time, YYYYMMDDHHMMSS, such as 19851231101530, or only the date.", comment: "Metadata window: the format of a field")
        }
    }

    // MARK: The text of a row

    @objc(traverse:string:)
    public func traverse(_ node: XMLNode!, string: NSMutableString!) {
        // The separator goes before every value but the first one appended,
        // not whenever the string is still empty: an empty first value was
        // dropped, \B\C read as B\C, and the index of a value row went
        // past the values -setObject: and -keyDown: split from it.
        var first = string.length == 0
        self.appendLeafValues(node, to: string, first: &first)
    }

    private func appendLeafValues(_ node: XMLNode!, to string: NSMutableString!, first: inout Bool) {
        var i = 0

        while i < (node?.childCount ?? 0) {
            if let value = node.child(at: i)?.stringValue, node.child(at: i)?.childCount == 0 {
                if !first { string.appendFormat("\\%@", value as NSString) }
                else { string.append(value) }
                first = false
            }

            if (node.child(at: i)?.childCount ?? 0) > 0 {
                self.appendLeafValues(node.child(at: i), to: string, first: &first)
            }
            i += 1
        }
    }

    @objc(stringsSeparatedForNode:)
    public func stringsSeparated(for node: XMLNode!) -> String! {
        if (node?.childCount ?? 0) == 0 { return node?.stringValue }

        let string = NSMutableString()

        self.traverse(node, string: string)

        return string as String
    }

    /// The tag of a dictionary keyword: 0, or -1 when the dictionary has none.
    @objc(getGroupAndElementForName:group:element:)
    public func getGroupAndElement(forName name: String!, group gp: UnsafeMutablePointer<Int32>!,
                                   element el: UnsafeMutablePointer<Int32>!) -> Int32 {
        var group: UInt32 = 0xffff, element: UInt32 = 0xffff
        if !DICOMKeyword.resolve(name, group: &group, element: &element) {
            return -1
        }
        gp.pointee = Int32(group)
        el.pointee = Int32(element)
        return 0
    }

    /// Fills the dictionary array with "(0xgggg,0xeeee) Keyword" for each public
    /// attribute of the DICOM dictionary, by tag, group 0000 left out.
    @objc public func prepareDictionaryArray() {
        let list = dictionaryArray
        do {
            try IsiXDCMTKDictionary.enumeratePublicAttributes { tag, keyword in
                list?.add(String(format: "(0x%04x,0x%04x) %@", tag >> 16, tag & 0xffff, keyword))
            }
        } catch {
            NSLog("---- the DICOM dictionary could not be listed: %@", error.localizedDescription)
        }
    }
}

/// Tells that DICOM files kept their former comment, state or key image mark,
/// which the database has changed: in the log, and on screen for what someone
/// wrote. One notice stands for a write over many files.
nonisolated enum AnnotationWriteNotice {
    private static let failures = AnnotationWriteFailures()
    /// The image comments, the study comments and the interpretation status.
    private static let shown: Set<String> = ["0020,4000", "0032,4000", "4008,0212"]

    static func tell(of fields: [String], refusedBy refused: Int, of files: Int, reasons: [String]) {
        NSLog("Updating DICOM files: %@ not written in %ld of %ld files: %@", fields.joined(separator: " "), refused, files,
              reasons.joined(separator: "; "))
        guard !shown.isDisjoint(with: fields), failures.add(files: refused, reasons: reasons) else { return }
        onMainRunLoop {
            while let notice = failures.next() {
                let message = String(format: NSLocalizedString("The comment or status was saved in the database, but it could not be written in %ld DICOM files. Whoever receives only these files will not see it.", comment: "After a comment or a status was changed in the study list or in a viewer; the reasons follow"), notice.files)
                HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Editing", comment: ""),
                                            message: ([message] + notice.reasons).joined(separator: "\n\n"),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
        }
    }
}
