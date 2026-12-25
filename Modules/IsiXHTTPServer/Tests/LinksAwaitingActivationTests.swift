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
import IsiXHTTPServer

@Suite struct LinksAwaitingActivationTests {
    /// The second link arrives while the question of the first is on screen:
    /// it is not asked about on its own, and the question is about both.
    @Test func oneQuestionForTheLinksThatArriveMeanwhile() {
        var waiting = LinksAwaitingActivation<String>()
        let asks = ["first", "second"].map { waiting.hold($0) }
        #expect(asks == [true, false])
        #expect(waiting.links == ["first", "second"])
    }

    @Test func acceptedLinksGoInTheOrderTheyCame() {
        var waiting = LinksAwaitingActivation<String>()
        for link in ["first", "second", "first"] { _ = waiting.hold(link) }
        let carriedOut = waiting.decide(accepted: true)
        #expect(carriedOut == ["first", "second", "first"])
        #expect(waiting.links.isEmpty)
    }

    /// Refused, none is carried out, and a later link asks again, for itself alone.
    @Test func refusedLinksAreDropped() {
        var waiting = LinksAwaitingActivation<String>()
        for link in ["first", "second"] { _ = waiting.hold(link) }
        let refused = waiting.decide(accepted: false)
        #expect(refused.isEmpty)
        let asksAgain = waiting.hold("third")
        let carriedOut = waiting.decide(accepted: true)
        #expect(asksAgain && carriedOut == ["third"])
    }
}
