// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import AppKit
import IsiXPluginKit

@MainActor
public final class AIReportPlugin: IsiXPlugin {
    private var context: IsiXPluginContext?
    private var observation: IsiXObservation?
    private var sessions: [UUID: AIReportSession] = [:]

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        self.context = context
        try context.register(IsiXCommand(id: "ct-research-report", title: "Rascunho de TC por IA…",
                                         placement: .report, requirement: .viewer)) { [weak self] invocation in
            guard let self, let viewer = invocation.viewer else { return }
            try self.open(viewer: viewer)
        }
        observation = try context.observe([.viewerOpened, .viewerWillClose]) { [weak self] event in
            guard let self else { return }
            switch event {
            case .viewerOpened(let id), .viewerWillClose(let id):
                // viewerOpened also means a different series replaced a window's contents.
                for session in self.sessions.values where session.viewerID == id {
                    session.invalidateSource()
                }
            default: break
            }
        }
    }

    private func open(viewer: IsiXViewer) throws {
        guard let context else { return }
        let phase = try viewer.currentPosition().phase
        if let session = sessions.values.first(where: {
            $0.viewerID == viewer.id && $0.phase == phase && $0.sourceIsValid
        }) {
            session.window.showWindow(nil)
            session.window.window?.makeKeyAndOrderFront(nil)
            return
        }
        let id = UUID()
        let session = try AIReportSession(context: context, viewer: viewer, phase: phase)
        session.onClose = { [weak self] in self?.sessions.removeValue(forKey: id) }
        sessions[id] = session
        session.window.showWindow(nil)
        session.window.window?.makeKeyAndOrderFront(nil)
    }

    public func deactivate() {
        let active = Array(sessions.values)
        sessions.removeAll()
        for session in active { session.shutdown() }
        observation = nil
        context = nil
    }
}

@MainActor
private final class AIReportSession {
    let viewerID: IsiXViewerID
    let phase: Int
    let window: AIReportWindowController
    private(set) var sourceIsValid = true
    var onClose: (() -> Void)?

    private let context: IsiXPluginContext
    private let initialSeriesUID: String
    private var task: IsiXTask?
    private var generation = UUID()
    private var binding: CTSourceBinding?
    private var descriptor: CTVolumeDescriptor?
    private var result: AIReportRun?
    private var roiIDs: [String: IsiXROIID] = [:]
    private var isClosed = false

    init(context: IsiXPluginContext, viewer: IsiXViewer, phase: Int) throws {
        let attributes = try viewer.attributes(slice: 0, phase: phase)
        guard attributes.modality == "CT", !attributes.isSUV,
              let uid = attributes.seriesInstanceUID, !uid.isEmpty else {
            throw AIReportError("Abra uma série de TC escalar com geometria DICOM antes de iniciar a análise.")
        }
        let series = try viewer.series()
        let geometry = try viewer.geometry(slice: 0, phase: phase)
        self.context = context
        self.viewerID = viewer.id
        self.phase = phase
        self.initialSeriesUID = uid
        window = AIReportWindowController(seriesSummary:
            "TC · \(geometry.columns) × \(geometry.rows) · \(series.sliceCount) cortes · fase \(phase + 1)")
        window.onAnalyze = { [weak self] key, configuration, indication in
            self?.analyze(apiKey: key, configuration: configuration, indication: indication)
        }
        window.onCancel = { [weak self] in self?.cancel() }
        window.onSelectFinding = { [weak self] finding in
            do { try self?.select(finding) } catch { self?.window.showError(error) }
        }
        window.onApplyROIs = { [weak self] in
            do { try self?.applyAllROIs() } catch { self?.window.showError(error) }
        }
        window.onRemoveROIs = { [weak self] in
            do { try self?.removeOwnROIs() } catch { self?.window.showError(error) }
        }
        window.onClose = { [weak self] in
            guard let self else { return }
            if self.sourceIsValid { try? self.removeOwnROIs() }
            self.isClosed = true
            self.task?.cancel()
            self.onClose?()
        }
    }

    func invalidateSource() {
        sourceIsValid = false
        task?.cancel()
        window.sourceClosed()
    }

    func shutdown() {
        window.close()
        invalidateSource()
    }

    private func sourceViewer() throws -> IsiXViewer {
        guard sourceIsValid, !isClosed,
              let viewer = try context.viewer(withID: viewerID), viewer.isOpen,
              try viewer.attributes(slice: 0, phase: phase).seriesInstanceUID == initialSeriesUID else {
            throw AIReportError("A janela de origem foi fechada ou recebeu outra série. Abra uma nova análise.")
        }
        return viewer
    }

    private func analyze(apiKey: String, configuration: AIReportConfiguration, indication: String) {
        guard task == nil || task?.isFinished == true else { return }
        do {
            try configuration.validate()
            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  indication.utf8.count <= 16_000 else {
                throw AIReportError("Confira a chave da API e limite o contexto clínico a 16 kB.")
            }
            let viewer = try sourceViewer()
            if !roiIDs.isEmpty { try removeOwnROIs() }
            let windowLevel = try viewer.windowLevel()
            let phase = self.phase
            let runID = UUID()
            generation = runID
            window.setBusy(true)
            window.setStatus("Lendo o volume e preparando o NIfTI…")
            task = try context.startTask(named: "Rascunho de TC por IA") { [weak self] progress in
                guard let self else { throw CancellationError() }
                do {
                    let prepared = try await Self.prepare(viewer: viewer, phase: phase,
                                                          window: windowLevel, progress: progress)
                    defer { try? prepared.removeTemporaryFiles() }
                    try Task.checkCancellation()
                    try await MainActor.run {
                        guard self.generation == runID, !self.isClosed else {
                            throw CancellationError()
                        }
                        try prepared.binding.validate(viewer: self.sourceViewer())
                    }
                    let client = OpenAIReportClient()
                    let answer = try await client.analyze(fileURL: prepared.fileURL,
                        volume: prepared.descriptor, clinicalContext: indication,
                        apiKey: apiKey, configuration: configuration) { [weak self] message in
                            try? progress.reportIndeterminate(message: message)
                            Task { @MainActor [weak self] in
                                guard let self, self.task != nil, self.generation == runID, !self.isClosed,
                                      self.sourceIsValid else { return }
                                self.window.setStatus(message)
                            }
                        }
                    try Task.checkCancellation()
                    try await self.complete(answer, prepared: prepared, runID: runID)
                    progress.report(1, message: "Rascunho disponível para revisão")
                } catch {
                    await self.failed(error, runID: runID)
                    throw error
                }
            }
        } catch {
            window.setBusy(false)
            window.showError(error)
        }
    }

    private nonisolated static func prepare(viewer: IsiXViewer, phase: Int, window: IsiXWindowLevel,
                                            progress: IsiXTaskProgress) async throws -> ExportedCTVolume {
        let volume = try await viewer.volume(phase: phase, progress: progress)
        try Task.checkCancellation()
        return try CTVolumeExporter.export(volume, window: window) { fraction in
            progress.report(fraction, message: "Convertendo volume para NIfTI")
        }
    }

    private func complete(_ answer: AIReportRun, prepared: ExportedCTVolume, runID: UUID) throws {
        try Task.checkCancellation()
        guard generation == runID, !isClosed else { throw CancellationError() }
        try prepared.binding.validate(viewer: sourceViewer())
        try answer.document.validate(for: prepared.descriptor)
        if !roiIDs.isEmpty { try removeOwnROIs() }
        binding = prepared.binding
        descriptor = prepared.descriptor
        result = answer
        task = nil
        window.setBusy(false)
        window.display(answer)
    }

    private func failed(_ error: Error, runID: UUID) {
        guard generation == runID, !isClosed else { return }
        task = nil
        window.setBusy(false)
        guard sourceIsValid else { window.sourceClosed(); return }
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            window.setStatus("Análise cancelada; limpeza dos arquivos temporários solicitada.")
        } else {
            window.showError(error)
        }
    }

    private func cancel() {
        window.setStatus("Cancelando a análise e removendo os arquivos temporários…")
        task?.cancel()
    }

    private func resultViewer() throws -> IsiXViewer {
        let viewer = try sourceViewer()
        guard let binding, let descriptor, let result else {
            throw AIReportError("Ainda não há resultado para localizar nesta série.")
        }
        try binding.validate(viewer: viewer)
        try result.document.validate(for: descriptor)
        return viewer
    }

    private func roi(for finding: AIReportFinding, viewer: IsiXViewer) throws -> IsiXROIID? {
        if let id = roiIDs[finding.id], try containsROI(id, viewer: viewer) { return id }
        guard let box = finding.location else { return nil }
        let colors: [Int: IsiXROIColor] = [
            4: .init(red: 1, green: 0.32, blue: 0.08),
            3: .init(red: 0.25, green: 0.8, blue: 0.4),
            2: .init(red: 1, green: 0.82, blue: 0.12),
            1: .init(red: 0.65, green: 0.65, blue: 0.65)]
        let created = try viewer.addROI(IsiXROIDraft(kind: .rectangle,
            points: [.init(x: box.x, y: box.y), .init(x: box.x + box.w, y: box.y + box.h)],
            name: "IA · \(finding.severityTitle) · \(finding.title)", slice: box.z, phase: phase,
            color: colors[finding.severity],
            comment: "Rascunho por IA. \(finding.description)"))
        roiIDs[finding.id] = created.id
        return created.id
    }

    private func containsROI(_ id: IsiXROIID, viewer: IsiXViewer) throws -> Bool {
        do { _ = try viewer.roi(withID: id); return true }
        catch IsiXPluginError.roiNotFound { return false }
    }

    private func applyAllROIs() throws {
        let viewer = try resultViewer()
        guard let result else { return }
        let before = roiIDs
        do {
            for finding in result.document.findings { _ = try roi(for: finding, viewer: viewer) }
        } catch {
            for (key, id) in Array(roiIDs) where before[key] != id {
                do { try viewer.removeROI(id); roiIDs.removeValue(forKey: key) } catch { }
            }
            throw error
        }
        viewer.setNeedsDisplay()
        window.setStatus("\(roiIDs.count) ROIs vinculadas ao volume de origem.")
    }

    private func select(_ finding: AIReportFinding) throws {
        let viewer = try resultViewer()
        guard let box = finding.location, let id = try roi(for: finding, viewer: viewer) else {
            window.setStatus("Este achado não tem localização por coordenadas.")
            return
        }
        try viewer.setCurrentPhase(phase)
        try viewer.setCurrentSlice(box.z)
        for ownID in roiIDs.values {
            _ = try? viewer.updateROI(ownID, IsiXROIUpdate(isSelected: ownID == id))
        }
        viewer.setNeedsDisplay()
        window.setStatus("\(finding.title) · corte \(box.z + 1)")
    }

    private func removeOwnROIs() throws {
        guard !roiIDs.isEmpty else { return }
        let viewer = try resultViewer()
        for (key, id) in Array(roiIDs) {
            if try containsROI(id, viewer: viewer) { try viewer.removeROI(id) }
            roiIDs.removeValue(forKey: key)
        }
        viewer.setNeedsDisplay()
        window.setStatus("ROIs desta análise removidas.")
    }
}
