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

/// The local database as the tools need it. The legacy Horos build provides one backed by
/// `DicomDatabase`; the IsiX plugin and the tests provide a `MirrorStudyDatabase`, an in-memory copy.
protocol StudyDatabase: AnyObject {
    /// Whether `create_smart_album` is offered. IsiX's plugin API creates regular albums only.
    var supportsSmartAlbums: Bool { get }
    /// Brings the database up to date before a message is answered. Nothing to do for a live store.
    @MainActor func refresh() async throws
    /// Main-thread context of the local database.
    var context: NSManagedObjectContext { get }
    var studyEntity: NSEntityDescription { get }
    var albumEntity: NSEntityDescription { get }
    func lock()
    func unlock()
    func save() throws
    /// Predicate of a smart album, with its date variables resolved as Horos resolves them.
    func smartAlbumPredicate(_ predicateString: String) -> NSPredicate?
    /// Runs `body`, turning an Objective-C exception (a predicate Core Data rejects, a smart
    /// album it cannot evaluate) into a thrown error instead of a crash of the host app.
    func guarded<T>(_ what: String, _ body: () throws -> T) throws -> T
}

extension StudyDatabase {
    func guarded<T>(_ what: String, _ body: () throws -> T) throws -> T { try body() }
    var supportsSmartAlbums: Bool { true }
    @MainActor func refresh() async throws {}
}

/// Side effects in the host's database window. Optional: without it the tools still work.
@MainActor
protocol BrowserActions: AnyObject {
    /// Whether the database window can select an album or a study. IsiX's plugin API cannot: there
    /// the tools offer `open_in_viewer` instead of `show_in_browser`, and the window hides its buttons.
    var canSelectInBrowser: Bool { get }
    func albumsDidChange(select albumName: String?)
    func showAlbum(named name: String) -> Bool
    func revealStudy(_ study: NSManagedObject) -> Bool
    func openStudy(_ study: NSManagedObject) -> Bool
}

extension BrowserActions {
    var canSelectInBrowser: Bool { true }
}

struct StudyRow: Identifiable, Hashable {
    let id: NSManagedObjectID
    let studyInstanceUID: String
    let patientName: String
    let patientID: String
    let birthDate: Date?
    let sex: String
    let date: Date?
    let modality: String
    let studyDescription: String
    let accessionNumber: String
    let institution: String
    let referringPhysician: String
    let numberOfImages: Int
    let comment: String

    var displayName: String {
        patientName.replacingOccurrences(of: "^", with: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// What a tool call produced: JSON for the model, a line for the transcript and, for searches, rows for the table.
struct ToolOutcome {
    var json: JSONValue
    var summary: String
    var isError = false
    var rows: [StudyRow]? = nil
    var resultTitle: String? = nil
    var totalMatches: Int? = nil
    /// Album created or changed, for a "show" button in the transcript.
    var albumName: String? = nil

    /// The model reads the error in English, the transcript shows it in the user's language.
    static func failure(_ error: Error) -> ToolOutcome {
        ToolOutcome(json: ["error": .string(L10n.modelText(of: error))], summary: error.localizedDescription, isError: true)
    }
}

@MainActor
final class StudyToolbox {
    let database: StudyDatabase
    weak var browser: BrowserActions?
    let catalog: FieldCatalog
    var calendar: Calendar = .current

    static let defaultLimit = 50
    static let maximumLimit = 200
    /// Rows the results table receives from one search.
    static let tableLimit = 1_000

    /// Every match of each search, so an album can take all of them, not just the rows shown.
    private var resultSets: [String: [NSManagedObjectID]] = [:]
    private var resultOrder: [String] = []
    private var resultCounter = 0

    init(database: StudyDatabase, browser: BrowserActions? = nil) {
        self.database = database
        self.browser = browser
        self.catalog = FieldCatalog(studyEntity: database.studyEntity)
    }

    private var builder: PredicateBuilder {
        var builder = PredicateBuilder(catalog: catalog, calendar: calendar)
        builder.smartAlbumPredicate = { [weak self] name in self?.smartPredicate(forAlbumNamed: name) }
        return builder
    }

    // MARK: - Tool schemas

    var toolDefinitions: [JSONValue] {
        let filterSchema: JSONValue = [
            "type": "object",
            "properties": [
                "field": ["type": "string", "description": "Database field, e.g. name, patientID, date, modality, studyName, series.seriesDescription, album."],
                "op": ["type": "string", "enum": .array(FilterOperator.allCases.map { .string($0.rawValue) })],
                "value": ["description": .string("Value to compare with. Dates as YYYY-MM-DD, YYYY-MM or YYYY. For op=since: " + RelativeDate.allCases.map(\.rawValue).joined(separator: ", "))],
                "values": ["type": "array", "items": [:], "description": "For in/not_in (list) and between ([from, to], inclusive)."],
            ],
            "required": ["field", "op"],
        ]
        let filters: JSONValue = ["type": "array", "items": filterSchema, "description": "Conditions on study fields. Empty = all studies."]
        let match: JSONValue = ["type": "string", "enum": ["all", "any"], "description": "all = every filter must match (AND, default); any = at least one (OR)."]
        let studySelection: [String: JSONValue] = [
            "result_id": ["type": "string", "description": "result_id returned by search_studies: takes ALL studies of that search, not only the rows shown."],
            "study_uids": ["type": "array", "items": ["type": "string"], "description": "Study Instance UIDs, when only some studies should be used."],
            "exclude_uids": ["type": "array", "items": ["type": "string"], "description": "Study Instance UIDs to leave out of result_id."],
        ]

        func tool(_ name: String, _ description: String, _ properties: [String: JSONValue], _ required: [String] = []) -> JSONValue {
            ["type": "function",
             "function": ["name": .string(name), "description": .string(description),
                          "parameters": ["type": "object", "properties": .object(properties),
                                         "required": .array(required.map { .string($0) })]]]
        }

        var tools: [JSONValue] = [
            tool("search_studies",
                 "Find studies in the local \(HostApp.name) database (never queries PACS). Returns the total number of matches, a result_id and up to `limit` rows.",
                 ["filters": filters, "match": match,
                  "sort_by": ["type": "string", "description": "Field to sort by (default: date)."],
                  "descending": ["type": "boolean", "description": "Sort descending (default true)."],
                  "limit": ["type": "integer", "description": "Rows to return, 0-\(Self.maximumLimit) (default \(Self.defaultLimit)). Use 0 to only count."],
                  "offset": ["type": "integer", "description": "Rows to skip, for paging."]]),
            tool("distinct_values",
                 "List the distinct values of one field with how many studies have each, optionally within filters. Use it to discover how values are written (modalities, descriptions, institutions, physicians) or to summarise.",
                 ["field": ["type": "string"], "filters": filters, "match": match,
                  "granularity": ["type": "string", "enum": ["year", "month", "day"], "description": "For date fields (default month)."],
                  "limit": ["type": "integer", "description": "Maximum values to return (default 50)."]],
                 ["field"]),
            tool("list_albums", "List the albums of the local database with their type and number of studies.", [:]),
            tool("create_album",
                 "Create a regular album containing studies. Fails if an album with that name exists (then ask the user, or use add_studies_to_album).",
                 studySelection.merging(["name": ["type": "string", "description": "Album name."]]) { $1 },
                 ["name"]),
            tool("add_studies_to_album",
                 "Add studies to an existing regular (non-smart) album.",
                 studySelection.merging(["album": ["type": "string", "description": "Existing album name."]]) { $1 },
                 ["album"]),
        ]
        if database.supportsSmartAlbums {
            tools.append(tool("create_smart_album",
                 "Create a smart album: it stores the filters and always shows the studies matching them, including future ones. Relative dates (op=since) stay relative.",
                 ["name": ["type": "string"], "filters": filters, "match": match],
                 ["name", "filters"]))
        }
        if browser?.canSelectInBrowser ?? true {
            tools.append(tool("show_in_browser",
                 "Show something in the \(HostApp.name) database window: select an album, or reveal one study (optionally opening it in the viewer).",
                 ["album": ["type": "string", "description": "Album to select."],
                  "study_uid": ["type": "string", "description": "Study Instance UID to reveal."],
                  "open_viewer": ["type": "boolean", "description": "Also open the study in the 2D viewer."]]))
        } else if browser != nil {
            tools.append(tool("open_in_viewer",
                 "Open one study of the local database in the \(HostApp.name) 2D viewer: its image series, up to four, each in a viewer of its own.",
                 ["study_uid": ["type": "string", "description": "Study Instance UID to open."]],
                 ["study_uid"]))
        }
        return tools
    }

    // MARK: - Dispatch

    func execute(name: String, arguments: String) -> ToolOutcome {
        let args: JSONValue
        do {
            let text = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            args = text.isEmpty ? [:] : try JSONValue.parse(text)
        } catch {
            return .failure(ToolError(localized: "The arguments are not valid JSON: %@", String(arguments.prefix(200))))
        }
        do {
            return try database.guarded("run \(name)") { () throws -> ToolOutcome in
                switch name {
                case "search_studies": return try searchStudies(args)
                case "distinct_values": return try distinctValues(args)
                case "list_albums": return try listAlbums()
                case "create_album": return try createAlbum(args)
                case "add_studies_to_album": return try addToAlbum(args)
                case "create_smart_album" where database.supportsSmartAlbums: return try createSmartAlbum(args)
                case "show_in_browser" where browser?.canSelectInBrowser ?? true: return try showInBrowser(args)
                case "open_in_viewer" where browser != nil: return try openInViewer(args)
                default: return .failure(ToolError(localized: "Unknown tool '%@'.", name))
                }
            }
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Helpers

    private func filters(from args: JSONValue) throws -> [StudyFilter] {
        guard let value = args["filters"] else { return [] }
        let list: [JSONValue]
        switch value {
        case .array(let items): list = items
        case .object: list = [value]
        case .string(let text):
            // Some models send the list as a JSON string.
            guard let parsed = try? JSONValue.parse(text), let items = parsed.arrayValue ?? (parsed.objectValue.map { _ in [parsed] }) else {
                throw ToolError(localized: "`filters` must be a list of {field, op, value} objects.")
            }
            list = items
        case .null: list = []
        default: throw ToolError(localized: "`filters` must be a list of {field, op, value} objects.")
        }
        return try list.map { item in
            guard let filter = StudyFilter(json: item) else { throw ToolError(localized: "Each filter needs a `field`: %@", item.serialized()) }
            return filter
        }
    }

    private func fetchRequest(_ predicate: NSPredicate?) -> NSFetchRequest<NSManagedObject> {
        let request = NSFetchRequest<NSManagedObject>(entityName: database.studyEntity.name ?? "Study")
        request.predicate = predicate
        return request
    }

    /// The exception guard sits inside the lock: an Objective-C exception unwinding through
    /// this frame would skip the `defer` and leave the database locked for every other thread.
    private func withLock<T>(_ body: () throws -> T) throws -> T {
        database.lock()
        defer { database.unlock() }
        return try database.guarded("use the local database", body)
    }

    private func studyIDs(_ predicate: NSPredicate, limit: Int = 0) throws -> [NSManagedObjectID] {
        let request = NSFetchRequest<NSManagedObjectID>(entityName: database.studyEntity.name ?? "Study")
        request.predicate = predicate
        request.resultType = .managedObjectIDResultType
        request.fetchLimit = limit
        return try database.context.fetch(request)
    }

    /// Relative dates resolved for a search now.
    private func resolved(_ predicate: NSPredicate) -> NSPredicate {
        predicate.withSubstitutionVariables(RelativeDate.substitutionVariables(now: Date(), calendar: calendar))
    }

    private func storeResult(_ ids: [NSManagedObjectID]) -> String {
        resultCounter += 1
        let key = "R\(resultCounter)"
        resultSets[key] = ids
        resultOrder.append(key)
        while resultOrder.count > 30 { resultSets[resultOrder.removeFirst()] = nil }
        return key
    }

    private func albums() -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: database.albumEntity.name ?? "Album")
        let found = (try? database.context.fetch(request)) ?? []
        return found.sorted { (string($0, "name")).localizedCaseInsensitiveCompare(string($1, "name")) == .orderedAscending }
    }

    private func album(named name: String) -> NSManagedObject? {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = albums()
        return all.first { string($0, "name") == target }
            ?? all.first { string($0, "name").compare(target, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    private func isSmart(_ album: NSManagedObject) -> Bool {
        (album.value(forKey: "smartAlbum") as? NSNumber)?.boolValue ?? false
    }

    private func smartPredicate(forAlbumNamed name: String) -> NSPredicate? {
        guard let album = album(named: name), isSmart(album) else { return nil }
        return database.smartAlbumPredicate(string(album, "predicateString")) ?? NSPredicate(value: false)
    }

    private func string(_ object: NSManagedObject, _ key: String) -> String {
        (object.value(forKey: key) as? String) ?? ""
    }

    private lazy var dayFormatter: DateFormatter = formatter("yyyy-MM-dd")
    private lazy var minuteFormatter: DateFormatter = formatter("yyyy-MM-dd HH:mm")

    private func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    func row(for study: NSManagedObject) -> StudyRow {
        StudyRow(
            id: study.objectID,
            studyInstanceUID: string(study, "studyInstanceUID"),
            patientName: string(study, "name"),
            patientID: string(study, "patientID"),
            birthDate: study.value(forKey: "dateOfBirth") as? Date,
            sex: string(study, "patientSex"),
            date: study.value(forKey: "date") as? Date,
            modality: string(study, "modality"),
            studyDescription: string(study, "studyName"),
            accessionNumber: string(study, "accessionNumber"),
            institution: string(study, "institutionName"),
            referringPhysician: string(study, "referringPhysician"),
            numberOfImages: (study.value(forKey: "numberOfImages") as? NSNumber)?.intValue ?? 0,
            comment: string(study, "comment"))
    }

    private func json(for row: StudyRow) -> JSONValue {
        var object: [String: JSONValue] = [
            "uid": .string(row.studyInstanceUID),
            "patient_name": .string(row.patientName),
            "patient_id": .string(row.patientID),
            "study_date": row.date.map { .string(minuteFormatter.string(from: $0)) } ?? .null,
            "modality": .string(row.modality),
            "description": .string(row.studyDescription),
            "images": .number(Double(row.numberOfImages)),
        ]
        if let birth = row.birthDate { object["birth_date"] = .string(dayFormatter.string(from: birth)) }
        if !row.sex.isEmpty { object["sex"] = .string(row.sex) }
        if !row.accessionNumber.isEmpty { object["accession"] = .string(row.accessionNumber) }
        if !row.institution.isEmpty { object["institution"] = .string(row.institution) }
        if !row.referringPhysician.isEmpty { object["referring_physician"] = .string(row.referringPhysician) }
        if !row.comment.isEmpty { object["comment"] = .string(row.comment) }
        return .object(object)
    }

    /// Studies named by `result_id` and/or `study_uids`, minus `exclude_uids`.
    private func selectedStudies(_ args: JSONValue) throws -> [NSManagedObject] {
        var ids: [NSManagedObjectID] = []
        var seen = Set<NSManagedObjectID>()
        if let resultID = args["result_id"]?.stringValue, !resultID.isEmpty {
            guard let stored = resultSets[resultID.uppercased()] else {
                throw ToolError(localized: "Unknown result_id '%@'. Run search_studies again and use the result_id it returns.", resultID)
            }
            for id in stored where seen.insert(id).inserted { ids.append(id) }
        }
        let uids = (args["study_uids"]?.arrayValue ?? []).compactMap(\.stringValue)
        if !uids.isEmpty {
            let request = fetchRequest(NSPredicate(format: "studyInstanceUID IN %@", uids))
            let found = try database.context.fetch(request)
            let foundUIDs = Set(found.map { string($0, "studyInstanceUID") })
            let missing = uids.filter { !foundUIDs.contains($0) }
            if !missing.isEmpty {
                throw ToolError(localized: "No study with UID %@ in the local database.", missing.prefix(5).joined(separator: ", "))
            }
            for study in found where seen.insert(study.objectID).inserted { ids.append(study.objectID) }
        }
        if ids.isEmpty {
            throw ToolError(localized: "No studies selected: pass result_id from search_studies or study_uids.")
        }
        let excluded = Set((args["exclude_uids"]?.arrayValue ?? []).compactMap(\.stringValue))
        let studies = ids.compactMap { try? database.context.existingObject(with: $0) }
            .filter { !excluded.contains(string($0, "studyInstanceUID")) }
        if studies.isEmpty {
            throw ToolError(localized: "None of the selected studies is left: they were all excluded or are no longer in the database.")
        }
        return studies
    }

    // MARK: - Tools

    private func searchStudies(_ args: JSONValue) throws -> ToolOutcome {
        let filters = try filters(from: args)
        let match = args["match"]?.stringValue ?? "all"
        let predicate = resolved(try builder.predicate(for: filters, match: match))
        let limit = max(0, min(args["limit"]?.intValue ?? Self.defaultLimit, Self.maximumLimit))
        let offset = max(0, args["offset"]?.intValue ?? 0)
        let descending = args["descending"]?.boolValue ?? true
        var sortField = try catalog.resolve(args["sort_by"]?.stringValue ?? "date")
        if !sortField.isSortable { sortField = try catalog.resolve("date") }

        return try withLock {
            let sortDescriptors = [NSSortDescriptor(key: sortField.keyPath, ascending: !descending),
                                   NSSortDescriptor(key: "name", ascending: true)]
            let idRequest = NSFetchRequest<NSManagedObjectID>(entityName: database.studyEntity.name ?? "Study")
            idRequest.predicate = predicate
            idRequest.sortDescriptors = sortDescriptors
            idRequest.resultType = .managedObjectIDResultType
            let ids = try database.context.fetch(idRequest)
            let resultID = storeResult(ids)

            // Rows for the table: everything matched, up to a sane display limit. The rows for the
            // model come out of the same fetch whenever they fall inside it.
            let tableRequest = fetchRequest(predicate)
            tableRequest.sortDescriptors = sortDescriptors
            tableRequest.fetchLimit = Self.tableLimit
            let tableRows = try database.context.fetch(tableRequest).map(row(for:))
            var rows: [StudyRow] = []
            if limit > 0 {
                if offset + limit <= tableRows.count || tableRows.count == ids.count {
                    rows = Array(tableRows.dropFirst(offset).prefix(limit))
                } else {
                    let request = fetchRequest(predicate)
                    request.sortDescriptors = sortDescriptors
                    request.fetchOffset = offset
                    request.fetchLimit = limit
                    rows = try database.context.fetch(request).map(row(for:))
                }
            }
            // For the transcript and the results table only; the model has its own filters.
            let filterText = filters.isEmpty ? L10n.string("all studies")
                : filters.map(\.displayText).joined(separator: match == "any" ? L10n.string(" OR ") : "; ")
            var json: [String: JSONValue] = [
                "result_id": .string(resultID),
                "total_matches": .number(Double(ids.count)),
                "returned": .number(Double(rows.count)),
                "offset": .number(Double(offset)),
                "studies": .array(rows.map(json(for:))),
            ]
            if offset + rows.count < ids.count, limit > 0 {
                json["note"] = .string("More studies match than were returned. Use offset to page, or result_id to act on all \(ids.count).")
            }
            return ToolOutcome(json: .object(json),
                               summary: ids.count == 1 ? L10n.format("Searched %@ → 1 study", filterText)
                                   : L10n.format("Searched %@ → %ld studies", filterText, ids.count),
                               rows: tableRows, resultTitle: filterText, totalMatches: ids.count)
        }
    }

    private func distinctValues(_ args: JSONValue) throws -> ToolOutcome {
        guard let fieldName = args["field"]?.stringValue else { throw ToolError(localized: "`%@` is required.", "field") }
        let field = try catalog.resolve(fieldName)
        let filters = try filters(from: args)
        let predicate = resolved(try builder.predicate(for: filters, match: args["match"]?.stringValue ?? "all"))
        let limit = max(1, min(args["limit"]?.intValue ?? 50, 500))
        let granularity = args["granularity"]?.stringValue ?? "month"
        let format = granularity == "year" ? "yyyy" : granularity == "day" ? "yyyy-MM-dd" : "yyyy-MM"
        let bucket = formatter(format)
        let scanLimit = 50_000

        return try withLock {
            var counts: [String: Int] = [:]
            var scanned = 0
            var capped = false
            func key(_ value: Any?) -> String {
                let text: String
                switch value {
                case let date as Date: text = bucket.string(from: date)
                case let string as String: text = string.trimmingCharacters(in: .whitespaces)
                case let number as NSNumber: text = number.stringValue
                default: text = ""
                }
                return text.isEmpty ? "(empty)" : text
            }
            // From a store on disk only values and object IDs are fetched, never the studies or series
            // themselves: materialising those froze the Horos window on large databases.
            if let relationship = field.toManyRelationship, let attribute = field.toManyAttribute {
                guard let link = database.studyEntity.relationshipsByName[relationship],
                      let entity = link.destinationEntity?.name, let inverse = link.inverseRelationship else {
                    throw ToolError(localized: "Cannot list the values of %@: '%@' has no inverse relationship.", field.name, relationship)
                }
                // Each study counts once per value.
                var studiesByValue: [String: Set<NSManagedObjectID>] = [:]
                if inverse.isToMany {
                    // Albums: few rows, each asked for its matching studies.
                    scanned = try database.context.count(for: fetchRequest(predicate))
                    for related in try database.context.fetch(NSFetchRequest<NSManagedObject>(entityName: entity)) {
                        let member = NSPredicate(format: "ANY %K == %@", argumentArray: [relationship, related])
                        let studies = try studyIDs(NSCompoundPredicate(andPredicateWithSubpredicates: [predicate, member]))
                        if !studies.isEmpty { studiesByValue[key(related.value(forKey: attribute)), default: []].formUnion(studies) }
                    }
                } else if database.context.persistentStoreCoordinator?.persistentStores.allSatisfy({ $0.type == NSInMemoryStoreType }) ?? false {
                    // Series of a copy in memory, which has no index: a fetch by study would compare
                    // every series with every study. Each study already has its series at hand.
                    let request = fetchRequest(predicate)
                    request.fetchLimit = scanLimit
                    let studies = try database.context.fetch(request)
                    scanned = studies.count
                    capped = scanned >= scanLimit
                    for study in studies {
                        for case let related as NSManagedObject in (study.value(forKey: relationship) as? NSSet) ?? [] {
                            studiesByValue[key(related.value(forKey: attribute)), default: []].insert(study.objectID)
                        }
                    }
                } else {
                    // Series: their value and owning study, a slice of studies at a time.
                    let studies = try studyIDs(predicate, limit: scanLimit)
                    scanned = studies.count
                    capped = scanned >= scanLimit
                    for start in stride(from: 0, to: studies.count, by: 500) {
                        let request = NSFetchRequest<NSDictionary>(entityName: entity)
                        request.predicate = NSPredicate(format: "%K IN %@", argumentArray: [inverse.name, Array(studies[start..<min(start + 500, studies.count)])])
                        request.resultType = .dictionaryResultType
                        request.propertiesToFetch = [attribute, inverse.name]
                        for entry in try database.context.fetch(request) {
                            guard let study = entry[inverse.name] as? NSManagedObjectID else { continue }
                            studiesByValue[key(entry[attribute]), default: []].insert(study)
                        }
                    }
                }
                counts = studiesByValue.mapValues(\.count)
            } else {
                // The object ID keeps one row per study: a filter across series can make Core Data
                // select DISTINCT, which would merge studies that share the value.
                let objectID = NSExpressionDescription()
                objectID.name = "objectID"
                objectID.expression = NSExpression.expressionForEvaluatedObject()
                objectID.expressionResultType = .objectIDAttributeType
                let request = NSFetchRequest<NSDictionary>(entityName: database.studyEntity.name ?? "Study")
                request.predicate = predicate
                request.resultType = .dictionaryResultType
                request.propertiesToFetch = [field.keyPath, objectID]
                request.fetchLimit = scanLimit
                for entry in try database.context.fetch(request) {
                    scanned += 1
                    counts[key(entry[field.keyPath]), default: 0] += 1
                }
                capped = scanned >= scanLimit
            }
            let sorted = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            var json: [String: JSONValue] = [
                "field": .string(field.name),
                "studies_scanned": .number(Double(scanned)),
                "distinct_count": .number(Double(sorted.count)),
                "values": .array(sorted.prefix(limit).map { ["value": .string($0.key), "studies": .number(Double($0.value))] }),
            ]
            if field.kind == .date { json["granularity"] = .string(granularity) }
            if capped { json["note"] = .string("Only the first \(scanLimit) studies were scanned.") }
            return ToolOutcome(json: .object(json),
                               summary: sorted.count == 1 ? L10n.format("Listed 1 distinct value of %@", field.name)
                                   : L10n.format("Listed %ld distinct values of %@", sorted.count, field.name))
        }
    }

    private func listAlbums() throws -> ToolOutcome {
        try withLock {
            let list = albums().map { album -> JSONValue in
                let smart = isSmart(album)
                var object: [String: JSONValue] = ["name": .string(string(album, "name")), "smart": .bool(smart)]
                if smart {
                    let predicate = database.smartAlbumPredicate(string(album, "predicateString")) ?? NSPredicate(value: false)
                    object["studies"] = .number(Double((try? database.context.count(for: fetchRequest(predicate))) ?? 0))
                } else {
                    object["studies"] = .number(Double((album.value(forKey: "studies") as? NSSet)?.count ?? 0))
                }
                return .object(object)
            }
            return ToolOutcome(json: ["albums": .array(list)],
                               summary: list.count == 1 ? L10n.string("Listed 1 album") : L10n.format("Listed %ld albums", list.count))
        }
    }

    private func validatedAlbumName(_ args: JSONValue, key: String = "name") throws -> String {
        let name = (args[key]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ToolError(localized: "`%@` is required.", key) }
        guard name.count <= 128 else { throw ToolError(localized: "Album names are limited to 128 characters.") }
        return name
    }

    private func createAlbum(_ args: JSONValue) throws -> ToolOutcome {
        let name = try validatedAlbumName(args)
        return try withLock {
            if let existing = album(named: name) {
                let count = (existing.value(forKey: "studies") as? NSSet)?.count ?? 0
                let existingName = string(existing, "name")
                if isSmart(existing) {
                    throw ToolError(localized: "An album named '%@' already exists (smart album). Ask the user whether to add the studies to it (add_studies_to_album) or to choose another name.", existingName)
                }
                throw ToolError(localized: "An album named '%@' already exists (%ld studies). Ask the user whether to add the studies to it (add_studies_to_album) or to choose another name.", existingName, count)
            }
            let studies = try selectedStudies(args)
            let album = NSEntityDescription.insertNewObject(forEntityName: database.albumEntity.name ?? "Album", into: database.context)
            album.setValue(name, forKey: "name")
            album.mutableSetValue(forKey: "studies").addObjects(from: studies)
            do { try database.save() } catch {
                database.context.delete(album)
                throw Self.saveFailure(error)
            }
            browser?.albumsDidChange(select: nil)
            return ToolOutcome(json: ["created": true, "album": .string(name), "studies_added": .number(Double(studies.count))],
                               summary: studies.count == 1 ? L10n.format("Created album “%@” with 1 study", name)
                                   : L10n.format("Created album “%@” with %ld studies", name, studies.count),
                               albumName: name)
        }
    }

    private func addToAlbum(_ args: JSONValue) throws -> ToolOutcome {
        let name = try validatedAlbumName(args, key: "album")
        return try withLock {
            guard let album = album(named: name) else {
                throw ToolError(localized: "There is no album named '%@'. Existing albums: %@.", name,
                                albums().map { string($0, "name") }.joined(separator: ", "))
            }
            guard !isSmart(album) else {
                throw ToolError(localized: "'%@' is a smart album: its studies come from its filters and cannot be added by hand.", name)
            }
            let studies = try selectedStudies(args)
            let members = album.mutableSetValue(forKey: "studies")
            let newStudies = studies.filter { !members.contains($0) }
            members.addObjects(from: newStudies)
            do { try database.save() } catch {
                // Otherwise the unsaved additions stay in the context and go out with Horos's next save.
                for study in newStudies { members.remove(study) }
                throw Self.saveFailure(error)
            }
            let added = newStudies.count
            let albumName = string(album, "name")
            browser?.albumsDidChange(select: nil)
            return ToolOutcome(json: ["album": .string(albumName), "studies_added": .number(Double(added)),
                                      "already_in_album": .number(Double(studies.count - added)),
                                      "album_total": .number(Double(members.count))],
                               summary: added == 1 ? L10n.format("Added 1 study to “%@”", albumName)
                                   : L10n.format("Added %ld studies to “%@”", added, albumName),
                               albumName: albumName)
        }
    }

    private static func saveFailure(_ error: Error) -> ToolError {
        ToolError(english: L10n.english("Could not save the album: %@", L10n.modelText(of: error)),
                  localized: L10n.format("Could not save the album: %@", error.localizedDescription))
    }

    private func createSmartAlbum(_ args: JSONValue) throws -> ToolOutcome {
        let name = try validatedAlbumName(args)
        let filters = try filters(from: args)
        guard !filters.isEmpty else { throw ToolError(localized: "A smart album needs at least one filter.") }
        // Smart albums of smart albums would be stored as text that Horos cannot expand again.
        var plain = PredicateBuilder(catalog: catalog, calendar: calendar)
        plain.smartAlbumPredicate = nil
        let predicate = try plain.predicate(for: filters, match: args["match"]?.stringValue ?? "all")
        let format = predicate.predicateFormat
        guard database.smartAlbumPredicate(format) != nil else {
            throw ToolError(localized: "These filters cannot be stored as a smart album.")
        }
        return try withLock {
            if let existing = album(named: name) {
                throw ToolError(localized: "An album named '%@' already exists. Ask the user for another name.", string(existing, "name"))
            }
            let count = (try? database.context.count(for: fetchRequest(resolved(predicate)))) ?? 0
            let album = NSEntityDescription.insertNewObject(forEntityName: database.albumEntity.name ?? "Album", into: database.context)
            album.setValue(name, forKey: "name")
            album.setValue(NSNumber(value: true), forKey: "smartAlbum")
            album.setValue(format, forKey: "predicateString")
            do { try database.save() } catch {
                database.context.delete(album)
                throw Self.saveFailure(error)
            }
            browser?.albumsDidChange(select: nil)
            return ToolOutcome(json: ["created": true, "album": .string(name), "smart": true,
                                      "predicate": .string(format), "studies_matching_now": .number(Double(count))],
                               summary: count == 1 ? L10n.format("Created smart album “%@” (1 study now)", name)
                                   : L10n.format("Created smart album “%@” (%ld studies now)", name, count),
                               albumName: name)
        }
    }

    private func showInBrowser(_ args: JSONValue) throws -> ToolOutcome {
        guard let browser else { throw ToolError(localized: "The %@ database window is not available.", HostApp.name) }
        if let name = args["album"]?.stringValue, !name.isEmpty {
            guard let album = try withLock({ album(named: name) }) else { throw ToolError(localized: "There is no album named '%@'.", name) }
            let albumName = string(album, "name")
            guard browser.showAlbum(named: albumName) else {
                throw ToolError(localized: "%@ did not select the album '%@'.", HostApp.name, albumName)
            }
            return ToolOutcome(json: ["shown_album": .string(albumName)],
                               summary: L10n.format("Showed album “%@” in %@", albumName, HostApp.name))
        }
        if let uid = args["study_uid"]?.stringValue, !uid.isEmpty {
            let study = try withLock { try database.context.fetch(fetchRequest(NSPredicate(format: "studyInstanceUID == %@", uid))).first }
            guard let study else { throw ToolError(localized: "No study with UID %@ in the local database.", uid) }
            let open = args["open_viewer"]?.boolValue ?? false
            let done = open ? browser.openStudy(study) : browser.revealStudy(study)
            guard done else {
                throw open ? ToolError(localized: "%@ could not open that study.", HostApp.name)
                    : ToolError(localized: "%@ could not select that study.", HostApp.name)
            }
            let name = row(for: study).displayName
            return ToolOutcome(json: [open ? "opened" : "revealed": .string(uid)],
                               summary: open ? L10n.format("Opened %@ in %@", name, HostApp.name)
                                   : L10n.format("Revealed %@ in %@", name, HostApp.name))
        }
        throw ToolError(localized: "Pass `album` or `study_uid`.")
    }

    private func openInViewer(_ args: JSONValue) throws -> ToolOutcome {
        guard let browser else { throw ToolError(localized: "%@ cannot open viewers from this window.", HostApp.name) }
        guard let uid = args["study_uid"]?.stringValue, !uid.isEmpty else { throw ToolError(localized: "`%@` is required.", "study_uid") }
        let study = try withLock { try database.context.fetch(fetchRequest(NSPredicate(format: "studyInstanceUID == %@", uid))).first }
        guard let study else { throw ToolError(localized: "No study with UID %@ in the local database.", uid) }
        guard browser.openStudy(study) else { throw ToolError(localized: "%@ could not open that study.", HostApp.name) }
        return ToolOutcome(json: ["opened": .string(uid)],
                           summary: L10n.format("Opened %@ in %@", row(for: study).displayName, HostApp.name))
    }
}

struct ToolError: LocalizedError {
    /// What the model reads, in English.
    let message: String
    /// What the user reads, in the application's language.
    let userMessage: String

    /// The same text for the model and the user, such as a message that came from elsewhere.
    init(_ message: String) {
        self.message = message
        userMessage = message
    }

    /// A message of `Localizable.strings`: `key` is the English text, a format for `arguments`.
    init(localized key: String, _ arguments: CVarArg...) {
        message = L10n.english(key, arguments: arguments)
        userMessage = L10n.format(key, arguments: arguments)
    }

    init(english: String, localized: String) {
        message = english
        userMessage = localized
    }

    var errorDescription: String? { userMessage }
}
