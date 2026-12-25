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

/// The hanging protocol of a study, among those stored for each modality.
///
/// A study can have several modalities ("CT\PT"). Those of a hybrid scanner
/// go first, PT and then NM, since the CT or the MR of a PET-CT, a PET-MR or a
/// SPECT-CT is there for them; the others follow in alphabetical order. The
/// order in which the preference keeps the modalities has no part in it.
public struct HangingProtocolChoice: Sendable, Equatable {
    /// The key of the list the protocol is in.
    public let modality: String
    /// Its place in that list.
    public let index: Int
    /// Whether it was chosen for the description of the study; otherwise it is
    /// the first of the list, the default of the modality.
    public let matchesDescription: Bool

    /// The modalities of `study` that `keys` has, the first to be asked first.
    /// A key found only inside the text (CT in "RTSTRUCT") counts when no
    /// modality of the study is a key itself.
    public static func modalities(of study: String, among keys: some Sequence<String>) -> [String] {
        let own = Set(study.components(separatedBy: "\\").map { $0.trimmingCharacters(in: .whitespaces) })
        let equal = keys.filter(own.contains)
        let found = equal.isEmpty ? keys.filter { (study as NSString).range(of: $0).location != NSNotFound } : equal
        func place(_ modality: String) -> Int { ["PT", "NM"].firstIndex(of: modality) ?? 2 }
        return found.sorted { (place($0), $0) < (place($1), $1) }
    }

    /// The protocol of a study of `modalities` described by `description`,
    /// among `protocols`: the names of the protocols of each modality, nil for
    /// one without a name.
    ///
    /// A protocol whose name the description contains wins, whichever modality
    /// of the study it is stored for; without one, it is the default of the
    /// first modality. A study without a description takes the first protocol
    /// that has a name.
    public init?(modalities: String, description: String?, protocols: [String: [String?]]) {
        let candidates = Self.modalities(of: modalities, among: protocols.filter { !$0.value.isEmpty }.keys)
        for modality in candidates {
            let index = protocols[modality]?.firstIndex { name in
                guard let name else { return false }
                guard let description else { return true }
                return (description as NSString).range(of: name, options: [.caseInsensitive, .literal]).location != NSNotFound
            }
            if let index {
                self.init(modality: modality, index: index, matchesDescription: true)
                return
            }
        }
        guard let first = candidates.first else { return nil }
        self.init(modality: first, index: 0, matchesDescription: false)
    }

    private init(modality: String, index: Int, matchesDescription: Bool) {
        self.modality = modality
        self.index = index
        self.matchesDescription = matchesDescription
    }
}
