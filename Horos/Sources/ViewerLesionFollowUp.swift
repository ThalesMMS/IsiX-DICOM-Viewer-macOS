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
import IsiXROI
import IsiXSegmentation

extension ViewerController {
    @objc func compareCTLesions(_ sender: Any?) {
        ViewerLesionFollowUp.present(self)
    }
}

@MainActor
final class ViewerLesionFollowUp: NSWindowController, NSWindowDelegate {
    fileprivate typealias Tracking = LesionFollowUp
    private static var panel: ViewerLesionFollowUp?
    static func masksChanged() { panel?.sourceChanged() }
    static func pulmonaryReviewChanged(layerID: UUID) {
        guard let panel, panel.visits.contains(where:{ $0.masks.contains { $0.id == layerID } }) else { return }
        panel.worker?.cancel()
        panel.unavailable()
    }
    @MainActor private struct Visit {
        weak var viewer: ViewerController?
        let identity: CTViewerIdentity
        let date: Date
        let rois: [FollowUpSource]
        let masks: [MaskLayer]
        let frames: [UUID:[MaskSourceSlice]]
        var entries: [FollowUpSource]
        var revisions: [Tracking.Revision] { entries.filter(\.item.covered).map(\.revision) }
        var anatomy = [LandmarkRegistration.Anchor]()
        /// The masks the geometry of the slices does not let measure, by name.
        var refused = [(mask: String, reason: Tracking.Stack.Refusal)]()
        private var number: String { viewer?.currentSeries()?.id?.stringValue ?? "—" }
        /// The exam and the masks of it refused for `reason`; nil without any.
        func refusals(_ reason: Tracking.Stack.Refusal) -> String? {
            let names = refused.filter { $0.reason == reason }.map { String($0.mask.prefix(30)) }
            return names.isEmpty ? nil : "\(date.formatted(date:.numeric,time:.omitted)) • #\(number) • "+names.joined(separator:", ")
        }
        var title: String {
            let name = viewer?.currentSeries()?.seriesDescription ?? viewer?.currentSeries()?.name ?? "CT"
            let stamp = date.formatted(date:.numeric,time:.shortened)
            return "\(stamp) • #\(number) • \(name.prefix(30)) • …\(identity.series.suffix(10))"
        }
        /// The direction the viewer numbered its images in when they were listed.
        var flipped = false
        /// What the lists say of `entry`, with the number of its image.
        @MainActor func display(_ entry: FollowUpSource) -> String {
            var number: Int?
            if let id = entry.layerID {
                if let viewer, let layer = masks.first(where:{ $0.id == id }) {
                    number = ViewerMaskLayers.existing(for:viewer)?.shownNumber(ofSlice:entry.slice,of:layer)
                }
            } else if let viewer, let count = viewer.pixList(identity.phase)?.count {
                number = ShownSliceNumber.of(entry.slice,among:count,in:viewer)
            }
            return entry.display(image:ShownSliceNumber.text(number))
        }
        var confirmation: String { title + "\n" + identity.series + " • 4D #" + String(identity.phase+1) }
        /// Where the viewer's stack has the image of `entry`, whose slice is
        /// counted in its mask when it is of one.
        @MainActor func imageIndex(of entry: FollowUpSource) -> Int? {
            guard let id = entry.layerID else { return entry.slice }
            guard let viewer, let layer = masks.first(where:{ $0.id == id }),
                  let places = ViewerMaskLayers.existing(for:viewer)?.navigationImages(layer:layer)?.indices,
                  places.indices.contains(entry.slice) else { return nil }
            return places[entry.slice]
        }
        @MainActor func unchanged() -> Bool {
            guard let viewer, CTViewerIdentity(viewer) == identity else { return false }
            let current = ViewerLesionSources.rois(in:viewer,phase:identity.phase)
            guard rois.count == current.count, zip(rois,current).allSatisfy({ left,right in
                left.item.key == right.item.key && left.title == right.title && left.slice == right.slice
            }) else { return false }
            let layers = ViewerLesionSources.masks(in:viewer,phase:identity.phase)
            return masks.count == layers.count && zip(masks,layers).allSatisfy { a,b in
                a.id == b.id && a.voxelRevision == b.voxelRevision && a.labels == b.labels &&
                a.currentSeriesInstanceUID == b.currentSeriesInstanceUID && a.anatomyReview == b.anatomyReview &&
                a.trackingUIDs == b.trackingUIDs && a.segmentAlgorithms == b.segmentAlgorithms &&
                (!PulmonaryCandidates.accepts(b) || frames[b.id] == ViewerPulmonarySource.frames(layer:b,viewer:viewer))
            }
        }
    }

    private var visits = [Visit]()
    private weak var originViewer: ViewerController?
    private var preferredLayer: UUID?
    private var processGraph: ProcessGraph?
    private var worker: Task<Void,Never>?
    private var history = Tracking.History()
    /// The journal of the interval is there and could not be read: `history` is
    /// empty, and nothing is written over what is stored.
    private var unreadable = false
    /// The series the reader chose for exams with several open, and those the
    /// first menu offers for one of them now, in place of the intervals.
    private var chosen = Set<FollowUpExam>()
    private var offered = [FollowUpExam]()
    private let intervals = NSPopUpButton()
    private let used = NSTextField(wrappingLabelWithString:"")
    private let pairs = NSPopUpButton()
    private let records = NSPopUpButton()
    private let before = NSPopUpButton()
    private let after = NSPopUpButton()
    private let status = NSTextField(wrappingLabelWithString:"")
    private let detail = NSTextField(wrappingLabelWithString:"")
    private let timeline = NSTextField(wrappingLabelWithString:"")
    private let compatible = NSButton(checkboxWithTitle:NSLocalizedString("Comparable anatomy and acquisition phases", comment:""),target:nil,action:nil)
    private let complete = NSButton(checkboxWithTitle:NSLocalizedString("Both searches complete in this region", comment:""),target:nil,action:nil)
    private var proposals = [Tracking.Proposal]()
    private var currentRegistration = ""
    private var index: Int { intervals.indexOfSelectedItem }
    private var a: Visit { visits[index] }
    private var b: Visit { visits[index+1] }
    private var validIndex: Bool { index >= 0 && index+1 < visits.count }
    private var store: FollowUpStore { FollowUpJournal.store }
    private var historyKey: String { key(a,b) }
    private func key(_ a: Visit, _ b: Visit) -> String { FollowUpExam.links(a.identity.exam,b.identity.exam) }

    static func present(_ viewer: ViewerController, preferredLayer: UUID? = nil) {
        panel?.close()
        let window = NSPanel(contentRect:NSRect(x:0,y:0,width:720,height:541),
                             styleMask:[.titled,.closable,.utilityWindow],backing:.buffered,defer:false)
        window.title = NSLocalizedString("CT lesion follow-up",comment:"")
        let panel = ViewerLesionFollowUp(window:window)
        panel.originViewer = viewer
        panel.processGraph = viewer.sessionGraph.processGraph
        Self.panel = panel
        window.delegate = panel
        window.isReleasedWhenClosed = false
        panel.build()
        window.center()
        panel.showWindow(nil)
        panel.collect(viewer, preferredLayer: preferredLayer)
    }

    func windowWillClose(_ notification: Notification) {
        worker?.cancel()
        NotificationCenter.default.removeObserver(self)
        if Self.panel === self { Self.panel = nil }
    }

    private func build() {
        guard let view = window?.contentView else { return }
        window?.identifier = NSUserInterfaceItemIdentifier("CTFollowUp")
        for (name,control) in [("series",used),("compatible",compatible),("before",before),("after",after),
                               ("records",records),("status",status),("detail",detail),("timeline",timeline)] as [(String,NSView)] {
            control.identifier = NSUserInterfaceItemIdentifier(name)
        }
        func place(_ c: NSView,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ height:CGFloat = 28) {
            c.frame = NSRect(x:x,y:y,width:width,height:height)
            view.addSubview(c)
        }
        place(intervals,16,493,688)
        used.font = .systemFont(ofSize:11)
        used.maximumNumberOfLines = 2
        place(used,20,459,680,30)
        place(status,20,396,680,60)
        place(compatible,20,364,680)
        place(complete,20,336,680)
        place(pairs,16,298,688)
        place(records,16,263,688)
        place(before,16,228,688)
        place(after,16,193,688)
        place(detail,20,133,680,55)
        place(timeline,20,83,680,49)
        place(NSButton(title:NSLocalizedString("Reportable measurements…",comment:""),target:self,
                       action:#selector(editMeasurements)),16,49,230,30)
        place(NSButton(title:NSLocalizedString("Copy summary…",comment:""),target:self,
                       action:#selector(previewSummary)),250,49,150,30)
        place(NSButton(title:"RECIST 1.1…",target:self,action:#selector(assessTargets)),408,49,135,30)
        let sr = NSPopUpButton(frame:.zero,pullsDown:true)
        sr.addItems(withTitles:["DICOM SR",NSLocalizedString("Export…",comment:""),
                                NSLocalizedString("Import…",comment:""),NSLocalizedString("Review…",comment:"")])
        sr.target = self
        sr.action = #selector(measurementReport(_:))
        place(sr,550,49,154,30)
        for popup in [intervals,pairs,before,after,records] {
            popup.target = self
            popup.action = #selector(selected(_:))
        }
        for button in [compatible,complete] {
            button.target = self
            button.action = #selector(reconsider)
        }
        let actions: [(String,Selector)] = [
            (NSLocalizedString("Show both", comment:""),#selector(jump)),
            (NSLocalizedString("Confirm", comment:""),#selector(confirm)),
            (NSLocalizedString("Split / merge", comment:""),#selector(branch)),
            (NSLocalizedString("Unlink", comment:""),#selector(unlink)),
            (NSLocalizedString("Undo", comment:""),#selector(undoLink))]
        for (i,item) in actions.enumerated() {
            let button = NSButton(title:item.0,target:self,action:item.1)
            button.font = .systemFont(ofSize:12)
            place(button,CGFloat(16+i*138),17,136,32)
        }
        for name in [NSNotification.Name.OsirixRemoveROI,.OsirixROIChange,.OsirixCloseViewer,.OsirixViewerDidChange] {
            NotificationCenter.default.addObserver(self,selector:#selector(sourceChanged),name:name,object:nil)
        }
        NotificationCenter.default.addObserver(self,selector:#selector(numbersChanged),name:ShownSliceNumber.changed,object:nil)
    }

    @objc private func sourceChanged() {
        // Removal can be posted inside a mutable ROI list operation.
        Task { @MainActor [weak self] in
            guard let self, self.validIndex else { return }
            // Earlier visits may contribute to the timeline even though
            // they are outside the selected pair.
            guard self.check() else { return }
            // A save moves the links of its layer in the stored history, also
            // those of a hidden layer, which this list does not hold. The next
            // change made here must not write the former ones over them.
            let listed = self.history.links
            self.load()
            if self.history.links != listed { self.reloadRecords() }
            self.describe()
        }
    }

    /// A viewer numbers its images from the other end. When only that changed
    /// the entries are listed again; when its stack was turned end for end too,
    /// the places kept for them are of the former one, and they are measured again.
    @objc private func numbersChanged() {
        Task { @MainActor [weak self] in
            guard let self, self.validIndex,
                  self.visits.contains(where:{ $0.viewer.map { $0.imageView()?.flippedData ?? false } == !$0.flipped }) else { return }
            if self.visits.allSatisfy({ $0.unchanged() }) {
                self.listEntries()
            } else if let viewer = self.originViewer, !viewer.windowWillClose() {
                self.worker?.cancel()
                self.unavailable()
                self.visits = []
                self.currentRegistration = ""
                self.collect(viewer,preferredLayer:self.preferredLayer)
            }
        }
    }

    /// The entries of the two visits in their menus, each selected as it was,
    /// with the numbers of now: a viewer may have been flipped while they were measured.
    private func listEntries() {
        for i in visits.indices { visits[i].flipped = visits[i].viewer?.imageView()?.flippedData ?? false }
        for (button,visit) in [(before,a),(after,b)] {
            let selected = button.indexOfSelectedItem
            button.removeAllItems()
            button.addItem(withTitle:"—")
            for (i,source) in visit.entries.enumerated() { button.addItem(withTitle:"\(i+1) • "+visit.display(source)) }
            if (0..<button.numberOfItems).contains(selected) { button.selectItem(at:selected) }
        }
    }

    /// Which masks of `visits` were not measured, and why, a line for each reason.
    private func notices(_ visits: [Visit]) -> [String] {
        Tracking.Stack.Refusal.allCases.compactMap { reason in
            let list = visits.compactMap { $0.refusals(reason) }
            guard !list.isEmpty else { return nil }
            let format: String
            switch reason {
            case .uneven:
                format = NSLocalizedString("Mask not measured, its slices are not evenly spaced: %@",comment:"Lesion follow-up: %@ is the date, the series number and the mask")
            case .tilted:
                format = NSLocalizedString("Mask not measured, its slices are tilted (gantry): %@",comment:"Lesion follow-up: %@ is the date, the series number and the mask")
            case .unplaced:
                format = NSLocalizedString("Mask not measured, it needs two or more slices with a known position and pixel size: %@",comment:"Lesion follow-up: %@ is the date, the series number and the mask")
            }
            return String(format:format,list.joined(separator:"; "))
        }
    }

    private func unavailable() {
        intervals.removeAllItems()
        offered = []
        used.stringValue = ""
        for selector in [pairs,before,after,records] { selector.removeAllItems() }
        status.toolTip = nil
        status.stringValue = NSLocalizedString("Open CT studies from different dates for one patient. Reopen follow-up after changes.",comment:"")
        detail.stringValue = ""
        timeline.stringValue = ""
    }

    /// Asks which series of one exam is compared, in the panel itself: a
    /// question in a window of its own would hold the viewers it is about.
    private func offer(_ series: [Visit]) {
        unavailable()
        offered = series.map(\.identity.exam)
        let phases = Set(offered.map(\.series)).count < offered.count
        let titles = series.map { $0.title + (phases ? " • 4D #\($0.identity.phase+1)" : "") }
        for title in [NSLocalizedString("Choose the series to compare…",comment:"Lesion follow-up: first item of the list of open series of one exam")]+titles {
            // Not addItem(withTitle:), which takes away an item of the same title.
            intervals.menu?.addItem(withTitle:title,action:nil,keyEquivalent:"")
        }
        intervals.selectItem(at:0)
        status.stringValue = NSLocalizedString("Several series of one exam are open. Choose the one to compare in the list above.",comment:"Lesion follow-up: the list above has the open series of one exam")
    }

    private func chooseSeries() {
        guard offered.indices.contains(index-1), let viewer = originViewer, !viewer.windowWillClose() else { return }
        let picked = offered[index-1]
        chosen = chosen.filter { $0.study != picked.study }
        chosen.insert(picked)
        unavailable()
        collect(viewer,preferredLayer:preferredLayer)
    }

    private func collect(_ viewer: ViewerController, preferredLayer: UUID?) {
        self.preferredLayer = preferredLayer
        guard let base = CTViewerIdentity(viewer) else { unavailable(); return }
        status.stringValue = NSLocalizedString("Measuring…",comment:"")
        var open = [Visit]()
        for case let item as ViewerController in ViewerController.getDisplayed2DViewers() ?? [] {
            guard let id = CTViewerIdentity(item), item === viewer || id.comparable(to:base),
                  let date = id.date else { continue }
            let rois = ViewerLesionSources.rois(in:item,phase:id.phase)
            let masks = ViewerLesionSources.masks(in:item,phase:id.phase)
            var frames = [UUID:[MaskSourceSlice]]()
            for layer in masks where PulmonaryCandidates.accepts(layer) {
                frames[layer.id] = ViewerPulmonarySource.frames(layer:layer,viewer:item)
            }
            open.append(Visit(viewer:item,identity:id,date:date,rois:rois,masks:masks,frames:frames,entries:rois,
                              flipped:item.imageView()?.flippedData ?? false))
        }
        let groups = Tracking.visits(of:open.map { visit in
            .init(exam:visit.identity.exam,measured:!visit.rois.isEmpty || !visit.masks.isEmpty,originating:visit.viewer === viewer)
        },chosen:chosen)
        if let several = groups.first(where:{ $0.count > 1 }) {
            offer(several.map { open[$0] })
            return
        }
        visits = groups.map { open[$0[0]] }
        visits.sort { $0.date < $1.date }
        // The rulers reviewed from a report are known by the same names.
        if var archive = try? reportArchive(), archive.journal.move(FollowUpSource.renamed(visits.flatMap(\.rois))) {
            try? archive.commit()
        }
        let source = visits.firstIndex { $0.viewer === viewer && $0.identity == base }
        guard let selected = Tracking.initialInterval(dates:visits.map(\.date),originatingIndex:source),
              zip(visits,visits.dropFirst()).allSatisfy({ $0.identity.comparable(to:$1.identity) })
        else { unavailable(); return }
        let layers = visits.map { visit in visit.masks.map { ($0,visit.frames[$0.id]) } }
        let job = Task.detached(priority:.userInitiated) {
            layers.map { group in
                var sources = [FollowUpSource](), refused = [(mask: String, reason: LesionFollowUp.Stack.Refusal)]()
                for (layer,frames) in group {
                    do throws(LesionFollowUp.Stack.Refusal) { sources += try ViewerLesionSources.measure(layer,frames:frames) }
                    catch { refused.append((layer.name,error)) }
                }
                return (sources:sources,refused:refused)
            }
        }
        worker = Task { [weak self] in
            let data = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard let self, !Task.isCancelled else { return }
            for i in visits.indices {
                visits[i].entries += data[i].sources.filter { !$0.isAnatomicalStructure }
                visits[i].anatomy = data[i].sources.compactMap(\.anatomy)
                visits[i].refused = data[i].refused
                if let preferredLayer, i == source {
                    visits[i].entries.removeAll { $0.layerID != preferredLayer }
                    guard !visits[i].entries.isEmpty else {
                        unavailable()
                        let notice = notices([visits[i]])
                        if !notice.isEmpty { status.stringValue = notice.joined(separator:"\n") }
                        return
                    }
                }
            }
            for i in 1..<visits.count {
                let dates = [visits[i-1].title,visits[i].title]
                intervals.addItem(withTitle:"\(i) • "+dates.joined(separator:" → "))
            }
            intervals.selectItem(at:selected)
            changeInterval()
        }
    }

    @objc private func selected(_ sender: NSPopUpButton) {
        if sender === intervals { offered.isEmpty ? changeInterval() : chooseSeries() }
        else if sender === pairs { choose() }
        else if sender === records { chooseRecord() }
        else { describe() }
    }

    private func changeInterval() {
        guard validIndex else { return }
        used.stringValue = a.title + "\n" + b.title
        load()
        if history.migrate(previous:a.revisions,current:b.revisions) { try? store.write(history,historyKey) }
        listEntries()
        for button in [before,after] { button.selectItem(at:0) }
        compatible.state = .off
        complete.state = .off
        reconsider()
    }

    private func load() {
        do {
            history = try stored(a,b)
            unreadable = false
        } catch {
            history = .init()
            unreadable = true
        }
    }

    /// The links of an interval other than the one shown; none when they cannot be read.
    private func links(_ a: Visit, _ b: Visit) -> Tracking.History { (try? stored(a,b)) ?? .init() }

    /// The links stored for two visits, which follow the ROIs and the masks of
    /// these to the names they have now.
    private func stored(_ a: Visit, _ b: Visit) throws -> Tracking.History {
        var links = try FollowUpJournal.links(a.identity,a.date,b.identity,b.date)
        if links.move(FollowUpSource.renamed(a.rois+a.entries+b.rois+b.entries)) { try? store.write(links,key(a,b)) }
        return links
    }

    /// Whether the links of the interval can be changed; says why not.
    private func editable() -> Bool {
        if unreadable { describe(); NSSound.beep() }
        return !unreadable
    }

    private typealias Fit = (RegistrationTransform?,String,String,[Tracking.Control])
    private func alignment(_ left: Visit,_ right: Visit) -> Fit {
        let manual = NSLocalizedString("Manual review only",comment:"")
        let refused: Fit = (nil,"manual",manual,[])
        guard let source = left.viewer, let target = right.viewer,
              left.identity.phase == 0, right.identity.phase == 0 else { return refused }
        let forward = target.registration.registrationDecision(for:source)
        let reverse = source.registration.registrationDecision(for:target)
        let decisions = [forward,reverse].compactMap { $0 }
        guard decisions.allSatisfy({ !$0.rejected && $0.quality?.verdict == .accepted }) else { return refused }
        let frame = source.registration.frameOfReferenceUID
        if decisions.isEmpty && !frame.isEmpty && frame == target.registration.frameOfReferenceUID {
            let controls = ViewerLesionSources.controls(left.anatomy,right.anatomy,transform:.identity)
            return (.identity,registrationKey([frame],controls:controls),"DICOM • Frame of Reference",controls)
        }
        let fit: LandmarkRegistrationResult
        let method: String
        if decisions.isEmpty, !source.registration.hasLandmarks, !target.registration.hasLandmarks {
            guard let automatic = LandmarkRegistration.anatomical(
                moving:left.anatomy, fixed:right.anatomy,
                movingBounds:source.registration.volumeBounds(), fixedBounds:target.registration.volumeBounds()
            ) else { return refused }
            fit = automatic
            method = "SEG"
        } else {
            // Judged where the findings are, not only on the landmarks.
            fit = target.registration.landmarkRegistration(with:source,movingTargets:left.entries.map(\.item.center),
                                                           fixedTargets:right.entries.map(\.item.center))
            method = "ROI"
        }
        guard let matrix = fit.transform, let quality = fit.quality,
              quality.verdict == .accepted, quality.maxMM < 5 else { return refused }
        // A stale saved registration cannot override moved landmarks.
        for saved in [forward?.transform,reverse?.transform.inverse].compactMap({ $0 }) {
            if !zip(saved.rowMajor,matrix.rowMajor).allSatisfy({ abs($0-$1) < 0.001 }) { return refused }
        }
        let metrics = String(format:"%@ • %ld • RMS %.2f mm • max %.2f mm • %.1f%%",locale:Locale.current,
                             method,quality.landmarkCount,quality.rmsMM,quality.maxMM,quality.overlapFraction*100)
        // Landmarks that solved the global fit cannot independently test
        // its local residual. Only use separate coded anatomical structures.
        let controls = method == "ROI" ? ViewerLesionSources.controls(left.anatomy,right.anatomy,transform:matrix) : []
        let revision = [method] + matrix.rowMajor.map { String($0) }
        return (matrix,registrationKey(revision,controls:controls),metrics,controls)
    }

    private func registrationKey(_ revision: [String],controls: [Tracking.Control]) -> String {
        guard controls.count >= 2 else { return lesionFingerprint(revision) }
        return lesionFingerprint(revision + controls.map { "\($0.code) \($0.mapped) \($0.observed)" })
    }

    private func check() -> Bool {
        guard validIndex else { return false }
        guard a.unchanged(), b.unchanged(), currentRegistration.isEmpty ||
                currentRegistration == alignment(a,b).1 else { unavailable(); return false }
        return true
    }

    @objc private func reconsider() {
        guard validIndex else { return }
        let (matrix,revision,summary,controls) = alignment(a,b)
        currentRegistration = revision
        guard check() else { return }
        status.stringValue = (["\(summary) • \(a.entries.count) → \(b.entries.count)"] + notices([a,b])).joined(separator:"\n")
        status.toolTip = status.stringValue
        reloadRecords()
        let target = ViewerLesionSources.field(in:b.viewer,phase:b.identity.phase)
        let origin = ViewerLesionSources.field(in:a.viewer,phase:a.identity.phase)
        let transform = matrix ?? .identity
        let previous = a.entries.map { Tracking.project($0.item,transform:transform.matrix,into:target,controls:controls) }
        let inverse = transform.inverse
        let reverse = controls.map { Tracking.Control(code:$0.code,mapped:inverse.apply($0.observed),
                                                     observed:inverse.apply($0.mapped)) }
        let current = b.entries.map { entry in
            // Test reverse coverage in the earlier grid, then retain the
            // current centre for the assignment in the later grid.
            let source = entry.item
            let visible = Tracking.project(source,transform:inverse.matrix,into:origin,controls:reverse).refined.covered
            return source.projected(center:source.center,extent:source.extent,fits:visible)
        }
        proposals = Tracking.propose(previous:previous.map(\.refined),current:current,
                                     registered:matrix != nil && origin != nil && target != nil,
                                     compatiblePhase:compatible.state == .on,bothSearchesComplete:complete.state == .on,
                                     masksRefused:!(a.refused.isEmpty && b.refused.isEmpty),
                                     rigidPrevious:previous.map(\.rigid))
        pairs.removeAllItems()
        for (i,row) in proposals.enumerated() {
            let state: String
            switch row.status {
            case .proposed: state = NSLocalizedString("Proposed",comment:"")
            case .ambiguous: state = NSLocalizedString("Ambiguous",comment:"")
            case .possibleNew: state = NSLocalizedString("Possibly new",comment:"")
            case .notFound: state = NSLocalizedString("Not found again",comment:"")
            case .notAssessable: state = NSLocalizedString("Not assessable",comment:"")
            }
            let prior = row.before.map { String($0+1) } ?? "—"
            let next = row.after.map { String($0+1) } ?? "—"
            let distance = row.distanceMM.map { String(format:" • %.1f mm",locale:Locale.current,$0) } ?? ""
            let other = row.alternatives.isEmpty ? "" : " • ≈ " + row.alternatives.map { String($0+1) }.joined(separator:", ")
            var explanation = ""
            if let index = row.before, row.after != nil,
               case let .regional(offset,count,worst) = previous[index].adjustment {
                let name = NSLocalizedString("Regional adjustment",comment:"")
                let magnitude = (offset.x*offset.x + offset.y*offset.y + offset.z*offset.z).squareRoot()
                explanation = String(format:" • %@ %.1f mm • n=%ld • max %.1f mm",locale:Locale.current,name,magnitude,count,worst)
            }
            pairs.addItem(withTitle:"\(i+1) • \(state) • \(prior) → \(next)\(distance)\(other)\(explanation)")
        }
        choose()
    }

    private func choose() {
        guard validIndex else { return }
        if proposals.indices.contains(pairs.indexOfSelectedItem) {
            let record = proposals[pairs.indexOfSelectedItem]
            before.selectItem(at:(record.before ?? -1)+1)
            after.selectItem(at:(record.after ?? -1)+1)
            if let i = record.before,
               let old = history.links.first(where:{ $0.refers(to:a.entries[i].revision,earlier:true) }),
               let j = b.entries.firstIndex(where:{ old.refers(to:$0.revision,earlier:false) }) {
                after.selectItem(at:j+1)
            }
        }
        describe()
    }

    private var active: [Tracking.History.Link] {
        history.active(previous:Set(a.entries.filter(\.item.covered).map(\.item.key)),
                       current:Set(b.entries.filter(\.item.covered).map(\.item.key)),
                       registration:currentRegistration,compatiblePhase:compatible.state == .on).filter { $0.sources != nil }
    }

    private var selectedRecord: Tracking.History.Link? {
        let i = records.indexOfSelectedItem-1
        return history.links.indices.contains(i) ? history.links[i] : nil
    }

    private func reloadRecords() {
        records.removeAllItems()
        records.addItem(withTitle:NSLocalizedString("Saved findings",comment:""))
        for (i,link) in history.links.enumerated() {
            let state: String
            switch Tracking.History.state(of:link,previous:a.revisions,current:b.revisions,registration:currentRegistration) {
            case .legacy: state = NSLocalizedString("Legacy record — associate manually",comment:"")
            case .unavailable: state = NSLocalizedString("Source unavailable",comment:"")
            case .pending: state = NSLocalizedString("Pending review",comment:"")
            case .reviewed: state = NSLocalizedString("Reviewed",comment:"")
            }
            let name = b.entries.first { link.refers(to:$0.revision,earlier:false) }?.title ?? ""
            let suffix = link.derivation == nil ? "" : " • " + NSLocalizedString("Guided copy",comment:"")
            records.addItem(withTitle:"\(i+1) • \(state) • \(name) • \(link.track.uuidString.prefix(8))\(suffix)")
        }
    }

    private func chooseRecord() {
        guard validIndex, let link = selectedRecord else { return }
        let i = a.entries.firstIndex { link.refers(to:$0.revision,earlier:true) }
        let j = b.entries.firstIndex { link.refers(to:$0.revision,earlier:false) }
        before.selectItem(at:(i ?? -1)+1)
        after.selectItem(at:(j ?? -1)+1)
        describe()
    }

    private var selection: (FollowUpSource,FollowUpSource)? {
        guard validIndex, a.entries.indices.contains(before.indexOfSelectedItem-1),
              b.entries.indices.contains(after.indexOfSelectedItem-1) else { return nil }
        return (a.entries[before.indexOfSelectedItem-1],b.entries[after.indexOfSelectedItem-1])
    }

    private func describe() {
        detail.stringValue = ""
        timeline.stringValue = ""
        guard !unreadable else {
            detail.stringValue = NSLocalizedString("The saved links of these exams could not be read. Their file was kept as it is and no change is saved over it.",comment:"Lesion follow-up: in place of the state of the selected pair")
            return
        }
        guard let (left,right) = selection else { return }
        let record = history.links.firstIndex {
            $0.refers(to:left.revision,earlier:true) && $0.refers(to:right.revision,earlier:false)
        }
        records.selectItem(at:(record ?? -1)+1)
        if let link = selectedRecord {
            let state = Tracking.History.state(of:link,previous:a.revisions,current:b.revisions,registration:currentRegistration)
            if state == .pending {
                detail.stringValue = NSLocalizedString("Pending review",comment:"")
                return
            }
            if let report = link.report {
                detail.stringValue = kindTitle(report.kind) + " • " + categoryTitle(report.category) +
                    " • " + String(report.revision.prefix(8)) + " • " + report.date.formatted()
            }
        }
        guard compatible.state == .on else { return }
        guard left.item.compatible(with:right.item) else {
            detail.stringValue = NSLocalizedString("Not assessable",comment:"")
            return
        }
        if let link = selectedRecord, !link.comparableMeasurements {
            detail.stringValue += " • " + NSLocalizedString("Not assessable",comment:"")
            return
        }
        guard let link = active.first(where:{ $0.previous.contains(left.item.key) && $0.current.contains(right.item.key) }) else {
            detail.stringValue = NSLocalizedString("Review organ, side and target identity before confirming.",comment:"")
            return
        }
        if !detail.stringValue.isEmpty { detail.stringValue += "\n" }
        detail.stringValue += "✓ \(link.previous.count) → \(link.current.count)"
        guard link.previous.count == 1, link.current.count == 1,
              let difference = Tracking.Difference(from:left.item,to:right.item,earlier:a.date,later:b.date) else { return }
        let percent = difference.percent.map { String(format:" • %+.2f%%",locale:Locale.current,$0) } ?? ""
        detail.stringValue += String(format:" • Δ %+.3f ",locale:Locale.current,difference.change) + left.item.unit.rawValue + percent
        var rows = [String]()
        func entry(_ visit: Visit,_ source: FollowUpSource) -> String {
            visit.date.formatted(date:.numeric,time:.omitted)+" • "+source.item.method+" "+source.item.value.formatted()+" "+source.item.unit.rawValue
        }
        rows = [entry(a,left),entry(b,right)]
        var start = left.item.key
        for i in (0..<index).reversed() {
            let earlier = visits[i], later = visits[i+1]
            let preceding = links(earlier,later)
            guard earlier.unchanged(), later.unchanged(),
                  let pair = preceding.active(previous:Set(earlier.entries.map(\.item.key)),
                                              current:Set(later.entries.map(\.item.key)),
                                              registration:alignment(earlier,later).1,compatiblePhase:compatible.state == .on)
                    .first(where:{ $0.current == [start] && $0.previous.count == 1 }),
                  let initial = earlier.entries.first(where:{ $0.item.key == pair.previous[0] && $0.item.covered }) else { break }
            start = initial.item.key
            rows.insert(entry(earlier,initial),at:0)
        }
        timeline.stringValue = rows.joined(separator:" → ")
    }

    @objc private func jump() {
        guard check() else { return }
        let dictionary = Thread.current.threadDictionary
        let key = "org.isix.viewer.independentNavigation"
        let previous = dictionary[key]
        dictionary[key] = true
        defer {
            if let previous { dictionary[key] = previous }
            else { dictionary.removeObject(forKey:key) }
        }
        for (visit,button) in [(a,before),(b,after)] {
            let i = button.indexOfSelectedItem-1
            guard let viewer = visit.viewer, visit.entries.indices.contains(i) else { continue }
            let entry = visit.entries[i]
            guard let index = visit.imageIndex(of:entry) else { continue }
            viewer.imageView()?.setIndex(index)
            viewer.adjustSlider()
            if let point = entry.focus, let view = viewer.imageView(), view.curImage == index,
               let pix = view.curDCM {
                let origin = ViewTransform.openingOrigin(content:CGRect(origin:point,size:CGSize(width:1,height:1)),
                    width:pix.pwidth,height:pix.pheight,scale:view.scaleValue,pixelRatio:pix.pixelRatio)
                view.setOriginX(origin.x,y:origin.y)
                ViewerFusedPair.frame(with:viewer,fresh:false,leads:true)
            }
            viewer.window?.orderFront(nil)
            // The other visit stays where it is; a series fused with this one does not.
            ViewerFusedPair.place(with:viewer,leads:true)
        }
    }

    @objc private func confirm() { commit(split:false) }
    @objc private func branch() { commit(split:true) }

    private func commit(split: Bool) {
        guard check(), editable() else { return }
        guard compatible.state == .on, let (left,right) = selection,
              left.item.compatible(with:right.item) else { NSSound.beep(); return }
        var prior = [left.item.key], next = [right.item.key]
        // The link the pair has here already, also when the menu does not show it.
        var own = history.links.first { $0.refers(to:left.revision,earlier:true) && $0.refers(to:right.revision,earlier:false) }
        if split {
            guard let link = active.first(where: { $0.previous.contains(left.item.key) != $0.current.contains(right.item.key) })
            else { NSSound.beep(); return }
            prior = Array(Set(prior+link.previous)).sorted()
            next = Array(Set(next+link.current)).sorted()
            own = link
        }
        let track = own?.track
        let found: Tracking.Identity
        do { found = try identity(left,right,previous:prior,current:next,own:track) }
        catch { NSAlert(error:error).runModal(); return }
        // Before the question: nobody reviews a pair that cannot be confirmed.
        guard confirmed(previous:prior,current:next,as:found) != nil else { refuse(previous:prior,current:next); return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Confirm",comment:"")
        alert.informativeText = ([a.confirmation,a.display(left),"",b.confirmation,b.display(right),"\(prior.count) → \(next.count)",
                                 NSLocalizedString("Review organ, side and target identity before confirming.",comment:"")]).joined(separator:"\n")
        alert.addButton(withTitle:NSLocalizedString("Confirm",comment:""))
        alert.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
        if case .unified = found {
            alert.informativeText += "\n\n" + NSLocalizedString("This lesion has another identifier in other intervals. Confirming gives it the same one in all of them. Measurement types and categories are kept.",comment:"Lesion follow-up: in the question that confirms a pair")
        }
        guard alert.runModal() == .alertFirstButtonReturn, check(), editable() else { return }
        do {
            // What the question was about, still: a report or a mask can have come meanwhile.
            guard try identity(left,right,previous:prior,current:next,own:track) == found,
                  let updated = confirmed(previous:prior,current:next,as:found) else { refuse(previous:prior,current:next); return }
            if case .unified(let track,let others) = found, try !store.unify(others,as:track) { refuse(previous:prior,current:next); return }
            history = updated
        } catch {
            NSAlert(error:error).runModal()
            load()
            reloadRecords()
            describe()
            return
        }
        save()
    }

    /// The same measurements may have been confirmed first in the interval before
    /// or in the one after, which the reader can open in any order. `own` is the
    /// track of the link that is confirmed again or extended.
    private func identity(_ left: FollowUpSource, _ right: FollowUpSource, previous: [String], current: [String],
                          own: UUID?) throws -> Tracking.Identity {
        func track(_ earlier: Visit, _ later: Visit, where match: (Tracking.History.Link) -> Bool) -> UUID? {
            guard earlier.unchanged(), later.unchanged() else { return nil }
            return links(earlier,later).active(previous:Set(earlier.entries.map(\.item.key)),current:Set(later.entries.map(\.item.key)),
                                               registration:alignment(earlier,later).1,compatiblePhase:compatible.state == .on)
                .first(where:match)?.track
        }
        let before = index > 0 ? track(visits[index-1],a) { $0.current == previous } : nil
        let after = visits.indices.contains(index+2) ? track(b,visits[index+2]) { $0.previous == current } : nil
        let reports = try reportArchive().journal
        let imported = [left,right].compactMap { reports.origin(revision:$0.item.key) }
        return Tracking.identity(known:imported+[before,own,after].compactMap { $0 },
                                 imported:reports.importedTracks.union(imported),exported:Set(reports.tracks.values))
    }

    /// The links of the interval with the pair confirmed; nil when its identity refuses it.
    private func confirmed(previous: [String], current: [String], as identity: Tracking.Identity) -> Tracking.History? {
        var links = history
        if case .unified(let track,let others) = identity, !links.unify(others,as:track) { return nil }
        guard identity != .conflict, links.confirm(previous:previous,current:current,registration:currentRegistration,
                                                   track:identity.track,revisions:a.revisions+b.revisions) else { return nil }
        return links
    }

    /// Says why when it is the identity. A pair that no identity would let be
    /// confirmed, as one of several measurements to several, has another cause.
    private func refuse(previous: [String], current: [String]) {
        NSSound.beep()
        var links = history
        guard links.confirm(previous:previous,current:current,registration:currentRegistration,
                            revisions:a.revisions+b.revisions) else { return }
        detail.stringValue = NSLocalizedString("Not confirmed. One of these measurements already has another identifier, given by an imported report or used by another lesion.",comment:"Lesion follow-up: why a pair was refused")
    }

    @objc private func unlink() {
        guard check(), editable(), let link = selectedRecord else { return }
        history.unlink(link)
        records.selectItem(at:0)
        save()
    }

    @objc private func undoLink() {
        guard check(), editable() else { return }
        history.undoLast()
        save()
    }

    private func save() {
        do { try store.write(history,historyKey) }
        catch {
            NSAlert(error:error).runModal()
            load()
        }
        reloadRecords()
        describe()
    }
}

// MARK: - Manual reporting

private extension ViewerLesionFollowUp {
    typealias Choice = Tracking.ReportSelection

    func kindTitle(_ kind: Choice.Kind) -> String {
        switch kind {
        case .longAxis: NSLocalizedString("Long axis",comment:"")
        case .shortAxis: NSLocalizedString("Short axis",comment:"")
        case .distance: NSLocalizedString("Distance",comment:"")
        case .area: NSLocalizedString("Area",comment:"")
        case .volume: NSLocalizedString("Volume",comment:"")
        case .nonMeasurable: NSLocalizedString("Non-measurable",comment:"")
        case .notAssessed: NSLocalizedString("Not assessed",comment:"")
        }
    }

    func categoryTitle(_ category: Choice.Category) -> String {
        switch category {
        case .unspecified: NSLocalizedString("Unspecified",comment:"")
        case .target: NSLocalizedString("Target",comment:"")
        case .nonTarget: NSLocalizedString("Non-target",comment:"")
        }
    }

    @objc func editMeasurements() {
        guard check(), editable() else { return }
        guard let link = selectedRecord, compatible.state == .on, let (left,right) = selection,
              link.previous.count == 1, link.current.count == 1,
              Tracking.History.state(of:link,previous:a.revisions,current:b.revisions,
                                     registration:currentRegistration) == .reviewed else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Reportable measurements",comment:"")
        alert.informativeText = NSLocalizedString("Choose the measurement and meaning for each visit. The image and other measurements are preserved.",comment:"")
        let form = NSView(frame:NSRect(x:0,y:0,width:480,height:174))
        let kinds = Choice.Kind.allCases
        let categories = Choice.Category.allCases
        func row(_ visit: Visit, _ selected: FollowUpSource, _ choice: Choice?, y: CGFloat) -> () -> Choice? {
            let field = NSTextField(labelWithString:visit.date.formatted(date:.numeric,time:.omitted))
            field.frame = NSRect(x:0,y:y+60,width:480,height:20)
            let sources = NSPopUpButton(frame:NSRect(x:0,y:y+30,width:480,height:26))
            for (i,entry) in visit.entries.enumerated() {
                sources.addItem(withTitle:"\(i+1) • \(visit.display(entry)) • \(entry.item.key.prefix(8))")
                if entry.item.key == selected.item.key { sources.selectItem(at:i) }
            }
            let type = NSPopUpButton(frame:NSRect(x:0,y:y,width:235,height:26))
            type.addItem(withTitle:NSLocalizedString("Choose type…",comment:""))
            type.addItems(withTitles:kinds.map { kindTitle($0) })
            let category = NSPopUpButton(frame:NSRect(x:245,y:y,width:235,height:26))
            category.addItems(withTitles:categories.map { categoryTitle($0) })
            if let choice {
                type.selectItem(at:(kinds.firstIndex(of:choice.kind) ?? -1)+1)
                category.selectItem(at:categories.firstIndex(of:choice.category) ?? 0)
            }
            for view in [field,sources,type,category] as [NSView] { form.addSubview(view) }
            return {
                let j = sources.indexOfSelectedItem, k = type.indexOfSelectedItem-1, c = category.indexOfSelectedItem
                guard visit.entries.indices.contains(j), kinds.indices.contains(k), categories.indices.contains(c) else { return nil }
                return Choice(kind:kinds[k],category:categories[c],measurement:visit.entries[j].item,context:"viewer")
            }
        }
        let prior = row(a,left,link.priorReport,y:90)
        let current = row(b,right,link.report,y:0)
        alert.accessoryView = form
        alert.addButton(withTitle:NSLocalizedString("Confirm",comment:""))
        alert.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
        guard alert.runModal() == .alertFirstButtonReturn, check(), selectedRecord == link else { return }
        guard let first = prior(), let second = current(),
              history.select(first,second,for:link,revisions:a.revisions+b.revisions) else {
            detail.stringValue = NSLocalizedString("Choose compatible measurements that are not assigned to another finding.",comment:"")
            return
        }
        chooseRecord()
        save()
    }

    func summaryRows() -> [Tracking.SummaryRow] {
        guard check() else { return [] }
        return active.compactMap { link in
            guard let left = a.entries.first(where:{ link.previous == [$0.item.key] }),
                  let right = b.entries.first(where:{ link.current == [$0.item.key] }) else { return nil }
            return Tracking.SummaryRow(link:link,name:right.title,previous:left.item,current:right.item,
                                       earlier:a.date,later:b.date,registration:currentRegistration)
        }
    }

    @objc func previewSummary() {
        let rows = summaryRows()
        guard !rows.isEmpty else { detail.stringValue = NSLocalizedString("No reviewed comparisons available.",comment:""); return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Select reviewed comparisons",comment:"")
        let boxes = rows.enumerated().map { i,row in
            let button = NSButton(checkboxWithTitle:"\(i+1) • \(row.name) • \(row.link.track.uuidString.prefix(8))",target:nil,action:nil)
            button.state = row.link == selectedRecord ? .on : .off
            button.frame = NSRect(x:2,y:(rows.count-i-1)*24,width:446,height:24)
            return button
        }
        let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:470,height:min(240,rows.count*24)))
        scroll.hasVerticalScroller = true
        let content = NSView(frame:NSRect(x:0,y:0,width:450,height:rows.count*24))
        boxes.forEach { content.addSubview($0) }
        scroll.documentView = content
        scroll.contentView.scroll(to:NSPoint(x:0,y:max(0,content.frame.height-scroll.contentSize.height)))
        alert.accessoryView = scroll
        alert.addButton(withTitle:NSLocalizedString("Preview",comment:""))
        alert.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
        guard alert.runModal() == .alertFirstButtonReturn, summaryRows() == rows else { return }
        let selected = zip(rows,boxes).compactMap { row,button in
            button.state == .on ? row.text(locale:.current,timeZone:.current) : nil
        }
        guard !selected.isEmpty else { return }
        let preview = NSAlert()
        preview.messageText = NSLocalizedString("Reviewed comparisons",comment:"")
        let text = selected.joined(separator:"\n")
        let panel = NSTextView.scrollableTextView()
        panel.frame = NSRect(x:0,y:0,width:520,height:190)
        guard let view = panel.documentView as? NSTextView else { return }
        view.isEditable = false
        view.string = text
        preview.accessoryView = panel
        preview.addButton(withTitle:NSLocalizedString("Copy",comment:""))
        preview.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
        guard preview.runModal() == .alertFirstButtonReturn else { return }
        guard summaryRows() == rows else {
            detail.stringValue = NSLocalizedString("Source changed. Open the preview again.",comment:"")
            return
        }
        NSPasteboard.general.clearContents()
        if !NSPasteboard.general.setString(text,forType:.string) { NSSound.beep() }
    }
}

// MARK: - Assisted CT time-point assessment

private extension ViewerLesionFollowUp {
    typealias Assessment = TargetResponse

    private func acquisition(_ visit: Visit) -> Double {
        guard let images = visit.viewer?.pixList(visit.identity.phase) as? [DCMPix],
              images.allSatisfy({ $0.sliceThickness > 0 && $0.sliceThickness <= 5 }) else { return 0 }
        return images.map(\.sliceThickness).max() ?? 0
    }

    /// A saved result is historical once an input, its reportable category
    /// or its alignment changes. Do not carry that nadir into a new visit.
    func episodeIsCurrent(_ episode: Assessment.Episode) -> Bool {
        let inputs = [episode.baseline]+episode.visits
        for (prior,later) in zip(inputs,inputs.dropFirst()) {
            guard let first = visits.first(where:{ lesionFingerprint([$0.identity.study]) == prior.study }),
                  let second = visits.first(where:{ lesionFingerprint([$0.identity.study]) == later.study }),
                  first.unchanged(), second.unchanged(), first.date == prior.date, second.date == later.date,
                  acquisition(first) == prior.thicknessMM, acquisition(second) == later.thicknessMM else { return false }
            let stored = links(first,second)
            let verified = stored.active(previous:Set(first.revisions.map(\.key)),current:Set(second.revisions.map(\.key)),
                                         registration:alignment(first,second).1,compatiblePhase:true)
            for reading in later.readings {
                guard let earlier = prior.readings.first(where:{ $0.track == reading.track }),
                      stored.supports(reading,after:earlier,active:verified,earlier:first.revisions,
                                      later:second.entries.map(\.revision)) else { return false }
            }
        }
        return true
    }

    private func answerTitle(_ answer: Assessment.Answer) -> String {
        switch answer {
        case .measured: NSLocalizedString("Measured",comment:"")
        case .disappeared: NSLocalizedString("Disappeared",comment:"")
        case .tooSmall: NSLocalizedString("Present, too small to measure",comment:"")
        case .missing: NSLocalizedString("Not assessed",comment:"")
        case .notTarget: NSLocalizedString("Not a target",comment:"RECIST 1.1: state of a measurement of the earlier exam that is not a target lesion")
        }
    }

    /// The targets the time point has to answer for, those with nothing measured
    /// in the later exam included.
    private func targetRoster(continuing episode: Assessment.Episode?) -> Assessment.Roster {
        func entries(_ visit: Visit) -> [Assessment.Roster.Entry] { visit.entries.map { .init(item:$0.item,revision:$0.revision) } }
        var preceding = [Tracking.History.Link]()
        if index > 0, visits[index-1].unchanged() {
            let before = visits[index-1]
            preceding = links(before,a).active(previous:Set(before.revisions.map(\.key)),current:Set(a.revisions.map(\.key)),
                                               registration:alignment(before,a).1,compatiblePhase:true)
        }
        return .init(history:history,active:active,preceding:preceding,earlier:entries(a),later:entries(b),episode:episode)
    }

    /// The lesion by the name of its measurement in the earlier exam, or of the
    /// last one that an open exam has of it.
    private func name(_ subject: Assessment.Roster.Subject) -> String {
        let source = (a.entries+visits.flatMap(\.entries)).first { $0.item.key == subject.revision }
        guard let source, !source.title.isEmpty else { return String(subject.track.uuidString.prefix(6)) }
        return source.title
    }

    private func explain(_ refusal: Assessment.Unanswered, _ roster: Assessment.Roster) -> String {
        func names(_ tracks: [UUID]) -> String {
            roster.subjects.filter { tracks.contains($0.track) }.map { subject in
                let source = a.entries.first { $0.item.key == subject.revision }
                return source.map { a.display($0) } ?? name(subject)
            }.joined(separator:"; ")
        }
        var lines = [String]()
        if !refusal.open.isEmpty {
            lines.append(String(format:NSLocalizedString("Not calculated. Choose the organ and the state of: %@",comment:"RECIST 1.1: %@ is the list of the target lesions without them"),names(refusal.open)))
        }
        if !refusal.unreviewed.isEmpty {
            lines.append(String(format:NSLocalizedString("Not calculated. Confirm the pair and choose Target for both exams in the reportable measurements of: %@",comment:"RECIST 1.1: %@ is the list of the lesions measured in both exams and not reviewed as targets in the two"),names(refusal.unreviewed)))
        }
        return lines.joined(separator:"\n")
    }

    @objc func assessTargets() {
        guard check(), compatible.state == .on else { NSSound.beep(); return }
        let earlier = lesionFingerprint([a.identity.study]), later = lesionFingerprint([b.identity.study])
        let dates = Dictionary(visits.map { (lesionFingerprint([$0.identity.study]),$0.date) },uniquingKeysWith:{ first,_ in first })
        let stored = store.response(earlier:earlier,later:later,open:Set(dates.keys))
        let journalKey = stored.found?.name ?? FollowUpStore.responses + lesionFingerprint([UUID().uuidString])
        var journal = stored.found?.journal ?? .init()
        let renamed = journal.move(FollowUpSource.renamed(visits.flatMap(\.rois))), redated = journal.follow(dates:dates)
        if renamed || redated { try? store.write(journal,journalKey) }
        else { _ = try? store.take(journalKey,as:Assessment.Journal.self) }
        // What the patient was called at the baseline: the exams, checked to be
        // of one patient, are what tells the episode.
        let patient = journal.current?.baseline.patient ??
            lesionFingerprint([a.identity.patient,a.identity.name,String(describing:a.identity.birth)])
        let previous = journal.current
        let continued = previous?.visits.last?.study == earlier && previous.map(episodeIsCurrent) == true ? previous : nil
        let roster = targetRoster(continuing:continued)
        let subjects = roster.subjects
        let alert = NSAlert()
        alert.messageText = Assessment.version
        alert.informativeText = NSLocalizedString("Select reviewed targets. Group paired organs and all lymph nodes together.",comment:"")
        if stored.found == nil && stored.unreadable {
            alert.informativeText += "\n\n" + NSLocalizedString("A saved response assessment could not be read. Its file was kept as it is and nothing is saved over it.",comment:"Lesion follow-up, RECIST 1.1")
        }
        if subjects.contains(where:{ if case .earlier = $0.evidence { true } else { false } }) {
            alert.informativeText += "\n\n" + NSLocalizedString("Measurements of the earlier exam without a pair are listed too. Say whether the lesion disappeared, was not assessed or is not a target. Each length counts as the long axis, or as the short axis of a lymph node.",comment:"RECIST 1.1")
        }
        let guidance = alert.informativeText
        let h = 125 + 30*subjects.count
        let content = NSView(frame:NSRect(x:0,y:0,width:560,height:h))
        func menu(_ items: [String], _ x: Int, _ y: Int, _ w: Int) -> NSPopUpButton {
            let button = NSPopUpButton(frame:NSRect(x:x,y:y,width:w,height:26))
            button.addItems(withTitles:items)
            content.addSubview(button)
            return button
        }
        let action = menu([NSLocalizedString("Choose baseline…",comment:""),
                           NSLocalizedString("New baseline",comment:"") + " • " + a.title,
                           NSLocalizedString("Continue episode",comment:""),
                           NSLocalizedString("Saved findings",comment:"")],0,h-30,557)
        action.autoenablesItems = false
        action.item(at:2)?.isEnabled = continued != nil
        action.item(at:3)?.isEnabled = previous != nil
        let organs = Assessment.Organ.allCases
        let selections = subjects.enumerated().map { i,subject in
            let y = h-62-30*i
            let source = a.entries.first { $0.item.key == subject.revision }
            var title = "\(subject.track.uuidString.prefix(6)) • \(name(subject))"
            if case .pair(_,let report) = subject.evidence, let now = b.entries.first(where:{ $0.item.key == report.revision }) {
                title = "\(subject.track.uuidString.prefix(6)) • \(now.title)"
            } else if case .earlier = subject.evidence, let source {
                // Its track may be new, and tells the reader nothing.
                title = name(subject) + " • " + source.item.value.formatted(.number.precision(.fractionLength(0...1))) + " mm"
            }
            let label = NSTextField(labelWithString:title)
            label.frame = NSRect(x:0,y:y,width:152,height:24)
            label.lineBreakMode = .byTruncatingTail
            label.toolTip = source.map { a.display($0) } ?? title
            content.addSubview(label)
            let organ = menu(["—"] + organs.map { $0.rawValue },156,y,170)
            organ.selectItem(at:(organs.firstIndex { $0 == subject.organ } ?? -1)+1)
            let paired = !subject.answers.isEmpty
            let state = menu([paired ? NSLocalizedString("Choose state…",comment:"RECIST 1.1: before the state of a target lesion is chosen")
                                     : NSLocalizedString("Pending review",comment:"")],328,y,229)
            // A target with nothing in the earlier exam is measured by one of the measurements of the later.
            let states = subject.answers.flatMap { answer -> [(answer:Assessment.Answer,measurement:String?)] in
                answer == .measured && !subject.measurements.isEmpty ? subject.measurements.map { (answer:answer,measurement:$0) } : [(answer:answer,measurement:nil)]
            }
            for (answer,measurement) in states {
                let entry = measurement.flatMap { key in b.entries.first { $0.item.key == key } }
                // By the menu: the button would drop an item with the title of another.
                state.menu?.addItem(withTitle:([answerTitle(answer)]+[entry.map { b.display($0) }].compactMap { $0 }).joined(separator:" • "),
                                    action:nil,keyEquivalent:"")
            }
            for button in [organ,state] { button.isEnabled = paired }
            return (organ,state,states)
        }
        let others = menu([NSLocalizedString("Non-target",comment:"") + " • NE",
                           NSLocalizedString("Non-target",comment:"") + " • CR",
                           NSLocalizedString("Non-target",comment:"") + " • non-CR/non-PD",
                           NSLocalizedString("Non-target",comment:"") + " • PD"],0,34,557)
        let new = menu([NSLocalizedString("New lesion — indeterminate",comment:""),
                        NSLocalizedString("No new lesion",comment:""),
                        NSLocalizedString("Unequivocal new lesion",comment:"")],0,3,557)
        let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:580,height:min(315,h)))
        scroll.hasVerticalScroller = true
        scroll.documentView = content
        scroll.contentView.scroll(to:NSPoint(x:0,y:max(0,content.frame.height-scroll.contentSize.height)))
        alert.accessoryView = scroll
        alert.addButton(withTitle:NSLocalizedString("Preview",comment:""))
        alert.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
        var targets = (baseline:[Assessment.Reading](),current:[Assessment.Reading]())
        while true {
            guard alert.runModal() == .alertFirstButtonReturn, check(), action.indexOfSelectedItem > 0 else { return }
            guard action.indexOfSelectedItem != 3 else { break }
            var choices = [UUID:(organ:Assessment.Organ?,answer:Assessment.Answer?)](), measurements = [UUID:String]()
            for (subject,menus) in zip(subjects,selections) where choices[subject.track] == nil {
                let organ = menus.0.indexOfSelectedItem-1, state = menus.1.indexOfSelectedItem-1
                let chosen = menus.2.indices.contains(state) ? menus.2[state] : nil
                choices[subject.track] = (organ:organs.indices.contains(organ) ? organs[organ] : nil,answer:chosen?.answer)
                measurements[subject.track] = chosen?.measurement
            }
            do {
                targets = try roster.readings(continuing:action.indexOfSelectedItem == 2,
                                              choices,measurements:measurements)
                break
            } catch let refusal as Assessment.Unanswered {
                // The same sheet again, with what was filled in.
                alert.informativeText = explain(refusal,roster) + "\n\n" + guidance
                alert.layout()
            } catch {
                detail.stringValue = NSLocalizedString("Not assessable",comment:"") + " • " + String(describing:error)
                return
            }
        }
        let historical = action.indexOfSelectedItem == 3
        // Nothing is stored before the reader confirms what the preview shows.
        var draft = journal
        do {
            if !historical {
                let visit = Assessment.Visit(patient:patient,study:later,date:b.date,thicknessMM:acquisition(b),
                    readings:targets.current,nonTargets:Assessment.NonTargets.allCases[others.indexOfSelectedItem],
                    newLesion:Assessment.NewLesion.allCases[new.indexOfSelectedItem])
                if action.indexOfSelectedItem == 2, let previous, let last = previous.visits.last {
                    guard last.study == earlier, episodeIsCurrent(previous) else { throw Assessment.Limitation.conflictingIdentity }
                    try draft.revise(baseline:previous.baseline,visits:previous.visits+[visit])
                } else {
                    let start = Assessment.Visit(patient:patient,study:earlier,date:a.date,thicknessMM:acquisition(a),
                        readings:targets.baseline,nonTargets:.notEvaluated,newLesion:.indeterminate)
                    try draft.revise(baseline:start,visits:[visit])
                }
            }
            guard let episode = draft.current else { return }
            let rows = try episode.calculate()
            let valid = episodeIsCurrent(episode)
            let status = !valid ? NSLocalizedString("Source changed. Open the preview again.",comment:"") :
                episode.reviewedAt == nil ? NSLocalizedString("Pending review",comment:"") : NSLocalizedString("Reviewed",comment:"")
            var lines = ["\(episode.revision.uuidString.prefix(8)) • \(episode.baseline.date.formatted()) • \(rows.first?.baseline ?? 0) mm"]
            for row in rows {
                let sum = row.sum.map { "\($0) mm" } ?? "—"
                let note = row.limitation.map { " • " + $0.rawValue } ?? ""
                lines.append("\(row.date.formatted()) • \(sum) • nadir \(row.nadir) mm (\(row.nadirDate.formatted()) • \(row.nadirRevision.uuidString.prefix(8))) • \(row.targets.rawValue) → \(row.overall.rawValue)\(note)")
            }
            let result = AssessmentResultAlert.result(title:Assessment.version + " • " + status,
                                                      text:lines.joined(separator:"\n"),historical:historical)
            let response = result.runModal()
            guard check() else { return }
            if historical {
                guard response == .alertSecondButtonReturn else { return }
                if episode.reviewedAt != nil {
                    guard AssessmentResultAlert.deletion().runModal() == .alertFirstButtonReturn, check() else { return }
                }
                draft.undoLast()
            } else {
                guard response == .alertFirstButtonReturn else { return }
                guard episodeIsCurrent(episode) else {
                    detail.stringValue = NSLocalizedString("Source changed. Open the preview again.",comment:"")
                    return
                }
                draft.review(episode.revision)
            }
            if draft.current == nil { try store.remove(journalKey) } else { try store.write(draft,journalKey) }
        } catch {
            detail.stringValue = NSLocalizedString("Not assessable",comment:"") + " • " + String(describing:error)
        }
    }
}

// MARK: - Result of an assessment

/// The questions about an assessment. One that was only calculated is stored by
/// Confirm, and has nothing to delete. AppKit gives Escape to the button
/// whose title is its own word for Cancel, which in some languages is also the
/// word for Undo: here the keys are given by what each button does, and the one
/// that deletes has none.
@MainActor
private enum AssessmentResultAlert {
    static func result(title: String, text: String, historical: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle:historical ? NSLocalizedString("OK",comment:"") : NSLocalizedString("Confirm",comment:""))
        if historical { addDeletion(to:alert) } else { addCancel(to:alert) }
        return alert
    }

    /// Asked before an assessment that was reviewed goes.
    static func deletion() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("Delete the last assessment, which was already reviewed?",comment:"RECIST 1.1 result")
        alert.informativeText = NSLocalizedString("It cannot be recovered. The measurements and the links of the lesions are kept.",comment:"RECIST 1.1 result: deleting a reviewed assessment")
        addDeletion(to:alert)
        return alert
    }

    private static func addDeletion(to alert: NSAlert) {
        let delete = alert.addButton(withTitle:NSLocalizedString("Delete Last Assessment",comment:"RECIST 1.1 result: button that deletes the assessment it shows"))
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        addCancel(to:alert)
    }

    private static func addCancel(to alert: NSAlert) {
        alert.addButton(withTitle:NSLocalizedString("Cancel",comment:"")).keyEquivalent = "\u{1b}"
    }
}

// MARK: - Comprehensive measurement reports

private extension ViewerLesionFollowUp {
    typealias Report = DICOMLinearReport
    typealias Source = DICOMDerivedDocument.Source
    typealias Failure = DICOMDerivedDocument.Failure

    func reportArchive() throws -> Report.Archive {
        guard let folder = FollowUpJournal.folder(.reports) else { throw Failure.source }
        return try Report.Archive(folder:folder)
    }

    @objc func measurementReport(_ sender: NSPopUpButton) {
        do {
            switch sender.indexOfSelectedItem {
            case 1:
                guard check(), !active.isEmpty else { throw Failure.measurement }
                let selection = NSAlert()
                selection.messageText = NSLocalizedString("Select reviewed comparisons",comment:"")
                let candidates = active.filter { link in
                    guard link.current.count == 1, link.previous.count == 1 else { return false }
                    return b.entries.contains { $0.item.key == link.current[0] && $0.endpoints != nil }
                }
                guard !candidates.isEmpty else { throw Failure.measurement }
                let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:500,height:min(255,candidates.count*28+26)))
                scroll.hasVerticalScroller = true
                let controls = NSView(frame:NSRect(x:0,y:0,width:470,height:candidates.count*28+26))
                let boxes = candidates.enumerated().map { i,link in
                    let name = b.entries.first { $0.item.key == link.current[0] }.map { b.display($0) } ?? ""
                    let label = "\(link.track.uuidString.prefix(8)) • \(name)"
                    let box = NSButton(checkboxWithTitle:label,target:nil,action:nil)
                    box.frame = NSRect(x:0,y:28*(candidates.count-i),width:462,height:26)
                    box.state = link == selectedRecord ? .on : .off
                    controls.addSubview(box)
                    return box
                }
                let add = NSButton(checkboxWithTitle:NSLocalizedString("Import into database",comment:""),target:nil,action:nil)
                add.frame = NSRect(x:0,y:0,width:462,height:26)
                controls.addSubview(add)
                scroll.documentView = controls
                selection.accessoryView = scroll
                selection.informativeText = b.confirmation
                selection.addButton(withTitle:NSLocalizedString("Export",comment:""))
                selection.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
                guard selection.runModal() == .alertFirstButtonReturn else { return }
                let selected = zip(candidates,boxes).compactMap { $1.state == .on ? $0 : nil }
                guard !selected.isEmpty else { throw Failure.measurement }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "SR-\(UUID().uuidString).dcm"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try export(selected,to:url)
                if add.state == .on { processGraph?.currentBrowser?.addFilesAndFolder(toDatabase:[url.path]) }
                else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            case 2:
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = false
                panel.canChooseDirectories = false
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try receive(url)
            case 3: try inspectReceived()
            default: break
            }
        } catch { NSAlert(error:error).runModal() }
    }

    @objc(exportReviewedMeasurementReportToURL:error:)
    func exportReviewedMeasurementReport(to url: URL) throws {
        guard let selectedRecord else { throw Failure.measurement }
        try export([selectedRecord],to:url)
    }

    func export(_ links: [Tracking.History.Link], to url: URL) throws {
        guard check(), let viewer = b.viewer, let pixes = viewer.pixList(b.identity.phase) as? [DCMPix],
              !links.isEmpty, links.allSatisfy({ active.contains($0) }) else { throw Failure.measurement }
        let archive = try reportArchive()
        var bindings = [String:UUID]()
        let values = try links.map { link -> (Report.Measurement,Source) in
            guard link.previous.count == 1, link.current.count == 1,
                  let current = b.entries.first(where:{ $0.item.key == link.current[0] }),
                  let points = current.endpoints, current.item.unit == .mm,
                  pixes.indices.contains(current.slice) else { throw Failure.measurement }
            let pix = pixes[current.slice]
            guard let path = pix.srcFile,
                  let frame = PresentationStateOverlay.frameNumber(frameInFile:pix.frameNo) else { throw Failure.source }
            let source = try Source(url:URL(fileURLWithPath:path),frame:frame)
            guard source.study == b.identity.study, source.patient == b.identity.patient,
                  source.series == b.identity.series, source.sop == pix.imageObj()?.sopInstanceUID(),
                  source.columns == pix.pwidth, source.rows == pix.pheight else { throw Failure.source }
            let uid = archive.journal.uid(for:link.track)
            let kind: Report.Kind
            switch link.report?.kind {
            case .longAxis: kind = .longAxis
            case .shortAxis: kind = .shortAxis
            case .distance, nil: kind = .distance
            default: throw Failure.measurement
            }
            let ref = Report.Reference(series:source.series,sopClass:source.sopClass,sop:source.sop,frame:source.frame)
            let name = current.title.isEmpty ? link.track.uuidString : current.title
            let value = Report.Measurement(trackingUID:uid,identifier:name,kind:kind,mm:current.item.value,
                                           points:points,reference:ref)
            bindings[uid] = link.track
            return (value,source)
        }
        try archive.publish(values,bindings:bindings,to:url)
    }

    struct Located {
        let viewer: ViewerController
        let identity: CTViewerIdentity
        let image: DCMPix
        let slice: Int
        let source: Source
    }

    /// An absent series can arrive later. A matching SOP in the wrong
    /// context, an impossible frame or a contradictory ruler is an error.
    func locate(_ value: Report.Measurement, in document: Report.Document) throws -> Located? {
        var result: Located?
        let ref = value.reference
        for case let viewer as ViewerController in ViewerController.getDisplayed2DViewers() ?? [] {
            guard let identity = CTViewerIdentity(viewer), identity.study == document.study,
                  identity.series == ref.series, let list = viewer.pixList(identity.phase) as? [DCMPix] else { continue }
            for (i,pix) in list.enumerated() where pix.imageObj()?.sopInstanceUID() == ref.sop {
                guard let path = pix.srcFile else { throw Failure.source }
                let source = try Source(url:URL(fileURLWithPath:path),frame:ref.frame)
                guard try Report.patient(source.header) == document.patient, source.study == document.study,
                      source.sop == ref.sop else { throw Failure.source }
                try value.validate(source:source)
                guard PresentationStateOverlay.frameNumber(frameInFile:pix.frameNo) == (ref.frame ?? 1) else { continue }
                guard result == nil else { throw Failure.conflict }
                result = Located(viewer:viewer,identity:identity,image:pix,slice:i,source:source)
            }
        }
        return result
    }

    func lines(_ value: Report.Measurement, available: Bool) -> String {
        let kind: Choice.Kind = value.kind == .longAxis ? .longAxis : value.kind == .shortAxis ? .shortAxis : .distance
        let ref = value.reference
        let frame = ref.frame.map { " #\($0)" } ?? ""
        let warning = available ? "" : " • " + NSLocalizedString("Source unavailable",comment:"")
        return "\(value.identifier.prefix(60)) • \(kindTitle(kind)) • \(value.mm.formatted()) mm • …\(ref.sop.suffix(10))\(frame)\(warning)"
    }

    @objc(importMeasurementReportFromURL:error:)
    func receive(_ url: URL) throws {
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 8*1024*1024 else {
            throw Failure.document
        }
        let data = try Data(contentsOf:url)
        let report = try Report.decode(data)
        var archive = try reportArchive()
        guard let viewer = originViewer, let pix = viewer.imageView()?.curDCM, let path = pix.srcFile,
              let frame = PresentationStateOverlay.frameNumber(frameInFile:pix.frameNo),
              try Report.patient(Source(url:URL(fileURLWithPath:path),frame:frame).header) == report.patient else {
            throw Failure.source
        }
        guard try archive.journal.add(report,data:data) else {
            detail.stringValue = NSLocalizedString("Already imported",comment:"")
            return
        }
        let preview = NSAlert()
        preview.messageText = "DICOM SR • " + NSLocalizedString("Pending review",comment:"")
        let descriptions = try report.measurements.map { value in
            try lines(value,available:locate(value,in:report) != nil) + "\n" + value.trackingUID
        }
        let panel = NSTextView.scrollableTextView()
        panel.frame = NSRect(x:0,y:0,width:535,height:195)
        guard let text = panel.documentView as? NSTextView else { throw Failure.document }
        text.isEditable = false
        text.string = descriptions.joined(separator:"\n\n")
        preview.accessoryView = panel
        preview.informativeText = report.study + "\n" + report.document.sop
        preview.addButton(withTitle:NSLocalizedString("Import",comment:""))
        preview.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
        guard preview.runModal() == .alertFirstButtonReturn else { return }
        guard try reportArchive().folder == archive.folder else { throw Failure.conflict }
        for value in report.measurements { _ = try locate(value,in:report) }
        try archive.commit(received:data)
        detail.stringValue = "DICOM SR • " + NSLocalizedString("Pending review",comment:"")
    }
}

private extension ViewerLesionFollowUp {
    @objc func reviewReceived() {
        do { try inspectReceived() }
        catch { NSAlert(error:error).runModal() }
    }

    func inspectReceived() throws {
        var archive = try reportArchive()
        guard let pix = originViewer?.imageView()?.curDCM, let path = pix.srcFile,
              let frame = PresentationStateOverlay.frameNumber(frameInFile:pix.frameNo) else { throw Failure.source }
        let patient = try Report.patient(Source(url:URL(fileURLWithPath:path),frame:frame).header)
        var entries = [(Report.Document,Report.Measurement)]()
        let list = NSPopUpButton(frame:NSRect(x:0,y:0,width:555,height:28))
        for record in archive.journal.entries.reversed() where record.imported && record.document.patient == patient {
            let report = record.document
            for measurement in report.measurements {
                guard archive.journal.latest(measurement.trackingUID,study:report.study)?.document == report else { continue }
                entries.append((report,measurement))
                let available = try locate(measurement,in:report) != nil
                let status = record.reviewed[measurement.trackingUID] == nil ?
                    NSLocalizedString("Pending review",comment:"") : NSLocalizedString("Reviewed",comment:"")
                let label = lines(measurement,available:available)
                list.addItem(withTitle:"\(entries.count) • \(status) • \(label)")
            }
        }
        guard !entries.isEmpty else { throw Failure.measurement }
        let choose = NSAlert()
        choose.messageText = "DICOM SR"
        choose.accessoryView = list
        choose.addButton(withTitle:NSLocalizedString("Show",comment:""))
        choose.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
        guard choose.runModal() == .alertFirstButtonReturn, entries.indices.contains(list.indexOfSelectedItem) else { return }
        let (report,value) = entries[list.indexOfSelectedItem]
        guard let location = try locate(value,in:report) else {
            detail.stringValue = NSLocalizedString("Source unavailable",comment:"")
            return
        }
        let viewer = location.viewer
        viewer.imageView()?.setIndex(location.slice)
        viewer.adjustSlider()
        viewer.window?.orderFront(nil)
        ViewerFusedPair.place(with:viewer,leads:true)
        let key = value.trackingUID
        let existing = ViewerLesionSources.rois(in:viewer,phase:location.identity.phase)
        if archive.journal.move(FollowUpSource.renamed(existing)) {
            try archive.commit()
            archive = try reportArchive()
        }
        let previous = archive.journal.latest(key,study:report.study)?.reviewed[key]
        if let previous, existing.contains(where:{ $0.item.key == previous }) {
            let alert = NSAlert()
            alert.messageText = lines(value,available:true)
            alert.informativeText = key
            alert.addButton(withTitle:NSLocalizedString("Export…",comment:""))
            alert.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let save = NSSavePanel()
            save.nameFieldStringValue = "SR-\(UUID().uuidString).dcm"
            guard save.runModal() == .OK, let url = save.url else { return }
            guard let refreshed = try locate(value,in:report), refreshed.viewer === viewer,
                  ViewerLesionSources.rois(in:viewer,phase:location.identity.phase).contains(where:{ $0.item.key == previous }),
                  let track = archive.journal.tracks[key] else { throw Failure.source }
            try archive.publish([(value,refreshed.source)],bindings:[key:track],to:url)
            return
        }
        let confirm = NSAlert()
        confirm.messageText = lines(value,available:true)
        confirm.informativeText = "\(key)\n\(value.reference.sop)\n\(value.points)"
        confirm.addButton(withTitle:NSLocalizedString("Confirm",comment:""))
        confirm.addButton(withTitle:NSLocalizedString("Cancel",comment:""))
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        guard let refreshed = try locate(value,in:report), refreshed.viewer === viewer, refreshed.image === location.image,
              refreshed.identity == location.identity, refreshed.slice == location.slice,
              let list = ViewerROISlices(viewer,movie:location.identity.phase)?.list(at:location.slice),
              try reportArchive().folder == archive.folder else { throw Failure.source }
        let image = refreshed.image
        let origin = DCMPix.originCorrected(accordingToOrientation:image)
        guard let roi = ROI(type:.tMesure,Float(image.pixelSpacingX),Float(image.pixelSpacingY),origin) else {
            throw Failure.measurement
        }
        roi.pix = image
        roi.name = value.identifier
        roi.points = ViewerROIInterchange.myPoints(value.points)
        guard let source = ViewerLesionSources.roi(roi,index:location.slice,image:image,viewer:viewer,identity:location.identity),
              abs(source.item.value-value.mm) <= max(0.0001,value.mm*0.00001) else { throw Failure.measurement }
        try archive.journal.review(value,document:report,revision:source.item.key)
        try archive.commit()
        viewer.add(toUndoQueue:"roi")
        list.add(roi)
        viewer.imageView()?.roiSet(roi)
        postViewerNotification(.OsirixAddROI,viewer,["ROI":roi,"sliceNumber":NSNumber(value:location.slice)])
        viewer.imageView()?.needsDisplay = true
        // At once: a save made later is for a series the viewer leaves, and
        // does not update what the next one compares the ROIs with.
        viewer.saveROI(location.identity.phase)
        Self.present(viewer)
    }
}
