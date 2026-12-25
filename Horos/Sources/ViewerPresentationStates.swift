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
import IsiXDICOMFile
import IsiXImaging

/// Reads the headers of presentation states, away from the main thread. A file
/// is read once, whichever viewers show its study, until it changes.
private actor PresentationStateReader {
    static let process = PresentationStateReader()
    private var read: [String: StudyPresentationState?] = [:]

    func states(at paths: [String]) -> [StudyPresentationState] {
        paths.compactMap { path -> StudyPresentationState? in
            let key = FileRevision.cacheKey(forPath: path) ?? path
            if let known = read[key] { return known }
            var state: StudyPresentationState?
            autoreleasepool {
                _ = HorosObjCException.caught {
                    state = GSPSDocument.document(contentsOfFile: path).map { StudyPresentationState($0, path: path) }
                }
            }
            if state == nil { NSLog("GSPS: %@ could not be read", (path as NSString).lastPathComponent) }
            if read.count >= 4096 { read.removeAll() }
            read.updateValue(state, forKey: key)
            return state
        }
    }
}

extension StudyPresentationState {
    init(_ document: GSPSDocument, path: String) {
        self.init(path: path, sopInstanceUID: document.sopInstanceUID, label: document.contentLabel,
                  contentDescription: document.contentDescription, author: document.contentCreator,
                  created: PresentationStateOverlay.creationStamp(date: document.creationDate, time: document.creationTime),
                  references: document.referencedImages.map {
                      Reference(sopInstanceUID: $0.sopInstanceUID, frames: $0.frameNumbers.isEmpty && !$0.namesInvalidFrame ? nil : $0.frameNumbers)
                  })
    }
}

/// The presentation states that came with the study of each 2D viewer: marks,
/// window and orientation somebody saved for its images. They are in no list of
/// series, having no image of their own, so the viewer says that there are some
/// in its title bar, and offers those of the images it shows there, in its
/// contextual menu and in the ROI menu.
@MainActor final class ViewerPresentationStates: NSObject {
    static let process = ViewerPresentationStates()

    /// What is known of one viewer.
    @MainActor private final class Known {
        /// Every state of its study.
        var states: [StudyPresentationState] = []
        var reading: Task<Void, Never>?
        var notice: (accessory: NSTitlebarAccessoryViewController, states: [StudyPresentationState])?
    }

    /// The state a menu item applies, and where.
    @MainActor private final class Choice: NSObject {
        weak var viewer: ViewerController?
        let state: StudyPresentationState
        init(_ state: StudyPresentationState, in viewer: ViewerController) { (self.state, self.viewer) = (state, viewer) }
    }

    /// By viewer, until it goes.
    private let viewers = NSMapTable<ViewerController, Known>.weakToStrongObjects()
    private var roiMenuItem: NSMenuItem?

    // MARK: - The menus

    /// Adds the submenu to the ROI menu, `menu`, after `item`: there only while
    /// the active viewer has states to offer. From here on the viewers are followed.
    func install(in menu: NSMenu, after item: NSMenuItem) {
        guard roiMenuItem == nil else { return }
        let submenuItem = command([])
        submenuItem.isHidden = true
        menu.insertItem(submenuItem, at: menu.index(of: item) + 1)
        roiMenuItem = submenuItem

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuOpens(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        for name in [Notification.Name.OsirixViewerControllerDidLoadImages, .OsirixViewerDidChange] {
            center.addObserver(self, selector: #selector(viewerChanged(_:)), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(imagesAdded(_:)), name: .OsirixAddToDB, object: nil)
    }

    /// Adds the submenu to the contextual menu of `viewer`, when it has states to offer.
    func addCommand(to menu: NSMenu, in viewer: ViewerController) {
        let items = items(for: viewer)
        if !items.isEmpty { menu.addItem(command(items)) }
    }

    private func command(_ items: [NSMenuItem]) -> NSMenuItem {
        let title = NSLocalizedString("Presentation States", comment: "Submenu of the 2D viewer: the DICOM presentation states (marks, window and orientation saved by somebody) that came with the study")
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""), submenu = NSMenu(title: title)
        submenu.items = items
        item.submenu = submenu
        return item
    }

    private func items(for viewer: ViewerController) -> [NSMenuItem] {
        offered(in: viewer).map { state in
            let item = NSMenuItem(title: state.title, action: #selector(applyState(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = Choice(state, in: viewer)
            return item
        }
    }

    @objc private func menuOpens(_ note: Notification) {
        guard let roiMenuItem, note.object as? NSMenu === NSApp.mainMenu else { return }
        let items = StudyViewers.activeViewer().map { self.items(for: $0) } ?? []
        roiMenuItem.submenu?.items = items
        roiMenuItem.isHidden = items.isEmpty
    }

    // MARK: - The states of a viewer

    /// The states of the images `viewer` shows, at any point in time; none for
    /// images made from the series, whose pixels are at other places.
    private func offered(in viewer: ViewerController) -> [StudyPresentationState] {
        guard let states = viewers.object(forKey: viewer)?.states, !states.isEmpty, !viewer.isPostprocessed() else { return [] }
        return StudyPresentationState.offered(states, for: files(of: viewer).map { Self.shown($0) })
    }

    private func files(of viewer: ViewerController) -> [DicomImage] {
        (0..<max(viewer.horos_movieCount, 1)).flatMap { (viewer.horos_fileList(at: $0) ?? []).compactMap { $0 as? DicomImage } }
    }

    private nonisolated static func shown(_ image: DicomImage) -> StudyPresentationState.ShownImage {
        StudyPresentationState.ShownImage(sopInstanceUID: image.sopInstanceUID() ?? "", frame: PresentationStateOverlay.frameNumber(frameInFile: image.frameID?.intValue ?? 0) ?? 0)
    }

    @objc private func viewerChanged(_ note: Notification) {
        guard let viewer = note.object as? ViewerController else { return }
        readStates(of: viewer)
    }

    /// Presentation states that arrive after the images, as a retrieve brings them.
    @objc private func imagesAdded(_ note: Notification) {
        guard let database = note.object as? DicomDatabase, database.isMainDatabase() else { return }
        let images = (note.userInfo?[OsirixAddToDBNotificationImagesArray] as? [Any] ?? []).lazy.compactMap { $0 as? DicomImage }
        let studies = Set(images.filter { DICOMSOPClass.isPresentationState($0.series?.seriesSOPClassUID) }.compactMap { $0.series?.study })
        guard !studies.isEmpty else { return }
        for case let viewer as ViewerController in ViewerController.getDisplayed2DViewers() ?? [] {
            if let study = viewer.currentStudy(), studies.contains(study) { readStates(of: viewer) }
        }
    }

    /// Reads what the study of `viewer` has now, once its images are shown.
    private func readStates(of viewer: ViewerController) {
        let known = viewers.object(forKey: viewer) ?? Known()
        viewers.setObject(known, forKey: viewer)
        known.reading?.cancel()
        guard let study = viewer.currentStudy(), (study.presentationStateSeries()?.count ?? 0) > 0 else {
            known.states = []
            tell(known, in: viewer)
            return
        }
        known.reading = Task { [weak self, weak viewer] in
            await Task.yield()
            guard !Task.isCancelled, let paths = Self.paths(of: viewer?.currentStudy()) else { return }
            let states = await PresentationStateReader.process.states(at: paths)
            guard !Task.isCancelled, let self, let viewer else { return }
            known.states = states
            self.tell(known, in: viewer)
        }
    }

    /// The files of the states of `study`: those of a shared database are fetched when they are not here yet.
    private static func paths(of study: DicomStudy?) -> [String]? {
        guard let study, !study.isDeleted else { return nil }
        var paths: [String] = []
        for case let series as DicomSeries in study.presentationStateSeries() ?? [] where !series.isDeleted {
            for case let image as DicomImage in series.images ?? [] {
                if let path = image.completePathResolved(), !paths.contains(path) { paths.append(path) }
            }
        }
        return paths
    }

    // MARK: - The notice

    /// Says in the title bar how many states there are for the images shown,
    /// with a menu of them; nothing when there are none.
    private func tell(_ known: Known, in viewer: ViewerController) {
        let states = offered(in: viewer)
        guard states != known.notice?.states ?? [] else { return }
        known.notice?.accessory.removeFromParent()
        known.notice = nil
        guard !states.isEmpty, let window = viewer.window else { return }

        let button = NSPopUpButton(frame: .zero, pullsDown: true), menu = NSMenu()
        menu.addItem(withTitle: String(format: NSLocalizedString("Presentation States: %ld", comment: "Title bar of the 2D viewer, on a menu: how many DICOM presentation states came with the study for the images shown"), states.count),
                     action: nil, keyEquivalent: "")
        for item in items(for: viewer) { menu.addItem(item) }
        button.menu = menu
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.bezelStyle = .accessoryBarAction
        button.toolTip = NSLocalizedString("Marks, window and orientation somebody saved for these images came with the study. Choose one to apply it.", comment: "Tool tip of the menu of DICOM presentation states in the title bar of the 2D viewer")
        button.sizeToFit()

        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        accessory.view = button
        window.addTitlebarAccessoryViewController(accessory)
        known.notice = (accessory, states)
    }

    // MARK: - Applying one

    /// Applies the state of `sender`, bringing one of its images on screen when
    /// the one shown is not: it is there that the marks and the orientation are.
    @objc private func applyState(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? Choice, let viewer = choice.viewer else { return }
        let state = choice.state
        if viewer.currentImage().map({ state.refers(to: Self.shown($0)) }) != true,
           let image = files(of: viewer).first(where: { state.refers(to: Self.shown($0)) }) {
            viewer.setImage(image)
        }
        guard viewer.applyGrayscaleSoftcopyPresentationState(fromPath: state.path) == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = NSLocalizedString("Grayscale Presentation State", comment: "")
        alert.informativeText = String(format: NSLocalizedString("Presentation states of this series that could not be read: %@", comment: "Opening a series of DICOM presentation states: the names of the files"), state.title)
        if let window = viewer.window { alert.beginSheetModal(for: window, completionHandler: nil) }
    }
}
