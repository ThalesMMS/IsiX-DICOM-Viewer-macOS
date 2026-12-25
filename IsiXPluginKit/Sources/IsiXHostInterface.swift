//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// The host's side of the kit. These declarations are SPI: the application
// imports them with `@_spi(IsiXHost) import IsiXPluginKit`, and they are left
// out of the public module interface plugins compile against. A plugin sees
// only the final classes and value types; the host implements these backends
// with its own viewer, image and ROI classes, which never cross to a plugin.

import AppKit
import ObjectiveC

/// Optional read-only brush access. A separate protocol keeps the existing
/// viewer backend independent of the host's ability to copy brush pixels.
@_spi(IsiXHost)
@MainActor
public protocol IsiXBrushMaskBackend: AnyObject {
    func brushMask(of id: IsiXROIID) throws -> IsiXROIMask
}

/// One viewer, as the host implements it.
@_spi(IsiXHost)
@MainActor
public protocol IsiXViewerBackend: AnyObject {
    var viewerID: IsiXViewerID { get }
    /// False from the moment the viewer starts closing; the backend must not
    /// keep the viewer alive.
    var isOpen: Bool { get }
    func seriesSummary() throws -> IsiXSeriesSummary
    func currentPosition() throws -> IsiXSlicePosition
    func setCurrentSlice(_ slice: Int) throws
    func image(slice: Int?, phase: Int?) throws -> IsiXImage
    func windowLevel() throws -> IsiXWindowLevel
    func setWindowLevel(_ windowLevel: IsiXWindowLevel) throws
    func commit(_ pixels: IsiXPixelData, replacing version: IsiXImageVersion) throws
    func rois(slice: Int?, phase: Int?) throws -> [IsiXROI]
    func addROI(_ draft: IsiXROIDraft) throws -> IsiXROI
    func removeROI(_ id: IsiXROIID) throws
    func statistics(of id: IsiXROIID) throws -> IsiXROIStatistics
    func setNeedsDisplay()
    func geometry(slice: Int?, phase: Int?) throws -> IsiXImageGeometry
    func attributes(slice: Int?, phase: Int?) throws -> IsiXImageAttributes
    func statistics(of id: IsiXROIID, slice: Int, phase: Int) throws -> IsiXROIStatistics
    /// Opens a new viewer with the series and returns its backend.
    func openDerivedSeries(_ series: IsiXDerivedSeries) throws -> any IsiXViewerBackend
    /// Changes the ROI in place and returns it as it is afterwards.
    func updateROI(_ id: IsiXROIID, _ update: IsiXROIUpdate) throws -> IsiXROI
    /// Shows another phase of the series, at the same slice.
    func setCurrentPhase(_ phase: Int) throws
    /// Creates the ROIs, all or none, telling its observers once and
    /// redrawing once, and returns them in the order given.
    func addROIs(_ drafts: [IsiXROIDraft]) throws -> [IsiXROI]
    /// The ROIs the query names, by phase, slice and place in their list.
    func rois(matching query: IsiXROIQuery) throws -> [IsiXROI]
    /// Changes the ROIs the query names, telling its observers once and
    /// redrawing once; the update has neither points nor a kind. Returns how
    /// many ROIs there were.
    func updateROIs(matching query: IsiXROIQuery, _ update: IsiXROIUpdate) throws -> Int
    /// Removes the ROIs the query names and redraws once. Returns how many
    /// ROIs there were.
    func removeROIs(matching query: IsiXROIQuery) throws -> Int
    /// The ROI with this identifier, on whichever image it is.
    func roi(withID id: IsiXROIID) throws -> IsiXROI
    /// The mask layers laid over the series shown, every phase, in the order
    /// they were laid.
    func maskLayers() throws -> [IsiXMaskLayer]
    /// Lays a mask over the series, at the draft's phase or the one shown,
    /// keeping the draft's bytes without copying them, and redraws.
    func addMaskLayer(_ draft: IsiXMaskLayerDraft) throws -> IsiXMaskLayer
    /// Changes the layer's name, opacity, visibility or labels and redraws.
    func updateMaskLayer(_ id: IsiXMaskLayerID, _ update: IsiXMaskLayerUpdate) throws -> IsiXMaskLayer
    /// Replaces the labels of whole slices of the layer and redraws.
    func replaceMaskVoxels(_ id: IsiXMaskLayerID, slices: Range<Int>, with storage: IsiXLabelVolume.Storage) throws
    /// Removes the layer and redraws.
    func removeMaskLayer(_ id: IsiXMaskLayerID) throws
    /// Writes the layer as a segmentation series of its study, in the
    /// database, and returns the new series' instance UID. Encodes off the
    /// main actor, reports to `progress` and stops when it is cancelled.
    func saveMaskLayer(_ id: IsiXMaskLayerID, as options: IsiXSegmentationOptions,
                       progress: IsiXTaskProgress?) async throws -> String
    /// The images of `phase`, the one shown when nil, copied into one block
    /// off the main actor, once the series has loaded. Reports to
    /// `progress` and stops when it is cancelled; throws `staleImage` when
    /// an image changed while it was copied.
    func volume(phase: Int?, progress: IsiXTaskProgress?) async throws -> IsiXVolume
    /// The ROIs `ids`, all of one phase, as one region: the union of the
    /// pixels each measures on its image, over every image.
    func volumeStatistics(of ids: [IsiXROIID], progress: IsiXTaskProgress?) async throws -> IsiXVolumeStatistics
    /// The voxels of the layer `id` holding `label`, measured on the images
    /// of the layer's phase, off the main actor.
    func volumeStatistics(ofLabel label: Int, inMaskLayer id: IsiXMaskLayerID,
                          progress: IsiXTaskProgress?) async throws -> IsiXVolumeStatistics
}

/// What a backend written before these requirements existed answers.
@_spi(IsiXHost)
public extension IsiXViewerBackend {
    func geometry(slice: Int?, phase: Int?) throws -> IsiXImageGeometry {
        try image(slice: slice, phase: phase).geometry
    }

    func attributes(slice: Int?, phase: Int?) throws -> IsiXImageAttributes {
        try image(slice: slice, phase: phase).attributes
    }

    func statistics(of id: IsiXROIID, slice: Int, phase: Int) throws -> IsiXROIStatistics {
        throw IsiXPluginError.hostFailure("This application cannot measure a ROI on another image.")
    }

    func openDerivedSeries(_ series: IsiXDerivedSeries) throws -> any IsiXViewerBackend {
        throw IsiXPluginError.hostFailure("This application cannot open a derived series.")
    }

    func updateROI(_ id: IsiXROIID, _ update: IsiXROIUpdate) throws -> IsiXROI {
        throw IsiXPluginError.hostFailure("This application cannot change a ROI of a plugin.")
    }

    func setCurrentPhase(_ phase: Int) throws {
        throw IsiXPluginError.hostFailure("This application cannot show another phase for a plugin.")
    }

    // A backend without the calls for many ROIs answers them one ROI at a
    // time, with the requirements it has: the result is the same, without
    // the single notice and the single redraw.

    func addROIs(_ drafts: [IsiXROIDraft]) throws -> [IsiXROI] {
        var made: [IsiXROI] = []
        do {
            for draft in drafts { made.append(try addROI(draft)) }
        } catch {
            // All or none: the ROIs made before the one refused go.
            for roi in made { try? removeROI(roi.id) }
            throw error
        }
        return made
    }

    func rois(matching query: IsiXROIQuery) throws -> [IsiXROI] {
        let summary = try seriesSummary()
        var found: [IsiXROI] = []
        for phase in 0..<max(summary.phaseCount, 1) where query.phase == nil || query.phase == phase {
            for slice in 0..<summary.sliceCount where query.slices?.contains(slice) ?? true {
                found += try rois(slice: slice, phase: phase).filter(query.matches)
            }
        }
        return found
    }

    func updateROIs(matching query: IsiXROIQuery, _ update: IsiXROIUpdate) throws -> Int {
        let found = try rois(matching: query)
        for roi in found { _ = try updateROI(roi.id, update) }
        return found.count
    }

    func removeROIs(matching query: IsiXROIQuery) throws -> Int {
        let found = try rois(matching: query)
        for roi in found { try removeROI(roi.id) }
        return found.count
    }

    func roi(withID id: IsiXROIID) throws -> IsiXROI {
        guard let found = try rois(matching: IsiXROIQuery(ids: [id])).first else { throw IsiXPluginError.roiNotFound }
        return found
    }

    // A backend written before mask layers existed shows none.

    func maskLayers() throws -> [IsiXMaskLayer] {
        throw IsiXPluginError.hostFailure("This application cannot show masks for plugins.")
    }

    func addMaskLayer(_ draft: IsiXMaskLayerDraft) throws -> IsiXMaskLayer {
        throw IsiXPluginError.hostFailure("This application cannot show masks for plugins.")
    }

    func updateMaskLayer(_ id: IsiXMaskLayerID, _ update: IsiXMaskLayerUpdate) throws -> IsiXMaskLayer {
        throw IsiXPluginError.hostFailure("This application cannot show masks for plugins.")
    }

    func replaceMaskVoxels(_ id: IsiXMaskLayerID, slices: Range<Int>, with storage: IsiXLabelVolume.Storage) throws {
        throw IsiXPluginError.hostFailure("This application cannot show masks for plugins.")
    }

    func removeMaskLayer(_ id: IsiXMaskLayerID) throws {
        throw IsiXPluginError.hostFailure("This application cannot show masks for plugins.")
    }

    // A backend written before segmentation objects were written saves none.

    func saveMaskLayer(_ id: IsiXMaskLayerID, as options: IsiXSegmentationOptions,
                       progress: IsiXTaskProgress?) async throws -> String {
        throw IsiXPluginError.hostFailure("This application cannot save masks as DICOM segmentations.")
    }

    // A backend without the volume read copies the images one at a time, on
    // the main actor, with the requirements it has: the same block, slower.

    func volume(phase: Int?, progress: IsiXTaskProgress?) async throws -> IsiXVolume {
        let summary = try seriesSummary()
        let phase = try phase ?? currentPosition().phase
        guard (0..<max(summary.phaseCount, 1)).contains(phase) else { throw IsiXPluginError.phaseOutOfRange(phase) }
        var voxels: [Float] = []
        var geometries: [IsiXImageGeometry] = []
        var attributes: [IsiXImageAttributes] = []
        for slice in 0..<summary.sliceCount {
            if Task.isCancelled || progress?.isCancelled == true { throw CancellationError() }
            let image = try image(slice: slice, phase: phase)
            guard let pixels = image.scalarPixels else {
                throw IsiXPluginError.invalidValue("A colour series has no volume of values.")
            }
            if voxels.isEmpty { voxels.reserveCapacity(pixels.samples.count * summary.sliceCount) }
            voxels.append(contentsOf: pixels.samples)
            geometries.append(image.geometry)
            attributes.append(image.attributes)
            progress?.report(Double(slice + 1) / Double(summary.sliceCount))
            await Task.yield()
        }
        guard let first = geometries.first else { throw IsiXPluginError.hostFailure("The series has no image.") }
        return try IsiXVolume(viewerID: viewerID, phase: phase, columns: first.columns, rows: first.rows, voxels: voxels,
                              geometries: geometries, attributes: attributes)
    }

    func volumeStatistics(of ids: [IsiXROIID], progress: IsiXTaskProgress?) async throws -> IsiXVolumeStatistics {
        throw IsiXPluginError.hostFailure("This application cannot measure ROIs over a volume.")
    }

    func volumeStatistics(ofLabel label: Int, inMaskLayer id: IsiXMaskLayerID,
                          progress: IsiXTaskProgress?) async throws -> IsiXVolumeStatistics {
        throw IsiXPluginError.hostFailure("This application cannot measure a mask label over a volume.")
    }
}

/// The application, as the host implements it.
@_spi(IsiXHost)
@MainActor
public protocol IsiXHostBackend: AnyObject {
    func mprWindows() -> [any IsiXMPRBackend]
    func frontmostViewer() -> (any IsiXViewerBackend)?
    func openViewers() -> [any IsiXViewerBackend]
    func viewer(withID id: IsiXViewerID) -> (any IsiXViewerBackend)?
    func parentWindow(forViewer id: IsiXViewerID?) -> NSWindow?
    func selectedStudies() async throws -> [IsiXStudy]
    func study(withInstanceUID uid: String) async throws -> IsiXStudy?
    func series(inStudy studyInstanceUID: String) async throws -> [IsiXSeries]
    func importFiles(at urls: [URL]) async throws -> IsiXImportResult
    /// A plugin added or removed a command: the menus need rebuilding.
    func commandsDidChange()
    func writeDerivedSeries(_ request: IsiXDerivedSeriesRequest) async throws -> [URL]
    /// The segmentation series of the study of `seriesInstanceUID` that
    /// reference it, read from their headers.
    func segmentations(forSeries seriesInstanceUID: String) async throws -> [IsiXSegmentationSummary]
    /// The segmentation series `seriesInstanceUID` as layer drafts on the
    /// images of `ontoSeries` at `phase`. Decodes off the main actor,
    /// reports to `progress` and stops when it is cancelled.
    func readSegmentation(seriesInstanceUID: String, ontoSeries: String, phase: Int,
                          progress: IsiXTaskProgress?) async throws -> [IsiXMaskLayerDraft]
    /// `readSegmentation`, and whether segments that overlap were left out
    /// for want of layers.
    func readSegmentationResult(seriesInstanceUID: String, ontoSeries: String, phase: Int,
                                progress: IsiXTaskProgress?) async throws -> IsiXSegmentationReadResult
    /// The plugin `plugin` started `task`. The host lists it with the work it
    /// has under way, reading `task.name` and `task.progress` from any
    /// thread, and calls `task.cancel()` on the main actor when the user
    /// cancels it there. A host that keeps the task keeps it until
    /// `taskDidFinish`.
    func taskDidStart(_ task: IsiXTask, of plugin: IsiXPluginInfo)
    /// The operation of `task` returned or threw, cancelled or not; called
    /// once for each `taskDidStart`, after the plugin was deactivated too.
    func taskDidFinish(_ task: IsiXTask, of plugin: IsiXPluginInfo)
}

@_spi(IsiXHost)
public extension IsiXHostBackend {
    func mprWindows() -> [any IsiXMPRBackend] { [] }
    func writeDerivedSeries(_ request: IsiXDerivedSeriesRequest) async throws -> [URL] {
        throw IsiXPluginError.hostFailure("This application cannot write DICOM files for plugins.")
    }

    /// A host written before segmentation objects were read knows none.
    func segmentations(forSeries seriesInstanceUID: String) async throws -> [IsiXSegmentationSummary] {
        throw IsiXPluginError.hostFailure("This application cannot read DICOM segmentations for plugins.")
    }

    func readSegmentation(seriesInstanceUID: String, ontoSeries: String, phase: Int,
                          progress: IsiXTaskProgress?) async throws -> [IsiXMaskLayerDraft] {
        throw IsiXPluginError.hostFailure("This application cannot read DICOM segmentations for plugins.")
    }

    func readSegmentationResult(seriesInstanceUID: String, ontoSeries: String, phase: Int,
                                progress: IsiXTaskProgress?) async throws -> IsiXSegmentationReadResult {
        throw IsiXPluginError.hostFailure("This application cannot tell what a segmentation read left out.")
    }

    /// A host written before tasks were listed shows nothing of them.
    func taskDidStart(_ task: IsiXTask, of plugin: IsiXPluginInfo) {}

    func taskDidFinish(_ task: IsiXTask, of plugin: IsiXPluginInfo) {}
}

/// Why a bundle's entry class could not be used. Found after the bundle's
/// executable was loaded and before any of the plugin's code runs.
@_spi(IsiXHost)
public enum IsiXEntryError: Error, Sendable, Equatable {
    /// No class of that name is known to the runtime.
    case classNotFound(String)
    /// The class exists, but in another image than the bundle's executable.
    case classOutsideBundle(String, image: String)
    /// The class does not adopt `IsiXPlugin`.
    case notAPlugin(String)

    public var message: String {
        switch self {
        case .classNotFound(let name):
            return "The entry class \(name) was not found in the plugin. Name it ModuleName.ClassName in NSPrincipalClass."
        case .classOutsideBundle(let name, let image):
            return "The entry class \(name) belongs to \(image), not to the plugin."
        case .notAPlugin(let name):
            return "The entry class \(name) does not adopt IsiXPlugin."
        }
    }
}

/// Why the runtime refused to run a command before calling its handler.
@_spi(IsiXHost)
public enum IsiXCommandRefusal: Error, Sendable, Equatable, LocalizedError {
    /// The command, by title, needs an open 2D viewer and none is open.
    case viewerRequired(String)

    public var errorDescription: String? {
        switch self {
        case .viewerRequired(let title):
            return "\"\(title)\" needs an open 2D viewer. Open a series and choose the command again."
        }
    }
}

/// The sentence the host shows the user for an error a plugin's command or
/// activation threw: the error's `LocalizedError.errorDescription`, the
/// localized description of a Cocoa or system error, or else its description.
@_spi(IsiXHost)
public func IsiXUserMessage(for error: any Error) -> String {
    if let localized = error as? any LocalizedError, let text = localized.errorDescription, !text.isEmpty {
        return text
    }
    let bridged = error as NSError
    let systemDomains = [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain, NSURLErrorDomain, NSMachErrorDomain]
    if bridged.userInfo[NSLocalizedDescriptionKey] != nil || systemDomains.contains(bridged.domain) {
        return bridged.localizedDescription
    }
    return String(describing: error)
}

/// Resolves, creates, activates and deactivates one plugin for the host,
/// and routes events and commands to it.
@_spi(IsiXHost)
@MainActor
public final class IsiXPluginRuntime {
    public enum State: Equatable, Sendable {
        case resolved, active, failed(String), deactivated
    }

    /// The class `className` names, once the bundle's executable at
    /// `executableURL` is loaded: a Swift class by its module-qualified name
    /// or any class by its Objective-C name. `Bundle.classNamed(_:)` does not
    /// find Swift classes, so the runtime is asked by name and the class's
    /// image must be the bundle's executable: a plugin cannot name a class of
    /// the application or of another plugin.
    public nonisolated static func resolveEntry(named className: String, executableURL: URL) throws(IsiXEntryError) -> any IsiXPlugin.Type {
        guard let found: AnyClass = NSClassFromString(className) else { throw .classNotFound(className) }
        let image = class_getImageName(found).map { String(cString: $0) } ?? ""
        let expected = executableURL.resolvingSymlinksInPath().standardizedFileURL.path
        let actual = URL(fileURLWithPath: image).resolvingSymlinksInPath().standardizedFileURL.path
        guard !image.isEmpty, actual == expected else { throw .classOutsideBundle(className, image: image) }
        guard let type = found as? any IsiXPlugin.Type else { throw .notAPlugin(className) }
        return type
    }

    public let info: IsiXPluginInfo
    public private(set) var state: State = .resolved
    private let entry: any IsiXPlugin.Type
    let context: IsiXPluginContext
    private var plugin: (any IsiXPlugin)?

    public init(info: IsiXPluginInfo, bundle: Bundle, entry: any IsiXPlugin.Type, host: any IsiXHostBackend) {
        self.info = info
        self.entry = entry
        self.context = IsiXPluginContext(info: info, bundle: bundle, host: host)
    }

    /// Creates the plugin and activates it. When activation throws, whatever
    /// the plugin registered is removed and the plugin is dropped.
    public func activate() throws {
        guard state == .resolved else { return }
        let instance = entry.init()
        do {
            try instance.activate(with: context)
            plugin = instance
            state = .active
        } catch {
            context.close()
            state = .failed(IsiXUserMessage(for: error))
            throw error
        }
    }

    /// Drops a plugin whose activation neither returned nor threw: the host
    /// caught an exception that escaped it. Whatever the plugin registered is
    /// removed, its tasks are cancelled, and it is not called again, not even
    /// to deactivate.
    public func abandon(reason: String) {
        guard state == .resolved || state == .active else { return }
        context.close()
        plugin = nil
        state = .failed(reason)
    }

    /// Cancels the plugin's tasks, removes its observations and commands, then
    /// lets it clean up. Called once, before the application quits.
    public func deactivate() {
        guard state == .active, let plugin else { return }
        context.close()
        plugin.deactivate()
        self.plugin = nil
        state = .deactivated
    }

    /// The plugin object while it is active, for diagnostics.
    public var instance: (any IsiXPlugin)? { plugin }

    /// The commands the plugin registered, in order.
    public var commands: [IsiXCommand] { context.commands }

    public var observationCount: Int { context.observations.count }

    public var runningTaskCount: Int { context.runningTaskCount }

    /// Whether the command can run now; the menu item is disabled otherwise.
    public func canRun(commandID: String, frontmostViewerOpen: Bool) -> Bool {
        guard state == .active, let command = commands.first(where: { $0.id == commandID }) else { return false }
        switch command.requirement {
        case .none: return true
        case .viewer: return frontmostViewerOpen
        }
    }

    /// Runs a command's handler and passes on what it throws. A command that
    /// needs a viewer is refused without one, as the menu disables it: the
    /// handler is not called.
    public func run(commandID: String) throws {
        guard state == .active, let command = commands.first(where: { $0.id == commandID }),
              let handler = context.handler(for: commandID) else {
            throw IsiXPluginError.pluginInactive
        }
        guard canRun(commandID: commandID, frontmostViewerOpen: context.frontmostViewerIsOpen) else {
            throw IsiXCommandRefusal.viewerRequired(command.title)
        }
        try handler(context.invocation(for: command))
    }

    public func deliver(_ event: IsiXEvent) {
        guard state == .active else { return }
        context.deliver(event)
    }

    /// The kinds of input the plugin's handlers take: none while it is not
    /// active or may not read viewers.
    public var inputKinds: IsiXInputKinds {
        guard state == .active else { return [] }
        return context.inputKinds
    }

    /// Gives a mouse or key event of a viewer to the plugin's input handlers;
    /// true when one of them took it, and the viewer does nothing else with it.
    public func handleInput(_ input: IsiXViewerInput) -> Bool {
        guard state == .active else { return false }
        return context.handleInput(input)
    }

    /// Whether the plugin draws over this viewer's image.
    public func hasOverlays(on viewer: IsiXViewerID) -> Bool {
        state == .active && context.hasOverlays(on: viewer)
    }

    /// Calls the plugin's overlays of the viewer, each in its own graphics state.
    public func drawOverlays(_ overlay: IsiXOverlayContext) {
        guard state == .active else { return }
        context.drawOverlays(overlay)
    }
}
