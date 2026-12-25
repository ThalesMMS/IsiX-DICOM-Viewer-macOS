//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Testing
import IsiXImaging

struct ImageValueInputTests {
    @Test func localizedScalarInputsAreCompleteAndFinite() {
        let br = Locale(identifier: "pt_BR")
        let us = Locale(identifier: "en_US")
        let ar = Locale(identifier: "ar_SA")
        #expect(ImageValueInput.decimal("−0,125", locale: br) == -0.125)
        #expect(ImageValueInput.decimal(" 0.0000002 ", locale: us) == 2e-7)
        #expect(ImageValueInput.decimal("٢٣٫٥", locale: ar) == 23.5)
        #expect(ImageValueInput.decimal("200.5", locale: br) == nil)
        #expect(ImageValueInput.decimal("200,5", locale: us) == nil)
        #expect(ImageValueInput.interval("3,5", locale: us) == 3.5)
        #expect(ImageValueInput.interval("3.5", locale: br) == 3.5)
        #expect(ImageValueInput.interval("٣٫٥", locale: ar) == 3.5)
        for invalid in ["", "100foo", "5e", "1e-600", "1e600", "NaN", "∞", "4,2.3", "1.2.3", "2 3"] {
            #expect(ImageValueInput.interval(invalid, locale: us) == nil)
        }
    }
}
