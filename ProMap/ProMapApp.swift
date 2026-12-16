import Combine
import SwiftUI

@MainActor
final class ProMapAppModel: ObservableObject {
    let project = ProjectStore()
    let mediaDeck = MediaDeck()
    let ndi = NDIController()
    let http: ExternalControlServer
    let outputs: ProjectionWindowManager

    private var cancellables = Set<AnyCancellable>()
    private var started = false
    private var lastHTTPSettings: ProMapSettings?
    private var lastNDIKey = ""

    init() {
        http = ExternalControlServer(project: project)
        outputs = ProjectionWindowManager(project: project, deck: mediaDeck, ndi: ndi)
        let childPublishers = [
            project.objectWillChange.eraseToAnyPublisher(),
            mediaDeck.objectWillChange.eraseToAnyPublisher(),
            ndi.objectWillChange.eraseToAnyPublisher(),
            http.objectWillChange.eraseToAnyPublisher(),
            outputs.objectWillChange.eraseToAnyPublisher()
        ]
        for publisher in childPublishers {
            publisher.receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)
        }
        project.loadRecovery()
        project.$document
            .receive(on: DispatchQueue.main)
            .sink { [weak self] document in self?.synchronize(document) }
            .store(in: &cancellables)
        project.$isFrozen
            .receive(on: DispatchQueue.main)
            .sink { [weak self] frozen in self?.mediaDeck.setFrozen(frozen) }
            .store(in: &cancellables)
        project.$previewSceneID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.synchronize(self.project.document)
            }
            .store(in: &cancellables)
        project.$transitionFrom
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.synchronize(self.project.document)
            }
            .store(in: &cancellables)
        ndi.$isConnected
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.synchronize(self.project.document)
            }
            .store(in: &cancellables)
        ndi.$sources
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.synchronize(self.project.document)
            }
            .store(in: &cancellables)
        ndi.$hasVideoFrame
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.synchronize(self.project.document)
            }
            .store(in: &cancellables)
    }

    func start() {
        guard !started else { return }
        started = true
        RenderDiagnostics.shared.startSystemSampling()
        project.configureInitialBlackout()
        AppEventLog.shared.record("App", "Started; blackout on launch=\(project.document.settings.blackoutOnLaunch), output blackout=\(project.isBlackout), displays=\(project.physicalDisplays.map(\.name).joined(separator: ", "))")
        if project.document.settings.ndiEnabled {
            ndi.checkLocalNetworkPermissionIfNeeded()
        }
        synchronize(project.document)
    }

    func importMedia() { project.importMedia() }

    private func synchronize(_ document: ProjectDocument) {
        mediaDeck.synchronize(assets: document.media)
        let liveIDs = Set(document.surfaces.filter(\.isVisible).compactMap(\.sourceID))
        let transitionIDs = Set(project.transitionFrom.filter(\.isVisible).compactMap(\.sourceID))
        let previewScene = project.previewSceneID.flatMap { id in document.scenes.first(where: { $0.id == id }) }
        let previewIDs = Set(previewScene?.surfaceStates.filter(\.isVisible).compactMap(\.sourceID) ?? [])
        if document.settings.ndiEnabled {
            ndi.checkLocalNetworkPermissionIfNeeded()
        }
        ndi.configure(enabled: document.settings.ndiEnabled, extraIPs: document.settings.ndiExtraIPs)
        if !document.settings.ndiEnabled { lastNDIKey = "" }
        let liveNDIAsset = document.surfaces.filter(\.isVisible).compactMap({ surface in
            document.media.first(where: { $0.id == surface.sourceID && $0.kind == .ndi })
        }).first
        let previewNDIAsset = previewScene?.surfaceStates.filter(\.isVisible).compactMap({ state in
            document.media.first(where: { $0.id == state.sourceID && $0.kind == .ndi })
        }).first
        let transitionNDIAsset = project.transitionFrom.filter(\.isVisible).compactMap({ state in
            document.media.first(where: { $0.id == state.sourceID && $0.kind == .ndi })
        }).first
        let activeNDIAsset = liveNDIAsset ?? transitionNDIAsset ?? previewNDIAsset
        var activeMediaIDs = liveIDs.union(transitionIDs)
        if activeNDIAsset != nil,
           document.settings.ndiFallback == .fallbackMedia,
           ndi.frame(fallback: .fallbackMedia) == nil,
           let fallbackMediaID = document.settings.ndiFallbackMediaID {
            activeMediaIDs.insert(fallbackMediaID)
        }
        mediaDeck.setActive(activeMediaIDs, previewIDs: previewIDs)
        if document.settings.ndiEnabled, let asset = activeNDIAsset {
            // A saved URL can go stale when an NDI sender restarts and is
            // advertised on a new port. Prefer the URL in the latest finder
            // result for this exact source name, then reconnect the receiver.
            let connectionURL = ndi.sources.first(where: { $0.name == asset.path })?.url ?? asset.ndiURL
            let key = "\(asset.path)|\(connectionURL)|\(document.settings.ndiBandwidth)|\(document.settings.ndiExtraIPs)"
            if key != lastNDIKey {
                lastNDIKey = key
                ndi.connect(name: asset.path, url: connectionURL,
                            highestBandwidth: document.settings.ndiBandwidth == "Highest quality")
            }
        } else {
            lastNDIKey = ""
            ndi.disconnectReceiver()
        }
        let httpSettings = document.settings
        if lastHTTPSettings?.httpEnabled != httpSettings.httpEnabled ||
            lastHTTPSettings?.httpPort != httpSettings.httpPort ||
            lastHTTPSettings?.httpBindAddress != httpSettings.httpBindAddress {
            http.configure()
        }
        lastHTTPSettings = httpSettings
    }
}

@main
struct ProMapApp: App {
    @StateObject private var model: ProMapAppModel

    init() {
        _model = StateObject(wrappedValue: ProMapAppModel())
    }

    var body: some Scene {
        WindowGroup {
            MainWorkspaceView(model: model)
                .onAppear { model.start() }
        }
        .windowStyle(.hiddenTitleBar)
        .commands { ProMapCommands(model: model) }

        Settings {
            SettingsWorkspaceView(model: model)
        }
    }
}

private struct ProMapCommands: Commands {
    @ObservedObject var model: ProMapAppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project") { model.project.newProject() }
                .keyboardShortcut("n", modifiers: .command)
            Button("Open Project…") { model.project.openProject() }
                .keyboardShortcut("o", modifiers: .command)
            Button("Save Project…") { model.project.saveProject() }
                .keyboardShortcut("s", modifiers: .command)
            Divider()
            Button("Import Media…") { model.importMedia() }
                .keyboardShortcut("i", modifiers: .command)
        }
        CommandMenu("Output") {
            Button(model.project.isBlackout ? "Restore Output" : "Blackout") {
                model.project.setBlackout(!model.project.isBlackout)
            }
            .keyboardShortcut("b", modifiers: [.command, .option])
            Button(model.project.isFrozen ? "Unfreeze Output" : "Freeze Output") {
                model.project.isFrozen.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            Divider()
            Button("Open Assigned Projectors") { model.outputs.openAssignedOutputs() }
            Button("Close Projector Outputs") { model.outputs.closeAll() }
            Button("Clear All Sources") { model.project.clearOutput() }
        }
        CommandMenu("Cues") {
            Button("Previous Cue") { model.project.previousCue() }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Next Cue") { model.project.nextCue() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
        }
    }
}
