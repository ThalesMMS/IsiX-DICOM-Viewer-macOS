//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import DicomData
import Foundation
import CoreGraphics

/// Boundary to the Part 10 product already linked into the viewer. Only
/// selected public header values are transferred to a derived instance.
enum DICOMDerivedDocument {
    typealias Element = DicomDataElement
    enum Failure: String, LocalizedError {
        case source, presentation, graphic, measurement, document, conflict, lookupTableWindow
        var errorDescription: String? {
            self == .lookupTableWindow
                ? NSLocalizedString("This image is shown through the VOI LUT of its file, and its window was changed. A presentation state cannot hold both: choose Default WL & WW, or turn off Use VOI LUT, and export again.",
                                    comment: "Refused export of a grayscale presentation state")
                : "DICOM • " + rawValue
        }
    }

    static func read(_ url: URL, through tag: Int) throws -> DicomDataSet {
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        return try read(data,through:tag)
    }

    static func read(_ data: Data, through tag: Int) throws -> DicomDataSet {
        let meta = try DicomPart10FileMetaParser.parse(data)
        guard let syntax = DicomTransferSyntax(uid:meta.transferSyntaxUID ?? "") else { throw Failure.source }
        return try DicomDataSetParser.dataSet(from:data,startingAt:meta.dataSetOffset,transferSyntax:syntax,throughTag:tag)
    }

    static func text(_ tag: Int, _ vr: DicomVR, _ value: String) -> Element {
        Element(tag:tag,vr:vr,value:value.isEmpty ? .empty : .strings([value]))
    }

    static func sequence(_ tag: Int, _ items: [[Element]]) -> Element {
        Element(tag:tag,vr:.SQ,value:.sequence(items.map { DicomSequenceItem(dataSet:.init(elements:$0)) }))
    }

    static func decimal(_ value: Double) throws -> String {
        let result = String(format:"%.10g",locale:Locale(identifier:"en_US_POSIX"),value)
        guard value.isFinite, result.utf8.count <= 16, let decoded = Double(result),
              abs(value-decoded) <= max(1e-7,abs(value)*1e-8) else { throw Failure.measurement }
        return result
    }

    static func write(_ dataSet: DicomDataSet, to destination: URL) throws {
        try write(DicomDataSetWriter.part10Data(from:dataSet),to:destination)
    }

    /// Writes `data` whole or not at all. A file already there gives way to it:
    /// the save panel asked about that. `completion` is what the file goes with:
    /// when it fails, the destination is again as it was, with its previous file
    /// or with none.
    static func write(_ data: Data, to destination: URL, completion: () throws -> Void = {}) throws {
        let manager = FileManager.default
        // A save panel grants the file chosen, not the folder it is in.
        let folder = try manager.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:destination,create:true)
        var recovery = false
        defer { if !recovery { try? manager.removeItem(at:folder) } }
        let stage = folder.appendingPathComponent("document.dcm"), previous = folder.appendingPathComponent("previous.dcm")
        try data.write(to:stage,options:.withoutOverwriting)
        var directory: ObjCBool = false
        let replaces = manager.fileExists(atPath:destination.path,isDirectory:&directory) && !directory.boolValue
        // A link stays, and the file it leads to is the one replaced.
        let destination = replaces ? destination.resolvingSymlinksInPath() : destination
        if replaces {
            // Its bytes alone: a copy of a locked file is locked too, and would stay behind.
            try Data(contentsOf:destination,options:.mappedIfSafe).write(to:previous,options:.withoutOverwriting)
            _ = try manager.replaceItemAt(destination,withItemAt:stage)
        } else {
            try manager.moveItem(at:stage,to:destination)
        }
        do {
            try completion()
        } catch {
            // Another program may have written there since.
            guard (try? Data(contentsOf:destination)) == data else { throw error }
            if replaces {
                do { _ = try manager.replaceItemAt(destination,withItemAt:previous) } catch let failure {
                    recovery = true
                    throw CocoaError(.fileWriteUnknown,userInfo:[
                        NSFilePathErrorKey:previous.path,NSUnderlyingErrorKey:failure,
                        NSLocalizedDescriptionKey:String(format:NSLocalizedString("The previous files could not all be restored. Recovery copies are in %@.",comment:""),folder.path)])
                }
            } else {
                try? manager.removeItem(at:destination)
            }
            throw error
        }
    }

    struct Source {
        let header: DicomDataSet
        let study, series, sop, sopClass, patient: String
        let columns, rows, count: Int
        let frame: Int?
        /// The functional groups of the frame (PS 3.3 C.7.6.16), its own before
        /// the shared one, which gives way to it. Empty for an object without.
        private let groups: [DicomDataSet]
        init(url: URL, frame: Int?) throws {
            let header = try read(url,through:0x0028_3010)
            func uid(_ tag: Int) throws -> String {
                guard let value = header.string(for:tag), DicomUID(value) != nil else { throw Failure.source }
                return value
            }
            study = try uid(0x0020_000D)
            series = try uid(0x0020_000E)
            sop = try uid(0x0008_0018)
            sopClass = try uid(0x0008_0016)
            patient = header.string(for:0x0010_0020) ?? ""
            let frames = header.integerString(for:0x0028_0008) ?? 1
            guard let w = header.int(for:0x0028_0011), let h = header.int(for:0x0028_0010), w > 0, h > 0,
                  frames > 0, frame.map({ (1...frames).contains($0) }) ?? true else { throw Failure.source }
            columns = w
            rows = h
            count = frames
            self.frame = frames == 1 ? nil : frame
            // Only an object that counts its frames has functional groups: an
            // enhanced one does, of a single frame too.
            let full = header.contains(0x0028_0008) ? try read(url,through:0x5200_9230) : header
            self.header = full
            let each = full.sequenceItems(for:0x5200_9230)
            var own: DicomDataSet?
            if !each.isEmpty, let index = frames == 1 ? 0 : frame.map({ $0-1 }) {
                guard each.indices.contains(index) else { throw Failure.source }
                own = each[index].dataSet
            }
            groups = [own,full.sequenceItems(for:0x5200_9229).first?.dataSet].compactMap { $0 }
        }

        /// What describes the frame with all of `tags`: the item of `sequence`
        /// in its functional groups, or the object itself.
        private func description(in sequence: Int, with tags: [Int]) -> DicomDataSet? {
            (groups.compactMap { $0.sequenceItems(for:sequence).first?.dataSet } + [header])
                .first { item in tags.allSatisfy { !item.strings(for:$0).isEmpty } }
        }

        /// The rescale of the frame to the values it is shown in, as the
        /// object writes it; nil when it states none.
        var rescale: (slope: String,intercept: String,type: String)? {
            guard let item = description(in:0x0028_9145,with:[0x0028_1053,0x0028_1052]),
                  let slope = item.string(for:0x0028_1053), let intercept = item.string(for:0x0028_1052) else { return nil }
            return (slope,intercept,item.string(for:0x0028_1054) ?? "US")
        }

        /// Whether the rescale the viewer applied, in single precision, is the
        /// one the state gives: the object's, or identity (PS 3.4 N.2) when it
        /// states none. The window would be read in other values otherwise. An
        /// image shown through a VOI LUT has left the object's rescale behind:
        /// it is the table that reads its output.
        func accounts(forSlope slope: Double, intercept: Double) -> Bool {
            func same(_ stated: String, _ applied: Double) -> Bool {
                Double(stated.trimmingCharacters(in:.whitespaces)).map { abs($0-applied) <= max(1e-9,abs($0)*1e-6) } ?? false
            }
            let stated = rescale ?? ("1","0","")
            return same(stated.slope,slope) && same(stated.intercept,intercept)
        }

        /// Pixel Spacing of the frame, row and column; empty without one.
        var pixelSpacing: [String] {
            description(in:0x0028_9110,with:[0x0028_0030])?.strings(for:0x0028_0030) ?? []
        }

        var reference: [Element] {
            var fields = [text(0x0008_1150,.UI,sopClass),text(0x0008_1155,.UI,sop)]
            if let frame { fields.append(text(0x0008_1160,.IS,String(frame))) }
            return fields
        }

        func contains(_ point: CGPoint) -> Bool {
            (0...Double(columns)).contains(point.x) && (0...Double(rows)).contains(point.y)
        }

        func common(modality: String, sopClass: String, instance: String, series: String) -> [Element] {
            let metadata: [(Int,DicomVR)] = [(0x0010_0010,.PN),(0x0010_0020,.LO),(0x0010_0030,.DA),(0x0010_0040,.CS),
                                              (0x0008_0020,.DA),(0x0008_0030,.TM),(0x0008_0050,.SH),(0x0008_0090,.PN),
                                              (0x0020_0010,.SH)]
            var elements = metadata.map { text($0.0,$0.1,header.string(for:$0.0) ?? "") }
            elements += [text(0x0008_0005,.CS,"ISO_IR 192"),text(0x0008_0016,.UI,sopClass),
                         text(0x0008_0018,.UI,instance),text(0x0008_0060,.CS,modality),
                         text(0x0008_0070,.LO,"IsiX"),text(0x0020_000D,.UI,study),
                         text(0x0020_000E,.UI,series),text(0x0020_0011,.IS,modality == "PR" ? "910" : "911"),
                         text(0x0020_0013,.IS,"1")]
            if let issuer = header.string(for:0x0010_0021) { elements.append(text(0x0010_0021,.LO,issuer)) }
            return elements
        }
    }

    static func stamp(_ now: Date = Date()) -> (date: String,time: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd"
        let date = formatter.string(from:now)
        formatter.dateFormat = "HHmmss"
        return (date,formatter.string(from:now))
    }

    enum Graphic {
        case point(CGPoint)
        case polyline([CGPoint])
        case circle(CGPoint,CGPoint)
        case ellipse([CGPoint])
        case label(String,CGPoint)
    }

    /// The VOI LUT an image is shown through (PS 3.3 C.11.2), as the viewer
    /// applied it: its input is the output of the rescale the state gives.
    struct LookupTable {
        private let first, depth: Int
        private let entries: [UInt16]

        /// `shown` is the window of the image, in the output of the table, and
        /// `full` the one that shows all of that output. Another window is
        /// refused: a state has a table or a window. The viewer keeps a wide
        /// window in whole values, less than one from the one it was given.
        init(first: Int, depth: Int, entries: [UInt32], shown: (level: Double,width: Double), full: (level: Double,width: Double)) throws {
            guard (1...65536).contains(entries.count), (8...16).contains(depth),
                  (Int(Int16.min)...Int(UInt16.max)).contains(first) else { throw Failure.presentation }
            guard abs(shown.level-full.level) < 1, abs(shown.width-full.width) < 1 else { throw Failure.lookupTableWindow }
            self.first = first
            self.depth = depth
            self.entries = entries.map { UInt16(truncatingIfNeeded:$0) }
        }

        /// The descriptor is signed only for an input that starts below zero.
        /// 65536 entries are written as 0, and the table as words, which have
        /// no limit of 64 KB.
        fileprivate var item: [Element] {
            let count = entries.count % 65536
            let descriptor = first < 0
                ? Element(tag:0x0028_3002,vr:.SS,value:.signedIntegers([Int(Int16(truncatingIfNeeded:count)),first,depth]))
                : Element(tag:0x0028_3002,vr:.US,value:.unsignedIntegers([UInt(count),UInt(first),UInt(depth)]))
            let words = entries.flatMap { [UInt8(truncatingIfNeeded:$0),UInt8(truncatingIfNeeded:$0 >> 8)] }
            return [descriptor,Element(tag:0x0028_3006,vr:.OW,value:.bytes(Data(words)))]
        }
    }

    struct Presentation {
        let source: Source
        let level, width: Double
        let rotation: Int
        let flipped: Bool
        let area: CGRect
        let magnification: Double
        let graphics: [Graphic]
        /// What the image is shown through in place of the window.
        var lookupTable: LookupTable?

        /// The samples in the graphic sequence remain in native image
        /// coordinates. Only the displayed area's corner order changes.
        private func corners() throws -> ([Int],[Int]) {
            let bounds = [area.minX,area.minY,area.maxX,area.maxY]
            guard area.width >= 1, area.height >= 1,
                  bounds.allSatisfy({ $0.isFinite && abs($0) < Double(Int32.max)-1 }) else { throw Failure.presentation }
            let l = Int(area.minX.rounded())+1, t = Int(area.minY.rounded())+1
            let r = Int(area.maxX.rounded()), b = Int(area.maxY.rounded())
            let points = [[l,t],[r,t],[r,b],[l,b]]
            let start = (4-rotation/90 + (flipped ? 1 : 0)) % 4
            return (points[start],points[(start+2)%4])
        }

        private func annotations() throws -> [Element] {
            guard !graphics.isEmpty else { return [] }
            var shapes = [[Element]](), texts = [[Element]]()
            for graphic in graphics {
                let kind: String, points: [CGPoint]
                switch graphic {
                case .point(let point): kind = "POINT"; points = [point]
                case .polyline(let line):
                    guard line.count >= 2 else { throw Failure.graphic }
                    kind = "POLYLINE"
                    points = line
                case .circle(let center,let edge):
                    guard center != edge else { throw Failure.graphic }
                    kind = "CIRCLE"
                    points = [center,edge]
                case .ellipse(let ends):
                    guard ends.count == 4 else { throw Failure.graphic }
                    let u = CGPoint(x:ends[1].x-ends[0].x,y:ends[1].y-ends[0].y)
                    let v = CGPoint(x:ends[3].x-ends[2].x,y:ends[3].y-ends[2].y)
                    guard hypot(u.x,u.y) >= hypot(v.x,v.y), hypot(v.x,v.y) > 0, abs(u.x*v.x + u.y*v.y) < 1e-5,
                          abs(ends[0].x+ends[1].x-ends[2].x-ends[3].x) < 1e-5,
                          abs(ends[0].y+ends[1].y-ends[2].y-ends[3].y) < 1e-5 else { throw Failure.graphic }
                    kind = "ELLIPSE"
                    points = ends
                case .label(let value,let p):
                    guard !value.isEmpty, value.unicodeScalars.count <= 1024, source.contains(p) else { throw Failure.graphic }
                    texts.append([text(0x0070_0004,.CS,"PIXEL"),text(0x0070_0006,.ST,value),
                                  Element(tag:0x0070_0014,vr:.FL,value:.floats([p.x,p.y])),text(0x0070_0015,.CS,"N")])
                    continue
                }
                guard points.count <= 8191, points.allSatisfy(source.contains) else { throw Failure.graphic }
                var element = [text(0x0070_0005,.CS,"PIXEL"),text(0x0070_0023,.CS,kind),
                    Element(tag:0x0070_0020,vr:.US,value:.unsignedIntegers([2])),
                    Element(tag:0x0070_0021,vr:.US,value:.unsignedIntegers([UInt(points.count)])),
                    Element(tag:0x0070_0022,vr:.FL,value:.floats(points.flatMap { [$0.x,$0.y] }))]
                if kind != "POINT" && (kind != "POLYLINE" || points.first == points.last) {
                    element.append(text(0x0070_0024,.CS,"N"))
                }
                shapes.append(element)
            }
            let layer = text(0x0070_0002,.CS,"FINDINGS")
            var annotation = [layer,sequence(0x0008_1140,[source.reference])]
            if !shapes.isEmpty { annotation.append(sequence(0x0070_0009,shapes)) }
            if !texts.isEmpty { annotation.append(sequence(0x0070_0008,texts)) }
            return [sequence(0x0070_0001,[annotation]),sequence(0x0070_0060,[[layer,text(0x0070_0062,.IS,"1")]])]
        }

        func dataSet(includeAnnotations: Bool = true) throws -> DicomDataSet {
            guard source.header.string(for:0x0028_0004) == "MONOCHROME2",
                  width >= 1, [0,90,180,270].contains(rotation), magnification > 0,
                  magnification < 10000, !source.header.contains(0x0028_3000) else { throw Failure.presentation }
            let profile = DicomPresentationStateModules.Profile.grayscale
            var fields = source.common(modality:"PR",sopClass:profile.sopClassUID,instance:DicomDataSetWriter.makeUID(),
                                       series:DicomDataSetWriter.makeUID())
            fields.append(text(0x0020_0060,.CS,source.header.string(for:0x0020_0060) ?? ""))
            let when = stamp()
            fields += [text(0x0070_0080,.CS,"PRESENTATION"),text(0x0070_0081,.LO,""),
                       text(0x0070_0082,.DA,when.date),text(0x0070_0083,.TM,when.time),text(0x0070_0084,.PN,""),
                       text(0x2050_0020,.CS,"IDENTITY"),text(0x0070_0041,.CS,flipped ? "Y" : "N"),
                       Element(tag:0x0070_0042,vr:.US,value:.unsignedIntegers([UInt(rotation)]))]
            fields.append(sequence(0x0008_1115,[[text(0x0020_000E,.UI,source.series),sequence(0x0008_1140,[source.reference])]]))
            fields.append(sequence(0x0028_3110,[try lookupTable.map { [sequence(0x0028_3010,[$0.item])] }
                ?? [text(0x0028_1050,.DS,try decimal(level)),text(0x0028_1051,.DS,try decimal(width))]]))
            if let rescale = source.rescale {
                fields += [text(0x0028_1052,.DS,rescale.intercept),text(0x0028_1053,.DS,rescale.slope),
                           text(0x0028_1054,.LO,rescale.type)]
            }
            let (top,bottom) = try corners()
            var display = [Element(tag:0x0070_0052,vr:.SL,value:.signedIntegers(top)),
                           Element(tag:0x0070_0053,vr:.SL,value:.signedIntegers(bottom)),
                           text(0x0070_0100,.CS,"MAGNIFY"),Element(tag:0x0070_0103,vr:.FL,value:.floats([magnification]))]
            let spacing = source.pixelSpacing
            if spacing.count == 2 { display.append(Element(tag:0x0070_0101,vr:.DS,value:.strings(spacing))) }
            else { display.append(Element(tag:0x0070_0102,vr:.IS,value:.strings(["1","1"]))) }
            fields.append(sequence(0x0070_005A,[display]))
            if includeAnnotations { fields += try annotations() }
            let document = DicomDataSet(elements:fields)
            let report = DicomPresentationStateModules.validate(document,profile:profile,targets:[source.sop:source.header])
            guard !report.diagnostics.contains(where:{ $0.severity == .error }) else { throw Failure.document }
            return document
        }
    }
}
