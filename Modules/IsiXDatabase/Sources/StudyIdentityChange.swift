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

/// What the index files a study by, and what a study given to an account of
/// the web portal is found by.
public struct StudyIdentity: Hashable, Sendable {
    public let studyUID: String
    public let patientUID: String

    /// Nil without one of the two: such a study is not told from another.
    public init?(studyUID: String?, patientUID: String?) {
        guard let studyUID, !studyUID.isEmpty, let patientUID, !patientUID.isEmpty else { return nil }
        self.studyUID = studyUID
        self.patientUID = patientUID
    }

    /// Whether the portal finds `study` by this identity: the same study, of a
    /// patient whose identifier begins with this one, without case and accents.
    /// Identifiers made with fewer fields are the beginning of the longer ones.
    func finds(_ study: StudyIdentity) -> Bool {
        studyUID == study.studyUID
            && study.patientUID.range(of: patientUID, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
    }

    /// Whether both name the study alike, by the same comparison.
    func isSame(as study: StudyIdentity) -> Bool {
        studyUID == study.studyUID
            && patientUID.compare(study.patientUID, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}

/// A study that took another identity in an index: another patient, the
/// identifier of its patient made of other fields, or, for a study merged into
/// another, the identity of that one.
public struct StudyIdentityChange: Equatable, Sendable {
    public let former: StudyIdentity
    public let current: StudyIdentity

    /// Nil when nothing changes, or one of them is not known.
    public init?(from former: StudyIdentity?, to current: StudyIdentity?) {
        guard let former, let current, former != current else { return nil }
        self.former = former
        self.current = current
    }
}

extension WebPortalStudyLink {
    /// What becomes of a study given to an account.
    public enum Following: Equatable, Sendable {
        case stays
        /// It is given by this identity from now on.
        case becomes(StudyIdentity)
        /// The account has the study by another link.
        case goes
    }

    /// What becomes of `links`, the studies given to one account, once the
    /// `changes` are in the index. A link follows the study it found, by the
    /// Study Instance UID and the former patient together: two patients may
    /// have a study of the same UID, and the link of the other one stays.
    ///
    /// `isTaken` tells whether a study in an index of the portal still has the
    /// identity of a link, or, when the second argument is false, is only found
    /// by it: that link was given for that study too, and stays.
    public static func following(_ changes: [StudyIdentityChange], links: [StudyIdentity?],
                                 isTaken: (StudyIdentity, _ exactly: Bool) -> Bool) -> [Following] {
        let changes = Dictionary(grouping: changes, by: \.former.studyUID)
        var identities = links
        var outcomes = links.map { _ in Following.stays }
        for (index, link) in links.enumerated() {
            guard let link, let found = changes[link.studyUID] else { continue }
            let exact = found.first { link.isSame(as: $0.former) }
            guard let change = exact ?? found.first(where: { link.finds($0.former) }),
                  !link.isSame(as: change.current), !isTaken(link, exact != nil) else { continue }
            identities[index] = nil
            if identities.contains(where: { $0?.finds(change.current) == true }) {
                outcomes[index] = .goes
            } else {
                identities[index] = change.current
                outcomes[index] = .becomes(change.current)
            }
        }
        return outcomes
    }
}
