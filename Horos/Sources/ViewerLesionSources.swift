//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import CryptoKit
import IsiXImaging
import IsiXROI
import IsiXSegmentation
import simd

extension CTViewerIdentity {
    var exam: FollowUpExam { .init(study:study,series:series,phase:phase) }
}

@MainActor
enum FollowUpJournal {
    /// Where the work on the exams the viewers show is kept.
    static func folder(_ kind: FollowUpFolder) -> URL? {
        let active = DicomDatabase.activeLocal()
        return kind.url(active:active?.baseDirPath,isDiscCopy:active?.isReadOnly == true,
                        standard:DicomDatabase.default()?.baseDirPath)
    }

    static var store: FollowUpStore {
        FollowUpStore(folder:folder(.journals),preferences:PreferencesSource.process.preferences)
    }

    /// The links of two visits, empty without any. They throw when they are there
    /// and cannot be read.
    static func links(_ a: CTViewerIdentity, _ earlier: Date, _ b: CTViewerIdentity, _ later: Date) throws -> LesionFollowUp.History {
        let former = FollowUpExam.formerLinks(a.exam,b.exam,patient:a.patient,dates:(earlier,later))
        return try store.links(a.exam,b.exam,former:former) ?? .init()
    }

    /// The links to a layer follow it to the segmentation it was saved as, in
    /// every interval that has them; `keys` leads from its old keys to the new.
    static func move(_ keys: [String:String]) {
        guard !keys.isEmpty else { return }
        let store = Self.store
        for name in store.names(FollowUpStore.links) {
            guard var journal = try? store.read(name,as:LesionFollowUp.History.self), journal.move(keys) else { continue }
            do { try store.write(journal,name) }
            catch { NSLog("---- follow-up: the links of a saved mask could not be written: %@",error.localizedDescription) }
        }
    }

    /// Only placed ROIs enter this batch. The source might have been linked
    /// in a different interval, so consult the same journal across visits.
    struct CopyBatch {
        let origin: CTViewerIdentity
        let destination: CTViewerIdentity
        let earlier: Bool
        let dates: (Date,Date)
        let tracks: [String:Set<UUID>]
        var copies: [(LesionFollowUp.Derivation,UUID)] = []

        @MainActor init?(from source: ViewerController, to target: ViewerController) {
            guard let a = CTViewerIdentity(source), let b = CTViewerIdentity(target), a.comparable(to:b),
                  let first = a.date, let second = b.date, first != second else { return nil }
            origin = a
            destination = b
            earlier = first < second
            dates = earlier ? (first,second) : (second,first)
            var index = [String:Set<UUID>]()
            let store = FollowUpJournal.store
            for name in store.names(FollowUpStore.links) {
                guard let journal = try? store.read(name,as:LesionFollowUp.History.self) else { continue }
                for link in journal.links where link.pending != true {
                    for source in link.sources?.values ?? [:].values { index[source,default:[]].insert(link.track) }
                }
            }
            guard !index.isEmpty else { return nil }
            tracks = index
        }

        @MainActor mutating func add(from source: ViewerController, roi: ROI, pix: DCMPix,
                                     to target: ViewerController, copy: ROI, targetPix: DCMPix,
                                     placement: GuidedCopyPlacement, plan: GuidedCopyPlan) {
            guard placement.sourceTemporalIndex == origin.phase, placement.targetTemporalIndex == destination.phase,
                  let before = ViewerLesionSources.roi(roi,index:placement.sourceImageIndex,image:pix,
                                                       viewer:source,identity:origin),
                  let track = track(of:before),
                  let after = ViewerLesionSources.roi(copy,index:placement.targetImageIndex,image:targetPix,
                                                      viewer:target,identity:destination),
                  let event = LesionFollowUp.Derivation(origin:before.revision,destination:after.revision,
                    matrix:plan.transform.rowMajor,offsetMM:plan.offsetMM,
                    algorithm:plan.transform.algorithm+" "+plan.transform.version) else { return }
            copies.append((event,track))
        }

        /// The one lesion the source is of, also in a journal that still has
        /// the source under its former name.
        private func track(of source: FollowUpSource) -> UUID? {
            let matches = [source.revision.source,source.former?.source].compactMap { $0.flatMap { tracks[$0] } }
                .reduce(Set<UUID>()) { $0.union($1) }
            return matches.count == 1 ? matches.first : nil
        }

        @MainActor func apply(undo: Bool) {
            guard !copies.isEmpty else { return }
            let (first,second) = earlier ? (origin,destination) : (destination,origin)
            guard var journal = try? FollowUpJournal.links(first,dates.0,second,dates.1) else { return }
            for (event,track) in copies {
                if undo { journal.discardDerived(destination:event.destination.source) }
                else {
                    journal.propose(event,track:track,originIsEarlier:earlier,
                                    registration:lesionFingerprint(event.matrix.map { String($0) }))
                }
            }
            do { try FollowUpJournal.store.write(journal,FollowUpExam.links(first.exam,second.exam)) }
            catch { NSLog("---- follow-up: the links of a guided copy could not be written: %@",error.localizedDescription) }
        }
    }
}

struct FollowUpSource: Sendable {
    let item: LesionFollowUp.Observation
    let title: String
    let slice: Int
    var layerID: UUID?
    var focus: CGPoint?
    var anatomy: LandmarkRegistration.Anchor?
    var isAnatomicalStructure = false
    var sourceID: String?
    var legacyKey: String?
    var endpoints: [CGPoint]?
    /// What the source and its measurement were known by while the patient ID
    /// was part of them, as it is in what earlier versions stored; a mask,
    /// while its key counted the slices as the stack did.
    var former: LesionFollowUp.Revision?
    /// From the former keys and sources to those of now.
    static func renamed(_ entries: [FollowUpSource]) -> [String:String] {
        entries.reduce(into:[:]) { names, entry in
            guard let former = entry.former else { return }
            names[former.key] = entry.revision.key
            names[former.source] = entry.revision.source
        }
    }
    var revision: LesionFollowUp.Revision {
        // SEG and composite volumes keep their exact original revision contract.
        .init(key:item.key,source:sourceID ?? item.key,legacy:sourceID == nil ? item.key : legacyKey)
    }
    /// What the lists say of it; `image` is the number the viewer writes on
    /// its image, which `slice`, its index in the stack or in the mask, is not
    /// in a flipped series.
    func display(image: String) -> String {
        guard item.covered else {
            return "\(title) • \(item.method) • #\(image) • " + NSLocalizedString("Not assessable",comment:"")
        }
        let number = item.value.formatted(.number.precision(.fractionLength(0...3)))
        return "\(title) • \(item.method) • \(number) \(item.unit.rawValue) • #\(image)"
    }
}

@MainActor
enum ViewerLesionSources {
    typealias Vector = SIMD3<Double>

    static func field(in viewer: ViewerController?, phase: Int) -> LesionFollowUp.Field? {
        guard let images = viewer?.pixList(phase) as? [DCMPix], let first = images.first else { return nil }
        var direction = [Double](repeating:0,count:9)
        first.orientationDouble(&direction)
        let spacing = SIMD2(first.pixelSpacingX,first.pixelSpacingY)
        var origins = [Vector]()
        var thickness = Double.infinity
        for image in images {
            var other = [Double](repeating:0,count:9)
            image.orientationDouble(&other)
            guard image.isOriginDefined, image.frameofReferenceUID == first.frameofReferenceUID,
                  image.pwidth == first.pwidth, image.pheight == first.pheight,
                  abs(image.pixelSpacingX - spacing.x) < 0.0001, abs(image.pixelSpacingY - spacing.y) < 0.0001,
                  zip(direction,other).allSatisfy({ abs($0 - $1) < 0.0001 }) else { return nil }
            if image.sliceThickness > 0 { thickness = min(thickness,image.sliceThickness) }
            origins.append(Vector(image.originX,image.originY,image.originZ))
        }
        return LesionFollowUp.Field(origins:origins,row:Vector(direction[0],direction[1],direction[2]),
            column:Vector(direction[3],direction[4],direction[5]),pixels:[first.pwidth,first.pheight],
            spacing:spacing,minimumThickness:thickness)
    }

    private static func patient(_ pixel: CGPoint, _ pix: DCMPix) -> Vector? {
        guard pixel.x.isFinite, pixel.y.isFinite, pixel.x >= 0, pixel.y >= 0,
              pixel.x < CGFloat(pix.pwidth), pixel.y < CGFloat(pix.pheight),
              pix.isOriginDefined, pix.pixelSpacingX > 0, pix.pixelSpacingY > 0 else { return nil }
        var direction = [Float](repeating:0,count:9)
        pix.orientation(&direction)
        guard abs(simd_length(SIMD3(direction[6],direction[7],direction[8]))-1) < 0.001 else { return nil }
        var xyz = [Float](repeating:0,count:3)
        pix.convertX(Float(pixel.x),pixY:Float(pixel.y),toDICOMCoords:&xyz,pixelCenter:true)
        return Vector(Double(xyz[0]),Double(xyz[1]),Double(xyz[2]))
    }

    static func controls(_ left: [LandmarkRegistration.Anchor], _ right: [LandmarkRegistration.Anchor],
                         transform: RegistrationTransform) -> [LesionFollowUp.Control] {
        let before = Dictionary(grouping:left,by:\.code)
        let after = Dictionary(grouping:right,by:\.code)
        return Set(before.keys).intersection(after.keys).sorted().compactMap { key in
            guard let a = before[key], let b = after[key], a.count == 1, b.count == 1,
                  (0.75...1.33).contains(a[0].volume/b[0].volume) else { return nil }
            return .init(code:key,mapped:transform.apply(a[0].centroid),observed:b[0].centroid)
        }
    }

    static func roi(_ roi: ROI, index: Int, image: DCMPix, viewer: ViewerController,
                    identity: CTViewerIdentity) -> FollowUpSource? {
        guard roi.hasPhysicalScale, roi.pix === image, !roi.hidden else { return nil }
        let points = ROI.points(of:roi.points)
        let anchors: [CGPoint]
        let unit: LesionFollowUp.Unit
        let native: Double
        var legacyValue: Double?
        switch roi.type {
        case .tMesure:
            guard points.count == 2, !(roi is HorosVolumeLengthROI) else { return nil }
            anchors = points
            unit = .mm
            // The legacy API returns Float centimetres. Keep that exact
            // value for migration, but avoid a second rounding at cutoffs.
            legacyValue = Double(roi.mesureLength(nil))*10
            let spacing = roi.spacing(measuring:points[0],points[1])
            guard spacing.x > 0, spacing.y > 0 else { return nil }
            native = hypot((points[1].x-points[0].x)*spacing.x,(points[1].y-points[0].y)*spacing.y)
        case .tROI, .tOval, .tCPolygon, .tPencil, .tPlain:
            unit = .area
            native = Double(roi.roiArea())*100
            if roi.type == .tPlain {
                guard roi.textureWidth > 0, roi.textureHeight > 0 else { return nil }
                let x = Int(roi.textureUpLeftCornerX), y = Int(roi.textureUpLeftCornerY)
                anchors = [CGPoint(x:x,y:y), CGPoint(x:x+Int(roi.textureWidth)-1,y:y+Int(roi.textureHeight)-1)]
            } else if roi.type == .tROI || roi.type == .tOval {
                let r = roi.rect
                let half = roi.type == .tOval
                anchors = [CGPoint(x:r.origin.x-(half ? r.width : 0),y:r.origin.y-(half ? r.height : 0)),
                           CGPoint(x:r.origin.x+r.width,y:r.origin.y+r.height)]
            } else {
                guard points.count >= 3 else { return nil }
                anchors = points
            }
        default: return nil
        }
        let vertices = anchors.compactMap { patient($0,image) }
        guard let first = vertices.first, anchors.count == vertices.count, native > 0, native.isFinite else { return nil }
        let minimum = vertices.reduce(first,simd_min), maximum = vertices.reduce(first,simd_max)
        var extent = simd_max(maximum-minimum,SIMD3(repeating:max(0.1,min(image.pixelSpacingX,image.pixelSpacingY))))
        let name = roi.name ?? ""
        guard let frame = PresentationStateOverlay.frameNumber(frameInFile:image.frameNo),
              let sop = image.imageObj()?.sopInstanceUID(), !sop.isEmpty else { return nil }
        let held = roi.persistentID
        let ids = IsiXPluginHost.shared.identities
        _ = ids.id(of:roi,in:ids.id(of:viewer),at:.init(phase:identity.phase,slice:index))
        guard let id = roi.persistentID else { return nil }
        let sourceID = identity.exam.source(sop:sop,frame:frame,roi:id)
        let formerID = identity.exam.source(sop:sop,frame:frame,roi:id,formerPatient:identity.patient)
        var geometry = [String(describing:anchors),String(describing:first),String(describing:extent)]
        if roi.type == .tPlain, let bytes = roi.textureBuffer {
            let digest = SHA256.hash(data:Data(bytes:bytes,count:Int(roi.textureWidth)*Int(roi.textureHeight)))
            geometry.append(Data(digest).base64EncodedString())
        }
        let measurement = [String(roi.type.rawValue),String(native)]
        let original = [String(index),name,String(roi.type.rawValue),String(legacyValue ?? native),id.uuidString]
        let legacy = held == id ? lesionFingerprint(original + geometry) : nil
        let revision = measurement + geometry + vertices.map { String(describing:$0) }
        let key = lesionFingerprint([sourceID] + revision)
        let former = LesionFollowUp.Revision(key:lesionFingerprint([formerID] + revision),source:formerID)
        // Keep the native revision key. On an oblique plane a box's other
        // diagonal may span more of a patient axis than the stored diagonal.
        if anchors.count == 2, unit == .area {
            guard let a = patient(CGPoint(x:anchors[0].x,y:anchors[1].y),image),
                  let b = patient(CGPoint(x:anchors[1].x,y:anchors[0].y),image) else { return nil }
            extent = simd_max(extent,simd_abs(a - b))
        }
        let entry = LesionFollowUp.Observation(key:key,unit:unit,method:"ROI",
                                                value:native,center:(maximum+minimum)/2,extent:extent)
        return entry.valid ? FollowUpSource(item:entry,title:name,slice:index,sourceID:sourceID,
                                             legacyKey:legacy,endpoints:unit == .mm ? anchors : nil,former:former) : nil
    }

    static func rois(in viewer: ViewerController, phase: Int) -> [FollowUpSource] {
        guard let identity = CTViewerIdentity(viewer), identity.phase == phase,
              let images = viewer.pixList(phase) as? [DCMPix], let lists = viewer.roiList(phase),
              images.count == lists.count else { return [] }
        var groups = [ROIStructureLink.Group:[Int:[ROI]]]()
        var members = [ROIStructureLink.Group:[FollowUpSource]]()
        var items = [FollowUpSource]()
        for (index,pix) in images.enumerated() {
            guard let rois = lists[index] as? [ROI] else { continue }
            for r in rois {
                if r.type == .tPlain, let group = r.structureLink?.group(named:r.name) {
                    groups[group,default:[:]][index,default:[]].append(r)
                    if let source = roi(r,index:index,image:pix,viewer:viewer,identity:identity) { members[group,default:[]].append(source) }
                } else if let source = roi(r,index:index,image:pix,viewer:viewer,identity:identity) { items.append(source) }
            }
        }
        for (group,slices) in groups {
            guard let parts = members[group], parts.count == slices.values.reduce(0, { $0 + $1.count }),
                  let largest = parts.max(by: { $0.item.value < $1.item.value }) else { continue }
            if slices.count == 1 { items += parts; continue }
            guard slices.values.allSatisfy({ $0.count == 1 }) else { continue }
            let input = ROIGroupSlice.snapshot(slices,images:images,areaOf:{ Double($0.roiArea()) })
            let measurement = ROIGroupMeasurements.measure(input,origins:ROIGroupSlice.origins(images))
            // Slices without ROI leave part of the lesion out: no measure to compare with another exam's.
            guard measurement.volume > 0, measurement.gapCount == 0 else { continue }
            let low = parts.map { $0.item.center-$0.item.extent/2 }.reduce(largest.item.center,simd_min)
            let high = parts.map { $0.item.center+$0.item.extent/2 }.reduce(largest.item.center,simd_max)
            let key = lesionFingerprint([group.id.uuidString,String(measurement.volume)] + parts.map { $0.legacyKey ?? $0.item.key })
            let entry = LesionFollowUp.Observation(key:key,unit:.mL,method:"ROI 3D",value:measurement.volume,
                                                    center:(low+high)/2,extent:high-low)
            if entry.valid { items.append(.init(item:entry,title:group.name,slice:largest.slice)) }
        }
        let occurrences = Dictionary(grouping:items,by: { $0.item.key })
        return items.filter { occurrences[$0.item.key]?.count == 1 }.sorted { $0.slice < $1.slice }
    }

    static func masks(in viewer: ViewerController, phase: Int) -> [MaskLayer] {
        guard let owner = ViewerMaskLayers.existing(for:viewer), !owner.masksHidden else { return [] }
        return owner.layers().compactMap { descriptor in
            guard let layer = owner.hostLayer(descriptor.id.rawValue), layer.key.phase == phase, layer.isVisible,
                  owner.navigationImages(layer:layer) != nil else { return nil }
            return layer
        }
    }

    /// A label the panel lists: shown, and not one whose review is incomplete.
    nonisolated private static func listed(_ label: MaskLabel, of layer: MaskLayer) -> Bool {
        guard label.isVisible else { return false }
        if let review = layer.anatomyReview {
            return review.phase == layer.key.phase && review.followUpEligible(label:label.value)
        }
        return AnatomyMaskReview.kind(of:label) == nil && !AnatomyReviewRecord.isReviewedLabel(label)
    }

    /// The regular native grid of a mask, without gaps or tilt.
    nonisolated private static func placed(_ layer: MaskLayer) throws(LesionFollowUp.Stack.Refusal)
        -> (placement: MaskPlacement, dx: Double, dy: Double, dz: Double) {
        guard let grid = layer.placement, let dx = grid.columnSpacing, let dy = grid.rowSpacing,
              dx > 0, dy > 0, grid.orientation.count >= 6 else { throw .unplaced }
        let o = grid.orientation
        let stack = try LesionFollowUp.Stack(origins:grid.origins,row:Vector(o[0],o[1],o[2]),column:Vector(o[3],o[4],o[5]))
        return (grid,dx,dy,abs(stack.step))
    }

    /// One pass over each immutable mask volume, independent of labels.
    /// Throws when its slices do not allow volumetry: the lesions it may hold
    /// are then unknown, unlike those of a mask without any.
    nonisolated static func measure(_ layer: MaskLayer, frames: [MaskSourceSlice]?)
        throws(LesionFollowUp.Stack.Refusal) -> [FollowUpSource] {
        // A class is not a single lesion. Never fall back to one volume
        // or a shared Tracking UID, even for an unreadable review.
        if PulmonaryCandidates.containsNoduleLabel(layer) {
            guard PulmonaryCandidates.accepts(layer),
                  let label = layer.labels.first(where:{ $0.value == 2 && $0.isVisible }),
                  let frames else { return [] }
            let session: PulmonaryReviewSession
            do { session = try PulmonaryReviewSession.restored(layer:layer,frames:frames) }
            catch PulmonaryCandidates.Failure.geometry {
                _ = try placed(layer)
                throw .uneven
            } catch { return [] }
            return session.accepted.compactMap { candidate in
                guard candidate.volumeMM3 > 0, candidate.id.layer == layer.id,
                      candidate.id.revision == layer.voxelRevision, candidate.key == layer.key,
                      frames.indices.contains(candidate.slice), frames[candidate.slice] == candidate.source
                else { return nil }
                let item = LesionFollowUp.Observation(key:session.followUpKey(for:candidate),unit:.mL,method:"SEG 3D",
                    value:candidate.volumeMM3/1000,center:candidate.centerMM,extent:candidate.extentMM,
                    organ:"lung",covered:!candidate.touchesBoundary,allowsAbsenceInference:false)
                guard item.valid else { return nil }
                let title = "\(label.name) #\(candidate.id.seed+1)"
                return FollowUpSource(item:item,title:title,slice:candidate.slice,layerID:layer.id,
                                      focus:CGPoint(x:candidate.column,y:candidate.row))
            }
        }
        guard layer.labels.contains(where:{ listed($0,of:layer) }) else { return [] }
        let (grid,dx,dy,dz) = try placed(layer)
        guard let keys = MaskLesionKeys(layer) else { throw .unplaced }
        let o = grid.orientation
        let row = Vector(o[0],o[1],o[2]), column = Vector(o[3],o[4],o[5])
        let normal = simd_cross(row,column)
        let volume = layer.volume
        struct Region {
            var count = 0
            var sum = Vector.zero
            var touchesBoundary = false
            var low = Vector(repeating:.infinity)
            var high = Vector(repeating:-.infinity)
            var slice = 0
            var maximum = 0
        }
        var regions = Array(repeating:Region(),count:volume.storage.maximumLabel+1)
        var counts = Array(repeating:0,count:regions.count)
        let step = volume.bytesPerLabel
        for k in 0..<volume.slices {
            if Task.isCancelled { return [] }
            let data = volume.plane(k)
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for i in 0..<(volume.rows*volume.columns) {
                    let n = step == 1 ? Int(bytes[i]) : Int(bytes.loadUnaligned(fromByteOffset:2*i,as:UInt16.self))
                    if n == 0 { continue }
                    let p = grid.origins[k] + row*(Double(i%volume.columns)*dx) + column*(Double(i/volume.columns)*dy)
                    regions[n].count += 1
                    regions[n].sum += p
                    if k == 0 || k == volume.slices-1 || i%volume.columns == 0 ||
                        i%volume.columns == volume.columns-1 || i/volume.columns == 0 || i/volume.columns == volume.rows-1 {
                        regions[n].touchesBoundary = true
                    }
                    regions[n].low = simd_min(regions[n].low,p)
                    regions[n].high = simd_max(regions[n].high,p)
                    counts[n] += 1
                }
            }
            for label in layer.labels where counts[label.value] > 0 {
                let n = label.value
                if counts[n] > regions[n].maximum { regions[n].maximum = counts[n]; regions[n].slice = k }
                counts[n] = 0
            }
        }
        return layer.labels.compactMap { label in
            let r = regions[label.value]
            guard listed(label,of:layer), r.count > 0 else { return nil }
            let key = keys.key(for:label), formerKey = keys.formerKey(for:label)
            let extent = (r.high-r.low) + simd_abs(row)*dx + simd_abs(column)*dy + simd_abs(normal)*dz
            let entry = LesionFollowUp.Observation(key:key,unit:.mL,method:"SEG",value:Double(r.count)*dx*dy*dz/1000,
                                                    center:(r.high+r.low)/2,extent:extent,organ:label.type.map { $0.scheme+"."+$0.value },
                                                    trackingUID:layer.trackingUIDs[label.value],covered:!r.touchesBoundary,
                                                    contrast:layer.anatomyReview?.contrast.rawValue)
            guard entry.valid else { return nil }
            var result = FollowUpSource(item:entry,title:label.name,slice:r.slice,layerID:layer.id,
                                        former:LesionFollowUp.Revision(key:formerKey,source:formerKey))
            // CID 7150 distinguishes an anatomical structure from a
            // morphologically abnormal structure. Never use a target label,
            // its number, or free text to derive its registration.
            if label.category?.scheme == "SCT", label.category?.value == "91723000" {
                result.isAnatomicalStructure = true
                if let type = label.type, type.scheme == "SCT", !type.value.isEmpty,
                   !r.touchesBoundary, entry.value >= 1 {
                    result.anatomy = .init(code:type.value, centroid:r.sum / Double(r.count), volume:entry.value)
                }
            }
            return result
        }
    }
}
