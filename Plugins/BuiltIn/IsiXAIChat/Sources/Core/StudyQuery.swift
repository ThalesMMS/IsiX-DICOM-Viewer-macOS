//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation

// Turns the filters a model writes into Core Data predicates over the Horos `Study` entity.
// Nothing here talks to Horos: the entity description is the whole contract, which is what
// lets the tests run against an in-memory store.

enum FieldKind: String {
    case string, date, number, bool
}

struct QueryField {
    /// Name the model uses, e.g. `name` or `series.modality`.
    let name: String
    /// Core Data key path from `Study`.
    let keyPath: String
    let kind: FieldKind
    /// Relationship crossed when the key path goes through a to-many (`series`, `albums`).
    let toManyRelationship: String?
    let summary: String

    /// The attribute below the to-many relationship, for SUBQUERY.
    var toManyAttribute: String? {
        guard let relationship = toManyRelationship else { return nil }
        return String(keyPath.dropFirst(relationship.count + 1))
    }

    var isSortable: Bool { toManyRelationship == nil }
}

/// The model reads these in English (`englishDescription`), the transcript in the user's language.
enum QueryError: LocalizedError, Equatable {
    case unknownField(String, known: [String])
    case unsupportedOperator(String, field: String, kind: FieldKind)
    /// `expected` is a key of `Localizable.strings`, the English text.
    case invalidValue(String, field: String, expected: String)
    /// A range given with `count` values instead of two.
    case invalidValueCount(Int, field: String, expected: String)
    case invalidRelativeDate(String, field: String)
    case missingValue(field: String, op: String)

    var errorDescription: String? { text(L10n.format(_:arguments:), L10n.string) }
    var englishDescription: String { text(L10n.english(_:arguments:), { $0 }) }

    private func text(_ format: (String, [CVarArg]) -> String, _ string: (String) -> String) -> String {
        switch self {
        case .unknownField(let name, let known):
            return format("Unknown field '%@'. Valid fields: %@.", [name, known.joined(separator: ", ")])
        case .unsupportedOperator(let op, let field, let kind):
            let allowed = FilterOperator.allowed(for: kind).map(\.rawValue).joined(separator: ", ")
            return format("Operator '%@' cannot be used with %@ field '%@'. Valid operators for %@ fields: %@.",
                          [op, kind.rawValue, field, kind.rawValue, allowed])
        case .invalidValue(let value, let field, let expected):
            return format("Invalid value '%@' for field '%@': expected %@.", [value, field, string(expected)])
        case .invalidValueCount(let count, let field, let expected):
            return format("Invalid value '%ld values' for field '%@': expected %@.", [count, field, string(expected)])
        case .invalidRelativeDate(let value, let field):
            let relative = RelativeDate.allCases.map(\.rawValue).joined(separator: ", ")
            return format("Invalid value '%@' for field '%@': expected one of %@.", [value, field, relative])
        case .missingValue(let field, let op):
            return format("Filter on '%@' with operator '%@' needs a value.", [field, op])
        }
    }
}

enum FilterOperator: String, CaseIterable {
    case equals, not_equals, contains, contains_any, not_contains, begins_with, ends_with, like, words
    case `in`, not_in, gt, gte, lt, lte, between, is_empty, is_not_empty, since

    static func parse(_ text: String) -> FilterOperator? {
        let key = text.lowercased().trimmingCharacters(in: .whitespaces)
        if let value = FilterOperator(rawValue: key) { return value }
        switch key {
        case "=", "==", "eq", "is", "equal", "exact": return .equals
        case "!=", "<>", "ne", "neq", "not", "is_not", "not_equal": return .not_equals
        case "has", "includes", "contain": return .contains
        case "contains_one_of", "any_contains", "contains_any_of": return .contains_any
        case "does_not_contain", "excludes": return .not_contains
        case "starts_with", "startswith", "prefix": return .begins_with
        case "endswith", "suffix": return .ends_with
        case "all_words", "match_words", "name_words": return .words
        case "one_of", "any_of": return .in
        case "none_of": return .not_in
        case ">", "after", "greater_than": return .gt
        case ">=", "on_or_after", "at_least": return .gte
        case "<", "before", "less_than": return .lt
        case "<=", "on_or_before", "at_most": return .lte
        case "range", "from_to": return .between
        case "empty", "is_null", "missing": return .is_empty
        case "not_empty", "is_not_null", "exists", "present": return .is_not_empty
        case "within", "within_last", "last", "relative": return .since
        default: return nil
        }
    }

    static func allowed(for kind: FieldKind) -> [FilterOperator] {
        switch kind {
        case .string:
            return [.equals, .not_equals, .contains, .contains_any, .not_contains, .begins_with, .ends_with, .like, .words,
                    .in, .not_in, .gt, .gte, .lt, .lte, .is_empty, .is_not_empty]
        case .date:
            return [.equals, .not_equals, .gt, .gte, .lt, .lte, .between, .since, .is_empty, .is_not_empty]
        case .number:
            return [.equals, .not_equals, .in, .not_in, .gt, .gte, .lt, .lte, .between, .is_empty, .is_not_empty]
        case .bool:
            return [.equals, .not_equals, .is_empty, .is_not_empty]
        }
    }
}

struct StudyFilter {
    var field: String
    var op: String
    var value: JSONValue?
    var values: [JSONValue]?

    init(field: String, op: String, value: JSONValue? = nil, values: [JSONValue]? = nil) {
        self.field = field
        self.op = op
        self.value = value
        self.values = values
    }

    /// Reads `{field, op|operator, value, values}`; a list in `value` counts as `values`.
    init?(json: JSONValue) {
        guard let field = (json["field"] ?? json["column"] ?? json["name"])?.stringValue else { return nil }
        self.field = field
        self.op = (json["op"] ?? json["operator"] ?? json["operation"])?.stringValue ?? "equals"
        if let list = json["values"]?.arrayValue {
            values = list
        } else if let list = json["value"]?.arrayValue {
            values = list
        }
        if let single = json["value"], single.arrayValue == nil { value = single }
    }

    var displayText: String {
        let rendered: String
        if let values { rendered = values.compactMap(\.stringValue).joined(separator: " … ") }
        else { rendered = value?.stringValue ?? "" }
        return rendered.isEmpty ? "\(field) \(op)" : "\(field) \(op) \(rendered)"
    }
}

// MARK: - Relative dates shared with Horos smart albums

/// The substitution variables Horos resolves in smart-album predicates
/// (`+[DicomDatabase predicateForSmartAlbumFilter:]`), with the same arithmetic.
enum RelativeDate: String, CaseIterable {
    case last_hour, last_6_hours, last_12_hours, today, yesterday, last_2_days
    case last_week, last_month, last_2_months, last_3_months, last_year

    var variable: String {
        switch self {
        case .last_hour: return "NSDATE_LASTHOUR"
        case .last_6_hours: return "NSDATE_LAST6HOURS"
        case .last_12_hours: return "NSDATE_LAST12HOURS"
        case .today: return "NSDATE_TODAY"
        case .yesterday: return "NSDATE_YESTERDAY"
        case .last_2_days: return "NSDATE_2DAYS"
        case .last_week: return "NSDATE_WEEK"
        case .last_month: return "NSDATE_MONTH"
        case .last_2_months: return "NSDATE_2MONTHS"
        case .last_3_months: return "NSDATE_3MONTHS"
        case .last_year: return "NSDATE_YEAR"
        }
    }

    static func parse(_ text: String) -> RelativeDate? {
        let key = text.lowercased().replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
        if let value = RelativeDate(rawValue: key) { return value }
        switch key {
        case "hour", "1h", "last_1_hour": return .last_hour
        case "6h": return .last_6_hours
        case "12h": return .last_12_hours
        case "2_days", "2d", "last_48_hours": return .last_2_days
        case "week", "7d", "last_7_days", "1w": return .last_week
        case "month", "31d", "30d", "last_30_days", "1m": return .last_month
        case "2_months", "2m": return .last_2_months
        case "3_months", "3m", "last_90_days": return .last_3_months
        case "year", "1y", "365d", "last_365_days", "last_12_months": return .last_year
        default: return nil
        }
    }

    static func substitutionVariables(now: Date = Date(), calendar: Calendar = .current) -> [String: Any] {
        let start = calendar.startOfDay(for: now)
        let day: TimeInterval = 86_400
        return [
            "NSDATE_LASTHOUR": now.addingTimeInterval(-3_600),
            "NSDATE_LAST6HOURS": now.addingTimeInterval(-6 * 3_600),
            "NSDATE_LAST12HOURS": now.addingTimeInterval(-12 * 3_600),
            "NSDATE_TODAY": start,
            "NSDATE_YESTERDAY": start.addingTimeInterval(-day),
            "NSDATE_2DAYS": start.addingTimeInterval(-2 * day),
            "NSDATE_WEEK": start.addingTimeInterval(-7 * day),
            "NSDATE_MONTH": start.addingTimeInterval(-31 * day),
            "NSDATE_2MONTHS": start.addingTimeInterval(-62 * day),
            "NSDATE_3MONTHS": start.addingTimeInterval(-93 * day),
            "NSDATE_YEAR": start.addingTimeInterval(-365 * day),
        ]
    }
}

// MARK: - Field catalog

struct FieldCatalog {
    private(set) var fields: [QueryField] = []
    private var lookup: [String: QueryField] = [:]

    private static let studyDescriptions: [String: String] = [
        "name": "Patient name, DICOM format with ^ between components (e.g. 'SILVA^JOAO'). Prefer operator 'words' for names.",
        "patientID": "Patient ID (MRN).",
        "patientUID": "Internal patient key (name + ID + birth date).",
        "dateOfBirth": "Patient birth date.",
        "patientSex": "Patient sex: M, F or O.",
        "date": "Study date and time.",
        "dateAdded": "When the study was added to the database.",
        "dateOpened": "When the study was last opened.",
        "modality": "Modalities in the study (CT, MR, CR, DX, US, MG, PT, NM, XA, RF, SR, …). 'equals' matches any series of that modality.",
        "studyName": "Study description (e.g. 'TORAX ABD', 'Head CRANIO').",
        "accessionNumber": "Accession number.",
        "id": "DICOM Study ID.",
        "studyInstanceUID": "Study Instance UID.",
        "institutionName": "Institution name.",
        "referringPhysician": "Referring physician.",
        "performingPhysician": "Performing physician.",
        "comment": "Comment 1 (user-editable).",
        "comment2": "Comment 2.",
        "comment3": "Comment 3.",
        "comment4": "Comment 4.",
        "numberOfImages": "Number of images in the study.",
        "stateText": "Status code shown in the \(HostApp.name) status column (0 = none).",
        "lockedStudy": "Whether the study is locked.",
        "hasDICOM": "Whether the study has DICOM files.",
        "reportURL": "Path/URL of the attached report, empty when there is none.",
    ]

    private static let seriesDescriptions: [String: String] = [
        "modality": "Modality of at least one series.",
        "seriesDescription": "Description of at least one series (e.g. 'AX T2 FLAIR').",
        "name": "Name/protocol of at least one series.",
        "id": "Series number of at least one series.",
        "numberOfImages": "Image count of at least one series.",
        "date": "Date of at least one series.",
        "seriesInstanceUID": "Series Instance UID of at least one series.",
        "seriesSOPClassUID": "SOP Class UID of at least one series.",
        "comment": "Comment on at least one series.",
    ]

    private static let hiddenStudyAttributes: Set<String> = ["windowsState", "expanded", "dictateURL"]

    private static let aliases: [String: String] = [
        "patientname": "name", "patient": "name", "nome": "name", "nomepaciente": "name", "patientsname": "name",
        "studydescription": "studyName", "description": "studyName", "descricao": "studyName", "study": "studyName",
        "birthdate": "dateOfBirth", "dob": "dateOfBirth", "patientbirthdate": "dateOfBirth", "birthday": "dateOfBirth",
        "sex": "patientSex", "gender": "patientSex",
        "accession": "accessionNumber", "an": "accessionNumber",
        "studydate": "date", "examdate": "date", "data": "date",
        "institution": "institutionName", "hospital": "institutionName",
        "referring": "referringPhysician", "referringphysicianname": "referringPhysician",
        "performing": "performingPhysician", "comments": "comment", "comment1": "comment",
        "images": "numberOfImages", "imagecount": "numberOfImages",
        "studyid": "id", "mrn": "patientID", "pid": "patientID", "studyuid": "studyInstanceUID", "uid": "studyInstanceUID",
        "status": "stateText", "locked": "lockedStudy",
        "modalities": "modality", "modalidade": "modality",
        "seriesmodality": "series.modality", "seriesdescription": "series.seriesDescription",
        "seriesname": "series.name", "seriesnumber": "series.id", "protocol": "series.seriesDescription",
        "albums": "album", "albumname": "album",
    ]

    init(studyEntity: NSEntityDescription) {
        for (name, attribute) in studyEntity.attributesByName.sorted(by: { $0.key < $1.key }) {
            guard !Self.hiddenStudyAttributes.contains(name), !attribute.isTransient,
                  let kind = Self.kind(of: attribute) else { continue }
            add(QueryField(name: name, keyPath: name, kind: kind, toManyRelationship: nil,
                           summary: Self.studyDescriptions[name] ?? ""))
        }
        if let series = studyEntity.relationshipsByName["series"], series.isToMany,
           let seriesEntity = series.destinationEntity {
            for (name, summary) in Self.seriesDescriptions.sorted(by: { $0.key < $1.key }) {
                guard let attribute = seriesEntity.attributesByName[name], let kind = Self.kind(of: attribute) else { continue }
                add(QueryField(name: "series.\(name)", keyPath: "series.\(name)", kind: kind,
                               toManyRelationship: "series", summary: summary))
            }
        }
        if let albums = studyEntity.relationshipsByName["albums"], albums.isToMany {
            add(QueryField(name: "album", keyPath: "albums.name", kind: .string, toManyRelationship: "albums",
                           summary: "Name of an album the study belongs to (smart albums are evaluated too)."))
        }
    }

    private mutating func add(_ field: QueryField) {
        fields.append(field)
        lookup[Self.normalize(field.name)] = field
    }

    private static func kind(of attribute: NSAttributeDescription) -> FieldKind? {
        switch attribute.attributeType {
        case .stringAttributeType: return .string
        case .dateAttributeType: return .date
        case .booleanAttributeType: return .bool
        case .integer16AttributeType, .integer32AttributeType, .integer64AttributeType,
             .doubleAttributeType, .floatAttributeType, .decimalAttributeType: return .number
        default: return nil
        }
    }

    static func normalize(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { !"_- ".contains($0) }
    }

    func resolve(_ name: String) throws -> QueryField {
        let key = Self.normalize(name)
        if let field = lookup[key] { return field }
        if let alias = Self.aliases[key], let field = lookup[Self.normalize(alias)] { return field }
        throw QueryError.unknownField(name, known: fields.map(\.name))
    }

    /// Field list for the system prompt.
    var promptDescription: String {
        fields.map { field in
            let summary = field.summary.isEmpty ? "" : " — \(field.summary)"
            return "- \(field.name) (\(field.kind.rawValue))\(summary)"
        }.joined(separator: "\n")
    }
}

// MARK: - Predicate building

struct PredicateBuilder {
    let catalog: FieldCatalog
    var calendar: Calendar = .current
    /// Resolves an album name to the predicate of a smart album with that name, or nil for a regular album.
    var smartAlbumPredicate: ((String) -> NSPredicate?)?

    /// Builds the predicate. `match` is `all` (AND) or `any` (OR). Relative dates stay as
    /// `$NSDATE_*` variables so the same predicate can be saved as a smart album.
    func predicate(for filters: [StudyFilter], match: String = "all") throws -> NSPredicate {
        let parts = try filters.map { try predicate(for: $0) }
        if parts.isEmpty { return NSPredicate(value: true) }
        if parts.count == 1 { return parts[0] }
        let any = ["any", "or"].contains(match.lowercased())
        return any ? NSCompoundPredicate(orPredicateWithSubpredicates: parts)
                   : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }

    func predicate(for filter: StudyFilter) throws -> NSPredicate {
        let field = try catalog.resolve(filter.field)
        guard let op = FilterOperator.parse(filter.op) else {
            throw QueryError.unsupportedOperator(filter.op, field: field.name, kind: field.kind)
        }
        guard FilterOperator.allowed(for: field.kind).contains(op) else {
            throw QueryError.unsupportedOperator(op.rawValue, field: field.name, kind: field.kind)
        }
        if field.name == "album", let smart = smartAlbumPredicate {
            return try albumPredicate(field: field, op: op, filter: filter, smart: smart)
        }
        switch field.kind {
        case .string: return try stringPredicate(field: field, op: op, filter: filter)
        case .date: return try datePredicate(field: field, op: op, filter: filter)
        case .number: return try numberPredicate(field: field, op: op, filter: filter)
        case .bool: return try boolPredicate(field: field, op: op, filter: filter)
        }
    }

    // MARK: Generic helpers

    /// `%K <op> value`, or `ANY` across a to-many relationship.
    /// Inside a SUBQUERY the key path starts with the iterator variable (`$x.modality`), which
    /// `%K` would treat as a plain key, so it goes into the format literally.
    private func compare(_ field: QueryField, _ op: String, _ value: Any) -> NSPredicate {
        if field.keyPath.hasPrefix("$") {
            return NSPredicate(format: "\(field.keyPath) \(op) %@", argumentArray: [value])
        }
        let any = field.toManyRelationship == nil ? "" : "ANY "
        return NSPredicate(format: "\(any)%K \(op) %@", argumentArray: [field.keyPath, value])
    }

    /// Negation that does not drop rows whose value is missing, and that means
    /// "no series matches" across a to-many relationship.
    private func negate(_ field: QueryField, _ positive: (QueryField) -> NSPredicate) -> NSPredicate {
        if let relationship = field.toManyRelationship, let attribute = field.toManyAttribute {
            let inner = QueryField(name: attribute, keyPath: "$x.\(attribute)", kind: field.kind, toManyRelationship: nil, summary: "")
            return Self.subqueryCount(relationship, positive(inner), "==")
        }
        let isNil = NSPredicate(format: "%K == nil", field.keyPath)
        return NSCompoundPredicate(orPredicateWithSubpredicates: [isNil, NSCompoundPredicate(notPredicateWithSubpredicate: positive(field))])
    }

    /// `SUBQUERY(relationship, $x, condition).@count <op> 0` with `condition` kept as the object it
    /// is. Interpolating its `predicateFormat` into a new format string would parse the values in it
    /// a second time as format text. The `.@count` wrapper comes from the parser, which knows its
    /// shape; only if that shape is unknown does this fall back to the text.
    static func subqueryCount(_ relationship: String, _ condition: NSPredicate, _ op: String) -> NSPredicate {
        let template = NSPredicate(format: "SUBQUERY(\(relationship), $x, TRUEPREDICATE).@count \(op) 0")
        if let comparison = template as? NSComparisonPredicate,
           let count = replacingSubqueryPredicate(in: comparison.leftExpression, with: condition) {
            return NSComparisonPredicate(leftExpression: count, rightExpression: comparison.rightExpression,
                                         modifier: comparison.comparisonPredicateModifier,
                                         type: comparison.predicateOperatorType, options: comparison.options)
        }
        return NSPredicate(format: "SUBQUERY(\(relationship), $x, \(condition.predicateFormat)).@count \(op) 0")
    }

    /// The parser writes `SUBQUERY(…).@count` as a `valueForKeyPath:` function on the subquery.
    private static func replacingSubqueryPredicate(in expression: NSExpression, with condition: NSPredicate) -> NSExpression? {
        switch expression.expressionType {
        case .subquery:
            guard let collection = expression.collection as? NSExpression else { return nil }
            return NSExpression(forSubquery: collection, usingIteratorVariable: expression.variable, predicate: condition)
        case .function:
            guard let operand = replacingSubqueryPredicate(in: expression.operand, with: condition) else { return nil }
            // Rebuilt with init(forFunction:…), the count prints as FUNCTION(…, "valueForKeyPath:", @count),
            // which the parser reads back with @count as a key path: a smart album stored that way makes
            // the SQLite store raise. A key path expression over the subquery object prints `.@count`.
            if expression.function == "valueForKeyPath:", let path = expression.arguments?.first?.description,
               path.hasPrefix("@") {
                return NSExpression(format: "%@.\(path)", argumentArray: [operand])
            }
            return NSExpression(forFunction: operand, selectorName: expression.function, arguments: expression.arguments)
        default:
            return nil
        }
    }

    private func emptiness(_ field: QueryField, empty: Bool, isString: Bool) -> NSPredicate {
        if let relationship = field.toManyRelationship, let attribute = field.toManyAttribute {
            let present = isString ? "$x.\(attribute) != nil AND $x.\(attribute) != ''" : "$x.\(attribute) != nil"
            return Self.subqueryCount(relationship, NSPredicate(format: present), empty ? "==" : ">")
        }
        if isString {
            return empty ? NSPredicate(format: "%K == nil OR %K == ''", field.keyPath, field.keyPath)
                         : NSPredicate(format: "%K != nil AND %K != ''", field.keyPath, field.keyPath)
        }
        return NSPredicate(format: empty ? "%K == nil" : "%K != nil", field.keyPath)
    }

    private func requireValue(_ filter: StudyFilter, _ field: QueryField, _ op: FilterOperator) throws -> JSONValue {
        if let value = filter.value, !value.isNull { return value }
        if let first = filter.values?.first { return first }
        throw QueryError.missingValue(field: field.name, op: op.rawValue)
    }

    private func requireValues(_ filter: StudyFilter, _ field: QueryField, _ op: FilterOperator) throws -> [JSONValue] {
        if let values = filter.values, !values.isEmpty { return values }
        if let value = filter.value, let text = value.stringValue {
            // "CT, MR" written as one string.
            let parts = text.split(whereSeparator: { ",;|".contains($0) }).map { JSONValue.string($0.trimmingCharacters(in: .whitespaces)) }
            if !parts.isEmpty { return parts }
        }
        throw QueryError.missingValue(field: field.name, op: op.rawValue)
    }

    // MARK: Strings

    private func stringPredicate(field: QueryField, op: FilterOperator, filter: StudyFilter) throws -> NSPredicate {
        func text(_ value: JSONValue) throws -> String {
            guard let text = value.stringValue else {
                throw QueryError.invalidValue(value.serialized(), field: field.name, expected: "text")
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func equals(_ target: QueryField, _ value: String) -> NSPredicate {
            // A study's modality text can list several ("CT\SR"); a series of that modality counts.
            if field.name == "modality", target.toManyRelationship == nil, !target.keyPath.hasPrefix("$"),
               let seriesModality = try? catalog.resolve("series.modality") {
                return NSCompoundPredicate(orPredicateWithSubpredicates: [compare(target, "==[cd]", value), compare(seriesModality, "==[cd]", value)])
            }
            // Horos shows names with spaces where the database has ^ ("SILVA JOAO" / "SILVA^JOAO").
            if field.name == "name" {
                let dicom = value.split(whereSeparator: { $0.isWhitespace || $0 == "^" }).joined(separator: "^")
                if dicom != value {
                    return NSCompoundPredicate(orPredicateWithSubpredicates: [compare(target, "==[cd]", value), compare(target, "==[cd]", dicom)])
                }
            }
            return compare(target, "==[cd]", value)
        }
        /// What `equals` does not find, studies without a value included.
        func differs(_ value: String) -> NSPredicate {
            if field.name == "name" {
                return negate(field) { equals($0, value) }
            }
            if field.name == "modality", let series = try? catalog.resolve("series.modality") {
                return NSCompoundPredicate(andPredicateWithSubpredicates: [negate(field) { compare($0, "==[cd]", value) }, negate(series) { compare($0, "==[cd]", value) }])
            }
            return negate(field) { compare($0, "==[cd]", value) }
        }

        switch op {
        case .equals:
            return equals(field, try text(try requireValue(filter, field, op)))
        case .not_equals:
            return differs(try text(try requireValue(filter, field, op)))
        case .contains:
            return compare(field, "CONTAINS[cd]", try text(try requireValue(filter, field, op)))
        case .contains_any:
            let values = try requireValues(filter, field, op).map(text)
            return NSCompoundPredicate(orPredicateWithSubpredicates: values.map { compare(field, "CONTAINS[cd]", $0) })
        case .not_contains:
            let value = try text(try requireValue(filter, field, op))
            return negate(field) { compare($0, "CONTAINS[cd]", value) }
        case .begins_with:
            return compare(field, "BEGINSWITH[cd]", try text(try requireValue(filter, field, op)))
        case .ends_with:
            return compare(field, "ENDSWITH[cd]", try text(try requireValue(filter, field, op)))
        case .like:
            return compare(field, "LIKE[cd]", try text(try requireValue(filter, field, op)))
        case .words:
            let phrase = try text(try requireValue(filter, field, op))
            let words = phrase.split(whereSeparator: { $0.isWhitespace || "^,;.".contains($0) }).map(String.init)
            guard !words.isEmpty else { throw QueryError.missingValue(field: field.name, op: op.rawValue) }
            return NSCompoundPredicate(andPredicateWithSubpredicates: words.map { compare(field, "CONTAINS[cd]", $0) })
        case .in:
            let values = try requireValues(filter, field, op).map(text)
            return NSCompoundPredicate(orPredicateWithSubpredicates: values.map { equals(field, $0) })
        case .not_in:
            let values = try requireValues(filter, field, op).map(text)
            return NSCompoundPredicate(andPredicateWithSubpredicates: values.map(differs))
        case .gt: return compare(field, ">", try text(try requireValue(filter, field, op)))
        case .gte: return compare(field, ">=", try text(try requireValue(filter, field, op)))
        case .lt: return compare(field, "<", try text(try requireValue(filter, field, op)))
        case .lte: return compare(field, "<=", try text(try requireValue(filter, field, op)))
        case .is_empty: return emptiness(field, empty: true, isString: true)
        case .is_not_empty: return emptiness(field, empty: false, isString: true)
        case .between, .since:
            throw QueryError.unsupportedOperator(op.rawValue, field: field.name, kind: field.kind)
        }
    }

    // MARK: Albums

    private func albumPredicate(field: QueryField, op: FilterOperator, filter: StudyFilter,
                                smart: (String) -> NSPredicate?) throws -> NSPredicate {
        let names: [String]
        switch op {
        case .equals, .not_equals:
            names = [try requireValue(filter, field, op).stringValue ?? ""]
        case .in, .not_in:
            names = try requireValues(filter, field, op).compactMap(\.stringValue)
        default:
            return try stringPredicate(field: field, op: op, filter: filter)
        }
        let positives = names.map { name -> NSPredicate in
            smart(name) ?? compare(field, "==[cd]", name)
        }
        let positive = NSCompoundPredicate(orPredicateWithSubpredicates: positives)
        if op == .equals || op == .in { return positive }
        return NSCompoundPredicate(notPredicateWithSubpredicate: positive)
    }

    // MARK: Dates

    /// A written date and the span it names: a whole day for `2026-01-15`, a month for `2026-01`.
    struct DateSpan: Equatable {
        let start: Date
        let end: Date
    }

    func parseDate(_ text: String) -> DateSpan? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var calendar = self.calendar
        calendar.timeZone = self.calendar.timeZone
        func span(_ components: DateComponents, _ unit: Calendar.Component) -> DateSpan? {
            guard let start = calendar.date(from: components),
                  let end = calendar.date(byAdding: unit, value: 1, to: start) else { return nil }
            // The calendar rolls 2026-02-30 over to March 2; refuse it so the model corrects the date.
            let built = calendar.dateComponents([.year, .month, .day], from: start)
            guard built.year == components.year, built.month == components.month, built.day == components.day else { return nil }
            return DateSpan(start: start, end: end)
        }
        func ints(_ pattern: String) -> [Int]? {
            guard let regex = try? NSRegularExpression(pattern: "^" + pattern + "$"),
                  let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) else { return nil }
            return (1..<match.numberOfRanges).compactMap { index in
                Range(match.range(at: index), in: trimmed).flatMap { Int(trimmed[$0]) }
            }
        }
        if let v = ints(#"(\d{4})-(\d{1,2})-(\d{1,2})[T ](\d{1,2}):(\d{2}):(\d{2})(?:\.\d+)?Z?"#), v.count == 6 {
            return span(DateComponents(year: v[0], month: v[1], day: v[2], hour: v[3], minute: v[4], second: v[5]), .second)
        }
        if let v = ints(#"(\d{4})-(\d{1,2})-(\d{1,2})[T ](\d{1,2}):(\d{2})"#), v.count == 5 {
            return span(DateComponents(year: v[0], month: v[1], day: v[2], hour: v[3], minute: v[4]), .minute)
        }
        if let v = ints(#"(\d{4})-(\d{1,2})-(\d{1,2})"#) ?? ints(#"(\d{4})(\d{2})(\d{2})"#) ?? ints(#"(\d{4})/(\d{1,2})/(\d{1,2})"#), v.count == 3 {
            return span(DateComponents(year: v[0], month: v[1], day: v[2]), .day)
        }
        // Day first, as written in Brazil and Europe, unless only month first makes sense (01/27/2026).
        // When both readings are valid dates the caller must say which one it means.
        if let v = Self.dayMonthYear(trimmed) {
            if Self.isAmbiguousDayMonth(trimmed) { return nil }
            let (day, month) = v.second > 12 ? (v.second, v.first) : (v.first, v.second)
            return span(DateComponents(year: v.year, month: month, day: day), .day)
        }
        if let v = ints(#"(\d{4})-(\d{1,2})"#), v.count == 2 {
            return span(DateComponents(year: v[0], month: v[1], day: 1), .month)
        }
        if let v = ints(#"(\d{4})"#), v.count == 1 {
            return span(DateComponents(year: v[0], month: 1, day: 1), .year)
        }
        return nil
    }

    /// `31/01/2026` or `01.31.2026`: the two numbers before the year, in the order written.
    private static func dayMonthYear(_ text: String) -> (first: Int, second: Int, year: Int)? {
        guard let regex = try? NSRegularExpression(pattern: #"^(\d{1,2})[/.](\d{1,2})[/.](\d{4})$"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let numbers = (1...3).compactMap { Range(match.range(at: $0), in: text).flatMap { Int(text[$0]) } }
        return numbers.count == 3 ? (numbers[0], numbers[1], numbers[2]) : nil
    }

    /// `01/02/2026` is January 2 in the US and February 1 in Brazil.
    static func isAmbiguousDayMonth(_ text: String) -> Bool {
        guard let v = dayMonthYear(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return v.first != v.second && (1...12).contains(v.first) && (1...12).contains(v.second)
    }

    private func datePredicate(field: QueryField, op: FilterOperator, filter: StudyFilter) throws -> NSPredicate {
        let expected = "a date like 2026-01-31, 2026-01, 2026 or 2026-01-31T14:30"
        func span(_ value: JSONValue) throws -> DateSpan {
            guard let text = value.stringValue, let span = parseDate(text) else {
                let shown = value.stringValue ?? value.serialized()
                if Self.isAmbiguousDayMonth(shown) {
                    throw QueryError.invalidValue(shown, field: field.name,
                                                  expected: "an unambiguous date: it reads as day/month or month/day, so write it as YYYY-MM-DD")
                }
                throw QueryError.invalidValue(shown, field: field.name, expected: expected)
            }
            return span
        }
        func range(_ start: Date, _ end: Date) -> NSPredicate {
            if let relationship = field.toManyRelationship, let attribute = field.toManyAttribute {
                return NSPredicate(format: "SUBQUERY(\(relationship), $x, $x.\(attribute) >= %@ AND $x.\(attribute) < %@).@count > 0", start as NSDate, end as NSDate)
            }
            return NSPredicate(format: "%K >= %@ AND %K < %@", field.keyPath, start as NSDate, field.keyPath, end as NSDate)
        }

        switch op {
        case .equals:
            let s = try span(try requireValue(filter, field, op))
            return range(s.start, s.end)
        case .not_equals:
            let s = try span(try requireValue(filter, field, op))
            return negate(field) { inner in
                NSCompoundPredicate(andPredicateWithSubpredicates: [compare(inner, ">=", s.start as NSDate), compare(inner, "<", s.end as NSDate)])
            }
        case .gt: return compare(field, ">=", try span(try requireValue(filter, field, op)).end as NSDate)
        case .gte: return compare(field, ">=", try span(try requireValue(filter, field, op)).start as NSDate)
        case .lt: return compare(field, "<", try span(try requireValue(filter, field, op)).start as NSDate)
        case .lte: return compare(field, "<", try span(try requireValue(filter, field, op)).end as NSDate)
        case .between:
            let values = try requireValues(filter, field, op)
            guard values.count == 2 else {
                throw QueryError.invalidValue(values.compactMap(\.stringValue).joined(separator: ", "), field: field.name, expected: "two dates [from, to], both inclusive")
            }
            let from = try span(values[0]), to = try span(values[1])
            return range(min(from.start, to.start), max(from.end, to.end))
        case .since:
            let value = try requireValue(filter, field, op)
            guard let text = value.stringValue, let relative = RelativeDate.parse(text) else {
                throw QueryError.invalidRelativeDate(value.stringValue ?? value.serialized(), field: field.name)
            }
            let variable = NSExpression(forVariable: relative.variable)
            let key = NSExpression(forKeyPath: field.keyPath)
            let comparison = NSComparisonPredicate(leftExpression: key, rightExpression: variable,
                                                   modifier: field.toManyRelationship == nil ? .direct : .any,
                                                   type: .greaterThanOrEqualTo, options: [])
            return comparison
        case .is_empty: return emptiness(field, empty: true, isString: false)
        case .is_not_empty: return emptiness(field, empty: false, isString: false)
        default:
            throw QueryError.unsupportedOperator(op.rawValue, field: field.name, kind: field.kind)
        }
    }

    // MARK: Numbers and booleans

    private func numberPredicate(field: QueryField, op: FilterOperator, filter: StudyFilter) throws -> NSPredicate {
        func number(_ value: JSONValue) throws -> NSNumber {
            if case .number(let number) = value { return NSNumber(value: number) }
            if let text = value.stringValue, let number = Double(text.replacingOccurrences(of: ",", with: ".")) { return NSNumber(value: number) }
            throw QueryError.invalidValue(value.stringValue ?? value.serialized(), field: field.name, expected: "a number")
        }
        switch op {
        case .equals: return compare(field, "==", try number(try requireValue(filter, field, op)))
        case .not_equals:
            let value = try number(try requireValue(filter, field, op))
            return negate(field) { compare($0, "==", value) }
        case .gt: return compare(field, ">", try number(try requireValue(filter, field, op)))
        case .gte: return compare(field, ">=", try number(try requireValue(filter, field, op)))
        case .lt: return compare(field, "<", try number(try requireValue(filter, field, op)))
        case .lte: return compare(field, "<=", try number(try requireValue(filter, field, op)))
        case .between:
            let values = try requireValues(filter, field, op).map(number)
            guard values.count == 2 else {
                throw QueryError.invalidValueCount(values.count, field: field.name, expected: "two numbers [min, max]")
            }
            return NSCompoundPredicate(andPredicateWithSubpredicates: [compare(field, ">=", values[0]), compare(field, "<=", values[1])])
        case .in:
            let values = try requireValues(filter, field, op).map(number)
            return NSCompoundPredicate(orPredicateWithSubpredicates: values.map { compare(field, "==", $0) })
        case .not_in:
            let values = try requireValues(filter, field, op).map(number)
            return NSCompoundPredicate(andPredicateWithSubpredicates: values.map { value in negate(field) { compare($0, "==", value) } })
        case .is_empty: return emptiness(field, empty: true, isString: false)
        case .is_not_empty: return emptiness(field, empty: false, isString: false)
        default:
            throw QueryError.unsupportedOperator(op.rawValue, field: field.name, kind: field.kind)
        }
    }

    private func boolPredicate(field: QueryField, op: FilterOperator, filter: StudyFilter) throws -> NSPredicate {
        switch op {
        case .equals, .not_equals:
            let value = try requireValue(filter, field, op)
            guard var flag = value.boolValue else {
                throw QueryError.invalidValue(value.stringValue ?? value.serialized(), field: field.name, expected: "true or false")
            }
            if op == .not_equals { flag.toggle() }
            // Horos leaves most flags unset rather than false.
            return flag ? compare(field, "==", NSNumber(value: true))
                        : NSPredicate(format: "%K == nil OR %K == NO", field.keyPath, field.keyPath)
        case .is_empty: return emptiness(field, empty: true, isString: false)
        case .is_not_empty: return emptiness(field, empty: false, isString: false)
        default:
            throw QueryError.unsupportedOperator(op.rawValue, field: field.name, kind: field.kind)
        }
    }
}
