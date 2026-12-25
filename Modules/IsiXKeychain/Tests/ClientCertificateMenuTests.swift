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
import IsiXKeychain

/// The client certificate menu when certificates share a name, as a renewed
/// certificate and the one it replaces do.
struct ClientCertificateMenuTests {
    private let name = "Workstation 1"
    private let old = ClientCertificateMenu.Candidate(name: "Workstation 1", reference: Data([1]),
                                                      expiration: Date(timeIntervalSince1970: 1_790_000_000), serialNumber: Data([0x0A, 0x01]))
    private let new = ClientCertificateMenu.Candidate(name: "Workstation 1", reference: Data([2]),
                                                      expiration: Date(timeIntervalSince1970: 1_821_536_000), serialNumber: Data([0x0A, 0x02]))

    @Test(arguments: [false, true], [Data([1]), Data([2])])
    func bothCertificatesOfOneNameAreListedAndTheOneInUseIsSelected(newFirst: Bool, inUse: Data) throws {
        let (choices, selected) = ClientCertificateMenu.choices(newFirst ? [new, old] : [old, new], inUse: (name, inUse))
        #expect(choices.map(\.reference) == (newFirst ? [new, old] : [old, new]).map(\.reference))
        #expect(Set(choices.map(\.title)).count == 2)
        #expect(choices[try #require(selected)].reference == inUse)
        #expect(choices.allSatisfy { $0.name == name && $0.title.hasPrefix(name + " (") })
    }

    @Test func aRenewedCertificateIsOfferedBesideTheOneThatIsGone() {
        let (choices, selected) = ClientCertificateMenu.choices([new], inUse: (name, old.reference))
        #expect(choices.map(\.title) == [name, name + " (not in the Keychain)"])
        #expect(choices.map(\.reference) == [new.reference, old.reference])
        #expect(choices.map(\.name) == [name, name])
        #expect(selected == 1)
    }

    @Test func theSerialNumberTellsApartCertificatesThatExpireTheSameDay() {
        let twin = ClientCertificateMenu.Candidate(name: name, reference: Data([3]), expiration: old.expiration, serialNumber: Data([0x0A, 0x03]))
        let titles = ClientCertificateMenu.choices([old, twin, new], inUse: nil).choices.map(\.title)
        #expect(Set(titles).count == 3)
        #expect(titles[0].contains("0A01") && titles[1].contains("0A03") && !titles[2].contains("0A02"))
    }

    @Test func aNameOfItsOwnStaysAsItIsAndNoneInUseSelectsNone() {
        let other = ClientCertificateMenu.Candidate(name: "Laptop", reference: Data([4]), expiration: nil, serialNumber: Data())
        let made = ClientCertificateMenu.choices([other, new], inUse: nil)
        #expect(made.choices.map(\.title) == ["Laptop", name])
        #expect(made.selected == nil)
    }
}
