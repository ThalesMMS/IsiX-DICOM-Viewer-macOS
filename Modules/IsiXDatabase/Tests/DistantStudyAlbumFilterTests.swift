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

@Suite struct DistantStudyAlbumFilterTests {

    /// A study as a node answers it: only the keys of a query answer. Any
    /// other key it is asked for is noted, as the album filter must never
    /// reach one.
    final class FoundStudy: NSObject {
        @objc let modality: String?
        @objc let studyName: String?
        @objc let institutionName: String?
        @objc let date: NSDate?
        private(set) var undefinedKeys: [String] = []

        init(_ modality: String?, _ studyName: String?, at institution: String?, daysAgo: Double) {
            self.modality = modality
            self.studyName = studyName
            institutionName = institution
            date = NSDate(timeInterval: -daysAgo * 86_400, since: DistantStudyAlbumFilterTests.now)
        }

        override func value(forUndefinedKey key: String) -> Any? {
            undefinedKeys.append(key)
            return nil
        }
    }

    static let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
    private let variables = SmartAlbumDateVariables(now: DistantStudyAlbumFilterTests.now, timeZone: TimeZone(identifier: "America/Sao_Paulo")!)

    /// The album's filter as the database reads it, dates taken at `now`.
    private func album(_ format: String) -> NSPredicate {
        NSPredicate(format: variables.expandedFormat(format)).withSubstitutionVariables(variables.substitutionVariables)
    }

    private func kept(_ format: String, _ studies: [FoundStudy]) -> [FoundStudy] {
        let filter = DistantStudyAlbumFilter.predicate(forAlbumFilter: album(format))
        return studies.filter { filter.evaluate(with: $0) }
    }

    @Test func anAlbumOfOneInstitutionsAbdomenAndChestCTsKeepsOnlyThem() {
        let format = """
            modality CONTAINS "CT" AND dateAdded >= $NSDATE_WEEK AND institutionName CONTAINS[cd] "MEGA" \
            AND (studyName CONTAINS[cd] "ABD" OR studyName CONTAINS[cd] "TORAX" OR studyName CONTAINS[cd] "CTA ") \
            AND NOT (studyName CONTAINS[cd] "ANGIO" AND (studyName CONTAINS[cd] "CRANI" OR studyName CONTAINS[cd] "PESCOCO")) \
            AND NOT studyName CONTAINS[cd] "CORONARI"
            """
        let abdomen = FoundStudy("CT", "TC Abdome total", at: "Mega Imagem", daysAgo: 1)
        let chest = FoundStudy("CT\\SR", "TC TORAX", at: "MEGA", daysAgo: 6)
        let study = [
            abdomen, chest,
            FoundStudy("CT", "TC Abdome total", at: "Outra Clinica", daysAgo: 1),
            FoundStudy("MR", "RM Abdome", at: "Mega Imagem", daysAgo: 1),
            FoundStudy("CT", "ANGIO TC CRANIO", at: "Mega Imagem", daysAgo: 1),
            FoundStudy("CT", "ANGIOTC CORONARIAS", at: "Mega Imagem", daysAgo: 1),
            FoundStudy("CT", "TC Abdome total", at: "Mega Imagem", daysAgo: 10),
            FoundStudy("CT", nil, at: nil, daysAgo: 1),
        ]
        #expect(kept(format, study) == [abdomen, chest])
        #expect(study.allSatisfy { $0.undefinedKeys.isEmpty })
    }

    @Test func aConditionOnAKeyOnlyTheDatabaseHasDecidesNothing() {
        let ct = FoundStudy("CT", "TC Abdome", at: "Mega", daysAgo: 1)
        let mr = FoundStudy("MR", "RM Cranio", at: "Mega", daysAgo: 1)
        let both = [ct, mr]
        #expect(kept("(comment != '' AND comment != NIL)", both) == both)
        #expect(kept("modality == 'CT' AND lockedStudy == YES", both) == [ct])
        #expect(kept("modality == 'CT' AND NOT (lockedStudy == YES)", both) == [ct])
        #expect(kept("NOT (modality == 'MR' AND ANY albums.name == 'Ensino')", both) == both)
        #expect(kept("NOT NOT (modality == 'MR' AND dateOpened >= $NSDATE_TODAY)", both) == [mr])
        #expect(kept("modality == 'MR' AND SUBQUERY(series, $s, $s.modality == 'SR').@count > 0", both) == [mr])
        #expect(kept("modality == 'CT' AND lowercase(comment) == 'urgente'", both) == [ct])
        #expect(kept("modality == 'CT' AND patientSex == 'F'", both) == [ct])
        #expect(both.allSatisfy { $0.undefinedKeys.isEmpty })
    }

    @Test func theNumericFormOfTheDatesComparesAsDates() {
        let recent = FoundStudy("CT", "TC", at: "Mega", daysAgo: 1)
        let old = FoundStudy("CT", "TC", at: "Mega", daysAgo: 40)
        #expect(kept("date >= $WEEK", [recent, old]) == [recent])
        #expect(kept("dateAdded >= $MONTH", [recent, old]) == [recent])
        #expect(kept("date BETWEEN {$3MONTHS, $MONTH}", [recent, old]) == [old])
        #expect(kept("date >= $NSDATE_2DAYS", [recent, old]) == [recent])
    }

    @Test func whatTheStudyAnswersIsLeftAsItIs() {
        let filter = album("modality CONTAINS[cd] 'CT' AND lowercase(studyName) CONTAINS 'abd'")
        let rewritten = DistantStudyAlbumFilter.predicate(forAlbumFilter: filter)
        #expect(rewritten.predicateFormat == filter.predicateFormat)
        #expect(rewritten.evaluate(with: FoundStudy("CT", "TC ABDOME", at: nil, daysAgo: 0)))
        let everything = NSPredicate(value: true)
        #expect(DistantStudyAlbumFilter.predicate(forAlbumFilter: everything) === everything)
        #expect(!DistantStudyAlbumFilter.predicate(forAlbumFilter: NSPredicate(value: false)).evaluate(with: nil))
    }
}
