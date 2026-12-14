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
@_spi(IsiXHost) import IsiXPluginKit
import IsiXROI
import IsiXSegmentation
import Synchronization

/// The identities the plugin API gives the application's objects: one
/// identifier per 2D viewer, kept for as long as the viewer lives, one per
/// ROI, which the ROI holds and archives, and the closed state of each
/// viewer. Keys are weak: an identity never keeps a viewer or a ROI alive.
@MainActor
final class IsiXObjectIdentities {
    typealias ROIPlace = ROIIdentityIndex<ROI>.Place

    private let viewerIDs = NSMapTable<ViewerController, NSUUID>.weakToStrongObjects()
    private let pixCommits = NSMapTable<DCMPix, NSNumber>.weakToStrongObjects()
    private var closed = Set<IsiXViewerID>()
    /// The ROIs of each open viewer a plugin was told of, by identifier.
    private var roiIndexes: [IsiXViewerID: ROIIdentityIndex<ROI>] = [:]
    /// What the host does when ROIs of a viewer were added or changed many
    /// at a time: it tells the plugins of each, without the notification
    /// per ROI that the application's own observers would get too.
    var batchObserver: (@MainActor (IsiXViewerID, [IsiXROIID], IsiXROIChange) -> Void)?
    /// The ROI and viewer identifiers of each ROI handed out, by the ROI's
    /// address. A ROI announces its removal from its own -dealloc, when
    /// neither the ROI nor the view it points to may be used: the address is
    /// all that is safe to read then.
    private var roiOwners: [UInt: (IsiXROIID, IsiXViewerID)] = [:]

    func id(of viewer: ViewerController) -> IsiXViewerID {
        if let known = viewerIDs.object(forKey: viewer) { return IsiXViewerID(rawValue: known as UUID) }
        let id = UUID()
        viewerIDs.setObject(id as NSUUID, forKey: viewer)
        return IsiXViewerID(rawValue: id)
    }

    func knownID(of viewer: ViewerController) -> IsiXViewerID? {
        viewerIDs.object(forKey: viewer).map { IsiXViewerID(rawValue: $0 as UUID) }
    }

    /// The identifier of a live ROI of the viewer `viewer`, found on the
    /// image at `place` when that is known.
    ///
    /// The ROI keeps the identifier it holds, which its archive gave it or
    /// an earlier call did. One that holds none takes the identifier of its
    /// tie to a ratio, or a new one. A ROI that holds the identifier of
    /// another ROI of the viewer is a copy made through the archive, and
    /// takes a new one.
    func id(of roi: ROI, in viewer: IsiXViewerID, at place: ROIPlace? = nil) -> IsiXROIID {
        let held = roi.persistentID
        let identifier = roiIndexes[viewer, default: ROIIdentityIndex()].identifier(
            of: roi, held: held, suggested: ROIPersistentIdentifier.identifier(tiedBy: roi.ratioLink), place: place,
            isPresent: { self.isPresent($0, in: viewer) })
        if held != identifier { roi.persistentID = identifier }
        let id = IsiXROIID(rawValue: identifier)
        roiOwners[Self.address(of: roi)] = (id, viewer)
        return id
    }

    /// Whether `roi` is in a list of the viewer `id` names.
    private func isPresent(_ roi: ROI, in id: IsiXViewerID) -> Bool {
        for case let viewer as ViewerController in viewerIDs.keyEnumerator().allObjects where knownID(of: viewer) == id {
            for phase in 0..<max(Int(viewer.maxMovieIndex()), 1) {
                for case let list? in IsiXViewerAdapter.roiLists(of: viewer, phase: phase) where list.indexOfObjectIdentical(to: roi) != NSNotFound {
                    return true
                }
            }
        }
        return false
    }

    /// The ROI of the viewer a plugin was told of under `id`, while it
    /// lives, and the image it was last found on.
    func knownROI(_ id: IsiXROIID, in viewer: IsiXViewerID) -> (roi: ROI, place: ROIPlace?)? {
        guard let index = roiIndexes[viewer], let roi = index.object(for: id.rawValue) else { return nil }
        return (roi, index.place(for: id.rawValue))
    }

    func note(_ place: ROIPlace, for id: IsiXROIID, in viewer: IsiXViewerID) {
        roiIndexes[viewer]?.note(place, for: id.rawValue)
    }

    static func address(of object: AnyObject) -> UInt {
        UInt(bitPattern: Unmanaged.passUnretained(object).toOpaque())
    }

    /// The identifiers handed out for the ROI at this address, if any.
    func owner(ofROIAt address: UInt) -> (IsiXROIID, IsiXViewerID)? { roiOwners[address] }

    func forgetROI(at address: UInt) {
        if let (id, viewer) = roiOwners[address] { roiIndexes[viewer]?.forget(id.rawValue, objectAt: address) }
        roiOwners[address] = nil
    }

    func markClosed(_ id: IsiXViewerID) {
        closed.insert(id)
        roiIndexes[id] = nil
    }

    func isClosed(_ id: IsiXViewerID) -> Bool { closed.contains(id) }

    /// How many times plugins committed pixels to this image.
    func commitCount(of pix: DCMPix) -> UInt64 { pixCommits.object(forKey: pix)?.uint64Value ?? 0 }

    func countCommit(to pix: DCMPix) {
        pixCommits.setObject(NSNumber(value: commitCount(of: pix) + 1), forKey: pix)
    }
}

/// A 2D viewer for plugins. It holds the viewer weakly and hands out copies
/// only: pixels are copied out of the image's buffer when read and copied
/// into it on commit, on the main actor, after checking that the buffer is
/// still the one that was read. No pointer into the viewer reaches a plugin.
@MainActor
final class IsiXViewerAdapter: IsiXViewerBackend {
    let viewerID: IsiXViewerID
    private weak var viewer: ViewerController?
    private let identities: IsiXObjectIdentities

    init(viewer: ViewerController, identities: IsiXObjectIdentities) {
        self.viewer = viewer
        self.identities = identities
        self.viewerID = identities.id(of: viewer)
    }

    var isOpen: Bool {
        guard let viewer, !identities.isClosed(viewerID) else { return false }
        return viewer.window != nil
    }

    private func openViewer() throws -> ViewerController {
        guard isOpen, let viewer else { throw IsiXPluginError.viewerClosed }
        return viewer
    }

    private func phaseCount(_ viewer: ViewerController) -> Int { max(Int(viewer.maxMovieIndex()), 1) }

    /// The ROIs of one image, as the viewer keeps them.
    typealias ROIList = NSMutableArray

    /// The viewer's lists of ROIs of a time point, one per image.
    static func roiLists(of viewer: ViewerController, phase: Int) -> [ROIList?] {
        ((viewer.roiList(phase) as NSArray?) ?? []).map { $0 as? ROIList }
    }

    private struct Located {
        let viewer: ViewerController
        let pix: DCMPix
        let slice: Int
        let phase: Int
        let rois: ROIList?
    }

    private func locate(slice: Int?, phase: Int?) throws -> Located {
        let viewer = try openViewer()
        let p = phase ?? Int(viewer.curMovieIndex())
        guard (0..<phaseCount(viewer)).contains(p) else { throw IsiXPluginError.phaseOutOfRange(p) }
        let list: NSMutableArray = viewer.pixList(p) ?? NSMutableArray()
        let s = slice ?? Int(viewer.imageView()?.curImage ?? 0)
        guard (0..<list.count).contains(s), let pix = list[s] as? DCMPix else { throw IsiXPluginError.sliceOutOfRange(s) }
        let lists = Self.roiLists(of: viewer, phase: p)
        return Located(viewer: viewer, pix: pix, slice: s, phase: p, rois: s < lists.count ? lists[s] : nil)
    }

    // MARK: series and images

    func seriesSummary() throws -> IsiXSeriesSummary {
        let viewer = try openViewer()
        let series = viewer.currentSeries()
        return IsiXSeriesSummary(sliceCount: (viewer.pixList(Int(viewer.curMovieIndex())) ?? NSMutableArray()).count,
                                 phaseCount: phaseCount(viewer),
                                 currentSlice: Int(viewer.imageView()?.curImage ?? 0),
                                 currentPhase: Int(viewer.curMovieIndex()),
                                 studyInstanceUID: viewer.currentStudy()?.studyInstanceUID,
                                 seriesInstanceUID: series?.seriesDICOMUID ?? series?.seriesInstanceUID,
                                 seriesDescription: series?.seriesDescription ?? series?.name,
                                 modality: series?.modality)
    }

    func currentPosition() throws -> IsiXSlicePosition {
        let viewer = try openViewer()
        return IsiXSlicePosition(slice: Int(viewer.imageView()?.curImage ?? 0), phase: Int(viewer.curMovieIndex()))
    }

    func setCurrentSlice(_ slice: Int) throws {
        let located = try locate(slice: slice, phase: nil)
        let viewer = located.viewer
        // The viewer's image index counts from the other end when the series is shown flipped.
        let count = Int(viewer.getNumberOfImages())
        let flipped = viewer.imageView()?.flippedData ?? false
        viewer.setImageIndex(flipped ? count - 1 - located.slice : located.slice)
    }

    func setCurrentPhase(_ phase: Int) throws {
        let viewer = try openViewer()
        guard (0..<phaseCount(viewer)).contains(phase) else { throw IsiXPluginError.phaseOutOfRange(phase) }
        viewer.setMovieIndex(Int16(phase))
    }

    /// Identifies the image's buffer as it is now: the image object, its
    /// buffer's address and the commits made to it.
    private func token(of pix: DCMPix) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for value in [UInt64(UInt(bitPattern: ObjectIdentifier(pix).hashValue)),
                      UInt64(UInt(bitPattern: pix.fImage)), identities.commitCount(of: pix),
                      UInt64(bitPattern: Int64(pix.pwidth)), UInt64(bitPattern: Int64(pix.pheight)), pix.isRGB ? 1 : 0] {
            hash = (hash ^ value) &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    static func geometry(of pix: DCMPix) -> IsiXImageGeometry {
        var cosines = [Double](repeating: 0, count: 9)
        pix.orientationDouble(&cosines)
        var row = IsiXVector3(x: cosines[0], y: cosines[1], z: cosines[2])
        var column = IsiXVector3(x: cosines[3], y: cosines[4], z: cosines[5])
        // Without an orientation the image lies in the axial plane, as the
        // application draws and converts it.
        if row.length == 0 || column.length == 0 {
            row = IsiXVector3(x: 1, y: 0, z: 0)
            column = IsiXVector3(x: 0, y: 1, z: 0)
        }
        return IsiXImageGeometry(columns: Int(pix.pwidth), rows: Int(pix.pheight),
                                 columnSpacing: pix.pixelSpacingX, rowSpacing: pix.pixelSpacingY,
                                 imagePosition: IsiXVector3(x: pix.originX, y: pix.originY, z: pix.originZ),
                                 rowDirection: row, columnDirection: column,
                                 sliceThickness: pix.sliceThickness, sliceInterval: pix.sliceInterval,
                                 sliceLocation: pix.sliceLocation)
    }

    func image(slice: Int?, phase: Int?) throws -> IsiXImage {
        let located = try locate(slice: slice, phase: phase)
        let pix = located.pix
        let width = Int(pix.pwidth), height = Int(pix.pheight)
        guard width > 0, height > 0, let buffer = pix.fImage else { throw IsiXPluginError.hostFailure("The image has no pixels.") }
        let pixels: IsiXPixelData
        if pix.isRGB {
            // ARGB in memory, 8 bits each; the plugin gets RGBA.
            let argb = UnsafeRawPointer(buffer).assumingMemoryBound(to: UInt8.self)
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            for index in 0..<(width * height) {
                rgba[index * 4] = argb[index * 4 + 1]
                rgba[index * 4 + 1] = argb[index * 4 + 2]
                rgba[index * 4 + 2] = argb[index * 4 + 3]
                rgba[index * 4 + 3] = argb[index * 4]
            }
            pixels = .rgba8(try IsiXPixelBuffer(width: width, height: height, channels: 4, samples: rgba))
        } else {
            pixels = .float32(try IsiXPixelBuffer(width: width, height: height,
                                                  samples: Array(UnsafeBufferPointer(start: buffer, count: width * height))))
        }
        return IsiXImage(version: IsiXImageVersion(viewer: viewerID, slice: located.slice, phase: located.phase, token: token(of: pix)),
                         geometry: Self.geometry(of: pix), attributes: attributes(of: located), pixels: pixels)
    }

    private func attributes(of located: Located) -> IsiXImageAttributes {
        let pix = located.pix
        // The image's own series and study: the phases of a 4D viewer may be
        // series of their own, and the viewer's are those of the phase shown.
        let series = pix.imageObj()?.series ?? located.viewer.currentSeries()
        return IsiXImageAttributes(
            modality: pix.modalityString ?? series?.modality,
            studyInstanceUID: series?.study?.studyInstanceUID ?? located.viewer.currentStudy()?.studyInstanceUID,
            seriesInstanceUID: series?.seriesDICOMUID ?? series?.seriesInstanceUID,
            sopInstanceUID: pix.imageObj()?.sopInstanceUID(),
            echoTime: pix.echotime.flatMap { Double($0) },
            repetitionTime: pix.repetitiontime.flatMap { Double($0) },
            // The image's own acquisition time; without one (it is kept only
            // for some modalities), the date and time the database filed the
            // image under: acquisition, else content, series or study.
            acquisitionDate: (pix.value(forKey: "acquisitionTime") as? Date) ?? pix.imageObj()?.date,
            rescaleSlope: Double(pix.slope), rescaleIntercept: Double(pix.offset), isSUV: pix.suvConverted)
    }

    func attributes(slice: Int?, phase: Int?) throws -> IsiXImageAttributes {
        attributes(of: try locate(slice: slice, phase: phase))
    }

    func geometry(slice: Int?, phase: Int?) throws -> IsiXImageGeometry {
        Self.geometry(of: try locate(slice: slice, phase: phase).pix)
    }

    func windowLevel() throws -> IsiXWindowLevel {
        let viewer = try openViewer()
        return IsiXWindowLevel(center: Double(viewer.curWL()), width: Double(viewer.curWW()))
    }

    func setWindowLevel(_ windowLevel: IsiXWindowLevel) throws {
        let viewer = try openViewer()
        viewer.setWL(Float(windowLevel.center), ww: Float(windowLevel.width))
    }

    func commit(_ pixels: IsiXPixelData, replacing version: IsiXImageVersion) throws {
        guard version.viewer == viewerID else { throw IsiXPluginError.staleImage }
        let located = try locate(slice: version.slice, phase: version.phase)
        let pix = located.pix
        guard version.hostToken == token(of: pix), let buffer = pix.fImage else { throw IsiXPluginError.staleImage }
        let width = Int(pix.pwidth), height = Int(pix.pheight)
        switch pixels {
        case .float32(let new):
            guard !pix.isRGB, new.width == width, new.height == height, new.channels == 1 else { throw IsiXPluginError.dimensionMismatch }
            new.withUnsafeBufferPointer { source in
                buffer.update(from: source.baseAddress!, count: width * height)
            }
        case .rgba8(let new):
            guard pix.isRGB, new.width == width, new.height == height, new.channels == 4 else { throw IsiXPluginError.dimensionMismatch }
            let argb = UnsafeMutableRawPointer(buffer).assumingMemoryBound(to: UInt8.self)
            new.withUnsafeBufferPointer { rgba in
                for index in 0..<(width * height) {
                    argb[index * 4] = rgba[index * 4 + 3]
                    argb[index * 4 + 1] = rgba[index * 4]
                    argb[index * 4 + 2] = rgba[index * 4 + 1]
                    argb[index * 4 + 3] = rgba[index * 4 + 2]
                }
            }
        @unknown default:
            throw IsiXPluginError.dimensionMismatch
        }
        identities.countCommit(to: pix)
        pix.computePixMinPixMax()
        pix.needToCompute8bitRepresentation = true
        located.viewer.needsDisplayUpdate()
    }

    /// A new viewer with copies of the source images whose pixels are the
    /// plugin's, all in one buffer the viewer owns, as the application's own
    /// computed series are opened: the copies keep the sources' geometry,
    /// patient and study, and the files of the sources stand for them.
    func openDerivedSeries(_ series: IsiXDerivedSeries) throws -> any IsiXViewerBackend {
        let viewer = try openViewer()
        var sources: [(pix: DCMPix, file: Any)] = []
        for image in series.images {
            let located = try locate(slice: image.sourceSlice, phase: image.sourcePhase)
            let pix = located.pix
            guard !pix.isRGB, image.pixels.channels == 1, image.pixels.width == Int(pix.pwidth),
                  image.pixels.height == Int(pix.pheight) else { throw IsiXPluginError.dimensionMismatch }
            let files: NSMutableArray = viewer.fileList(located.phase) ?? NSMutableArray()
            guard located.slice < files.count else { throw IsiXPluginError.hostFailure("The source image has no file.") }
            sources.append((pix, files[located.slice]))
        }
        let total = series.images.reduce(0) { $0 + $1.pixels.samples.count }
        guard let volume = NSMutableData(length: total * MemoryLayout<Float>.size) else {
            throw IsiXPluginError.hostFailure("There is not enough memory for the derived series.")
        }
        var destination = volume.mutableBytes.assumingMemoryBound(to: Float.self)
        let pixList = NSMutableArray(capacity: series.images.count)
        let fileList = NSMutableArray(capacity: series.images.count)
        for (index, (image, source)) in zip(series.images, sources).enumerated() {
            image.pixels.withUnsafeBufferPointer { samples in
                destination.update(from: samples.baseAddress!, count: samples.count)
            }
            guard let copy = source.pix.copy() as? DCMPix else { throw IsiXPluginError.hostFailure("The source image could not be copied.") }
            copy.fImage = destination
            copy.tot = series.images.count
            copy.frameNo = index
            copy.id = index
            copy.computePixMinPixMax()
            pixList.add(copy)
            fileList.add(source.file)
            destination += image.pixels.samples.count
        }
        // The copies point into `volume`, so the viewer has to receive that
        // same NSMutableData: the message is sent through the method's
        // implementation with the NSData itself, because the Swift bridge of a
        // Data parameter does not promise to hand that object back. The
        // window keeps its controller, and releases it when it closes.
        typealias NewWindow = @convention(c) (AnyObject, Selector, NSMutableArray, NSMutableArray, NSData) -> Unmanaged<ViewerController>
        let selector = NSSelectorFromString("newWindow:::")
        let send = unsafeBitCast(viewer.method(for: selector), to: NewWindow.self)
        let created = send(viewer, selector, pixList, fileList, volume).takeUnretainedValue()
        // The copies still name the sources' files, but their pixels are the
        // plugin's: marked post-processed, the viewer's Revert Series and a
        // volume window's Revert and Tab do not read those files over them.
        created.setPostprocessed(true)
        created.needsDisplayUpdate()
        if let level = series.windowLevel {
            created.setWL(Float(level.center), ww: Float(level.width))
        } else {
            created.imageView()?.setWLWW(0, 0)
        }
        return IsiXViewerAdapter(viewer: created, identities: identities)
    }

    // MARK: ROIs

    private static let kinds: [(ToolMode, IsiXROIKind)] = [
        (.t2DPoint, .point), (.tMesure, .line), (.tROI, .rectangle), (.tOval, .oval), (.tCPolygon, .polygon),
        (.tOPolygon, .polyline), (.tAngle, .angle), (.tText, .text), (.tPlain, .brush),
    ]

    private static func kind(of mode: ToolMode) -> IsiXROIKind {
        kinds.first { $0.0 == mode }?.1 ?? .other
    }

    /// The application keeps ROI points with pixel centres at half
    /// coordinates; the plugin API puts them at whole ones, as DICOM does.
    private static func pixelPoint(_ point: NSPoint) -> IsiXPixelPoint {
        IsiXPixelPoint(x: Double(point.x) - 0.5, y: Double(point.y) - 0.5)
    }

    private static func hostPoint(_ point: IsiXPixelPoint) -> NSPoint {
        NSPoint(x: point.x + 0.5, y: point.y + 0.5)
    }

    /// The application keeps each colour component with 16 bits.
    static func hostColor(_ color: IsiXROIColor) -> RGBColor {
        func component(_ value: Double) -> UInt16 { UInt16((min(max(value, 0), 1) * 65535).rounded()) }
        return RGBColor(red: component(color.red), green: component(color.green), blue: component(color.blue))
    }

    static func pluginColor(_ color: RGBColor) -> IsiXROIColor {
        IsiXROIColor(red: Double(color.red) / 65535, green: Double(color.green) / 65535, blue: Double(color.blue) / 65535)
    }

    /// Gives the ROI a plugin's colour and opacity; nil keeps what it has. The
    /// ROI alone changes: the colour and opacity of the next ROI the user
    /// draws stay as they were.
    static func applyStyle(color: IsiXROIColor?, opacity: Double?, to roi: ROI) {
        if let color { roi.setColor(hostColor(color), globally: false) }
        if let opacity { roi.setOpacity(Float(opacity), globally: false) }
    }

    func snapshot(_ roi: ROI, slice: Int, phase: Int, pix: DCMPix, geometry known: IsiXImageGeometry? = nil) -> IsiXROI {
        let kind = Self.kind(of: roi.type)
        var points: [IsiXPixelPoint]
        switch kind {
        case .point, .text:
            // A text's rect has its middle for origin.
            points = [Self.pixelPoint(roi.rect.origin)]
        case .rectangle, .oval:
            // An oval's rect is its centre and radii, a rectangle's its origin and size.
            let corners = ROIBoundingBox.corners(of: roi.rect, oval: kind == .oval)
            points = [Self.pixelPoint(corners.lower), Self.pixelPoint(corners.upper)]
        default:
            points = ((roi.points as NSArray?) ?? []).compactMap { ($0 as? MyPoint).map { Self.pixelPoint($0.point) } }
        }
        let geometry = known ?? Self.geometry(of: pix)
        var patientPoints = points.map { geometry.patientPoint(of: $0) }
        if let vertices = ViewerROIInterchange.patientVertices(of: roi) {
            // A Length between slices and a path through the volume are
            // their points in the patient. Their points on an image are
            // redone as it is drawn, for the image shown then: the plugin
            // is given the patient's, and where each falls on this image.
            patientPoints = vertices.map { IsiXVector3(x: $0[0], y: $0[1], z: $0[2]) }
            let shown = patientPoints.map { geometry.pixelPoint(of: $0) }
            if shown.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) { points = shown }
        }
        let selected = roi.roImode == Int(ROI_selected) || roi.roImode == Int(ROI_selectedModify)
        let id = identities.id(of: roi, in: viewerID, at: Place(phase: phase, slice: slice))
        return IsiXROI(id: id, kind: kind, name: roi.name ?? "", comment: roi.comments ?? "",
                       slice: slice, phase: phase, points: points, patientPoints: patientPoints,
                       isSelected: selected, showsTextBox: roi.displayTextualData,
                       color: Self.pluginColor(roi.rgbcolor), opacity: Double(roi.opacity),
                       group: Self.isGrouped(roi) ? IsiXROIGroup(rawValue: roi.groupID) : nil, isLocked: roi._locked, isHidden: roi._hidden)
    }

    private typealias Place = IsiXObjectIdentities.ROIPlace

    private static func isGrouped(_ roi: ROI) -> Bool { roi.groupID != ROIGroups.ungrouped }

    /// Gives the ROI a plugin's comment, group, lock and hidden state; nil
    /// keeps what it has. The hidden state is set without the redraw its
    /// setter asks of the ROI's view: the caller redraws the viewer once.
    private static func applyAttributes(comment: String?, group: IsiXROIGroup?, isLocked: Bool?, isHidden: Bool?, to roi: ROI) {
        if let comment {
            roi.comments = comment
            // A text shows its comment under its name: its string and frame follow both.
            if roi.type == .tText { roi.setNameValue(roi.nameString) }
        }
        if let group { roi.groupID = group.rawValue }
        if let isLocked { roi.locked = isLocked }
        if let isHidden {
            roi._hidden = isHidden
            // A hidden ROI sleeps.
            if isHidden, roi.roImode != Int(ROI_sleep) { roi.roImode = Int(ROI_sleep) }
        }
    }

    /// The tool and the shape of the kinds a plugin gives points to.
    private static func shape(of kind: IsiXROIKind) -> (mode: ToolMode, shape: ROIDraftRules.Shape)? {
        switch kind {
        case .point: return (.t2DPoint, .point)
        case .line: return (.tMesure, .line)
        case .rectangle: return (.tROI, .rectangle)
        case .oval: return (.tOval, .oval)
        case .polygon: return (.tCPolygon, .polygon)
        case .polyline: return (.tOPolygon, .polyline)
        case .angle: return (.tAngle, .angle)
        case .text: return (.tText, .text)
        default: return nil
        }
    }

    /// The points a plugin gives a ROI of `kind`: as many as its shape
    /// takes, each finite.
    private static func check(_ points: [IsiXPixelPoint], of kind: IsiXROIKind, shape: ROIDraftRules.Shape) throws {
        guard ROIDraftRules.pointCount(of: shape).contains(points.count) else {
            throw IsiXPluginError.invalidROI("A \(kind) ROI takes \(ROIDraftRules.pointCountText(of: shape)) points.")
        }
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { throw IsiXPluginError.invalidROI("A point is not finite.") }
    }

    func rois(slice: Int?, phase: Int?) throws -> [IsiXROI] {
        let located = try locate(slice: slice, phase: phase)
        let geometry = Self.geometry(of: located.pix)
        return ((located.rois as NSArray?) ?? []).compactMap { $0 as? ROI }
            .map { snapshot($0, slice: located.slice, phase: located.phase, pix: located.pix, geometry: geometry) }
    }

    /// The ROI of a draft, on its image and in no list yet.
    private func make(_ draft: IsiXROIDraft, on located: Located) throws -> ROI {
        if let group = draft.group, group != .none, !ROIDraftRules.isGroup(group.rawValue) {
            throw IsiXPluginError.invalidROI("The group is not a number.")
        }
        return draft.kind == .brush ? try makeBrush(draft, on: located) : try makeShape(draft, on: located)
    }

    private func makeShape(_ draft: IsiXROIDraft, on located: Located) throws -> ROI {
        guard let (mode, shape) = Self.shape(of: draft.kind) else { throw IsiXPluginError.unsupportedROIKind(draft.kind) }
        try Self.check(draft.points, of: draft.kind, shape: shape)
        let pix = located.pix
        guard let roi = ROI(type: mode, Float(pix.pixelSpacingX), Float(pix.pixelSpacingY), DCMPix.originCorrected(accordingToOrientation: pix)) else {
            throw IsiXPluginError.hostFailure("The ROI could not be created.")
        }
        let points = draft.points.map(Self.hostPoint)
        switch draft.kind {
        case .point:
            roi.rect = NSRect(origin: points[0], size: .zero)
        case .text:
            // The frame of a text follows its string; its middle is the point.
            roi.rect = NSRect(origin: points[0], size: roi.rect.size)
        case .rectangle, .oval:
            roi.rect = ROIBoundingBox.rect(corner: points[0], corner: points[1], oval: draft.kind == .oval)
        default:
            for point in points { roi.addPoint(point) }
        }
        if let name = draft.name { roi.name = name }
        Self.applyStyle(color: draft.color, opacity: draft.opacity, to: roi)
        Self.applyAttributes(comment: draft.comment, group: draft.group, isLocked: draft.isLocked, isHidden: draft.isHidden, to: roi)
        roi.pix = pix
        return roi
    }

    /// A brush ROI of the mask's pixels that fall inside the image, as the
    /// application's own segmentation makes one.
    private func makeBrush(_ draft: IsiXROIDraft, on located: Located) throws -> ROI {
        guard let mask = draft.mask, draft.points.isEmpty else {
            throw IsiXPluginError.invalidROI("A brush ROI takes a mask and no points.")
        }
        let pix = located.pix
        let left = max(mask.column, 0), top = max(mask.row, 0)
        let right = min(mask.column + mask.width, Int(pix.pwidth)), bottom = min(mask.row + mask.height, Int(pix.pheight))
        guard right > left, bottom > top else { throw IsiXPluginError.invalidROI("The mask has no pixel inside the image.") }
        var clipped = [UInt8](repeating: 0, count: (right - left) * (bottom - top))
        for row in top..<bottom {
            let source = (row - mask.row) * mask.width + (left - mask.column)
            let target = (row - top) * (right - left)
            for column in 0..<(right - left) where mask.values[source + column] != 0 { clipped[target + column] = 255 }
        }
        let made = clipped.withUnsafeMutableBufferPointer { buffer in
            ROI(texture: buffer.baseAddress, textWidth: Int32(right - left), textHeight: Int32(bottom - top),
                textName: draft.name ?? ROI.defaultName() ?? "", positionX: Int32(left), positionY: Int32(top),
                spacingX: Float(pix.pixelSpacingX), spacingY: Float(pix.pixelSpacingY),
                imageOrigin: DCMPix.originCorrected(accordingToOrientation: pix))
        }
        guard let roi = made else { throw IsiXPluginError.hostFailure("The ROI could not be created.") }
        if roi.reduceTextureIfPossible() { throw IsiXPluginError.invalidROI("The mask has no pixel inside the image.") }
        roi.sliceThickness = pix.sliceThickness
        Self.applyStyle(color: draft.color, opacity: draft.opacity, to: roi)
        Self.applyAttributes(comment: draft.comment, group: draft.group, isLocked: draft.isLocked, isHidden: draft.isHidden, to: roi)
        roi.pix = pix
        return roi
    }

    func addROI(_ draft: IsiXROIDraft) throws -> IsiXROI {
        let located = try locate(slice: draft.slice, phase: draft.phase)
        guard let list = located.rois else { throw IsiXPluginError.sliceOutOfRange(located.slice) }
        let roi = try make(draft, on: located)
        let view = located.viewer.imageView()
        view?.roiSet(roi)
        list.add(roi)
        // As the view announces a ROI the user drew, then the change.
        NotificationCenter.default.post(name: .OsirixAddROI, object: view,
                                        userInfo: ["ROI": roi, "sliceNumber": NSNumber(value: located.slice)])
        NotificationCenter.default.post(name: .OsirixROIChange, object: roi)
        located.viewer.needsDisplayUpdate()
        return snapshot(roi, slice: located.slice, phase: located.phase, pix: located.pix)
    }

    // MARK: ROIs many at a time

    /// Makes every ROI before any enters its list, so that a draft refused
    /// leaves the series as it was, and makes them silent: a ROI tells of
    /// itself when it is made and when it is named, and each of those
    /// notices is read by every observer of the application. The lists are
    /// then announced as changed, once.
    func addROIs(_ drafts: [IsiXROIDraft]) throws -> [IsiXROI] {
        let viewer = try openViewer()
        var places: [[Int?]: Located] = [:]
        let made: [(roi: ROI, located: Located)] = try ROI.changingQuietly {
            try drafts.map { draft in
                let key = [draft.slice, draft.phase]
                let located = try places[key] ?? self.locate(slice: draft.slice, phase: draft.phase)
                places[key] = located
                guard located.rois != nil else { throw IsiXPluginError.sliceOutOfRange(located.slice) }
                return (try self.make(draft, on: located), located)
            }
        }
        // One plugin batch is one edit. A rejected draft must leave both
        // the ROI lists and the viewer's undo/redo history untouched.
        guard !made.isEmpty else { return [] }
        viewer.add(toUndoQueue: "roi")
        let view = viewer.imageView()
        for (roi, located) in made {
            view?.roiSet(roi)
            located.rois?.add(roi)
        }
        var geometries: [Place: IsiXImageGeometry] = [:]
        let added = made.map { roi, located in
            let place = Place(phase: located.phase, slice: located.slice)
            let geometry = geometries[place] ?? Self.geometry(of: located.pix)
            geometries[place] = geometry
            return snapshot(roi, slice: located.slice, phase: located.phase, pix: located.pix, geometry: geometry)
        }
        announce(.added, of: added.map(\.id), in: viewer)
        return added
    }

    /// Tells of ROIs added or changed together: the application once, by a
    /// change that names no ROI, which is how it is told of brushes resliced
    /// together and makes each list of ROIs read again; the plugins of each
    /// ROI; and the viewer, which redraws once.
    private func announce(_ change: IsiXROIChange, of ids: [IsiXROIID], in viewer: ViewerController) {
        guard !ids.isEmpty else { return }
        NotificationCenter.default.post(name: .OsirixROIChange, object: nil)
        identities.batchObserver?(viewerID, ids, change)
        viewer.needsDisplayUpdate()
    }

    /// A ROI where it is in the viewer.
    private struct Found {
        let roi: ROI
        let list: ROIList
        let place: Place
    }

    /// A ROI as the criteria see it. Its lock is its own: the application
    /// also treats a hidden ROI as locked, which is not what a plugin set.
    /// Its tool is given as the number of its
    /// kind's tool, so that every tool a plugin sees as `other` is one.
    private static func facts(of roi: ROI) -> ROIBatchCriteria.Facts {
        ROIBatchCriteria.Facts(group: roi.groupID, name: roi.name ?? "", tool: toolNumber(of: kind(of: roi.type)),
                               isLocked: roi._locked, isHidden: roi._hidden)
    }

    private static func toolNumber(of kind: IsiXROIKind) -> Int {
        kinds.first { $0.1 == kind }.map { Int($0.0.rawValue) } ?? -1
    }

    /// The ROIs a query names, by phase, slice and place in their list. A
    /// query by identifier looks each ROI up; any other walks the lists of
    /// the images it allows, without making a copy of any ROI.
    private func find(matching query: IsiXROIQuery, in viewer: ViewerController) -> [Found] {
        let criteria = ROIBatchCriteria(group: query.group?.rawValue, name: query.name, namePrefix: query.namePrefix,
                                        tools: query.kinds.map { Set($0.map(Self.toolNumber(of:))) }, slices: query.slices, phase: query.phase,
                                        isLocked: query.isLocked, isHidden: query.isHidden)
        if let ids = query.ids {
            let found: [(Found, Int)] = ids.compactMap { id in
                guard let (roi, list, located) = try? find(id) else { return nil }
                guard criteria.includes(phase: located.phase, slice: located.slice), criteria.matches(Self.facts(of: roi)) else { return nil }
                return (Found(roi: roi, list: list, place: Place(phase: located.phase, slice: located.slice)), list.indexOfObjectIdentical(to: roi))
            }
            return found.sorted { ($0.0.place.phase, $0.0.place.slice, $0.1) < ($1.0.place.phase, $1.0.place.slice, $1.1) }.map(\.0)
        }
        var found: [Found] = []
        for phase in criteria.phases(among: phaseCount(viewer)) {
            let lists = Self.roiLists(of: viewer, phase: phase)
            for slice in criteria.slices(among: lists.count) {
                guard let list = lists[slice] else { continue }
                for case let roi as ROI in list where criteria.matches(Self.facts(of: roi)) {
                    found.append(Found(roi: roi, list: list, place: Place(phase: phase, slice: slice)))
                }
            }
        }
        return found
    }

    func rois(matching query: IsiXROIQuery) throws -> [IsiXROI] {
        let viewer = try openViewer()
        var images: [Place: (DCMPix, IsiXImageGeometry)] = [:]
        return try find(matching: query, in: viewer).map { found in
            let image: (DCMPix, IsiXImageGeometry)
            if let known = images[found.place] {
                image = known
            } else {
                let pix = try locate(slice: found.place.slice, phase: found.place.phase).pix
                image = (pix, Self.geometry(of: pix))
                images[found.place] = image
            }
            return snapshot(found.roi, slice: found.place.slice, phase: found.place.phase, pix: image.0, geometry: image.1)
        }
    }

    func updateROIs(matching query: IsiXROIQuery, _ update: IsiXROIUpdate) throws -> Int {
        guard update.points == nil, update.kind == nil else {
            throw IsiXPluginError.invalidROI("Points and a kind are given to one ROI, with updateROI.")
        }
        if let group = update.group, group != .none, !ROIDraftRules.isGroup(group.rawValue) {
            throw IsiXPluginError.invalidROI("The group is not a number.")
        }
        let viewer = try openViewer()
        let found = find(matching: query, in: viewer)
        try ROI.changingQuietly {
            for item in found {
                Self.applyStyle(color: update.color, opacity: update.opacity, to: item.roi)
                Self.applyFields(of: update, to: item.roi)
            }
        }
        announce(.modified, of: found.map { identities.id(of: $0.roi, in: viewerID, at: $0.place) }, in: viewer)
        return found.count
    }

    /// Each ROI says that it leaves, as when the user deletes the ROIs of a
    /// series: a window that shows one closes, and a plugin told of one
    /// learns that it is gone. The lists are then emptied of them, and the
    /// application is told once that ROIs left and redraws once.
    ///
    /// Each ROI is told of once. A ROI says that it leaves again as it is
    /// deallocated, which doubled the notices of a removal of thousands: the
    /// ROIs found are let go here, with what the notices autoreleased, while
    /// those that are deallocated stay silent.
    func removeROIs(matching query: IsiXROIQuery) throws -> Int {
        let viewer = try openViewer()
        var found = find(matching: query, in: viewer)
        let count = found.count
        guard count > 0 else { return 0 }
        ROI.releasingAnnounced {
            autoreleasepool {
                take(found, out: viewer, together: true)
                found = []
            }
        }
        return count
    }

    /// Takes ROIs out of their lists. `together` also tells the application
    /// that ROIs left lists, which the removal of one ROI never did.
    private func take(_ found: [Found], out viewer: ViewerController, together: Bool) {
        for item in found { NotificationCenter.default.post(name: .OsirixRemoveROI, object: item.roi) }
        // By identity, from the last of each list: an observer of a removal
        // may have taken other ROIs out of the same list.
        var leaving: [ObjectIdentifier: (list: ROIList, rois: Set<ObjectIdentifier>)] = [:]
        for item in found {
            leaving[ObjectIdentifier(item.list), default: (item.list, [])].rois.insert(ObjectIdentifier(item.roi))
        }
        for (list, rois) in leaving.values {
            for index in stride(from: list.count - 1, through: 0, by: -1) where rois.contains(ObjectIdentifier(list[index] as AnyObject)) {
                list.removeObject(at: index)
            }
        }
        if together { NotificationCenter.default.post(name: .OsirixROIRemovedFromArray, object: nil) }
        viewer.needsDisplayUpdate()
    }

    func roi(withID id: IsiXROIID) throws -> IsiXROI {
        let (roi, _, located) = try find(id)
        return snapshot(roi, slice: located.slice, phase: located.phase, pix: located.pix)
    }

    private func roiList(at place: Place, of viewer: ViewerController) -> ROIList? {
        guard (0..<phaseCount(viewer)).contains(place.phase) else { return nil }
        let lists = Self.roiLists(of: viewer, phase: place.phase)
        return lists.indices.contains(place.slice) ? lists[place.slice] : nil
    }

    /// Where a ROI of this viewer is, by its identifier: on the image it was
    /// last found on, which is one list to look in; else wherever the ROI a
    /// plugin was told of under the identifier has gone; else, for an
    /// identifier kept from another session or put back by an undo, the ROI
    /// of the series that holds it.
    private func find(_ id: IsiXROIID) throws -> (ROI, ROIList, Located) {
        let viewer = try openViewer()
        let known = identities.knownROI(id, in: viewerID)
        if let known, let place = known.place, let list = roiList(at: place, of: viewer),
           list.indexOfObjectIdentical(to: known.roi) != NSNotFound {
            return (known.roi, list, try locate(slice: place.slice, phase: place.phase))
        }
        for phase in 0..<phaseCount(viewer) {
            for (slice, entry) in Self.roiLists(of: viewer, phase: phase).enumerated() {
                guard let list = entry else { continue }
                for case let roi as ROI in list {
                    let place = Place(phase: phase, slice: slice)
                    if let known, roi === known.roi {
                        identities.note(place, for: id, in: viewerID)
                        return (roi, list, try locate(slice: slice, phase: phase))
                    }
                    let held = roi.persistentID ?? ROIPersistentIdentifier.identifier(tiedBy: roi.ratioLink)
                    if held == id.rawValue, identities.id(of: roi, in: viewerID, at: place) == id {
                        return (roi, list, try locate(slice: slice, phase: phase))
                    }
                }
            }
        }
        throw IsiXPluginError.roiNotFound
    }

    func removeROI(_ id: IsiXROIID) throws {
        let (roi, list, located) = try find(id)
        take([Found(roi: roi, list: list, place: Place(phase: located.phase, slice: located.slice))], out: located.viewer, together: false)
    }

    /// What an update changes besides the points, the kind, the colour and
    /// the opacity.
    private static func applyFields(of update: IsiXROIUpdate, to roi: ROI) {
        if let name = update.name { roi.name = name }
        if let selected = update.isSelected { roi.roImode = selected ? Int(ROI_selected) : Int(ROI_sleep) }
        if let shows = update.showsTextBox { roi.displayTextualData = shows }
        Self.applyAttributes(comment: update.comment, group: update.group, isLocked: update.isLocked, isHidden: update.isHidden, to: roi)
    }

    /// Changes the ROI in place, as the application's own tools do: a
    /// rectangle or an oval given a polygon's outline becomes that polygon,
    /// as when it is rotated.
    func updateROI(_ id: IsiXROIID, _ update: IsiXROIUpdate) throws -> IsiXROI {
        let (roi, _, located) = try find(id)
        let current = Self.kind(of: roi.type)
        let kind = update.kind ?? current
        if kind != current && !(kind == .polygon && (current == .rectangle || current == .oval)) {
            throw IsiXPluginError.invalidROI("A \(current) ROI cannot become a \(kind) ROI.")
        }
        if kind != current, update.points == nil {
            throw IsiXPluginError.invalidROI("A ROI that becomes a polygon needs the polygon's points.")
        }
        if let points = update.points {
            guard let (_, shape) = Self.shape(of: kind) else { throw IsiXPluginError.unsupportedROIKind(kind) }
            try Self.check(points, of: kind, shape: shape)
        }
        if let group = update.group, group != .none, !ROIDraftRules.isGroup(group.rawValue) {
            throw IsiXPluginError.invalidROI("The group is not a number.")
        }
        if let points = update.points?.map(Self.hostPoint) {
            if kind != current {
                roi.isSpline = false
                roi.type = .tCPolygon
            }
            switch kind {
            case .point:
                roi.rect = NSRect(origin: points[0], size: .zero)
            case .text:
                roi.rect = NSRect(origin: points[0], size: roi.rect.size)
            case .rectangle, .oval:
                roi.rect = ROIBoundingBox.rect(corner: points[0], corner: points[1], oval: kind == .oval)
            default:
                roi.points = NSMutableArray(array: points.map { MyPoint(point: $0) as Any })
            }
            roi.forgetStatistics()
        }
        Self.applyStyle(color: update.color, opacity: update.opacity, to: roi)
        Self.applyFields(of: update, to: roi)
        roi.postChange()
        located.viewer.needsDisplayUpdate()
        return snapshot(roi, slice: located.slice, phase: located.phase, pix: located.pix)
    }

    func statistics(of id: IsiXROIID) throws -> IsiXROIStatistics {
        let (roi, _, located) = try find(id)
        return Self.measure(roi, on: located.pix)
    }

    func statistics(of id: IsiXROIID, slice: Int, phase: Int) throws -> IsiXROIStatistics {
        let (roi, _, own) = try find(id)
        let target = try locate(slice: slice, phase: phase)
        guard target.pix.pwidth == own.pix.pwidth, target.pix.pheight == own.pix.pheight else {
            throw IsiXPluginError.dimensionMismatch
        }
        return Self.measure(roi, on: target.pix)
    }

    /// The host's measurement of the ROI's outline on the pixels of `pix`.
    private static func measure(_ roi: ROI, on pix: DCMPix) -> IsiXROIStatistics {
        var mean: Float = 0, total: Float = 0, deviation: Float = 0, minimum: Float = 0, maximum: Float = 0
        pix.computeROI(roi, &mean, &total, &deviation, &minimum, &maximum)
        let kind = Self.kind(of: roi.type)
        var area: Double?
        var length: Double?
        switch kind {
        case .rectangle, .oval, .polygon, .brush:
            area = Double(roi.roiArea()) * 100 // cm² to mm²
        case .line:
            length = Double(roi.mesureLength(nil)) * 10 // cm to mm
        case .polyline:
            let points = ((roi.points as NSArray?) ?? []).compactMap { ($0 as? MyPoint)?.point }
            length = zip(points, points.dropFirst()).reduce(0) { sum, pair in
                sum + Double(roi.length(pair.0, pair.1)) * 10
            }
        default:
            break
        }
        return IsiXROIStatistics(mean: Double(mean), standardDeviation: Double(deviation), minimum: Double(minimum),
                                 maximum: Double(maximum), sum: Double(total), area: area, length: length)
    }

    // MARK: mask layers

    func maskLayers() throws -> [IsiXMaskLayer] { ViewerMaskLayers.of(try openViewer()).layers() }

    func addMaskLayer(_ draft: IsiXMaskLayerDraft) throws -> IsiXMaskLayer { try ViewerMaskLayers.of(try openViewer()).add(draft) }

    func updateMaskLayer(_ id: IsiXMaskLayerID, _ update: IsiXMaskLayerUpdate) throws -> IsiXMaskLayer {
        try ViewerMaskLayers.of(try openViewer()).update(id, update)
    }

    func replaceMaskVoxels(_ id: IsiXMaskLayerID, slices: Range<Int>, with storage: IsiXLabelVolume.Storage) throws {
        try ViewerMaskLayers.of(try openViewer()).replace(id, slices: slices, with: storage)
    }

    func removeMaskLayer(_ id: IsiXMaskLayerID) throws { try ViewerMaskLayers.of(try openViewer()).remove(id) }

    func saveMaskLayer(_ id: IsiXMaskLayerID, as options: IsiXSegmentationOptions,
                       progress: IsiXTaskProgress?) async throws -> String {
        try await ViewerMaskLayers.of(try openViewer()).save(id, as: options, progress: progress)
    }

    func setNeedsDisplay() {
        viewer?.needsDisplayUpdate()
    }
}

// MARK: - volumes

/// The images of one phase of a viewer, gathered on the main actor for a
/// read off it: a pointer to the values of each image, the objects that keep
/// those values alive (the images, and the phase's volume data, which holds
/// them in one buffer), which stay on the main actor and are let go there
/// once the read is over, and the state of each image, to tell afterwards
/// whether one changed meanwhile.
private struct BorrowedPhase {
    let phase: Int
    let columns: Int
    let rows: Int
    let images: [DCMPix]
    let volumeData: AnyObject?
    let values: PhaseValues
    let tokens: [UInt64]
    let geometries: [IsiXImageGeometry]
}

/// The values of each image of a phase, for the read off the main actor;
/// valid while the main actor keeps the phase's `BorrowedPhase`.
private struct PhaseValues: @unchecked Sendable {
    let images: [UnsafePointer<Float>]
}

/// Set when the viewer changes the values of a phase in place - a filter, a
/// revert - which it tells with OsirixUpdateVolumeData and the phase's list
/// of images, while the phase is read off the main actor.
private final class VolumeChangeFlag: Sendable {
    private let state = Mutex(false)

    func set() { state.withLock { $0 = true } }

    var isSet: Bool { state.withLock { $0 } }
}

extension IsiXViewerAdapter {
    /// The viewer once every image of its series is loaded: the loading
    /// thread fills the images' buffers, which are read only after it.
    private func loadedViewer(_ job: MaskJobProgress) async throws -> ViewerController {
        var viewer = try openViewer()
        while !viewer.isEverythingLoaded() {
            if Task.isCancelled || job.isCancelled() { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
            viewer = try openViewer()
        }
        return viewer
    }

    private func borrow(phase: Int, of viewer: ViewerController) throws -> BorrowedPhase {
        guard (0..<phaseCount(viewer)).contains(phase) else { throw IsiXPluginError.phaseOutOfRange(phase) }
        let listed = viewer.pixList(phase).map { Array($0) } ?? []
        let images = listed.compactMap { $0 as? DCMPix }
        guard let first = images.first, images.count == listed.count else { throw IsiXPluginError.hostFailure("The phase has no images.") }
        let columns = Int(first.pwidth), rows = Int(first.pheight)
        var values: [UnsafePointer<Float>] = []
        for pix in images {
            guard !pix.isRGB else { throw IsiXPluginError.invalidValue("A colour series has no volume of values.") }
            guard Int(pix.pwidth) == columns, Int(pix.pheight) == rows else { throw IsiXPluginError.dimensionMismatch }
            guard let buffer = pix.fImage else { throw IsiXPluginError.hostFailure("An image has no pixels.") }
            values.append(UnsafePointer(buffer))
        }
        return BorrowedPhase(phase: phase, columns: columns, rows: rows, images: images, volumeData: viewer.volumeData(phase),
                             values: PhaseValues(images: values), tokens: images.map { token(of: $0) },
                             geometries: images.map(Self.geometry(of:)))
    }

    /// Runs `work`, which reads `borrowed.values`, off the main actor with
    /// the cancellation of `job` and of the calling task, and its fractions
    /// reported to `job`. The objects `borrowed` holds live until the work is
    /// over, and the main actor lets them go.
    private func offMain<Result: Sendable>(
        _ borrowed: BorrowedPhase, in viewer: ViewerController, _ job: MaskJobProgress,
        _ work: @escaping @Sendable (_ isCancelled: () -> Bool, _ report: (Double) -> Void) throws -> Result
    ) async throws -> Result {
        defer { withExtendedLifetime(borrowed) {} }
        let flag = VolumeChangeFlag()
        let list = viewer.pixList(borrowed.phase).map { ObjectIdentifier($0) }
        let observer = NotificationCenter.default.addObserver(forName: .OsirixUpdateVolumeData, object: nil, queue: nil) { note in
            if let object = note.object.map({ $0 as AnyObject }), ObjectIdentifier(object) == list { flag.set() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let running = Task.detached(priority: .userInitiated) {
            try work({ Task.isCancelled || job.isCancelled() }, job.report)
        }
        // Task.value returns once the work is over, cancelled or not.
        let result = try await withTaskCancellationHandler { try await running.value } onCancel: { running.cancel() }
        // The values read are those of the images borrowed, unless one was
        // changed, replaced or committed to while they were read.
        let shown = try openViewer()
        let now = (shown.pixList(borrowed.phase).map { Array($0) } ?? []).compactMap { $0 as? DCMPix }
        guard !flag.isSet, now.count == borrowed.images.count, now.map({ token(of: $0) }) == borrowed.tokens else {
            throw IsiXPluginError.staleImage
        }
        return result
    }

    func volume(phase: Int?, progress: IsiXTaskProgress?) async throws -> IsiXVolume {
        let job = MaskJobProgress(progress)
        let viewer = try await loadedViewer(job)
        let borrowed = try borrow(phase: phase ?? Int(viewer.curMovieIndex()), of: viewer)
        let sliceAttributes = borrowed.images.enumerated().map { slice, pix in
            self.attributes(of: Located(viewer: viewer, pix: pix, slice: slice, phase: borrowed.phase, rois: nil))
        }
        let plane = borrowed.columns * borrowed.rows, sources = borrowed.values
        let (total, overflow) = plane.multipliedReportingOverflow(by: sources.images.count)
        guard !overflow else { throw IsiXPluginError.hostFailure("The volume is too large to copy.") }
        // One block, filled image by image straight from the viewer's buffers.
        let voxels = try await offMain(borrowed, in: viewer, job) { isCancelled, report in
            try [Float](unsafeUninitializedCapacity: total) { block, initialized in
                for (slice, values) in sources.images.enumerated() {
                    if isCancelled() { throw CancellationError() }
                    (block.baseAddress! + slice * plane).initialize(from: values, count: plane)
                    initialized = (slice + 1) * plane
                    report(Double(slice + 1) / Double(sources.images.count))
                }
            }
        }
        return try IsiXVolume(viewerID: viewerID, phase: borrowed.phase, columns: borrowed.columns, rows: borrowed.rows,
                              voxels: voxels, geometries: borrowed.geometries, attributes: sliceAttributes)
    }

    private static func pluginStatistics(_ statistics: VoxelStatistics) -> IsiXVolumeStatistics {
        IsiXVolumeStatistics(voxelCount: statistics.count, mean: statistics.mean, standardDeviation: statistics.standardDeviation,
                             minimum: statistics.minimum, maximum: statistics.maximum, sum: statistics.sum,
                             volume: statistics.volumeMm3)
    }

    /// The ROIs, measured as getROIValue samples each for the 2D statistics,
    /// on their own images, image by image on the main actor - the ROIs are
    /// the viewer's objects - letting other work run between two images.
    func volumeStatistics(of ids: [IsiXROIID], progress: IsiXTaskProgress?) async throws -> IsiXVolumeStatistics {
        let job = MaskJobProgress(progress)
        var bySlice: [Int: [ROI]] = [:]
        var phase: Int?
        for id in ids {
            let (roi, _, located) = try find(id)
            let kind = Self.kind(of: roi.type)
            guard [.rectangle, .oval, .polygon, .brush].contains(kind) else { throw IsiXPluginError.unsupportedROIKind(kind) }
            guard phase == nil || phase == located.phase else { throw IsiXPluginError.invalidROI("The ROIs lie on more than one phase.") }
            phase = located.phase
            bySlice[located.slice, default: []].append(roi)
        }
        guard let phase else { throw IsiXPluginError.invalidROI("No ROI to measure.") }
        let viewer = try openViewer()
        let images = (viewer.pixList(phase).map { Array($0) } ?? []).compactMap { $0 as? DCMPix }
        let spacing = IsiXVolume.sliceSpacing(of: images.map(Self.geometry(of:)))
        var statistics = VoxelStatistics()
        let slices = bySlice.keys.sorted()
        for (done, slice) in slices.enumerated() {
            if Task.isCancelled || job.isCancelled() { throw CancellationError() }
            let pix = try locate(slice: slice, phase: phase).pix
            var union = ROIPixelUnion(width: Int(pix.pwidth), height: Int(pix.pheight))
            for roi in bySlice[slice] ?? [] {
                var count = 0
                var locations: UnsafeMutablePointer<Float>?
                let values = pix.getROIValue(&count, roi, &locations)
                defer {
                    free(values)
                    free(locations)
                }
                if let values, let locations { union.add(values: values, locations: locations, count: count) }
            }
            union.drain(into: &statistics, voxelVolumeMm3: abs(pix.pixelSpacingX * pix.pixelSpacingY) * spacing)
            job.report(Double(done + 1) / Double(slices.count))
            await Task.yield()
        }
        return Self.pluginStatistics(statistics)
    }

    func volumeStatistics(ofLabel label: Int, inMaskLayer id: IsiXMaskLayerID,
                          progress: IsiXTaskProgress?) async throws -> IsiXVolumeStatistics {
        let job = MaskJobProgress(progress)
        let viewer = try await loadedViewer(job)
        guard let layer = ViewerMaskLayers.existing(for: viewer)?.hostLayer(id.rawValue) else { throw IsiXPluginError.maskLayerNotFound }
        let labels = layer.volume
        guard label <= labels.storage.maximumLabel else {
            throw IsiXPluginError.invalidValue("Label \(label) is beyond the layer's labels of \(labels.bytesPerLabel * 8) bits.")
        }
        let borrowed = try borrow(phase: layer.key.phase, of: viewer)
        let sources = borrowed.values
        guard borrowed.columns == labels.columns, borrowed.rows == labels.rows, sources.images.count == labels.slices else {
            throw IsiXPluginError.dimensionMismatch
        }
        let spacing = IsiXVolume.sliceSpacing(of: borrowed.geometries)
        let voxelVolumes = borrowed.images.map { abs($0.pixelSpacingX * $0.pixelSpacingY) * spacing }
        let statistics = try await offMain(borrowed, in: viewer, job) { isCancelled, report in
            try MaskLabelStatistics.measure(label: label, in: labels, voxelVolumesMm3: voxelVolumes, values: { sources.images[$0] },
                                            isCancelled: isCancelled, report: report)
        }
        return Self.pluginStatistics(statistics)
    }
}
