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
@testable import IsiXDatabase

/// The studies given to an account of the web portal, once their identity changed.
@Suite struct StudyIdentityChangeTests {
    private func identity(_ study: String, _ patient: String) -> StudyIdentity { StudyIdentity(studyUID: study, patientUID: patient)! }

    private func change(_ from: (String, String), _ to: (String, String)) -> StudyIdentityChange {
        StudyIdentityChange(from: identity(from.0, from.1), to: identity(to.0, to.1))!
    }

    private func following(_ changes: [StudyIdentityChange], _ links: [StudyIdentity?], index: [StudyIdentity] = []) -> [WebPortalStudyLink.Following] {
        WebPortalStudyLink.following(changes, links: links) { link, exactly in
            index.contains { exactly ? link.isSame(as: $0) : link.finds($0) }
        }
    }

    @Test func aLinkTakesTheNewPatientOfItsStudy() {
        let corrected = change(("1.1", "SILVA JOAO-1-19700101"), ("1.1", "SILVA JOAO CARLOS-1-19700101"))
        let links = [identity("1.1", "SILVA JOAO-1-19700101"), identity("1.1", "silva joão-1-19700101"), identity("1.2", "SILVA JOAO-1-19700101")]
        #expect(following([corrected], [links[0], links[2]]) == [.becomes(corrected.current), .stays])
        #expect(following([corrected], [links[1]]) == [.becomes(corrected.current)])
        // By the beginning, as the portal reads one made with fewer fields.
        #expect(following([corrected], [identity("1.1", "SILVA JOAO-1-")]) == [.becomes(corrected.current)])
    }

    @Test func theLinkOfAnotherPatientStays() {
        let corrected = change(("1.1", "SILVA JOAO-1-"), ("1.1", "LIMA ANA-2-"))
        let other = identity("1.1", "SOUZA RUI-4-")
        #expect(following([corrected], [other, nil]) == [.stays, .stays])
        // Nor does it follow while a study has the identity it names, a copy in another database for instance.
        let link = identity("1.1", "SILVA JOAO-1-")
        #expect(following([corrected], [link], index: [link]) == [.stays])
        // One that only begins like it does not hold an exact link, but holds one that names no study exactly.
        let longer = identity("1.1", "SILVA JOAO-1-19700101")
        #expect(following([corrected], [link], index: [longer]) == [.becomes(corrected.current)])
        #expect(following([corrected], [identity("1.1", "SILVA JOAO")], index: [longer]) == [.stays])
    }

    @Test func aMergedStudyLeavesOneLink() {
        let kept = ("2.1", "SILVA JOAO-1-")
        let merges = [change(("1.1", "LIMA ANA-2-"), kept), change(("1.2", "SILVA JOAO-1-"), kept)]
        let absorbed = [identity("1.1", "LIMA ANA-2-"), identity("1.2", "SILVA JOAO-1-")]
        #expect(following(merges, [absorbed[0]]) == [.becomes(identity(kept.0, kept.1))])
        #expect(following(merges, absorbed) == [.becomes(identity(kept.0, kept.1)), .goes])
        #expect(following(merges, [absorbed[0], identity("2.1", "silva joao-1-"), absorbed[1]]) == [.goes, .stays, .goes])
    }

    @Test func otherFieldsInTheIdentifierKeepEveryLink() {
        let studies = [("1.1", "SILVA JOAO-1-19700101", "-1-"), ("1.1", "SOUZA RUI-4-", "-4-"), ("1.3", "LIMA ANA-2-19800202", "-2-")]
        let links = studies.map { identity($0.0, $0.1) }
        let changes = studies.map { change(($0.0, $0.1), ($0.0, $0.2)) }
        #expect(following(changes, links) == studies.map { .becomes(identity($0.0, $0.2)) })
        // And back.
        #expect(following(studies.map { change(($0.0, $0.2), ($0.0, $0.1)) }, studies.map { identity($0.0, $0.2) }) == links.map { .becomes($0) })
    }

    @Test func aStudyWithoutAnIdentityIsNotFollowed() {
        #expect(StudyIdentity(studyUID: "1.1", patientUID: "") == nil && StudyIdentity(studyUID: nil, patientUID: "A") == nil)
        #expect(StudyIdentityChange(from: identity("1.1", "A"), to: nil) == nil)
        #expect(StudyIdentityChange(from: identity("1.1", "A"), to: identity("1.1", "A")) == nil)
    }
}
