//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// The plugin API version this framework implements. A plugin declares the
/// version it was built for under `IsiXPluginAPIVersion` in its Info.plist; the
/// host refuses a bundle whose version it does not support before loading it.
public let IsiXPluginAPIVersion: Int = 1

/// A plugin's entry point.
///
/// The bundle names the class that adopts this protocol under
/// `NSPrincipalClass`, qualified by its Swift module (`MyPlugin.MyPlugin`, or
/// `$(PRODUCT_MODULE_NAME).MyPlugin` in a build setting). The host creates one
/// instance with `init()` after the bundle passed its checks, calls
/// `activate(with:)` once, and `deactivate()` once when the application quits.
///
/// Everything here runs on the main actor. Long work goes to
/// `IsiXPluginContext.startTask(named:_:)`, on value snapshots.
@MainActor
public protocol IsiXPlugin: AnyObject {
    init()

    /// Registers the plugin's commands and observations. Throwing refuses the
    /// plugin: whatever it registered is removed and it is not called again.
    func activate(with context: IsiXPluginContext) throws

    /// Called once before the application quits. The host has already
    /// cancelled the plugin's tasks and removed its observations and commands.
    func deactivate()
}

public extension IsiXPlugin {
    func deactivate() {}
}

/// Something the plugin uses and declares under `IsiXPluginCapabilities` in its
/// Info.plist. A call that needs an undeclared capability throws
/// `IsiXPluginError.capabilityNotDeclared`.
public struct IsiXCapability: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    /// Viewers, their series, images, geometry and pixels, and their events.
    public static let viewerRead = IsiXCapability(rawValue: "viewer.read")
    public static let viewerMPR = IsiXCapability(rawValue: "viewer.mpr")
    public static let viewerMPRDrive = IsiXCapability(rawValue: "viewer.mpr.drive")
    /// Committing pixels, changing the window level of a viewer and opening
    /// a series the plugin computed in a new viewer.
    public static let viewerWrite = IsiXCapability(rawValue: "viewer.write")
    /// Reading, creating, measuring and removing ROIs, and ROI events.
    public static let roi = IsiXCapability(rawValue: "roi")
    /// Querying the studies, series, images and albums of the database, and
    /// opening a series of the database in a viewer.
    public static let databaseRead = IsiXCapability(rawValue: "database.read")
    /// Writing derived DICOM files of a study and importing files into the database.
    public static let databaseImport = IsiXCapability(rawValue: "database.import")
    /// Changing what the user edits in the database: comments, state and
    /// report of studies and series, key images, and the studies of albums.
    public static let databaseWrite = IsiXCapability(rawValue: "database.write")
    /// Sending images and files to the DICOM nodes the user configured with Send on.
    public static let networkSend = IsiXCapability(rawValue: "network.send")
    /// Querying the DICOM nodes the user configured with Query/Retrieve on:
    /// studies, series and the modality worklist.
    public static let networkQuery = IsiXCapability(rawValue: "network.query")
    /// Answering XML-RPC methods of the plugin's own through the application's
    /// XML-RPC interface.
    public static let xmlRPC = IsiXCapability(rawValue: "xmlrpc")
    /// Commands in the Report menu of the application's plugins
    /// (`IsiXCommand.Placement.report`).
    public static let report = IsiXCapability(rawValue: "report")
    /// Opening several series of the database together in one viewer, each a
    /// phase of it (`IsiXDatabase.open4DViewer(forSeries:)`).
    public static let viewer4D = IsiXCapability(rawValue: "viewer.4d")
    /// Setting the colour and opacity of a ROI (`IsiXROIDraft.color` and
    /// `opacity`, `IsiXROIUpdate.color` and `opacity`), with `roi`.
    public static let roiColor = IsiXCapability(rawValue: "roi.color")
    /// Suggesting a keyboard shortcut for a command (`IsiXCommand.shortcut`).
    public static let commandShortcut = IsiXCapability(rawValue: "command.shortcut")
    /// Saying that a task is under way without a fraction
    /// (`IsiXTaskProgress.reportIndeterminate(message:)`).
    public static let taskIndeterminate = IsiXCapability(rawValue: "task.indeterminate")
    /// ROIs many at a time and by criterion (`IsiXViewer.addROIs(_:)`,
    /// `rois(matching:)`, `updateROIs(matching:_:)` and
    /// `removeROIs(matching:)`), with `roi`.
    public static let roiBatch = IsiXCapability(rawValue: "roi.batch")
    /// The comment of a ROI when it is created, and its group, lock and
    /// hidden state then and later (`comment`, `group`, `isLocked` and
    /// `isHidden` of `IsiXROIDraft`; the last three of `IsiXROIUpdate`), with
    /// `roi`. An application that knows it also creates text and angle ROIs.
    public static let roiAttributes = IsiXCapability(rawValue: "roi.attributes")
    /// ROI identifiers that stay the same after the series is saved and
    /// opened again, and a ROI found by its identifier on whichever image it
    /// is (`IsiXViewer.roi(withID:)`), with `roi`.
    public static let roiIdentity = IsiXCapability(rawValue: "roi.identity")
    /// Label masks laid over a viewer's series, with their colours and names
    /// (`IsiXViewer.addMaskLayer(_:)`, `maskLayers()`,
    /// `updateMaskLayer(_:_:)`, `replaceMaskVoxels(_:slices:with:)` and
    /// `removeMaskLayer(_:)`).
    public static let viewerMask = IsiXCapability(rawValue: "viewer.mask")
    /// Mask layers written as DICOM segmentation series of their study, and
    /// segmentation series read back as layer drafts
    /// (`IsiXViewer.saveMaskLayer(_:as:progress:)`, with `viewer.mask`;
    /// `IsiXDatabase.segmentations(forSeries:)`,
    /// `readSegmentation(seriesInstanceUID:ontoSeries:phase:progress:)` and
    /// `readSegmentationResult(seriesInstanceUID:ontoSeries:phase:progress:)`,
    /// with `database.read`).
    public static let dicomSEG = IsiXCapability(rawValue: "dicom.seg")
    /// The images of a phase read as one volume off the main actor
    /// (`IsiXViewer.volume(phase:progress:)`, with `viewer.read`), and the
    /// statistics of a region over the volume: a set of ROIs
    /// (`volumeStatistics(of:progress:)`, with `roi`) or one label of a mask
    /// layer (`volumeStatistics(ofLabel:inMaskLayer:progress:)`, with
    /// `viewer.mask`).
    public static let viewerVolume = IsiXCapability(rawValue: "viewer.volume")
    /// Results refused when the images they were computed from are no longer
    /// where they were read (`sourceGeometry` of `IsiXMaskLayerDraft` and
    /// `IsiXDerivedSeries`, `IsiXViewer.addROIs(_:sourceGeometry:)`), each
    /// with the capability of its call.
    public static let viewerSource = IsiXCapability(rawValue: "viewer.source")
    /// The unit of a derived series (`IsiXDerivedSeries.valueUnit`), with
    /// `viewer.write`.
    public static let viewerUnit = IsiXCapability(rawValue: "viewer.unit")
    /// The series and images of one study of the database, when others have
    /// the same DICOM identifiers (`IsiXDatabase.series(of:)` and
    /// `images(of:)`), with `database.read`.
    public static let databaseRecord = IsiXCapability(rawValue: "database.record")
    /// Which local database the calls read, and holding to it
    /// (`IsiXDatabase.info()` and `pinned()`).
    public static let databaseIdentity = IsiXCapability(rawValue: "database.identity")
    /// Being told when a study stopped arriving (`IsiXEvent.studyArrived(_:)`),
    /// with `database.read`.
    public static let databaseArrival = IsiXCapability(rawValue: "database.arrival")
    /// One series of the database when it split a DICOM series in several
    /// (`IsiXSeries.databaseKey`), with the capability of each call it is given to.
    public static let databaseSeries = IsiXCapability(rawValue: "database.series")
    /// A derived series of the modality of the image it was made from
    /// (`IsiXDerivedSeriesRequest.keepsSourceModality`), with `database.import`.
    public static let databaseModality = IsiXCapability(rawValue: "database.modality")
    /// Being told that the user turned DICOM sending off in IsiX apart from a
    /// failure of the node (`IsiXPluginError.sendingDisabled`), with `network.send`.
    public static let networkDisabled = IsiXCapability(rawValue: "network.disabled")
}

/// The plugin's identity, as its Info.plist declares it.
public struct IsiXPluginInfo: Sendable, Equatable {
    public let identifier: String
    public let name: String
    public let version: String
    public let bundleURL: URL
    public let capabilities: Set<IsiXCapability>

    @_spi(IsiXHost)
    public init(identifier: String, name: String, version: String, bundleURL: URL, capabilities: Set<IsiXCapability>) {
        self.identifier = identifier
        self.name = name
        self.version = version
        self.bundleURL = bundleURL
        self.capabilities = capabilities
    }
}

/// Why a call into the host failed.
public enum IsiXPluginError: Error, Sendable, Equatable {
    /// The viewer was closed; the handle stays safe to call, and every call throws this.
    case viewerClosed
    /// The plugin did not declare the capability in its Info.plist.
    case capabilityNotDeclared(IsiXCapability)
    /// The plugin was deactivated, or its activation failed.
    case pluginInactive
    case sliceOutOfRange(Int)
    case phaseOutOfRange(Int)
    /// The image changed, or is another image, since the snapshot being
    /// committed was taken, or since the geometry given with a result was read.
    case staleImage
    /// The pixels to commit differ in size or format from the image they replace.
    case dimensionMismatch
    case roiNotFound
    case unsupportedROIKind(IsiXROIKind)
    case invalidROI(String)
    case invalidCommand(String)
    case commandAlreadyRegistered(String)
    case noDatabase
    case hostFailure(String)
    /// No study, series, image or album of the database has this identifier or name.
    case notFound(String)
    /// A value the database does not accept; nothing was changed.
    case invalidValue(String)
    /// No DICOM node the user configured has this identifier, or the node does
    /// not allow what was asked (Send, or Query/Retrieve, off).
    case nodeNotConfigured(String)
    /// The node could not be reached, refused the association or answered
    /// with a failure; the reason says which.
    case networkFailure(String)
    /// The mask layer is no longer laid: it was removed, or the viewer showed
    /// another series.
    case maskLayerNotFound
    /// Another local database was selected in Sources since
    /// `IsiXDatabase.pinned()`; the value is the name of the one held to.
    case databaseChanged(String)
    /// DICOM sending is turned off in the application, for every node; the
    /// value says so in the user's language. A plugin that did not declare
    /// `network.disabled` gets `networkFailure` with the same text.
    case sendingDisabled(String)
}

/// A sentence for the user. The application shows it when a command or an
/// activation throws one of these errors; a plugin's own errors are shown by
/// their `LocalizedError.errorDescription` too, when they provide one.
extension IsiXPluginError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .viewerClosed:
            return "The viewer was closed."
        case .capabilityNotDeclared(let capability):
            return "The plugin did not declare the capability \(capability) in its Info.plist."
        case .pluginInactive:
            return "The plugin is not active."
        case .sliceOutOfRange(let slice):
            return "The series has no slice \(slice)."
        case .phaseOutOfRange(let phase):
            return "The series has no phase \(phase)."
        case .staleImage:
            return "The image changed since the plugin read it. Run the command again."
        case .dimensionMismatch:
            return "The pixels differ in size or format from the image they belong to."
        case .roiNotFound:
            return "The ROI no longer exists."
        case .unsupportedROIKind(let kind):
            return "A plugin cannot create a ROI of kind \(kind)."
        case .invalidROI(let reason):
            return reason
        case .invalidCommand(let id):
            return "The command \"\(id)\" needs an identifier and a title."
        case .commandAlreadyRegistered(let id):
            return "The command \"\(id)\" is already registered."
        case .noDatabase:
            return "No local database is open."
        case .hostFailure(let reason):
            return reason
        case .notFound(let what):
            return "The database has no \(what)."
        case .invalidValue(let reason):
            return reason
        case .nodeNotConfigured(let node):
            return "\(node) is not a DICOM node configured in Locations for this. A plugin reaches only the nodes the user configured."
        case .networkFailure(let reason):
            return reason
        case .maskLayerNotFound:
            return "The mask layer no longer exists."
        case .databaseChanged(let name):
            return "\"\(name)\" is no longer the database selected in Sources."
        case .sendingDisabled(let reason):
            return reason
        }
    }
}
