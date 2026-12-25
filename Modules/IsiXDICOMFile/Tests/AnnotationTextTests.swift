//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXDICOMFile

/// What may be written into the text of a file, and what the user is told of
/// what was not. The writer itself is tests/test-dicom-tag-delete-private.py.
@Suite struct AnnotationTextTests {
    @Test func onlyASCIIGoesWhereThereIsNoEncoder() {
        for declared in ["\\ISO 2022 IR 87", "\\ISO 2022 IR 149", "ISO 2022 IR 6\\ISO 2022 IR 58", "iso-2022-ir-100", "ISO_IR 13"] {
            #expect(DICOMCharacterSet.writesOnlyASCII(declaring: declared), "\(declared)")
            #expect(DICOMCharacterSet.isASCII("CT CHEST^1", inTextDeclaring: declared), "\(declared)")
            #expect(!DICOMCharacterSet.isASCII("\u{732B}", inTextDeclaring: declared), "\(declared)")
            #expect(!DICOMCharacterSet.isASCII("a\u{1B}$Bb", inTextDeclaring: declared), "\(declared)")
        }
        for declared in ["", "ISO_IR 6", "ISO_IR 100", "ISO_IR 192", "GB18030", "GBK", "WINDOWS-1251"] {
            #expect(!DICOMCharacterSet.writesOnlyASCII(declaring: declared), "\(declared)")
        }
    }

    @Test func twoCodesOfASCIIAreOthersInJISX0201() {
        for text in ["a\\b", "a~b"] {
            #expect(!DICOMCharacterSet.isASCII(text, inTextDeclaring: "ISO_IR 13"))
            #expect(!DICOMCharacterSet.isASCII(text, inTextDeclaring: "ISO 2022 IR 13\\ISO 2022 IR 87"))
            #expect(DICOMCharacterSet.isASCII(text, inTextDeclaring: "\\ISO 2022 IR 13"))
        }
    }

    @Test func whatFailsBehindANoticeIsToldOnceAfterIt() {
        let failures = AnnotationWriteFailures()
        #expect(failures.next() == nil)
        #expect(failures.add(files: 300, reasons: ["charset", "charset"]))
        #expect(failures.next() == .init(files: 300, reasons: ["charset"]))
        // The first notice is on screen.
        #expect(!failures.add(files: 1, reasons: ["charset"]))
        #expect(!failures.add(files: 2, reasons: (1...9).map { "\($0)" } + ["charset"]))
        #expect(failures.next() == .init(files: 3, reasons: ["charset", "1", "2", "3", "4"]))
        #expect(failures.next() == nil)
        #expect(failures.add(files: 1, reasons: []))
    }

    @Test func aReasonDoesNotNameTheFile() {
        #expect(AnnotationWriteFailures.reasons(["Saved 0 edits", "DOE^JOHN.dcm: (0032,4000): not in IR 87", "other"],
                                                ofFileAt: "/scans/DOE^JOHN.dcm") == ["(0032,4000): not in IR 87", "other"])
        // As French and Chinese write the colon.
        #expect(AnnotationWriteFailures.reasons(["", "DOE^JOHN.dcm\u{A0}: illisible", "DOE^JOHN.dcm : illisible", "DOE^JOHN.dcm\u{FF1A}\u{65E0}"],
                                                ofFileAt: "/scans/DOE^JOHN.dcm") == ["illisible", "illisible", "\u{65E0}"])
        #expect(AnnotationWriteFailures.reasons([], ofFileAt: "/a") == [])
    }
}
