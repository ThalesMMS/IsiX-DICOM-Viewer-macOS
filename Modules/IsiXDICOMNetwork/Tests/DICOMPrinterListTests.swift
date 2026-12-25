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
@testable import IsiXDICOMNetwork

@Suite struct DICOMPrinterListTests {
    private func printer(_ name: String, host: String = "10.0.0.9", port: Any = "4080", film: String = "0", isDefault: Bool = false) -> [String: Any] {
        var printer: [String: Any] = ["printerName": name, "aeTitle": name, "host": host, "port": port, "filmSizeTag": film]
        if isDefault { printer["defaultPrinter"] = "1" }
        return printer
    }

    private func names(_ printers: [[String: Any]]) -> [String] {
        printers.compactMap { $0["printerName"] as? String }
    }

    private func defaults(_ printers: [[String: Any]]) -> [String] {
        names(printers.filter { $0["defaultPrinter"] != nil })
    }

    @Test func replacingKeepsThePrintersOfOneServer() {
        let list = DICOMPrinterList.merging([printer("LASER"), printer("COLOUR", isDefault: true)],
                                            into: [printer("OLD", isDefault: true)], replacing: true)
        #expect(names(list) == ["LASER", "COLOUR"])
        #expect(defaults(list) == ["COLOUR"])
    }

    @Test func addingKeepsTheConfiguredPrintersAndTheDefault() {
        let current = [printer("LASER", isDefault: true), printer("OTHER", host: "10.0.0.7")]
        let list = DICOMPrinterList.merging([printer("COLOUR", isDefault: true)], into: current, replacing: false)
        #expect(names(list) == ["LASER", "OTHER", "COLOUR"])
        #expect(defaults(list) == ["LASER"])
    }

    @Test func addingTheSavedListChangesNothing() {
        // Two entries of one printer, with other films, as they were configured.
        let current = [printer("LASER", film: "1"), printer("LASER", film: "2", isDefault: true), printer("COLOUR")]
        let list = DICOMPrinterList.merging(current, into: current, replacing: false)
        #expect(list as NSArray == current as NSArray)
    }

    @Test func aConfiguredPrinterKeepsItsSettings() {
        let list = DICOMPrinterList.merging([printer("LASER", port: 4080, film: "7")], into: [printer("LASER", film: "2", isDefault: true)],
                                            replacing: false)
        #expect(list as NSArray == [printer("LASER", film: "2", isDefault: true)] as NSArray)
    }

    @Test func thereIsAlwaysOneDefault() {
        #expect(defaults(DICOMPrinterList.merging([printer("A"), printer("B")], into: [], replacing: true)) == ["A"])
        #expect(defaults(DICOMPrinterList.merging([printer("B", isDefault: true)], into: [printer("A")], replacing: false)) == ["B"])
        #expect(defaults(DICOMPrinterList.merging([printer("A"), printer("B", isDefault: true), printer("C", isDefault: true)], into: [],
                                                  replacing: true)) == ["B"])
        #expect(DICOMPrinterList.merging([], into: [printer("A")], replacing: true).isEmpty)
    }
}
