//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import CryptoKit
import DicomData
import Foundation

/// A closed subset of Comprehensive SR. Generic reports and annotation
/// archives continue to use their existing readers.
enum DICOMLinearReport {
    typealias D = DICOMDerivedDocument
    typealias E = D.Element
    typealias Failure = D.Failure
    static let comprehensive = "1.2.840.10008.5.1.4.1.1.88.33"

    enum Kind: String, Codable {
        case distance = "410668003"
        case longAxis = "103339001"
        case shortAxis = "103340004"

        var meaning: String {
            switch self {
            case .distance: "Length"
            case .longAxis: "Long Axis"
            case .shortAxis: "Short Axis"
            }
        }
    }

    static func patient(_ header: DicomDataSet) throws -> String {
        guard let id = header.string(for:0x0010_0020), !id.isEmpty else { throw Failure.source }
        let parts = [id,header.string(for:0x0010_0021) ?? "",header.string(for:0x0010_0030) ?? "",
                     header.string(for:0x0010_0010) ?? ""]
        let bytes = try JSONEncoder().encode(parts)
        return Data(SHA256.hash(data:bytes)).base64EncodedString()
    }

    struct Reference: Codable, Equatable, Hashable {
        let series, sopClass, sop: String
        var frame: Int?
        var fields: [E] {
            var values = [D.text(0x0008_1150,.UI,sopClass),D.text(0x0008_1155,.UI,sop)]
            if let frame { values.append(D.text(0x0008_1160,.IS,String(frame))) }
            return values
        }
    }

    struct Measurement: Codable, Equatable {
        let trackingUID, identifier: String
        let kind: Kind
        let mm: Double
        let points: [CGPoint]
        let reference: Reference

        func validate() throws {
            guard DicomUID(trackingUID) != nil, !identifier.isEmpty, identifier.unicodeScalars.count <= 1024,
                  mm > 0, mm.isFinite, points.count == 2, points[0] != points[1],
                  points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.x >= 0 && $0.y >= 0 }),
                  DicomUID(reference.sop) != nil, DicomUID(reference.sopClass) != nil,
                  DicomUID(reference.series) != nil, reference.frame.map({ $0 > 0 }) ?? true else {
                throw Failure.measurement
            }
        }

        func validate(source: D.Source) throws {
            try validate()
            guard (source.count == 1 || source.frame != nil),
                  reference == Reference(series:source.series,sopClass:source.sopClass,sop:source.sop,frame:source.frame),
                  points.allSatisfy(source.contains) else { throw Failure.source }
            let pixels = source.pixelSpacing
            guard pixels.count == 2, let dy = Double(pixels[0]), let dx = Double(pixels[1]),
                  dy.isFinite, dx.isFinite, dx > 0, dy > 0 else { throw Failure.source }
            let actual = hypot((points[1].x-points[0].x)*dx,(points[1].y-points[0].y)*dy)
            guard abs(actual-mm) <= max(0.0001,mm*0.00001) else { throw Failure.measurement }
        }

        /// The measurement as its file holds it: Graphic Data is FL, whose
        /// nearest value may lie 0.00003 pixel away past column or row 512.
        var stored: Self {
            Self(trackingUID:trackingUID,identifier:identifier,kind:kind,mm:mm,
                 points:points.map { CGPoint(x:Double(Float($0.x)),y:Double(Float($0.y))) },reference:reference)
        }
    }

    struct Document: Codable, Equatable {
        let patient, study: String
        let document: Reference
        let predecessors: [Reference]
        let measurements: [Measurement]
    }

    /// Bind the opaque local identity independently of the DICOM UID's
    /// syntax. A rejected import never changes the previous value.
    struct Journal: Codable {
        struct Entry: Codable {
            let document: Document
            let imported: Bool
            let digest: String
            var reviewed: [String:String] = [:]
        }
        var device = DicomDataSetWriter.makeUID()
        private(set) var tracks = [String:UUID]()
        private(set) var entries = [Entry]()

        func uid(for track: UUID) -> String {
            tracks.first(where:{ $0.value == track })?.key ?? DicomDataSetWriter.makeUID()
        }

        /// The lesions another system identified, reviewed here or not yet.
        var importedTracks: Set<UUID> {
            Set(entries.filter(\.imported).flatMap(\.document.measurements).compactMap { tracks[$0.trackingUID] })
        }

        func latest(_ uid: String, study: String) -> Entry? {
            entries.last { entry in
                entry.document.study == study && entry.document.measurements.contains(where:{ $0.trackingUID == uid })
            }
        }

        func origin(revision: String) -> UUID? {
            for entry in entries.reversed() {
                for (uid,source) in entry.reviewed where source == revision {
                    if latest(uid,study:entry.document.study)?.document == entry.document { return tracks[uid] }
                }
            }
            return nil
        }

        mutating func review(_ measurement: Measurement, document: Document, revision: String) throws {
            let uid = measurement.trackingUID
            guard !revision.isEmpty, let i = entries.lastIndex(where:{ $0.document == document }),
                  document.measurements.contains(measurement),
                  latest(uid,study:document.study)?.document == document else { throw Failure.conflict }
            entries[i].reviewed[uid] = revision
        }

        /// The reviewed rulers known by another key from now on, by the old one.
        mutating func move(_ keys: [String:String]) -> Bool {
            var moved = false
            for i in entries.indices {
                for (uid,revision) in entries[i].reviewed {
                    guard let key = keys[revision] else { continue }
                    entries[i].reviewed[uid] = key
                    moved = true
                }
            }
            return moved
        }

        @discardableResult mutating func add(_ report: Document, data: Data,
                                             bindings: [String:UUID] = [:]) throws -> Bool {
            let digest = Data(SHA256.hash(data:data)).base64EncodedString()
            if let known = entries.first(where:{ $0.document.document.sop == report.document.sop }) {
                guard known.document == report && known.digest == digest else { throw Failure.conflict }
                return false
            }
            var updated = tracks
            let ids = report.measurements.map(\.trackingUID)
            guard !ids.isEmpty, Set(ids).count == ids.count else { throw Failure.conflict }
            for predecessor in report.predecessors {
                guard entries.contains(where:{ $0.document.document == predecessor &&
                    $0.document.study == report.study && $0.document.patient == report.patient }) else {
                    throw Failure.conflict
                }
            }
            for measurement in report.measurements {
                try measurement.validate()
                let uid = measurement.trackingUID
                for entry in entries where entry.document.measurements.contains(where:{ $0.trackingUID == uid }) {
                    guard report.patient == entry.document.patient else { throw Failure.conflict }
                }
                if let old = latest(uid,study:report.study) {
                    guard report.predecessors.contains(old.document.document) else { throw Failure.conflict }
                }
                let local = bindings[uid] ?? updated[uid] ?? UUID()
                guard updated[uid] == nil || updated[uid] == local,
                      !updated.contains(where:{ $0.key != uid && $0.value == local }) else { throw Failure.conflict }
                updated[uid] = local
            }
            tracks = updated
            entries.append(Entry(document:report,imported:bindings.isEmpty,digest:digest))
            return true
        }
    }

    private static func code(_ tag: Int, _ scheme: String, _ value: String, _ meaning: String) -> E {
        D.sequence(tag,[[D.text(0x0008_0100,.SH,value),D.text(0x0008_0102,.SH,scheme),D.text(0x0008_0104,.LO,meaning)]])
    }

    private static func item(_ type: String, _ relationship: String, _ number: String,
                             _ name: String, scheme: String = "DCM") -> [E] {
        var result = [D.text(0x0040_A040,.CS,type)]
        if !relationship.isEmpty { result.append(D.text(0x0040_A010,.CS,relationship)) }
        if !number.isEmpty { result.append(code(0x0040_A043,scheme,number,name)) }
        if type == "CONTAINER" { result.append(D.text(0x0040_A050,.CS,"SEPARATE")) }
        return result
    }

    private static func references(_ tag: Int, study: String, items: [Reference]) -> E {
        let grouped = Dictionary(grouping:items,by:\.series)
        let series = grouped.keys.sorted().map { uid -> [E] in
            var seen = Set<String>()
            let instances = (grouped[uid] ?? []).filter { seen.insert($0.sop).inserted }.map { ref in
                [D.text(0x0008_1150,.UI,ref.sopClass),D.text(0x0008_1155,.UI,ref.sop)]
            }
            return [D.text(0x0020_000E,.UI,uid),D.sequence(0x0008_1199,instances)]
        }
        return D.sequence(tag,[[D.text(0x0020_000D,.UI,study),D.sequence(0x0008_1115,series)]])
    }

    private static func group(_ m: Measurement) throws -> [E] {
        let identifier = item("TEXT","HAS OBS CONTEXT","112039","Tracking Identifier") +
            [D.text(0x0040_A160,.UT,m.identifier)]
        let uid = item("UIDREF","HAS OBS CONTEXT","112040","Tracking Unique Identifier") +
            [D.text(0x0040_A124,.UI,m.trackingUID)]
        let image = item("IMAGE","SELECTED FROM","","") + [D.sequence(0x0008_1199,[m.reference.fields])]
        let coordinates: [Double] = m.points.flatMap { [$0.x,$0.y] }
        let region = item("SCOORD","INFERRED FROM","111030","Image Region") +
            [D.text(0x0070_0023,.CS,"POLYLINE"),E(tag:0x0070_0022,vr:.FL,value:.floats(coordinates)),
             D.sequence(0x0040_A730,[image])]
        let measured = [D.text(0x0040_A30A,.DS,try D.decimal(m.mm)),code(0x0040_08EA,"UCUM","mm","millimeter")]
        let numeric = item("NUM","CONTAINS",m.kind.rawValue,m.kind.meaning,scheme:"SCT") +
            [D.sequence(0x0040_A300,[measured]),D.sequence(0x0040_A730,[region])]
        return item("CONTAINER","CONTAINS","125007","Measurement Group") +
            [D.sequence(0x0040_A730,[identifier,uid,numeric])]
    }

    static func encode(_ values: [(Measurement,D.Source)], journal: Journal) throws -> DicomDataSet {
        guard let source = values.first?.1, !values.isEmpty, values.count <= 128,
              Set(values.map { $0.0.trackingUID }).count == values.count else { throw Failure.measurement }
        let identity = try patient(source.header)
        var previous = [Reference]()
        for (value,origin) in values {
            guard try patient(origin.header) == identity, origin.study == source.study else { throw Failure.source }
            try value.validate(source:origin)
            try value.stored.validate(source:origin)
            if let entry = journal.latest(value.trackingUID,study:source.study),
               !previous.contains(entry.document.document) { previous.append(entry.document.document) }
        }
        let observer = item("CODE","HAS OBS CONTEXT","121005","Observer Type") +
            [code(0x0040_A168,"DCM","121007","Device")]
        let device = item("UIDREF","HAS OBS CONTEXT","121012","Device Observer UID") +
            [D.text(0x0040_A124,.UI,journal.device)]
        let groups = try values.map { try group($0.0) }
        let imaging = item("CONTAINER","CONTAINS","126010","Imaging Measurements") + [D.sequence(0x0040_A730,groups)]
        let now = D.stamp()
        var fields = source.common(modality:"SR",sopClass:comprehensive,instance:DicomDataSetWriter.makeUID(),
                                   series:DicomDataSetWriter.makeUID())
        fields += [D.text(0x0008_0023,.DA,now.date),D.text(0x0008_0033,.TM,now.time),
                   D.sequence(0x0008_1111,[]),D.text(0x0040_A491,.CS,"COMPLETE"),D.text(0x0040_A493,.CS,"UNVERIFIED"),
                   D.text(0x0040_A496,.CS,"PRELIMINARY"),D.sequence(0x0040_A372,[]),
                   references(0x0040_A375,study:source.study,items:values.map { $0.0.reference })]
        if !previous.isEmpty { fields.append(references(0x0040_A360,study:source.study,items:previous)) }
        fields += item("CONTAINER","","126000","Imaging Measurement Report")
        fields += [D.sequence(0x0040_A504,[[D.text(0x0008_0105,.CS,"DCMR"),D.text(0x0040_DB00,.CS,"1500")]]),
                   D.sequence(0x0040_A730,[observer,device,imaging])]
        return DicomDataSet(elements:fields)
    }
}

extension DICOMLinearReport {
    private static func uid(_ item: DicomDataSet, _ tag: Int) throws -> String {
        guard let value = item.string(for:tag), DicomUID(value) != nil else { throw Failure.document }
        return value
    }

    private static func single(_ item: DicomDataSet, _ tag: Int) throws -> DicomDataSet {
        let list = item.sequenceItems(for:tag)
        guard list.count == 1 else { throw Failure.document }
        return list[0].dataSet
    }

    private static func code(_ item: DicomDataSet, _ tag: Int, _ scheme: String) throws -> String {
        let concept = try single(item,tag)
        guard concept.string(for:0x0008_0102) == scheme, let value = concept.string(for:0x0008_0100),
              !value.isEmpty, !(concept.string(for:0x0008_0104) ?? "").isEmpty else { throw Failure.document }
        return value
    }

    private static func validate(_ item: DicomDataSet, _ type: String, _ relation: String?,
                                 _ concept: String? = nil) throws {
        guard item.string(for:0x0040_A040) == type, item.string(for:0x0040_A010) == relation else {
            throw Failure.document
        }
        if let concept, try code(item,0x0040_A043,"DCM") != concept { throw Failure.document }
    }

    private static func references(_ item: DicomDataSet, _ tag: Int, study: String) throws -> [Reference] {
        var output = [Reference]()
        for exam in item.sequenceItems(for:tag) {
            guard try uid(exam.dataSet,0x0020_000D) == study else { throw Failure.source }
            for series in exam.dataSet.sequenceItems(for:0x0008_1115) {
                let owner = try uid(series.dataSet,0x0020_000E)
                for instance in series.dataSet.sequenceItems(for:0x0008_1199) {
                    let sop = try uid(instance.dataSet,0x0008_1155)
                    guard !output.contains(where:{ $0.sop == sop }) else { throw Failure.conflict }
                    output.append(Reference(series:owner,sopClass:try uid(instance.dataSet,0x0008_1150),sop:sop))
                }
            }
        }
        return output
    }

    private static func decodeGroup(_ group: DicomDataSet, evidence: [Reference]) throws -> Measurement {
        try validate(group,"CONTAINER","CONTAINS","125007")
        let rows = group.sequenceItems(for:0x0040_A730).map(\.dataSet)
        guard rows.count == 3 else { throw Failure.document }
        try validate(rows[0],"TEXT","HAS OBS CONTEXT","112039")
        try validate(rows[1],"UIDREF","HAS OBS CONTEXT","112040")
        try validate(rows[2],"NUM","CONTAINS")
        let tracking = try uid(rows[1],0x0040_A124)
        let value = try single(rows[2],0x0040_A300)
        guard let name = rows[0].string(for:0x0040_A160),
              let kind = Kind(rawValue:try code(rows[2],0x0040_A043,"SCT")),
              try code(value,0x0040_08EA,"UCUM") == "mm",
              let number = value.decimalString(for:0x0040_A30A),
              !value.contains(0x0040_A161), !value.contains(0x0040_A162) else { throw Failure.measurement }
        let shape = try single(rows[2],0x0040_A730)
        try validate(shape,"SCOORD","INFERRED FROM","111030")
        let coordinates = shape.floats(for:0x0070_0022)
        guard shape.string(for:0x0070_0023) == "POLYLINE", coordinates.count == 4 else { throw Failure.graphic }
        let image = try single(shape,0x0040_A730)
        try validate(image,"IMAGE","SELECTED FROM")
        let ref = try single(image,0x0008_1199)
        let sop = try uid(ref,0x0008_1155)
        guard var source = evidence.first(where:{ $0.sop == sop }),
              try uid(ref,0x0008_1150) == source.sopClass else { throw Failure.source }
        if ref.contains(0x0008_1160) {
            guard ref.strings(for:0x0008_1160).count == 1, let frame = ref.integerString(for:0x0008_1160),
                  frame > 0 else { throw Failure.source }
            source.frame = frame
        }
        let ends = [CGPoint(x:coordinates[0],y:coordinates[1]),CGPoint(x:coordinates[2],y:coordinates[3])]
        let measurement = Measurement(trackingUID:tracking,identifier:name,kind:kind,mm:number,points:ends,reference:source)
        try measurement.validate()
        return measurement
    }

    static func decode(_ data: Data) throws -> Document {
        guard data.count <= 8*1024*1024 else { throw Failure.document }
        let header = try D.read(data,through:0x0040_A730)
        let template = try single(header,0x0040_A504)
        guard header.string(for:0x0008_0016) == comprehensive,
              header.string(for:0x0040_A491) == "COMPLETE", header.string(for:0x0008_0060) == "SR",
              template.string(for:0x0008_0105) == "DCMR", template.string(for:0x0040_DB00) == "1500"
        else { throw Failure.document }
        try validate(header,"CONTAINER",nil,"126000")
        let study = try uid(header,0x0020_000D)
        let report = Reference(series:try uid(header,0x0020_000E),sopClass:comprehensive,sop:try uid(header,0x0008_0018))
        let root = header.sequenceItems(for:0x0040_A730).map(\.dataSet)
        guard root.count == 3 else { throw Failure.document }
        try validate(root[0],"CODE","HAS OBS CONTEXT","121005")
        guard try code(root[0],0x0040_A168,"DCM") == "121007" else { throw Failure.document }
        try validate(root[1],"UIDREF","HAS OBS CONTEXT","121012")
        _ = try uid(root[1],0x0040_A124)
        try validate(root[2],"CONTAINER","CONTAINS","126010")
        let evidence = try references(header,0x0040_A375,study:study)
        let predecessors = try references(header,0x0040_A360,study:study)
        let groups = root[2].sequenceItems(for:0x0040_A730)
        guard (1...128).contains(groups.count) else { throw Failure.document }
        let values = try groups.map { try decodeGroup($0.dataSet,evidence:evidence) }
        guard Set(values.map(\.trackingUID)).count == values.count else { throw Failure.conflict }
        return Document(patient:try patient(header),study:study,document:report,predecessors:predecessors,measurements:values)
    }
}

extension DICOMLinearReport {
    /// Per-database metadata. Keep received Part 10 bytes separate from the
    /// compact index. Original files are immutable and never used as keys.
    struct Archive {
        let folder: URL
        private let original: Data?
        private static let filename = "measurements-v1.json"
        var journal: Journal

        init(folder: URL) throws {
            self.folder = folder
            let file = folder.appendingPathComponent(Self.filename)
            if FileManager.default.fileExists(atPath:file.path) {
                let bytes = try Data(contentsOf:file)
                original = bytes
                journal = try JSONDecoder().decode(Journal.self,from:bytes)
            } else {
                original = nil
                journal = Journal()
            }
        }

        func commit(received: Data? = nil, exported: (Data,URL)? = nil) throws {
            let path = folder.appendingPathComponent(Self.filename)
            let current: Data? = FileManager.default.fileExists(atPath:path.path) ? try Data(contentsOf:path) : nil
            guard current == original else { throw Failure.conflict }
            let data = try JSONEncoder().encode(journal)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,
                                                    attributes:[.posixPermissions:0o700])
            func store() throws { try data.write(to:path,options:.atomic) }
            if let received {
                let name = SHA256.hash(data:received).map { String(format:"%02x",$0) }.joined()
                let file = folder.appendingPathComponent(name+".dcm")
                if FileManager.default.fileExists(atPath:file.path) {
                    guard try Data(contentsOf:file) == received else { throw Failure.conflict }
                    try store()
                } else {
                    try D.write(received,to:file,completion:store)
                }
            } else if let exported {
                // An export replaces the file chosen, which must not be one of the archive.
                let chosen = exported.1, archive = folder.resolvingSymlinksInPath().path
                guard chosen.deletingLastPathComponent().resolvingSymlinksInPath().path != archive,
                      chosen.resolvingSymlinksInPath().deletingLastPathComponent().path != archive else { throw Failure.conflict }
                try D.write(exported.0,to:exported.1,completion:store)
            } else {
                try store()
            }
        }

        func publish(_ values: [(Measurement,D.Source)], bindings: [String:UUID], to url: URL) throws {
            let report = try encode(values,journal:journal)
            let data = try DicomDataSetWriter.part10Data(from:report)
            let decoded = try decode(data)
            var next = self
            guard Set(decoded.measurements.map(\.trackingUID)) == Set(bindings.keys),
                  try next.journal.add(decoded,data:data,bindings:bindings) else { throw Failure.conflict }
            try next.commit(exported:(data,url))
        }
    }
}
