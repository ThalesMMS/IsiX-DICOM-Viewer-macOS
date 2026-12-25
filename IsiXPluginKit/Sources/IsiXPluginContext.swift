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

/// What the host gives a plugin: its identity and bundle, commands, viewers,
/// events, the database and tasks. One per plugin, valid from activation to
/// deactivation; afterwards its methods throw `pluginInactive` or do nothing.
@MainActor
public final class IsiXPluginContext {
    public let info: IsiXPluginInfo
    /// The plugin's own bundle, for its resources.
    public let bundle: Bundle

    let host: any IsiXHostBackend
    let observations = ObservationRegistry()
    /// The XML-RPC methods the plugin answers; see IsiXXMLRPC.swift.
    let xmlRPCMethods = IsiXXMLRPCRegistry()
    private(set) var commands: [IsiXCommand] = []
    private var handlers: [String: @MainActor (IsiXCommandInvocation) throws -> Void] = [:]
    private var tasks: [ObjectIdentifier: IsiXTask] = [:]
    private(set) var isActive = true

    init(info: IsiXPluginInfo, bundle: Bundle, host: any IsiXHostBackend) {
        self.info = info
        self.bundle = bundle
        self.host = host
    }

    func requireActive() throws {
        guard isActive else { throw IsiXPluginError.pluginInactive }
    }

    // MARK: commands

    /// Adds a menu command. The host shows it in the menu its placement
    /// names and calls `handler` on the main actor when the user picks it,
    /// from the menu or with the command's keyboard shortcut.
    /// The Report menu needs the `report` capability, and a suggested
    /// shortcut the `command.shortcut` capability. A shortcut needs a key of
    /// one character that is not a space, or the command is invalid.
    public func register(_ command: IsiXCommand, handler: @escaping @MainActor (IsiXCommandInvocation) throws -> Void) throws {
        try requireActive()
        if command.placement == .report { try requireCapability(.report) }
        if let shortcut = command.shortcut {
            try requireCapability(.commandShortcut)
            guard shortcut.key.count == 1, shortcut.key.allSatisfy({ !$0.isWhitespace && !$0.isNewline }) else {
                throw IsiXPluginError.invalidCommand(command.id)
            }
        }
        guard !command.id.isEmpty, !command.title.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw IsiXPluginError.invalidCommand(command.id)
        }
        guard handlers[command.id] == nil else { throw IsiXPluginError.commandAlreadyRegistered(command.id) }
        commands.append(command)
        handlers[command.id] = handler
        host.commandsDidChange()
    }

    public func unregisterCommand(id: String) {
        guard handlers.removeValue(forKey: id) != nil else { return }
        commands.removeAll { $0.id == id }
        host.commandsDidChange()
    }

    func handler(for id: String) -> (@MainActor (IsiXCommandInvocation) throws -> Void)? {
        handlers[id]
    }

    // MARK: viewers

    /// The frontmost 2D viewer, if one is open.
    public func frontmostViewer() throws -> IsiXViewer? {
        try requireActive()
        try requireCapability(.viewerRead)
        return host.frontmostViewer().map { IsiXViewer(backend: $0, capabilities: info.capabilities, registry: observations) }
    }

    /// The open 2D viewers, frontmost first.
    public func openViewers() throws -> [IsiXViewer] {
        try requireActive()
        try requireCapability(.viewerRead)
        return host.openViewers().map { IsiXViewer(backend: $0, capabilities: info.capabilities, registry: observations) }
    }

    /// The viewer with this identifier, if it is still open.
    public func viewer(withID id: IsiXViewerID) throws -> IsiXViewer? {
        try requireActive()
        try requireCapability(.viewerRead)
        return host.viewer(withID: id).map { IsiXViewer(backend: $0, capabilities: info.capabilities, registry: observations) }
    }

    // MARK: events

    /// Calls `handler` on the main actor for each event of `kinds` the plugin
    /// may see, until the returned observation is invalidated or released, or
    /// the plugin is deactivated.
    public func observe(_ kinds: IsiXEventKinds = .all, _ handler: @escaping @MainActor (IsiXEvent) -> Void) throws -> IsiXObservation {
        try requireActive()
        guard let key = observations.add(kinds, handler) else { throw IsiXPluginError.pluginInactive }
        return IsiXObservation(registry: observations, key: key)
    }

    // MARK: database

    /// The local database; its methods need `database.read`, `database.import`
    /// or `database.write`.
    public func database() throws -> IsiXDatabase {
        try requireActive()
        guard info.capabilities.contains(.databaseRead) || info.capabilities.contains(.databaseImport)
            || info.capabilities.contains(.databaseWrite) else {
            throw IsiXPluginError.capabilityNotDeclared(.databaseRead)
        }
        return IsiXDatabase(host: host, capabilities: info.capabilities, registry: observations)
    }

    // MARK: tasks

    /// Runs `operation` outside the main actor. It is cancelled when the
    /// plugin is deactivated, or by the user in the application's Activity
    /// panel, which lists the task by `name` with what `progress` reports;
    /// it should check `Task.isCancelled` or `progress.isCancelled` and
    /// return.
    @discardableResult
    public func startTask(named name: String, _ operation: @escaping @Sendable (IsiXTaskProgress) async throws -> Void) throws -> IsiXTask {
        try requireActive()
        let task = IsiXTask(name: name, progress: IsiXTaskProgress(allowsIndeterminateReports: info.capabilities.contains(.taskIndeterminate)))
        tasks[ObjectIdentifier(task)] = task
        // The host is told of the end whatever became of the context in the
        // meantime: a task cancelled by a deactivation still leaves its list.
        let host = self.host, info = self.info
        host.taskDidStart(task, of: info)
        task.start(operation) { [weak self] finished in
            self?.tasks[ObjectIdentifier(finished)] = nil
            host.taskDidFinish(finished, of: info)
        }
        return task
    }

    var runningTaskCount: Int { tasks.count }

    // MARK: lifecycle

    func requireCapability(_ capability: IsiXCapability) throws {
        guard info.capabilities.contains(capability) else { throw IsiXPluginError.capabilityNotDeclared(capability) }
    }

    /// Cancels the tasks, removes observations and commands, and refuses new ones.
    func close() {
        guard isActive else { return }
        isActive = false
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        observations.close()
        xmlRPCMethods.close()
        let hadCommands = !commands.isEmpty
        commands.removeAll()
        handlers.removeAll()
        if hadCommands { host.commandsDidChange() }
    }

    func deliver(_ event: IsiXEvent) {
        guard isActive else { return }
        switch event {
        case .viewerOpened, .viewerWillClose, .sliceChanged:
            guard info.capabilities.contains(.viewerRead) else { return }
        case .roiChanged:
            guard info.capabilities.contains(.viewerRead), info.capabilities.contains(.roi) else { return }
        case .imagesAdded:
            guard info.capabilities.contains(.databaseRead) else { return }
        case .studyArrived:
            guard info.capabilities.contains(.databaseRead), info.capabilities.contains(.databaseArrival) else { return }
        }
        observations.deliver(event)
    }

    /// Whether the host has a frontmost 2D viewer, whatever the plugin may read of it.
    var frontmostViewerIsOpen: Bool { host.frontmostViewer() != nil }

    func invocation(for command: IsiXCommand) -> IsiXCommandInvocation {
        let viewer = info.capabilities.contains(.viewerRead)
            ? host.frontmostViewer().map { IsiXViewer(backend: $0, capabilities: info.capabilities, registry: observations) } : nil
        return IsiXCommandInvocation(command: command, viewer: viewer, parentWindow: host.parentWindow(forViewer: viewer?.id))
    }
}

extension IsiXPluginContext {
    /// Offers reviewed plain text to the study's editor. The host presents
    /// the proposal and asks the user before changing any text. Requires
    /// report and database.read. This call never writes the study's report.
    ///
    /// False means no editable destination accepted the proposal. True only
    /// means that review started. The completion receives true on insertion,
    /// false on refusal and nil on cancellation. Keep the source version
    /// stable and verify its identity and contents again in isCurrent.
    ///
    /// The small dispatch stub ships with the caller. A plugin built against
    /// this API can still load on an earlier v1 runtime and offer manual copy.
    @_alwaysEmitIntoClient
    public func reviewReportDraft(studyInstanceUID: String, seriesInstanceUID: String,
                                  revision: UUID, operation: UUID, text: String,
                                  isCurrent: @escaping @MainActor () -> Bool,
                                  completion: @escaping @MainActor (Bool?) -> Void) -> Bool {
        guard let entry = NSClassFromString("IsiXReportDraftBridgeV1") else { return false }
        let request = NSMutableDictionary()
        request["context"] = self
        request["study"] = studyInstanceUID
        request["series"] = seriesInstanceUID
        request["revision"] = revision
        request["operation"] = operation
        request["text"] = text
        request["current"] = isCurrent
        request["completion"] = completion
        let method = NSSelectorFromString("presentDraft:")
        guard (entry as AnyObject).responds(to: method) else { return false }
        _ = (entry as AnyObject).perform(method, with: request)
        return request["presented"] as? Bool == true
    }
}

/// Opting into draft review does not add a requirement to existing backends.
@_spi(IsiXHost)
@MainActor
public protocol IsiXReportDraftBackend: AnyObject {
    func presentReportDraft(studyUID: String, seriesUID: String, revision: UUID, operation: UUID,
                            text: String, isCurrent: @escaping @MainActor () -> Bool,
                            completion: @escaping @MainActor (Bool?) -> Void) -> Bool
}

@objc(IsiXReportDraftBridgeV1)
@MainActor
private final class ReportDraftBridge: NSObject {
    @objc static func presentDraft(_ request: NSMutableDictionary) {
        guard let context = request["context"] as? IsiXPluginContext, context.isActive,
              context.info.capabilities.isSuperset(of: [.report, .databaseRead]),
              let host = context.host as? any IsiXReportDraftBackend,
              let study = request["study"] as? String, IsiXDatabase.isValidUID(study),
              let series = request["series"] as? String, IsiXDatabase.isValidUID(series),
              let revision = request["revision"] as? UUID, let operation = request["operation"] as? UUID,
              let text = request["text"] as? String, !text.isEmpty, text.utf8.count <= 1_048_576,
              let current = request["current"] as? @MainActor () -> Bool,
              let completion = request["completion"] as? @MainActor (Bool?) -> Void else { return }
        request["presented"] = host.presentReportDraft(
            studyUID: study, seriesUID: series, revision: revision, operation: operation,
            text: text, isCurrent: { [weak context] in
                guard let context, context.isActive, current() else { return false }
                return context.isActive
            }, completion: { [weak context] accepted in
                if context?.isActive == true { completion(accepted) }
            })
    }
}

extension IsiXPluginContext {
    /// A local document import needs both database.read and database.import.
    /// Keep the lookup in the caller so older v1 hosts can still load it.
    @_alwaysEmitIntoClient
    public var supportsStudyDocumentImport: Bool {
        guard let entry = NSClassFromString("IsiXStudyDocumentBridgeV1") else { return false }
        let check = NSSelectorFromString("checkAvailability:")
        guard (entry as AnyObject).responds(to: check) else { return false }
        let request = NSMutableDictionary()
        request["context"] = self
        _ = (entry as AnyObject).perform(check, with: request)
        return request["available"] as? Bool == true
    }

    /// Import the confirmed PNG or PDF into the study shown in the preview.
    /// Keep the same operation when retrying an uncertain import of that
    /// document. Only a confirmed, indexed instance is returned as success.
    /// Errors in IsiXStudyDocument have code 1 (unavailable), 2 (target
    /// changed), 3 (creation failed), or 4 (import failed or uncertain).
    @_alwaysEmitIntoClient
    public func importStudyDocument(study: IsiXStudy, seriesInstanceUID: String, operation: UUID,
                                    data: Data, isPDF: Bool, reviewed: Bool, title: String,
                                    sourceSOPInstanceUIDs: [String], isCurrent: @escaping @MainActor () -> Bool,
                                    onCreated: @escaping @MainActor () -> Void) throws
        -> (seriesInstanceUID: String, sopInstanceUID: String, alreadyImported: Bool) {
        let method = NSSelectorFromString("importDocument:")
        guard let entry = NSClassFromString("IsiXStudyDocumentBridgeV1"),
              (entry as AnyObject).responds(to: method) else {
            throw NSError(domain: "IsiXStudyDocument", code: 1)
        }
        let request = NSMutableDictionary()
        request["context"] = self
        request["study"] = study
        request["series"] = seriesInstanceUID
        request["operation"] = operation
        request["data"] = data
        request["pdf"] = isPDF
        request["reviewed"] = reviewed
        request["title"] = title
        request["sources"] = sourceSOPInstanceUIDs
        request["current"] = isCurrent
        request["created"] = onCreated
        _ = (entry as AnyObject).perform(method, with: request)
        guard let series = request["outputSeries"] as? String, let sop = request["outputSOP"] as? String,
              let existing = request["existing"] as? Bool else {
            throw NSError(domain: "IsiXStudyDocument", code: request["error"] as? Int ?? 1)
        }
        return (series, sop, existing)
    }
}

@_spi(IsiXHost)
@MainActor
public protocol IsiXStudyDocumentBackend: AnyObject {
    func importStudyDocument(study: IsiXStudy, seriesInstanceUID: String, operation: UUID,
                             data: Data, isPDF: Bool, reviewed: Bool, title: String,
                             sourceSOPInstanceUIDs: [String], isCurrent: @escaping @MainActor () -> Bool,
                             onCreated: @escaping @MainActor () -> Void) throws
        -> (seriesInstanceUID: String, sopInstanceUID: String, alreadyImported: Bool)
}

@objc(IsiXStudyDocumentBridgeV1)
@MainActor
private final class StudyDocumentBridge: NSObject {
    private static func backend(_ context: IsiXPluginContext) -> (any IsiXStudyDocumentBackend)? {
        guard context.isActive, context.info.capabilities.isSuperset(of: [.databaseRead, .databaseImport]) else { return nil }
        return context.host as? any IsiXStudyDocumentBackend
    }

    @objc static func checkAvailability(_ request: NSMutableDictionary) {
        guard let context = request["context"] as? IsiXPluginContext else { return }
        request["available"] = backend(context) != nil
    }

    @objc static func importDocument(_ request: NSMutableDictionary) {
        guard let context = request["context"] as? IsiXPluginContext, let host = backend(context) else { return }
        guard let study = request["study"] as? IsiXStudy, IsiXDatabase.isValidUID(study.studyInstanceUID),
              let series = request["series"] as? String, IsiXDatabase.isValidUID(series),
              let sources = request["sources"] as? [String], sources.allSatisfy(IsiXDatabase.isValidUID),
              let operation = request["operation"] as? UUID,
              let current = request["current"] as? @MainActor () -> Bool,
              let created = request["created"] as? @MainActor () -> Void else {
            request["error"] = 2
            return
        }
        guard let data = request["data"] as? Data, !data.isEmpty, data.count <= 128 * 1024 * 1024,
              let isPDF = request["pdf"] as? Bool, let reviewed = request["reviewed"] as? Bool,
              let title = request["title"] as? String else {
            request["error"] = 3
            return
        }
        do {
            let result = try host.importStudyDocument(
                study: study, seriesInstanceUID: series, operation: operation, data: data,
                isPDF: isPDF, reviewed: reviewed, title: title, sourceSOPInstanceUIDs: sources,
                isCurrent: { context.isActive && current() && context.isActive },
                onCreated: { if context.isActive { created() } })
            request["outputSeries"] = result.seriesInstanceUID
            request["outputSOP"] = result.sopInstanceUID
            request["existing"] = result.alreadyImported
        } catch {
            request["error"] = (error as NSError).domain == "IsiXStudyDocument" ? (error as NSError).code : 4
        }
    }
}
