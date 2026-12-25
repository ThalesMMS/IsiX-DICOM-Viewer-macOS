//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXDICOMFile
import Testing

@Suite struct EditedValueFormatTests {
    private func accepts(_ vr: String, _ text: String) -> Bool? {
        EditedValueFormat(valueRepresentation: vr)?.accepts(text)
    }

    @Test(arguments: [("DS", "72,5"), ("IS", "1,0"), ("DA", "31/12/1985"),
                      ("DS", "0,625\\0,625"), ("DS", "0.625\\0,625"), ("DS", "1.234.5"), ("DS", "72.5 kg"), ("DS", "0.12345678901234567"), ("DS", "."), ("DS", " "),
                      ("IS", "1.0"), ("IS", "2147483648"), ("IS", "٣"),
                      ("DA", "31.12.1985"), ("DA", "1985-12-31"), ("DA", "31121985"), ("DA", "19850229"), ("DA", "19851301"), ("DA", "198512"),
                      ("TM", "10:15"), ("TM", "101530,5"), ("TM", "2460"), ("TM", "101530."), ("TM", "1"),
                      ("DT", "31/12/1985 10:15"), ("DT", "19850229"), ("DT", "19851231101530+1500"), ("DT", "19851"), ("DT", "19851210.5")])
    func aLocalOrImpossibleValueIsRefused(vr: String, text: String) {
        #expect(accepts(vr, text) == false)
    }

    @Test(arguments: [("DS", "72.5"), ("DS", "0.625\\0.625"), ("DS", "-1.5e-3"), ("DS", " 3 "), ("DS", ".5"), ("DS", "1\\\\2"),
                      ("IS", "-12"), ("IS", "+7\\8"),
                      ("DA", "19851231"), ("DA", "20000229"), ("DA", "19851231\\19860101"),
                      ("TM", "101530.123456"), ("TM", "10"), ("TM", "1015"), ("TM", "235960"),
                      ("DT", "1985"), ("DT", "198512"), ("DT", "19851231101530.5-0300"), ("DT", "19851231+0000"), ("DT", "1985123110")])
    func aValueOfTheFormatIsTaken(vr: String, text: String) {
        #expect(accepts(vr, text) == true)
    }

    @Test func anEmptyValueIsTaken() {
        #expect(EditedValueFormat.allCases.allSatisfy { $0.accepts("") })
    }

    @Test func otherTextHasNoFormat() {
        #expect(EditedValueFormat(valueRepresentation: "LO") == nil)
        #expect(EditedValueFormat(valueRepresentation: "UN") == nil)
        #expect(EditedValueFormat(valueRepresentation: nil) == nil)
    }

    @Test func aNumberWithACommaIsSuggestedWithAPoint() {
        #expect(EditedValueFormat.decimal.withPoints("72,5") == "72.5")
        #expect(EditedValueFormat.decimal.withPoints("0,625\\0.625") == "0.625\\0.625")
        #expect(EditedValueFormat.decimal.withPoints("1.234,5") == nil)
        #expect(EditedValueFormat.integer.withPoints("1,0") == nil)
        #expect(EditedValueFormat.date.withPoints("31/12/1985") == nil)
    }
}
