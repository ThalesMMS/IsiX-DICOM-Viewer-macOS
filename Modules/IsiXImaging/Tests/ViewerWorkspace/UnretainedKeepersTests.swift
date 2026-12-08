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
@testable import IsiXImaging

private final class Window {
    var forgot: [String] = []
}

private final class Viewer {}

/// The keepers of an object they do not retain, as the object asks for them
/// when it is released.
struct UnretainedKeepersTests {
    private typealias Keepers = UnretainedKeepers<Window, String>

    /// What the object's deinit does with the answer.
    private func tell(_ keepers: inout Keepers, released: ObjectIdentifier) -> Int {
        let told = keepers.keepers(ofReleased: released)
        for (window, field) in told { window.forgot.append(field) }
        return told.count
    }

    @Test func aReleasedObjectTellsThoseThatKeepItOnce() {
        var keepers = Keepers()
        let viewer = Viewer(), other = Viewer()
        let first = Window(), second = Window(), elsewhere = Window()
        keepers.note(first, keeps: ObjectIdentifier(viewer), forgetting: "viewer")
        keepers.note(second, keeps: ObjectIdentifier(viewer), forgetting: "fused")
        keepers.note(elsewhere, keeps: ObjectIdentifier(other), forgetting: "viewer")

        let told = keepers.keepers(ofReleased: ObjectIdentifier(viewer))
        #expect(told.count == 2)
        #expect(told.first?.keeper === first && told.first?.forgetting == "viewer")
        #expect(told.last?.keeper === second && told.last?.forgetting == "fused")
        // The identity is free for another object: nobody is told twice.
        #expect(keepers.keepers(ofReleased: ObjectIdentifier(viewer)).isEmpty)
        #expect(tell(&keepers, released: ObjectIdentifier(other)) == 1)
        #expect(elsewhere.forgot == ["viewer"])
        #expect(keepers.keptCount == 0)
    }

    @Test func aKeeperWithTwoFieldsOnOneObjectForgetsBoth() {
        var keepers = Keepers()
        let viewer = Viewer()
        let window = Window()
        keepers.note(window, keeps: ObjectIdentifier(viewer), forgetting: "viewer")
        keepers.note(window, keeps: ObjectIdentifier(viewer), forgetting: "fused")
        #expect(tell(&keepers, released: ObjectIdentifier(viewer)) == 2)
        #expect(window.forgot == ["viewer", "fused"])
    }

    @Test func aKeeperIsNotRetainedAndOneReleasedIsLeftOut() {
        var keepers = Keepers()
        let viewer = Viewer()
        let stays = Window()
        weak var gone: Window?
        do {
            let leaves = Window()
            gone = leaves
            keepers.note(leaves, keeps: ObjectIdentifier(viewer), forgetting: "viewer")
        }
        #expect(gone == nil)
        keepers.note(stays, keeps: ObjectIdentifier(viewer), forgetting: "viewer")
        let told = keepers.keepers(ofReleased: ObjectIdentifier(viewer))
        #expect(told.count == 1 && told.first?.keeper === stays)
    }

    @Test func anIdentityTakenByAnotherObjectStartsWithNoKeeper() {
        var keepers = Keepers()
        let window = Window()
        var identity: ObjectIdentifier
        do {
            let viewer = Viewer()
            identity = ObjectIdentifier(viewer)
            keepers.note(window, keeps: identity, forgetting: "viewer")
            #expect(tell(&keepers, released: identity) == 1)
        }
        // Whatever object has that identity next is released without anybody told.
        #expect(tell(&keepers, released: identity) == 0)
        identity = ObjectIdentifier(window)
        #expect(tell(&keepers, released: identity) == 0)
        #expect(window.forgot == ["viewer"])
    }
}
