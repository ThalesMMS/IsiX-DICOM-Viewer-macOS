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
import IsiXImaging

/// A Grayscale Softcopy Presentation State applied to a 2D viewer: the file
/// is read by GSPSDocument, matched against the viewer's images, and the
/// documented subset is applied (VOI, annotations as ROIs, rotation, flip and
/// magnification of the image shown). What belongs to which image and what
/// each annotation becomes are IsiXImaging's PresentationStateOverlay. Pixel
/// Data is never rewritten. The annotations are part of the view: the ROIs
/// drawn for them (ROI.isPresentationAnnotation) are not saved with the
/// user's, and go when another state is applied, until the user keeps them.
/// The viewer passes itself to each call: nothing here keeps it.
@MainActor enum ViewerPresentationState {

    /// Adds "Apply Grayscale Presentation State…" to the 2D viewer ROI menu,
    /// and with it those that came with the study, the export of one and what
    /// is done with the annotations.
    static func installMenuItems() {
        var owner: NSMenu? = nil
        var ignored: NSMenu? = nil
        let find = ViewerROIInterchange.findItem
        if find(NSApp.mainMenu, #selector(ViewerController.applyGrayscaleSoftcopyPresentationState(_:)), &ignored) != nil {
            return
        }

        var anchor = find(NSApp.mainMenu, #selector(ViewerController.roiExportInterchange(_:)), &owner)
        if anchor == nil {
            anchor = find(NSApp.mainMenu, #selector(ViewerController.roiSaveSeries(_:)), &owner)
        }
        guard let anchor, let owner else {
            NSLog("GSPS: ROI menu item not found; Apply Grayscale Presentation State was not installed")
            return
        }

        let item = NSMenuItem(title: NSLocalizedString("Apply Grayscale Presentation State…", comment: ""),
                              action: #selector(ViewerController.applyGrayscaleSoftcopyPresentationState(_:)),
                              keyEquivalent: "")
        item.target = nil
        owner.insertItem(item, at: owner.index(of: anchor) + 1)
        owner.insertItem(withTitle:NSLocalizedString("Export Grayscale Presentation State…",comment:""),
                         action:#selector(ViewerController.exportGrayscalePresentationState(_:)),
                         keyEquivalent:"",at:owner.index(of:item)+1)
        owner.insertItem(withTitle: NSLocalizedString("Remove Presentation State Annotations", comment: "ROI menu: takes away the marks drawn by the DICOM presentation state applied to the images"),
                         action: #selector(ViewerController.removePresentationStateAnnotations(_:)),
                         keyEquivalent: "", at: owner.index(of: item) + 2)
        owner.insertItem(withTitle: NSLocalizedString("Keep Annotations as ROIs", comment: "ROI menu: the marks drawn by the DICOM presentation state applied to the images become ROIs of the user, saved with the others"),
                         action: #selector(ViewerController.keepPresentationStateAnnotations(_:)),
                         keyEquivalent: "", at: owner.index(of: item) + 3)
        ViewerPresentationStates.process.install(in: owner, after: item)
    }

    /// The marks of the states applied to `viewer`, of every time point, each once.
    static func annotations(of viewer: ViewerController) -> [ROI] {
        var seen = Set<ObjectIdentifier>()
        return (0..<viewer.horos_movieCount).flatMap { (ViewerROISlices(viewer, movie: $0)?.all ?? []).flatMap { $0 } }
            .filter { $0.isPresentationAnnotation && seen.insert(ObjectIdentifier($0)).inserted }
    }

    /// Takes the marks of the states applied off every image, each announced
    /// as any ROI removed.
    private static func dropAnnotations(of viewer: ViewerController) {
        for movie in 0..<viewer.horos_movieCount { ViewerROIEdits.remove(from: viewer, movie: movie) { $0.isPresentationAnnotation } }
        viewer.horos_imageView?.needsDisplay = true
    }

    /// "Remove Presentation State Annotations", as one undo step; a beep when
    /// the images have none.
    static func removeAnnotations(of viewer: ViewerController) {
        guard !annotations(of: viewer).isEmpty else { return NSSound.beep() }
        viewer.add(toUndoQueue: "roi")
        dropAnnotations(of: viewer)
    }

    /// "Keep Annotations as ROIs", as one undo step: the marks are ROIs of the
    /// user from here on, saved with the others; a beep when there are none.
    static func keepAnnotations(of viewer: ViewerController) {
        let marks = annotations(of: viewer)
        guard !marks.isEmpty else { return NSSound.beep() }
        viewer.add(toUndoQueue: "roi")
        for roi in marks {
            roi.isPresentationAnnotation = false
            ViewerROIEdits.post(.OsirixROIChange, roi)
        }
    }

    /// The presentation of the image `sop`, trying the frames in turn.
    static func presentation(_ result: GSPSApplicationResult, sop: String, frames: [Int]) -> GSPSImagePresentation? {
        let presentations = result.presentations
        let keys = presentations.map { (sopInstanceUID: $0.sopInstanceUID, frameNumber: $0.frameNumber) }
        return PresentationStateOverlay.presentationIndex(sopInstanceUID: sop, frames: frames, in: keys).map { presentations[$0] }
    }

    /// The ROI an annotation becomes on the image `pix`, nil for one the
    /// viewer does not show.
    static func roi(from annotation: GSPSAnnotation, pix: DCMPix) -> ROI? {
        guard let shape = PresentationStateOverlay.shape(kind: annotation.kind, text: annotation.text, points: annotation.points) else {
            return nil
        }
        let origin = DCMPix.originCorrected(accordingToOrientation: pix)
        func make(_ type: ToolMode) -> ROI {
            ROI(type: type, Float(pix.pixelSpacingX), Float(pix.pixelSpacingY), origin)
        }
        let roi: ROI
        switch shape {
        case .text(let name, let anchor):
            roi = make(.tText)
            roi.name = name
            if let anchor { roi.rect = NSMakeRect(anchor.x, anchor.y, 0, 0) }
        case .point(let point):
            roi = make(.t2DPoint)
            roi.rect = NSMakeRect(point.x, point.y, 0, 0)
            roi.name = PresentationStateOverlay.shapeName
        case .oval(let rect):
            roi = make(.tOval)
            roi.rect = rect
            roi.name = PresentationStateOverlay.shapeName
        case .closedContour(let points):
            roi = make(.tCPolygon)
            roi.isSpline = false
            roi.points = ViewerROIInterchange.myPoints(points)
            roi.name = PresentationStateOverlay.shapeName
        case .polyline(let points):
            roi = make(.tOPolygon)
            roi.points = ViewerROIInterchange.myPoints(points)
            roi.name = PresentationStateOverlay.shapeName
        }
        roi.pix = pix
        return roi
    }

    /// Logs what the presentation state referenced but the viewer does not
    /// show, the modules it does not apply, and a pixel change if any.
    static func report(_ result: GSPSApplicationResult) {
        for missing in result.missingReferences {
            NSLog("GSPS: referenced SOP Instance UID %@ frame %@ is not in the open images; original pixels were not changed",
                  missing.sopInstanceUID, PresentationStateOverlay.framesDescription(missing.frameNumbers))
        }
        for flag in result.unsupportedFeatures {
            NSLog("GSPS: %@", flag)
        }
        if result.originalPixelsUnchanged == false {
            NSLog("GSPS: apply reported a pixel-buffer change; that is a defect in the documented subset")
        }
    }

    /// Use the same SOP and frame for parsing and application. The viewer
    /// index addresses the ROI list only, even when the stack is reversed.
    private static func shown(_ viewer: ViewerController) -> [(index: Int, pix: DCMPix, image: GSPSAvailableImage)] {
        let pixes = viewer.pixList() as? [Any] ?? []
        let files = viewer.fileList() as? [Any] ?? []
        return zip(pixes, files).enumerated().compactMap { index, pair in
            guard let pix = pair.0 as? DCMPix, let image = pair.1 as? DicomImage,
                  let frame = PresentationStateOverlay.frameNumber(frameInFile: pix.frameNo) else { return nil }
            let available = GSPSAvailableImage()
            available.sopInstanceUID = image.sopInstanceUID() ?? pix.imageObj()?.sopInstanceUID() ?? ""
            available.frameNumber = frame
            available.columns = pix.pwidth
            available.rows = pix.pheight
            return (index, pix, available)
        }
    }

    private static func applyWindow(_ presentation: GSPSImagePresentation, to pix: DCMPix, in view: DCMView,
                                    shared: Bool) {
        let level = Float(presentation.windowCenter), width = Float(presentation.windowWidth)
        if view.curDCM === pix && shared {
            view.setWLWW(level, width)
            return
        }
        pix.changeWLWW(level, width)
        guard view.curDCM === pix else { return }
        // A window for selected frames must not become the series default or
        // be broadcast to other tiles.
        var state = view.windowLevelState
        state.mirror(level: pix.wl, width: pix.ww, suvConverted: pix.suvConverted) { view.windowSUVFactor() }
        view.windowLevelState = state
        view.loadTextures()
    }

    /// Parses a GSPS file and applies the documented subset to the matching
    /// images. Missing referenced SOP Instance UIDs and unsupported modules
    /// are logged and shown; Pixel Data / fImage is not rewritten.
    static func apply(fromPath path: String, to viewer: ViewerController) -> GSPSApplicationResult? {
        guard let document = GSPSDocument.document(contentsOfFile: path) else {
            NSLog("GSPS: %@ is not a Softcopy Presentation State this application can read", (path as NSString).lastPathComponent)
            return nil
        }
        return apply([document], notices: [], to: viewer).first
    }

    /// What each of `documents`, the states of a series in its order, makes of
    /// `images`; the state each image is shown with, by its index, the most
    /// recent of those that refer to it; and a line that says which states
    /// were passed over, if any was. A state of a kind that is not applied
    /// takes no image from the others: its flags say so.
    static func choice(of documents: [GSPSDocument], for images: [GSPSAvailableImage])
        -> (results: [GSPSApplicationResult], states: [Int?], notice: String?) {
        let created = documents.map { PresentationStateOverlay.creationStamp(date: $0.creationDate, time: $0.creationTime) }
        let choice = PresentationStateOverlay.newestStates(imageCount: images.count, created: created) { state, image in
            documents[state].isSupportedSOPClass
                && documents[state].references(sopInstanceUID: images[image].sopInstanceUID, frame: images[image].frameNumber)
        }
        var notice: String?
        if !choice.passedOver.isEmpty {
            let names = choice.passedOver.map {
                PresentationStateOverlay.stateName(label: documents[$0].contentLabel, sopInstanceUID: documents[$0].sopInstanceUID, created: created[$0])
            }
            notice = String(format: NSLocalizedString("This series has %ld presentation states, and some refer to the same images: each image shows the most recent one. %ld not applied, or not to every image: %@", comment: "Opening a series of DICOM presentation states: how many states, how many of them were not applied, and their names"),
                            documents.count, names.count, names.joined(separator: ", "))
        }
        return (documents.map { $0.apply(to: images) }, choice.states, notice)
    }

    /// Applies the presentation states of a series, one to each image, and
    /// shows what was not applied in one alert, after `notices`.
    @discardableResult
    static func apply(_ documents: [GSPSDocument], notices: [String], to viewer: ViewerController) -> [GSPSApplicationResult] {
        let images = shown(viewer)
        var firstSample: UnsafeMutablePointer<Float>? = nil
        var firstValue: Float = 0

        for (_, pix, image) in images {
            if let samples = pix.fImage {
                firstSample = samples
                firstValue = samples[0]
                image.pixelFingerprint = Data(bytes: samples, count: MemoryLayout<Float>.size)
                break
            }
        }

        let (results, states, notice) = choice(of: documents, for: images.map(\.image))
        for result in results { viewer.horos_reportGSPSResult(result) }
        let presentations = zip(images, states).map { shown, state in
            state.flatMap { viewer.horos_presentation(results[$0], sop: shown.image.sopInstanceUID, frames: [NSNumber(value: shown.image.frameNumber)]) }
        }

        // The instance can reference all frames while the VOI references only some.
        let applied = presentations.compactMap { $0 }
        // The marks of the state shown before are of another reading, or are
        // about to come again. One that is of none of these images changes nothing.
        if !applied.isEmpty { dropAnnotations(of: viewer) }
        let first = applied.first
        let sharedWindow = applied.count == images.count && applied.allSatisfy {
            $0.hasVOI && $0.windowCenter == first?.windowCenter && $0.windowWidth == first?.windowWidth
        }
        let view: DCMView = viewer.imageView()
        let lists = ViewerROISlices(viewer, movie: Int(viewer.horos_curMovieIndex))
        for ((index, pix, _), presentation) in zip(images, presentations) {
            guard let presentation else { continue }

            if presentation.hasVOI {
                applyWindow(presentation, to: pix, in: view, shared: sharedWindow)
            }

            let rois = lists?.list(at: index)
            for annotation in presentation.annotations {
                if let roi = viewer.horos_roi(fromAnnotation: annotation, pix: pix) {
                    roi.isPresentationAnnotation = true
                    rois?.add(roi)
                }
            }

            if view.curDCM === pix {
                turn(view, as: presentation)
                ViewerFusedPair.frame(with: viewer, fresh: true, leads: true)
            }
        }

        if let firstSample, firstSample[0] != firstValue {
            NSLog("GSPS: stored samples changed while applying a presentation state")
        }

        view.needsDisplay = true

        var lines = notices + [notice].compactMap { $0 }
        for line in lines { NSLog("GSPS: %@", line) }
        for missing in results.flatMap(\.missingReferences) {
            lines.append(String(format: NSLocalizedString("Missing referenced SOP Instance UID %@", comment: ""), missing.sopInstanceUID))
        }
        lines.append(contentsOf: results.flatMap(\.localizedUnsupportedFeatures))
        if documents.count > 1 { lines = lines.indices.filter { lines.firstIndex(of: lines[$0]) == $0 }.map { lines[$0] } }
        if !lines.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = NSLocalizedString("Grayscale Presentation State", comment: "")
            alert.informativeText = lines.joined(separator: "\n")
            if let window = viewer.window {
                presentSheet(alert, on: window)
            }
        }
        return results
    }

    /// Turns the view as the state gives its image, whole: the rotation and
    /// the horizontal flip are all the orientations a state has, so a vertical
    /// flip the view had, of another session perhaps, would mirror what its
    /// author saw. Then frames the area the state displays, which is fitted to
    /// the view as the image is turned in it.
    private static func turn(_ view: DCMView, as presentation: GSPSImagePresentation) {
        view.rotation = Float(presentation.rotationDegrees)
        view.xFlipped = presentation.horizontalFlip
        view.yFlipped = false
        guard let area = presentation.displayedArea else { return }
        let magnification = PresentationStateOverlay.magnification(sizeMode: area.sizeMode, magnification: area.magnification)
        frame(NSRect(x: area.column, y: area.row, width: area.width, height: area.height), in: view,
              fits: PresentationStateOverlay.fitsView(sizeMode: area.sizeMode), magnification: magnification.map { Float($0) })
    }

    /// Frames the displayed area of a presentation state: `area`, in the
    /// pixels of the image, comes to the middle of the view, as large as the
    /// view allows when it `fits`, at `magnification` when one is given, and
    /// at the scale the view has otherwise. The area may begin before the
    /// image or end past it; what it holds beyond the image is empty. The
    /// pan is in the axes of the image, so the view's rotation and flips,
    /// set before this, turn the area with the image.
    private static func frame(_ area: NSRect, in view: DCMView, fits: Bool, magnification: Float?) {
        guard let pix = view.curDCM, area.size.width > 0, area.size.height > 0 else { return }
        if let magnification, magnification > 0 {
            view.scaleValue = magnification
        } else if fits {
            let viewport = view.convertToBacking(view.bounds)
            view.scaleValue = ViewTransform.fitScale(viewSize: viewport.size, width: Double(area.size.width), height: Double(area.size.height),
                                                     pixelRatio: pix.pixelRatio, rotation: view.rotation,
                                                     fallback: view.scaleValue > 0 ? view.scaleValue : 1)
        }
        let origin = ViewTransform.openingOrigin(content: area, width: pix.pwidth, height: pix.pheight,
                                                 scale: view.scaleValue, pixelRatio: pix.pixelRatio)
        view.setOriginX(origin.x, y: origin.y)
        ViewerSettingsPropagator.reframed(view)
        view.needsDisplay = true
    }

    /// How long a sheet waits for its window to come on screen.
    private static let sheetWait: TimeInterval = 10

    /// Shows the alert as a sheet of `window`: now when the window is on
    /// screen, otherwise as soon as it is. A viewer opened for a presentation
    /// state gets the state applied before its opener puts the window on
    /// screen, and a sheet begun on a window off screen comes up as a panel
    /// of its own, apart from the viewer and left behind when it closes. The
    /// wait ends when the window goes away; after `sheetWait` the alert is
    /// dropped, its lines being in the log already.
    private static func presentSheet(_ alert: NSAlert, on window: NSWindow) {
        if window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: nil)
            return
        }
        let deadline = Date(timeIntervalSinceNow: sheetWait)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak window] timer in
            let done = MainActor.assumeIsolated { () -> Bool in
                guard let window, Date() < deadline else { return true }
                guard window.isVisible else { return false }
                alert.beginSheetModal(for: window, completionHandler: nil)
                return true
            }
            if done { timer.invalidate() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Asks for a presentation state file and applies it.
    static func runOpenPanel(for viewer: ViewerController) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = NSLocalizedString("Choose a Grayscale Softcopy Presentation State", comment: "")
        guard let window = viewer.window else { return }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else {
                return
            }
            viewer.applyGrayscaleSoftcopyPresentationState(fromPath: url.path)
        }
    }
}

extension ViewerController {
    @objc(exportGrayscalePresentationStateToURL:annotations:error:)
    func exportGrayscalePresentationState(to url: URL, annotations: Bool) throws {
        try ViewerPresentationState.snapshot(self).write(to:url,annotations:annotations)
    }

    @objc func exportGrayscalePresentationState(_ sender: Any?) {
        ViewerPresentationState.export(from:self)
    }

    @objc func removePresentationStateAnnotations(_ sender: Any?) {
        ViewerPresentationState.removeAnnotations(of: self)
    }

    @objc func keepPresentationStateAnnotations(_ sender: Any?) {
        ViewerPresentationState.keepAnnotations(of: self)
    }
}

extension ViewerPresentationState {
    private typealias Document = DICOMDerivedDocument

    private static func graphic(_ roi: ROI) -> Document.Graphic? {
        let r = roi.rect, center = r.origin
        guard !roi.hidden, !(roi is HorosVolumeLengthROI) else { return nil }
        switch roi.type {
        case .tText: return .label(roi.name ?? "",center)
        case .t2DPoint: return .point(center)
        case .tROI:
            return .polyline([CGPoint(x:r.minX,y:r.minY),CGPoint(x:r.maxX,y:r.minY),CGPoint(x:r.maxX,y:r.maxY),
                              CGPoint(x:r.minX,y:r.maxY),CGPoint(x:r.minX,y:r.minY)])
        case .tOval:
            let h = [CGPoint(x:center.x-r.width,y:center.y),CGPoint(x:center.x+r.width,y:center.y)]
            let v = [CGPoint(x:center.x,y:center.y-r.height),CGPoint(x:center.x,y:center.y+r.height)]
            if r.width == r.height { return .circle(center,h[1]) }
            return .ellipse(r.width > r.height ? h+v : v+h)
        case .tMesure, .tOPolygon, .tCPolygon, .tPencil:
            var points = ROI.points(of:roi.points)
            guard roi.type == .tMesure || !roi.isSpline, let first = points.first else { return nil }
            if roi.type == .tCPolygon || roi.type == .tPencil, points.last != first { points.append(first) }
            return .polyline(points)
        default: return nil
        }
    }

    struct Snapshot {
        let presentation: DICOMDerivedDocument.Presentation
        let excluded: Int
        func write(to destination: URL, annotations: Bool) throws {
            let document = try presentation.dataSet(includeAnnotations:annotations)
            try DICOMDerivedDocument.write(document,to:destination)
        }
    }

    /// The VOI LUT `pix` is shown through, nil for an image shown through its
    /// window alone. Its values, its rescale and the window `shown` are of the
    /// output of the table: the file has the rescale of its input.
    private static func lookupTable(of pix: DCMPix, shown: (level: Double, width: Double)) throws -> Document.LookupTable? {
        guard pix.voilutApplied else { return nil }
        guard let table = pix.voilut_table else { throw Document.Failure.presentation }
        return try Document.LookupTable(first:Int(pix.horos_VOILUT_first),depth:Int(pix.horos_VOILUT_depth),
            entries:Array(UnsafeBufferPointer(start:table,count:Int(pix.horos_VOILUT_number))),
            shown:shown,full:(Double(pix.savedWL),Double(pix.savedWW)))
    }

    static func snapshot(_ viewer: ViewerController) throws -> Snapshot {
        guard let view = viewer.imageView(), let pix = view.curDCM, !pix.isRGB, !pix.suvConverted,
              viewer.blending() == nil, let path = pix.srcFile, !view.yFlipped,
              let frame = PresentationStateOverlay.frameNumber(frameInFile:pix.frameNo),
              view.rotation.isFinite, abs(view.rotation) <= 360, view.scaleValue > 0, pix.pixelRatio > 0
        else { throw Document.Failure.presentation }
        let source = try Document.Source(url:URL(fileURLWithPath:path),frame:frame)
        guard source.sop == pix.imageObj()?.sopInstanceUID(), source.columns == pix.pwidth, source.rows == pix.pheight,
              view.rotation.truncatingRemainder(dividingBy:90) == 0 else { throw Document.Failure.presentation }
        let table = try lookupTable(of:pix,shown:(Double(view.curWL),Double(view.curWW)))
        guard table != nil || source.accounts(forSlope:Double(pix.slope),intercept:Double(pix.offset)) else { throw Document.Failure.presentation }
        let rotation = (Int(view.rotation)+360)%360
        let size = view.convertToBacking(view.bounds).size
        let scale = Double(view.scaleValue)
        let sideways = rotation%180 != 0
        let width = (sideways ? size.height : size.width)/scale
        let height = (sideways ? size.width : size.height)/(scale*pix.pixelRatio)
        let area = CGRect(x:(Double(pix.pwidth)-width)/2-view.origin.x/scale,
                          y:(Double(pix.pheight)-height)/2+view.origin.y/(scale*pix.pixelRatio),
                          width:width,height:height)
        let lists = ViewerROISlices(viewer,movie:Int(viewer.horos_curMovieIndex))
        let rois = lists?.rois(at:view.curImage) ?? []
        let graphics = rois.compactMap { graphic($0) }
        let presentation = Document.Presentation(source:source,level:Double(view.curWL),width:Double(view.curWW),
            rotation:rotation,flipped:view.xFlipped,area:area,magnification:scale,graphics:graphics,lookupTable:table)
        return Snapshot(presentation:presentation,excluded:rois.count-graphics.count)
    }

    static func export(from viewer: ViewerController) {
        do {
            let state = try snapshot(viewer)
            let choice = NSAlert()
            choice.messageText = NSLocalizedString("Grayscale Presentation State",comment:"")
            choice.informativeText = String(format:NSLocalizedString("Current frame only. %ld graphics included, %ld excluded. Styles and color maps are not exported.",comment:""),
                                            state.presentation.graphics.count,state.excluded)
            choice.addButton(withTitle:NSLocalizedString("Export",comment:""))
            choice.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
            let annotations = NSButton(checkboxWithTitle:NSLocalizedString("Annotations",comment:""),target:nil,action:nil)
            annotations.state = .on
            annotations.sizeToFit()
            choice.accessoryView = annotations
            guard choice.runModal() == .alertFirstButtonReturn else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "GSPS-\(UUID().uuidString).dcm"
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            try state.write(to:destination,annotations:annotations.state == .on)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            NSAlert(error:error).runModal()
        }
    }
}
