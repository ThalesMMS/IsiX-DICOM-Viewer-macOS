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

/// The filter of a smart album, as a study a DICOM node found can meet it.
///
/// The nodes are asked only for the date and the modality the PACS On-Demand
/// settings give an album, so what they answer has to pass the album's own
/// filter before the album lists, counts or retrieves it. A study of a node
/// answers what a query answer carries (patient, description, modality,
/// institution, dates…), not what only the database keeps: the date a study
/// was added, opened or locked, its comments, notes and albums.
///
/// So the filter is rewritten for those studies. `dateAdded` asks for the
/// study's date, the nearest a study of a node has to "a new exam". Any other
/// condition on a key the node does not answer is left out: it counts as met,
/// and under an odd number of NOTs as not met, so that it never decides
/// whether the study is shown. A filter written with the `$WEEK` form of the
/// dates compares a date with seconds since the reference date, which the
/// database's store accepts and an object in memory does not: those seconds
/// become the date they stand for.
public enum DistantStudyAlbumFilter {
    /// The keys of a study a node's answer carries.
    public static let answeredKeys: Set<String> = [
        "accessionNumber", "date", "dateOfBirth", "institutionName", "modality", "name", "numberOfImages",
        "noFiles", "rawNoFiles", "patientID", "patientUID", "performingPhysician", "referringPhysician",
        "stateText", "studyInstanceUID", "studyName", "yearOld", "yearOldAcquisition",
    ]

    /// Keys of the database asked, of a node's study, under another name.
    public static let renamedKeys: [String: String] = ["dateAdded": "date"]

    /// The keys whose values are dates.
    public static let dateKeys: Set<String> = ["date", "dateOfBirth"]

    /// The album's filter as a study of a node meets it.
    public static func predicate(forAlbumFilter filter: NSPredicate) -> NSPredicate {
        rewritten(filter, negated: false)
    }

    private static func rewritten(_ predicate: NSPredicate, negated: Bool) -> NSPredicate {
        if let compound = predicate as? NSCompoundPredicate {
            let inner = compound.compoundPredicateType == .not ? !negated : negated
            let parts = (compound.subpredicates as? [NSPredicate] ?? []).map { rewritten($0, negated: inner) }
            return NSCompoundPredicate(type: compound.compoundPredicateType, subpredicates: parts)
        }
        guard let comparison = predicate as? NSComparisonPredicate else { return predicate }
        guard var left = expression(comparison.leftExpression), var right = expression(comparison.rightExpression) else {
            // A condition the study cannot answer neither keeps nor drops it.
            return NSPredicate(value: !negated)
        }
        if isDateKeyPath(left) { right = dates(in: right) }
        if isDateKeyPath(right) { left = dates(in: left) }
        if left === comparison.leftExpression && right === comparison.rightExpression { return comparison }
        if comparison.predicateOperatorType == .customSelector, let selector = comparison.customSelector {
            return NSComparisonPredicate(leftExpression: left, rightExpression: right, customSelector: selector)
        }
        return NSComparisonPredicate(leftExpression: left, rightExpression: right, modifier: comparison.comparisonPredicateModifier,
                                     type: comparison.predicateOperatorType, options: comparison.options)
    }

    /// The expression with its keys renamed; nil when it asks for a key a
    /// node's study does not answer, or for the study itself.
    private static func expression(_ expression: NSExpression) -> NSExpression? {
        switch expression.expressionType {
        case .constantValue, .variable:
            return expression
        case .keyPath:
            let path = expression.keyPath
            var components = path.components(separatedBy: ".")
            guard let first = components.first else { return nil }
            if let renamed = renamedKeys[first] {
                components[0] = renamed
                return NSExpression(forKeyPath: components.joined(separator: "."))
            }
            return answeredKeys.contains(first) ? expression : nil
        case .aggregate:
            guard let members = expression.collection as? [NSExpression] else { return expression }
            var changed = false
            var rewrittenMembers: [NSExpression] = []
            for member in members {
                guard let rewritten = self.expression(member) else { return nil }
                changed = changed || rewritten !== member
                rewrittenMembers.append(rewritten)
            }
            return changed ? NSExpression(forAggregate: rewrittenMembers) : expression
        case .function:
            // Kept as they are when they ask only for keys the study answers.
            let parts = [expression.operand] + (expression.arguments ?? [])
            for part in parts {
                guard let rewritten = self.expression(part), rewritten === part else { return nil }
            }
            return expression
        default:
            // The study itself, a subquery of its series, a block…: nothing a node's study answers.
            return nil
        }
    }

    private static func isDateKeyPath(_ expression: NSExpression) -> Bool {
        expression.expressionType == .keyPath && dateKeys.contains(expression.keyPath)
    }

    /// Seconds since the reference date written as the date they stand for.
    private static func dates(in expression: NSExpression) -> NSExpression {
        switch expression.expressionType {
        case .constantValue:
            guard let seconds = expression.constantValue as? NSNumber, !(expression.constantValue is NSDate) else { return expression }
            return NSExpression(forConstantValue: Date(timeIntervalSinceReferenceDate: seconds.doubleValue))
        case .aggregate:
            guard let members = expression.collection as? [NSExpression] else { return expression }
            let converted = members.map(dates(in:))
            return zip(converted, members).allSatisfy({ $0 === $1 }) ? expression : NSExpression(forAggregate: converted)
        default:
            return expression
        }
    }
}
