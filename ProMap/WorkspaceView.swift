import AppKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers

private enum WorkspaceMode: String, CaseIterable, Identifiable {
    case mapping = "Map"
    case scenes = "Scenes & Cues"
    case diagnostics = "Diagnostics"
    case settings = "Settings"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .mapping: "viewfinder"
        case .scenes: "rectangle.stack"
        case .diagnostics: "waveform.path.ecg"
        case .settings: "slider.horizontal.3"
        }
    }
}

private enum ProMapPalette {
    static let background = Color(red: 0.055, green: 0.064, blue: 0.078)
    static let panel = Color(red: 0.082, green: 0.094, blue: 0.114)
    static let raised = Color(red: 0.112, green: 0.128, blue: 0.153)
    static let border = Color.white.opacity(0.085)
    static let text = Color(red: 0.92, green: 0.94, blue: 0.97)
    static let secondary = Color(red: 0.55, green: 0.60, blue: 0.67)
    static let accent = Color(red: 0.29, green: 0.83, blue: 0.78)
    static let amber = Color(red: 1.0, green: 0.73, blue: 0.32)
    static let red = Color(red: 1.0, green: 0.34, blue: 0.36)
}

struct MainWorkspaceView: View {
    @ObservedObject var model: ProMapAppModel
    @State private var workspace: WorkspaceMode = .mapping
    @State private var selectedMaskID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(ProMapPalette.border).frame(height: 1)
            HStack(spacing: 0) {
                SourceLibraryPanel(model: model)
                    .frame(width: 258)
                Rectangle().fill(ProMapPalette.border).frame(width: 1)
                centerPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(ProMapPalette.border).frame(width: 1)
                if workspace == .mapping && !model.project.document.settings.operatorMode {
                    SurfaceInspectorPanel(model: model, selectedMaskID: $selectedMaskID)
                        .frame(width: 336)
                } else if workspace == .scenes {
                    CueInspectorPanel(model: model)
                        .frame(width: 336)
                } else {
                    QuickSettingsPanel(model: model)
                        .frame(width: 336)
                }
            }
            Rectangle().fill(ProMapPalette.border).frame(height: 1)
            footer
        }
        .frame(minWidth: 1180, minHeight: 720)
        .background(ProMapPalette.background)
        .foregroundStyle(ProMapPalette.text)
        .preferredColorScheme(.dark)
        .onAppear { model.start() }
    }

    private var topBar: some View {
        HStack(spacing: 18) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(ProMapPalette.accent.opacity(0.16))
                    Image(systemName: "viewfinder").font(.system(size: 16, weight: .bold)).foregroundStyle(ProMapPalette.accent)
                }
                .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("ProMap").font(.system(size: 15, weight: .semibold))
                    Text(model.project.document.name).font(.system(size: 10, weight: .medium)).foregroundStyle(ProMapPalette.secondary)
                        .lineLimit(1).frame(maxWidth: 180, alignment: .leading)
                }
            }

            HStack(spacing: 4) {
                ForEach(WorkspaceMode.allCases) { mode in
                    Button {
                        workspace = mode
                    } label: {
                        Label(mode.rawValue, systemImage: mode.symbol)
                            .font(.system(size: 11, weight: workspace == mode ? .semibold : .medium))
                            .foregroundStyle(workspace == mode ? ProMapPalette.text : ProMapPalette.secondary)
                            .padding(.horizontal, 11).padding(.vertical, 8)
                            .background(workspace == mode ? ProMapPalette.raised : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 7) {
                Circle().fill(model.project.isBlackout ? ProMapPalette.red : ProMapPalette.accent).frame(width: 7, height: 7)
                Text(model.project.isBlackout ? "BLACK" : "PROGRAM")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(0.7)
                    .foregroundStyle(model.project.isBlackout ? ProMapPalette.red : ProMapPalette.accent)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(ProMapPalette.raised.opacity(0.75), in: Capsule())

            Button {
                model.project.isFrozen.toggle()
            } label: {
                Label(model.project.isFrozen ? "Unfreeze" : "Freeze", systemImage: model.project.isFrozen ? "snowflake" : "pause.fill")
            }
            .buttonStyle(ToolbarButtonStyle(tint: model.project.isFrozen ? ProMapPalette.amber : nil))
            .help("Freeze the current output frame (⌘⌥F)")

            Button {
                model.project.setBlackout(!model.project.isBlackout)
            } label: {
                Label(model.project.isBlackout ? "Restore" : "Blackout", systemImage: model.project.isBlackout ? "light.max" : "moon.fill")
            }
            .buttonStyle(ToolbarButtonStyle(tint: model.project.isBlackout ? ProMapPalette.red : nil))
            .help("Blackout output (⌘⌥B)")

            Button {
                model.outputs.openAssignedOutputs()
            } label: {
                Label(model.outputs.openOutputIDs.isEmpty ? "Open Projector" : "Projecting",
                      systemImage: "display")
            }
            .buttonStyle(ToolbarButtonStyle(tint: model.outputs.openOutputIDs.isEmpty ? nil : ProMapPalette.accent))
            .help(model.outputs.openOutputIDs.isEmpty
                  ? "No projector window is open. Open assigned fullscreen outputs."
                  : "Projector output is active. Bring the fullscreen output forward.")
        }
        .padding(.horizontal, 16).frame(height: 58)
        .background(ProMapPalette.panel)
    }

    @ViewBuilder
    private var centerPanel: some View {
        switch workspace {
        case .mapping:
            MappingWorkspacePanel(model: model, selectedMaskID: $selectedMaskID)
        case .scenes:
            ScenesWorkspacePanel(model: model)
        case .diagnostics:
            DiagnosticsWorkspacePanel(model: model)
        case .settings:
            SettingsWorkspaceView(model: model, embedded: true)
        }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Image(systemName: model.project.isFrozen ? "snowflake" : "checkmark.circle.fill")
                .foregroundStyle(model.project.isFrozen ? ProMapPalette.amber : ProMapPalette.accent)
            Text(model.project.isFrozen ? "OUTPUT FROZEN" : model.project.statusMessage)
                .font(.system(size: 10, weight: .medium)).foregroundStyle(model.project.isFrozen ? ProMapPalette.amber : ProMapPalette.secondary)
                .lineLimit(1)
            Spacer()
            Text("\(model.project.physicalDisplays.count) displays")
            Text("·")
            Text("\(model.project.document.surfaces.count) surfaces")
            Text("·")
            Text(model.ndi.runtimeAvailable ? "NDI ready" : "NDI optional")
                .foregroundStyle(model.ndi.runtimeAvailable ? ProMapPalette.accent : ProMapPalette.secondary)
            if model.http.isRunning {
                Text("· HTTP \(model.project.document.settings.httpPort)")
                    .foregroundStyle(ProMapPalette.accent)
            }
        }
        .font(.system(size: 10, weight: .medium, design: .rounded))
        .padding(.horizontal, 16).frame(height: 30)
        .background(ProMapPalette.panel)
    }
}

private struct ToolbarButtonStyle: ButtonStyle {
    var tint: Color? = nil
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint ?? ProMapPalette.text)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(configuration.isPressed ? ProMapPalette.raised.opacity(0.7) : ProMapPalette.raised,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(ProMapPalette.border, lineWidth: 1))
    }
}

private struct SourceLibraryPanel: View {
    @ObservedObject var model: ProMapAppModel
    @State private var showsNDIAlert = false
    @State private var sourceName = ""
    @State private var sourceURL = ""
    @State private var search = ""
    @State private var draggedMediaID: UUID?

    private var filteredMedia: [MediaAsset] {
        guard !search.isEmpty else { return model.project.document.media }
        return model.project.document.media.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("MEDIA").font(.system(size: 10, weight: .bold)).tracking(1.1).foregroundStyle(ProMapPalette.secondary)
                    Text("Sources").font(.system(size: 18, weight: .semibold))
                }
                Spacer()
                Button(action: model.importMedia) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                        .frame(width: 29, height: 29)
                }
                .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent))
                .help("Import image or video")
            }
            .padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 12)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(ProMapPalette.secondary)
                TextField("Find a source", text: $search).textFieldStyle(.plain).font(.system(size: 11))
            }
            .padding(9).background(ProMapPalette.background, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(ProMapPalette.border, lineWidth: 1))
            .padding(.horizontal, 12).padding(.bottom, 12)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if filteredMedia.isEmpty {
                        emptyLibrary
                    }
                    ForEach(filteredMedia) { asset in
                        if search.isEmpty {
                            MediaSourceRow(model: model, asset: asset)
                                .onDrag {
                                    draggedMediaID = asset.id
                                    return NSItemProvider(object: asset.id.uuidString as NSString)
                                }
                                .onDrop(of: [UTType.text], delegate: MediaAssetReorderDropDelegate(
                                    targetID: asset.id, model: model, draggedID: $draggedMediaID
                                ))
                        } else {
                            MediaSourceRow(model: model, asset: asset)
                        }
                    }
                    if model.project.document.settings.ndiEnabled {
                        HStack {
                            Text("DISCOVERED NDI").font(.system(size: 9, weight: .bold)).tracking(0.8)
                                .foregroundStyle(ProMapPalette.secondary)
                            Spacer()
                            Text("\(model.ndi.sources.count)").font(.system(size: 9, weight: .semibold)).foregroundStyle(ProMapPalette.secondary)
                        }
                        .padding(.horizontal, 13).padding(.top, 16).padding(.bottom, 5)
                        ForEach(model.ndi.sources) { source in
                            HStack(spacing: 7) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(ProMapPalette.accent)
                                        Text(source.name).lineLimit(1).font(.system(size: 10, weight: .medium))
                                    }
                                    Text(source.url.isEmpty ? "Available on network" : source.url)
                                        .lineLimit(1).font(.system(size: 8)).foregroundStyle(ProMapPalette.secondary)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    model.ndi.preview(source, highestBandwidth: model.project.document.settings.ndiBandwidth == "Highest quality")
                                } label: {
                                    Image(systemName: model.ndi.previewSource?.id == source.id ? "stop.circle.fill" : "eye")
                                        .foregroundStyle(model.ndi.previewSource?.id == source.id ? ProMapPalette.amber : ProMapPalette.secondary)
                                        .frame(width: 24, height: 26)
                                }
                                .buttonStyle(.plain)
                                .help(model.ndi.previewSource?.id == source.id ? "Stop NDI preview" : "Preview this NDI source without mapping it")
                                Button {
                                    useNDI(source)
                                } label: {
                                    Image(systemName: "plus.circle")
                                        .foregroundStyle(ProMapPalette.accent)
                                        .frame(width: 24, height: 26)
                                }
                                .buttonStyle(.plain)
                                .help("Assign this NDI source to the selected surface")
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(model.ndi.previewSource?.id == source.id ? ProMapPalette.raised : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
                .padding(.horizontal, 9).padding(.bottom, 12)
            }

            if let previewSource = model.ndi.previewSource {
                NDIPreviewCard(controller: model.ndi, source: previewSource)
                    .padding(.horizontal, 11).padding(.vertical, 8)
            }

            Divider().overlay(ProMapPalette.border)
            VStack(alignment: .leading, spacing: 8) {
                Button { showsNDIAlert = true } label: {
                    Label("Add NDI source manually", systemImage: "dot.radiowaves.left.and.right")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(ProMapPalette.secondary)
                Button { model.project.clearOutput() } label: {
                    Label("Clear all surfaces", systemImage: "xmark.circle")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(ProMapPalette.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(13)
        }
        .background(ProMapPalette.panel)
        .alert("Add NDI source", isPresented: $showsNDIAlert) {
            TextField("NDI source name", text: $sourceName)
            TextField("Manual URL (optional)", text: $sourceURL)
            Button("Add") {
                if let id = model.project.addNDISource(name: sourceName, url: sourceURL) {
                    model.ndi.stopPreview()
                    model.project.selectMedia(id)
                }
                sourceName = ""; sourceURL = ""
            }
            Button("Cancel", role: .cancel) { sourceName = ""; sourceURL = "" }
        } message: {
            Text("Choose a discovered source above, or enter its advertised name or connection URL.")
        }
    }

    private func useNDI(_ source: NDISourceChoice) {
        if let id = model.project.addNDISource(name: source.name, url: source.url) {
            model.ndi.stopPreview()
            model.project.selectMedia(id)
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: 11) {
            Image(systemName: "film.stack").font(.system(size: 27, weight: .light)).foregroundStyle(ProMapPalette.secondary)
            Text("No media yet").font(.system(size: 12, weight: .semibold))
            Text("Import video or stills to map them onto a surface.")
                .font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary).multilineTextAlignment(.center)
            Button("Import media", action: model.importMedia).buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent))
        }
        .frame(maxWidth: .infinity).padding(.vertical, 36).padding(.horizontal, 15)
    }
}

private struct NDIPreviewCard: View {
    @ObservedObject var controller: NDIController
    let source: NDISourceChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("NDI PREVIEW").font(.system(size: 8, weight: .bold)).tracking(0.8)
                    .foregroundStyle(ProMapPalette.secondary)
                Spacer(minLength: 0)
                Text(source.name).font(.system(size: 9, weight: .medium)).lineLimit(1)
                Button { controller.stopPreview() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(ProMapPalette.secondary)
                }
                .buttonStyle(.plain).help("Close NDI preview")
            }
            ZStack {
                Color.black
                if let image = controller.previewImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFit()
                        .padding(2)
                } else {
                    VStack(spacing: 5) {
                        Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 18, weight: .light))
                        Text(controller.previewStatus).font(.system(size: 8, weight: .medium)).lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(ProMapPalette.secondary)
                    .padding(8)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            HStack {
                Text(controller.previewStatus).lineLimit(1)
                Spacer(minLength: 0)
                if controller.previewHasVideoFrame {
                    Text(controller.previewResolution).font(.system(size: 8, design: .monospaced))
                }
            }
            .font(.system(size: 8)).foregroundStyle(ProMapPalette.secondary)
        }
        .padding(8)
        .background(ProMapPalette.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ProMapPalette.border, lineWidth: 1))
    }
}

private struct MediaAssetReorderDropDelegate: DropDelegate {
    let targetID: UUID
    let model: ProMapAppModel
    @Binding var draggedID: UUID?

    func dropEntered(info: DropInfo) {
        guard let draggedID, draggedID != targetID else { return }
        let media = model.project.document.media
        guard let sourceIndex = media.firstIndex(where: { $0.id == draggedID }),
              let targetIndex = media.firstIndex(where: { $0.id == targetID }) else { return }

        let insertionIndex = targetIndex + (info.location.y > 26 ? 1 : 0)
        let destinationIndex = sourceIndex < insertionIndex ? insertionIndex - 1 : insertionIndex
        guard sourceIndex != destinationIndex else { return }
        withAnimation(.easeInOut(duration: 0.12)) {
            model.project.moveMedia(draggedID, toIndex: destinationIndex)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        return true
    }
}

private struct MediaSourceRow: View {
    @ObservedObject var model: ProMapAppModel
    @ObservedObject private var deck: MediaDeck
    let asset: MediaAsset

    init(model: ProMapAppModel, asset: MediaAsset) {
        self.model = model
        self.asset = asset
        _deck = ObservedObject(wrappedValue: model.mediaDeck)
    }

    private var assigned: Bool {
        model.project.document.surfaces.contains(where: { $0.sourceID == asset.id && $0.isVisible })
    }

    var body: some View {
        Button { model.project.selectMedia(asset.id) } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(asset.kind == .ndi ? ProMapPalette.accent.opacity(0.13) : ProMapPalette.raised)
                    Image(systemName: asset.kind == .ndi ? "dot.radiowaves.left.and.right" : asset.kind == .image ? "photo" : "play.rectangle.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(asset.kind == .ndi ? ProMapPalette.accent : ProMapPalette.secondary)
                }
                .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(asset.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        Text(asset.kind.title).font(.system(size: 8, weight: .bold)).tracking(0.5)
                        if assigned { Text("· LIVE").font(.system(size: 8, weight: .bold)).foregroundStyle(ProMapPalette.accent) }
                        if asset.kind == .ndi && assigned {
                            Text(model.ndi.isConnected ? "· CONNECTED" : "· WAITING")
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(model.ndi.isConnected ? ProMapPalette.accent : ProMapPalette.amber)
                        }
                        if asset.kind != .ndi, let status = deck.decoderStatus[asset.id] {
                            Text("· \(status.uppercased())")
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(status.localizedCaseInsensitiveContains("missing") || status.localizedCaseInsensitiveContains("unsupported")
                                                 ? ProMapPalette.red : ProMapPalette.secondary)
                        }
                    }
                    .foregroundStyle(ProMapPalette.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(ProMapPalette.secondary.opacity(0.8))
                    .help("Drag to reorder sources")
                if assigned { Circle().fill(ProMapPalette.accent).frame(width: 5, height: 5) }
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(model.project.selectedMediaID == asset.id ? ProMapPalette.raised : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .contextMenu {
            TriggerReferenceActions(token: asset.triggerToken, http: model.http)
            Divider()
            if asset.kind == .video {
                Button(asset.loops ? "Disable looping" : "Enable looping") {
                    if let index = model.project.document.media.firstIndex(where: { $0.id == asset.id }) {
                        model.project.document.media[index].loops.toggle()
                        model.mediaDeck.synchronize(assets: model.project.document.media)
                    }
                }
            }
            Divider()
            Button("Remove from project", role: .destructive) { model.project.removeMedia(asset.id) }
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

@MainActor
private struct TriggerReferenceActions: View {
    let token: String
    let http: ExternalControlServer

    var body: some View {
        Group {
            Button("Copy trigger token") { copy(token) }
            Button("Copy FreeShow API URL") { copy(http.universalURL()) }
            Button("Copy FreeShow JSON body") { copy(http.triggerPayload(for: token)) }
            Button("Copy Companion GET URL") { copy(http.companionURL(for: token)) }
        }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

private struct MappingWorkspacePanel: View {
    @ObservedObject var model: ProMapAppModel
    @Binding var selectedMaskID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("OUTPUT CANVAS").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(ProMapPalette.secondary)
                    Text(model.project.selectedOutput?.name ?? "Projector").font(.system(size: 14, weight: .semibold))
                }
                Spacer()
                Picker("Output", selection: Binding(get: { model.project.selectedOutputID }, set: { model.project.selectOutput($0) })) {
                    ForEach(model.project.document.outputs) { output in Text(output.name).tag(output.id) }
                }
                .labelsHidden().frame(width: 150).controlSize(.small)
                Button { model.project.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.plain).help("Undo last project change").disabled(!model.project.canUndo)
                Button { model.project.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .buttonStyle(.plain).help("Redo project change").disabled(!model.project.canRedo)
                Menu {
                    ForEach(CalibrationPattern.allCases) { pattern in
                        Button {
                            model.project.calibrationPattern = pattern
                        } label: {
                            if model.project.calibrationPattern == pattern { Label(pattern.rawValue, systemImage: "checkmark") }
                            else { Text(pattern.rawValue) }
                        }
                    }
                } label: {
                    Label(model.project.calibrationPattern == .off ? "Calibrate" : model.project.calibrationPattern.rawValue,
                          systemImage: "scope")
                }
                .menuStyle(.borderlessButton).fixedSize().font(.system(size: 10, weight: .medium))
                Button { model.project.addSurface() } label: {
                    Label("Surface", systemImage: "plus")
                }
                .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent))
                Button {
                    model.project.duplicateOutputForStacking(model.project.selectedOutputID)
                } label: {
                    Label("Stack", systemImage: "rectangle.stack.badge.plus")
                }
                .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent))
                .help("Create a separate, disabled canvas with the same sources and independently editable mapping")
                .disabled(!model.project.canDuplicateSelectedOutputForStacking)
            }
            .padding(.horizontal, 18).padding(.vertical, 13)
            Rectangle().fill(ProMapPalette.border).frame(height: 1)
            MappingPreview(model: model, selectedMaskID: $selectedMaskID)
                .padding(18)
            HStack(spacing: 14) {
                Label("Drag a surface or mask body to move it as a whole", systemImage: "hand.draw")
                Text("·")
                Text("Drag corners to keystone · hover edge midpoint + to insert · right-click point to remove")
                Spacer()
                if model.project.document.settings.mappingLocked {
                    Label("MAPPING LOCKED", systemImage: "lock.fill").foregroundStyle(ProMapPalette.amber)
                }
            }
            .font(.system(size: 9, weight: .medium)).foregroundStyle(ProMapPalette.secondary)
            .padding(.horizontal, 18).padding(.bottom, 12)
        }
        .background(ProMapPalette.background)
    }
}

private struct MappingPreview: View {
    @ObservedObject var model: ProMapAppModel
    @Binding var selectedMaskID: UUID?

    var body: some View {
        GeometryReader { geometry in
            let aspect = CGFloat(model.project.selectedOutput?.width ?? 16) / CGFloat(max(model.project.selectedOutput?.height ?? 9, 1))
            let size = fittedSize(in: geometry.size, aspect: aspect)
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.black)
                if model.project.document.settings.livePreviewEnabled {
                    MetalOutputView(project: model.project, deck: model.mediaDeck, ndi: model.ndi,
                                    outputID: model.project.selectedOutputID,
                                    frameRate: model.project.document.settings.previewFrameRate,
                                    renderScale: model.project.document.settings.previewRenderScale, isPreview: true)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                } else {
                    VStack(spacing: 7) {
                        Image(systemName: "eye.slash").font(.system(size: 20)).foregroundStyle(ProMapPalette.secondary)
                        Text("LIVE PREVIEW DISABLED").font(.system(size: 9, weight: .bold)).tracking(0.7)
                        Text("Projector output is unaffected")
                            .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                    }
                    .frame(width: size.width, height: size.height)
                    .background(Color.black)
                }
                MappingOverlay(model: model, selectedMaskID: $selectedMaskID)
                    .frame(width: size.width, height: size.height)
                    .coordinateSpace(name: "mappingCanvas")
                    .overlay(alignment: .topLeading) {
                        OffCanvasPointEventRouter(model: model, selectedMaskID: $selectedMaskID)
                            .frame(width: size.width, height: size.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                if model.project.isBlackout && model.project.previewSceneID == nil {
                    VStack(spacing: 8) {
                        Image(systemName: "moon.fill").font(.system(size: 22, weight: .light))
                        Text("OUTPUT BLACKOUT").font(.system(size: 9, weight: .bold)).tracking(1)
                    }
                    .foregroundStyle(.white.opacity(0.45)).allowsHitTesting(false)
                }
                if model.project.isFrozen {
                    Text("FROZEN").font(.system(size: 9, weight: .heavy)).tracking(1)
                        .foregroundStyle(ProMapPalette.amber).padding(6)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(10)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(ProMapPalette.border, lineWidth: 1))
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ProMapPalette.panel.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func fittedSize(in size: CGSize, aspect: CGFloat) -> CGSize {
        guard aspect > 0 else { return size }
        let height = min(size.height, size.width / aspect)
        return CGSize(width: height * aspect, height: height)
    }
}

private struct OffCanvasPointEventRouter: NSViewRepresentable {
    @ObservedObject var model: ProMapAppModel
    @Binding var selectedMaskID: UUID?

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, selectedMaskID: $selectedMaskID)
    }

    func makeNSView(context: Context) -> OffCanvasCanvasEventView {
        let view = OffCanvasCanvasEventView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: OffCanvasCanvasEventView, context: Context) {
        context.coordinator.update(model: model, selectedMaskID: $selectedMaskID)
    }

    static func dismantleNSView(_ nsView: OffCanvasCanvasEventView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        private enum DragTarget {
            case corner(surfaceID: UUID, index: Int, offset: CGSize)
            case mask(surfaceID: UUID, maskID: UUID, index: Int, role: MaskRole,
                      corners: [MappingPoint], offset: CGSize)
        }

        private var model: ProMapAppModel
        private var selectedMaskID: Binding<UUID?>
        private weak var view: OffCanvasCanvasEventView?
        private var eventMonitor: Any?
        private var activeDrag: DragTarget?

        init(model: ProMapAppModel, selectedMaskID: Binding<UUID?>) {
            self.model = model
            self.selectedMaskID = selectedMaskID
        }

        func update(model: ProMapAppModel, selectedMaskID: Binding<UUID?>) {
            self.model = model
            self.selectedMaskID = selectedMaskID
        }

        func attach(to view: OffCanvasCanvasEventView) {
            self.view = view
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func detach() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
            activeDrag = nil
            view = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let view, let window = view.window, event.window === window else {
                if event.type == .leftMouseUp { activeDrag = nil }
                return event
            }
            let location = view.convert(event.locationInWindow, from: nil)

            switch event.type {
            case .leftMouseDown:
                activeDrag = nil
                guard canEdit, let surface = model.project.selectedSurface, !surface.isLocked,
                      let target = dragTarget(at: location, in: surface, canvasSize: view.bounds.size) else {
                    return event
                }
                activeDrag = target
                switch target {
                case .corner(let surfaceID, _, _):
                    model.project.selectedSurfaceID = surfaceID
                case .mask(let surfaceID, let maskID, _, _, _, _):
                    model.project.selectedSurfaceID = surfaceID
                    selectedMaskID.wrappedValue = maskID
                }
                update(target, at: location, canvasSize: view.bounds.size)
                return nil
            case .leftMouseDragged:
                guard let activeDrag else { return event }
                update(activeDrag, at: location, canvasSize: view.bounds.size)
                return nil
            case .leftMouseUp:
                guard activeDrag != nil else { return event }
                activeDrag = nil
                return nil
            default:
                return event
            }
        }

        private var canEdit: Bool {
            !model.project.isFrozen
                && !model.project.document.settings.mappingLocked
                && !model.project.document.settings.operatorMode
                && model.project.previewSceneID == nil
        }

        private func dragTarget(at location: CGPoint, in surface: ProjectionSurface,
                                canvasSize: CGSize) -> DragTarget? {
            var closestTarget: DragTarget?
            var closestDistanceSquared = CGFloat(24 * 24)

            for (index, point) in surface.corners.enumerated() {
                let position = CGPoint(x: CGFloat(point.x) * canvasSize.width,
                                      y: CGFloat(point.y) * canvasSize.height)
                guard isOutsideCanvas(position, size: canvasSize) else { continue }
                let distanceSquared = squaredDistance(position, location)
                guard distanceSquared <= closestDistanceSquared else { continue }
                closestDistanceSquared = distanceSquared
                closestTarget = .corner(surfaceID: surface.id, index: index,
                                        offset: CGSize(width: position.x - location.x,
                                                       height: position.y - location.y))
            }

            for mask in surface.masks where mask.isEnabled || mask.id == selectedMaskID.wrappedValue {
                for (index, point) in mask.points.enumerated() {
                    let normalizedPoint = mask.role == .input
                        ? MappingGeometry.mapSourcePoint(point, corners: surface.corners)
                        : CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
                    let position = CGPoint(x: normalizedPoint.x * canvasSize.width,
                                           y: normalizedPoint.y * canvasSize.height)
                    guard isOutsideCanvas(position, size: canvasSize) else { continue }
                    let distanceSquared = squaredDistance(position, location)
                    guard distanceSquared < closestDistanceSquared else { continue }
                    closestDistanceSquared = distanceSquared
                    closestTarget = .mask(surfaceID: surface.id, maskID: mask.id, index: index,
                                          role: mask.role, corners: surface.corners,
                                          offset: CGSize(width: position.x - location.x,
                                                         height: position.y - location.y))
                }
            }
            return closestTarget
        }

        private func isOutsideCanvas(_ point: CGPoint, size: CGSize) -> Bool {
            point.x < 0 || point.x > size.width || point.y < 0 || point.y > size.height
        }

        private func squaredDistance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
            let dx = first.x - second.x
            let dy = first.y - second.y
            return dx * dx + dy * dy
        }

        private func update(_ target: DragTarget, at location: CGPoint, canvasSize: CGSize) {
            switch target {
            case .corner(let surfaceID, let index, let offset):
                model.project.updateCorner(surfaceID: surfaceID, index: index,
                    point: MappingPoint(Double((location.x + offset.width) / max(canvasSize.width, 1)),
                                        Double((location.y + offset.height) / max(canvasSize.height, 1))))
            case .mask(let surfaceID, let maskID, let index, let role, let corners, let offset):
                let outputPoint = MappingPoint(Double((location.x + offset.width) / max(canvasSize.width, 1)),
                                               Double((location.y + offset.height) / max(canvasSize.height, 1)))
                let targetPoint = role == .input
                    ? MappingGeometry.inverseMapOutputPoint(outputPoint, corners: corners)
                    : outputPoint
                model.project.updateMask(surfaceID: surfaceID, maskID: maskID) { mask in
                    guard mask.points.indices.contains(index) else { return }
                    mask.points[index] = targetPoint.clamped()
                }
            }
        }
    }
}

private final class OffCanvasCanvasEventView: NSView {
    override var isFlipped: Bool { true }
}

private struct MappingOverlay: View {
    @ObservedObject var model: ProMapAppModel
    @Binding var selectedMaskID: UUID?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let previewScene = model.project.previewSceneID.flatMap { id in
                model.project.document.scenes.first(where: { $0.id == id })
            }
            let exclusionState = previewScene?.globalExclusions ?? model.project.document.globalExclusions
            let globalExclusions = model.project.globalExclusions(for: model.project.selectedOutputID, from: exclusionState)
            ZStack(alignment: .topLeading) {
                MappingArtwork(surfaces: model.project.surfacesForSelectedOutput,
                               media: model.project.document.media,
                               globalExclusions: globalExclusions,
                               calibrationPattern: model.project.calibrationPattern,
                               selectedSurfaceID: model.project.selectedSurfaceID,
                               selectedMaskID: selectedMaskID)
                if let surface = model.project.selectedSurface {
                    if !model.project.document.settings.operatorMode {
                        SurfaceQuadDragHandle(model: model, surface: surface, canvasSize: size)
                        SurfaceMaskHandles(model: model, surface: surface, canvasSize: size,
                                           selectedMaskID: $selectedMaskID)
                        GlobalExclusionHandles(model: model, masks: globalExclusions,
                                               canvasSize: size, selectedMaskID: $selectedMaskID)
                        SurfaceCornerHandles(model: model, surface: surface, canvasSize: size)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if !model.project.document.settings.mappingLocked { model.project.selectedSurfaceID = model.project.selectedSurfaceID ?? model.project.surfacesForSelectedOutput.first?.id } }
        }
        .allowsHitTesting(!model.project.isFrozen && !model.project.document.settings.mappingLocked
                          && !model.project.document.settings.operatorMode && model.project.previewSceneID == nil)
    }
}

private struct MappingArtwork: View {
    let surfaces: [ProjectionSurface]
    let media: [MediaAsset]
    let globalExclusions: [MappingMask]
    let calibrationPattern: CalibrationPattern
    let selectedSurfaceID: UUID?
    let selectedMaskID: UUID?

    var body: some View {
        Canvas { context, canvasSize in
            for surface in surfaces {
                let path = MappingGeometry.quadPath(surface.corners, size: canvasSize)
                let isSelected = surface.id == selectedSurfaceID
                let color = isSelected ? ProMapPalette.accent : Color.white.opacity(0.42)
                context.fill(path, with: .color(color.opacity(isSelected ? 0.045 : 0.015)))
                context.stroke(path, with: .color(color), lineWidth: isSelected ? 1.5 : 1)
                let sourceName = surface.sourceID.flatMap { id in media.first(where: { $0.id == id })?.name }
                let label = sourceName.map { "\(surface.name) · \($0)" } ?? surface.name
                context.draw(Text(label).font(.system(size: 9, weight: .semibold)).foregroundColor(color),
                             at: MappingGeometry.centroid(surface.corners, size: canvasSize))
                for mask in surface.masks where mask.isEnabled || mask.id == selectedMaskID {
                    let maskPoints = mask.points.map { point -> CGPoint in
                        let projected = mask.role == .input
                            ? MappingGeometry.mapSourcePoint(point, corners: surface.corners)
                            : CGPoint(x: point.x, y: point.y)
                        return CGPoint(x: projected.x * canvasSize.width, y: projected.y * canvasSize.height)
                    }
                    guard let maskPath = MappingGeometry.polygonPath(maskPoints) else { continue }
                    let maskColor = mask.role == .input ? ProMapPalette.accent : Color.purple
                    let selected = mask.id == selectedMaskID
                    context.fill(maskPath, with: .color(maskColor.opacity(selected ? 0.12 : 0.06)))
                    context.stroke(maskPath,
                                   with: .color(selected ? .white : maskColor.opacity(mask.isEnabled ? 0.95 : 0.4)),
                                   lineWidth: selected ? 2 : 1.25)
                }
            }
            for mask in globalExclusions where mask.isEnabled || mask.id == selectedMaskID {
                let points = mask.points.map { CGPoint(x: $0.x * canvasSize.width, y: $0.y * canvasSize.height) }
                guard let path = MappingGeometry.polygonPath(points) else { continue }
                context.fill(path, with: .color(ProMapPalette.red.opacity(0.14)))
                context.stroke(path, with: .color(ProMapPalette.red.opacity(0.85)), lineWidth: 1)
            }
            if calibrationPattern == .grid {
                drawGrid(in: &context, size: canvasSize)
            }
        }
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        for index in 0...10 {
            let fraction = CGFloat(index) / 10
            let x = size.width * fraction
            let y = size.height * fraction
            var vertical = Path()
            vertical.move(to: CGPoint(x: x, y: 0))
            vertical.addLine(to: CGPoint(x: x, y: size.height))
            var horizontal = Path()
            horizontal.move(to: CGPoint(x: 0, y: y))
            horizontal.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(vertical, with: .color(ProMapPalette.accent.opacity(0.2)), lineWidth: 0.5)
            context.stroke(horizontal, with: .color(ProMapPalette.accent.opacity(0.2)), lineWidth: 0.5)
            if index < 10 {
                let label = Text("\(index)").font(.system(size: 7, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
                context.draw(label, at: CGPoint(x: x + 8, y: 8))
            }
        }
    }
}

private struct MappingPolygonShape: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        MappingGeometry.polygonPath(points) ?? Path()
    }
}

private struct MaskEdgeInsertionHitShape: Shape {
    let start: CGPoint
    let end: CGPoint
    let buttonCenter: CGPoint

    func path(in rect: CGRect) -> Path {
        var edge = Path()
        edge.move(to: start)
        edge.addLine(to: end)

        var hitArea = edge.strokedPath(StrokeStyle(lineWidth: 28, lineCap: .round))
        hitArea.addEllipse(in: CGRect(x: buttonCenter.x - 19, y: buttonCenter.y - 19,
                                       width: 38, height: 38))
        return hitArea
    }
}

private struct SurfaceQuadDragHandle: View {
    @ObservedObject var model: ProMapAppModel
    let surface: ProjectionSurface
    let canvasSize: CGSize
    @State private var lastTranslation = CGSize.zero

    private var displayedCorners: [CGPoint] {
        surface.corners.map { CGPoint(x: CGFloat($0.x) * canvasSize.width, y: CGFloat($0.y) * canvasSize.height) }
    }

    var body: some View {
        let shape = MappingPolygonShape(points: displayedCorners)
        shape.fill(Color.clear)
            .contentShape(shape)
            .frame(width: canvasSize.width, height: canvasSize.height)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("mappingCanvas"))
                .onChanged { value in
                    let deltaX = value.translation.width - lastTranslation.width
                    let deltaY = value.translation.height - lastTranslation.height
                    lastTranslation = value.translation
                    model.project.selectedSurfaceID = surface.id
                    model.project.moveSurface(surface.id,
                        dx: Double(deltaX / max(canvasSize.width, 1)),
                        dy: Double(deltaY / max(canvasSize.height, 1)))
                }
                .onEnded { _ in lastTranslation = .zero })
            .onTapGesture { model.project.selectedSurfaceID = surface.id }
            .allowsHitTesting(!surface.isLocked)
    }
}

private struct MaskBodyDragHandle: View {
    @ObservedObject var model: ProMapAppModel
    let mask: MappingMask
    let surface: ProjectionSurface?
    let canvasSize: CGSize
    @Binding var selectedMaskID: UUID?
    @State private var lastTranslation = CGSize.zero

    private var displayedPoints: [CGPoint] {
        mask.points.map { point in
            let outputPoint: MappingPoint
            if mask.role == .input, let surface {
                outputPoint = MappingHomography.sourceToOutput(point, corners: surface.corners)
            } else {
                outputPoint = point
            }
            return CGPoint(x: CGFloat(outputPoint.x) * canvasSize.width,
                           y: CGFloat(outputPoint.y) * canvasSize.height)
        }
    }

    var body: some View {
        let shape = MappingPolygonShape(points: displayedPoints)
        shape.fill(Color.clear)
            .contentShape(shape)
            .frame(width: canvasSize.width, height: canvasSize.height)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("mappingCanvas"))
                .onChanged { value in
                    let previousTranslation = lastTranslation
                    let delta: MappingPoint
                    if mask.role == .input, let surface {
                        let previousCursor = MappingPoint(
                            Double((value.startLocation.x + previousTranslation.width) / max(canvasSize.width, 1)),
                            Double((value.startLocation.y + previousTranslation.height) / max(canvasSize.height, 1)))
                        let currentCursor = MappingPoint(
                            Double(value.location.x / max(canvasSize.width, 1)),
                            Double(value.location.y / max(canvasSize.height, 1)))
                        let previousSource = MappingHomography.outputToSource(previousCursor, corners: surface.corners)
                        let currentSource = MappingHomography.outputToSource(currentCursor, corners: surface.corners)
                        delta = MappingPoint(currentSource.x - previousSource.x, currentSource.y - previousSource.y)
                    } else {
                        delta = MappingPoint(
                            Double((value.translation.width - previousTranslation.width) / max(canvasSize.width, 1)),
                            Double((value.translation.height - previousTranslation.height) / max(canvasSize.height, 1)))
                    }
                    lastTranslation = value.translation
                    selectedMaskID = mask.id
                    if let surface {
                        model.project.moveMask(surfaceID: surface.id, maskID: mask.id, dx: delta.x, dy: delta.y)
                    } else {
                        model.project.moveGlobalExclusion(mask.id, dx: delta.x, dy: delta.y)
                    }
                }
                .onEnded { _ in lastTranslation = .zero })
            .onTapGesture { selectedMaskID = mask.id }
    }
}

private struct MaskEdgeInsertionHandles: View {
    @ObservedObject var model: ProMapAppModel
    let mask: MappingMask
    let surface: ProjectionSurface?
    let canvasSize: CGSize
    @Binding var selectedMaskID: UUID?

    private var displayedPoints: [CGPoint] {
        mask.points.map { point in
            let outputPoint: MappingPoint
            if mask.role == .input, let surface {
                outputPoint = MappingHomography.sourceToOutput(point, corners: surface.corners)
            } else {
                outputPoint = point
            }
            return CGPoint(x: CGFloat(outputPoint.x) * canvasSize.width,
                           y: CGFloat(outputPoint.y) * canvasSize.height)
        }
    }

    private var edgeColor: Color {
        guard surface != nil else { return ProMapPalette.red }
        return mask.role == .input ? ProMapPalette.accent : .purple
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(mask.points.indices, id: \.self) { edgeIndex in
                let nextIndex = (edgeIndex + 1) % mask.points.count
                let start = displayedPoints[edgeIndex]
                let end = displayedPoints[nextIndex]
                let midpoint = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                MaskEdgeInsertionControl(start: start, end: end, midpoint: midpoint,
                                         color: edgeColor, canAdd: mask.points.count < 16) {
                    let outputPoint = MappingPoint(Double(midpoint.x / max(canvasSize.width, 1)),
                                                   Double(midpoint.y / max(canvasSize.height, 1)))
                    let point = mask.role == .input && surface != nil
                        ? MappingHomography.outputToSource(outputPoint, corners: surface?.corners ?? [])
                        : outputPoint
                    let insertionIndex = (edgeIndex + 1) % mask.points.count
                    selectedMaskID = mask.id
                    if let surface {
                        model.project.insertMaskPoint(surfaceID: surface.id, maskID: mask.id,
                                                      before: insertionIndex, point: point)
                    } else {
                        model.project.insertGlobalExclusionPoint(maskID: mask.id,
                                                                 before: insertionIndex, point: point)
                    }
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .allowsHitTesting(mask.points.count >= 3)
    }
}

private struct MaskEdgeInsertionControl: View {
    let start: CGPoint
    let end: CGPoint
    let midpoint: CGPoint
    let color: Color
    let canAdd: Bool
    let onInsert: () -> Void
    @State private var isHovered = false

    private var hitBounds: CGRect {
        let minimumX = min(start.x, end.x) - 20
        let minimumY = min(start.y, end.y) - 20
        let maximumX = max(start.x, end.x) + 20
        let maximumY = max(start.y, end.y) + 20
        return CGRect(x: minimumX, y: minimumY,
                      width: max(maximumX - minimumX, 1), height: max(maximumY - minimumY, 1))
    }

    var body: some View {
        let bounds = hitBounds
        let localStart = CGPoint(x: start.x - bounds.minX, y: start.y - bounds.minY)
        let localEnd = CGPoint(x: end.x - bounds.minX, y: end.y - bounds.minY)
        let localMidpoint = CGPoint(x: midpoint.x - bounds.minX, y: midpoint.y - bounds.minY)
        let hitShape = MaskEdgeInsertionHitShape(start: localStart, end: localEnd,
                                                buttonCenter: localMidpoint)
        Button(action: onInsert) {
            ZStack(alignment: .topLeading) {
                Color.clear
                Circle()
                    .fill(Color.black.opacity(0.95))
                    .overlay(Circle().stroke(color, lineWidth: 1.5))
                    .overlay {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(color)
                    }
                    .frame(width: 30, height: 30)
                    .opacity(isHovered ? 1 : 0)
                    .position(x: localMidpoint.x, y: localMidpoint.y)
                    .allowsHitTesting(false)
            }
            .frame(width: bounds.width, height: bounds.height)
            .contentShape(hitShape)
        }
        .buttonStyle(.plain)
        .help("Add a point at the midpoint of this edge")
        .accessibilityLabel("Add mask point")
        .disabled(!canAdd)
        .onHover { isHovered = $0 }
        .position(x: bounds.midX, y: bounds.midY)
    }
}

private struct SurfaceCornerHandles: View {
    @ObservedObject var model: ProMapAppModel
    let surface: ProjectionSurface
    let canvasSize: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(surface.corners.enumerated()), id: \.offset) { item in
                SurfaceCornerHandle(model: model, surface: surface, index: item.offset,
                                    point: item.element, canvasSize: canvasSize)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .allowsHitTesting(!surface.isLocked)
    }
}

private struct SurfaceCornerHandle: View {
    @ObservedObject var model: ProMapAppModel
    let surface: ProjectionSurface
    let index: Int
    let point: MappingPoint
    let canvasSize: CGSize

    @State private var dragOffset: CGSize?

    private var pointPosition: CGPoint {
        CGPoint(x: CGFloat(point.x) * canvasSize.width,
                y: CGFloat(point.y) * canvasSize.height)
    }

    var body: some View {
        ZStack {
            CornerHandle(number: index + 1, color: ProMapPalette.accent)
            Rectangle().fill(Color.clear)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .frame(width: 44, height: 44)
        .position(pointPosition)
        .gesture(dragGesture)
        .onTapGesture { model.project.selectedSurfaceID = surface.id }
        .help("Drag corner \(index + 1)")
        .accessibilityLabel("Corner \(index + 1)")
        .accessibilityHint("Drag to move this corner")
        .allowsHitTesting(!surface.isLocked)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("mappingCanvas"))
            .onChanged { value in
                let offset: CGSize
                if let dragOffset {
                    offset = dragOffset
                } else {
                    offset = CGSize(width: pointPosition.x - value.location.x,
                                    height: pointPosition.y - value.location.y)
                    dragOffset = offset
                }

                model.project.updateCorner(surfaceID: surface.id, index: index,
                    point: MappingPoint(Double((value.location.x + offset.width) / max(canvasSize.width, 1)),
                                        Double((value.location.y + offset.height) / max(canvasSize.height, 1))))
            }
            .onEnded { _ in dragOffset = nil }
    }
}

private struct SurfaceMaskHandles: View {
    @ObservedObject var model: ProMapAppModel
    let surface: ProjectionSurface
    let canvasSize: CGSize
    @Binding var selectedMaskID: UUID?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(surface.masks.filter { $0.isEnabled || $0.id == selectedMaskID }) { mask in
                MaskBodyDragHandle(model: model, mask: mask, surface: surface,
                                   canvasSize: canvasSize, selectedMaskID: $selectedMaskID)
                MaskEdgeInsertionHandles(model: model, mask: mask, surface: surface,
                                         canvasSize: canvasSize, selectedMaskID: $selectedMaskID)
                ForEach(Array(mask.points.enumerated()), id: \.offset) { item in
                    SurfaceMaskPointHandle(model: model, surface: surface, mask: mask,
                                           index: item.offset, point: item.element,
                                           canvasSize: canvasSize, selectedMaskID: $selectedMaskID)
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .allowsHitTesting(!surface.isLocked)
    }
}

private struct SurfaceMaskPointHandle: View {
    @ObservedObject var model: ProMapAppModel
    let surface: ProjectionSurface
    let mask: MappingMask
    let index: Int
    let point: MappingPoint
    let canvasSize: CGSize
    @Binding var selectedMaskID: UUID?

    @State private var dragOffset: CGSize?

    private var displayPoint: CGPoint {
        mask.role == .input
            ? MappingGeometry.mapSourcePoint(point, corners: surface.corners)
            : CGPoint(x: point.x, y: point.y)
    }

    private var pointPosition: CGPoint {
        CGPoint(x: displayPoint.x * canvasSize.width,
                y: displayPoint.y * canvasSize.height)
    }

    var body: some View {
        ZStack {
            pointMarker
            Rectangle().fill(Color.clear)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .frame(width: 44, height: 44)
        .position(pointPosition)
        .gesture(dragGesture)
        .onTapGesture { selectedMaskID = mask.id }
        .contextMenu {
            Button("Remove point", role: .destructive) {
                model.project.removeMaskPoint(surfaceID: surface.id, maskID: mask.id, index: index)
            }
            .disabled(mask.points.count <= 3)
        }
        .help("Drag to move this mask point")
        .accessibilityLabel("Mask point \(index + 1)")
        .accessibilityHint("Drag to move this mask point")
        .allowsHitTesting(!surface.isLocked)
    }

    private var pointMarker: some View {
        ZStack {
            Circle().fill(Color.white).frame(width: 22, height: 22)
            Circle().fill(Color.black.opacity(0.9)).frame(width: 18, height: 18)
            Circle().stroke(mask.role == .input ? ProMapPalette.accent : Color.purple, lineWidth: 3)
                .frame(width: selectedMaskID == mask.id ? 17 : 15, height: selectedMaskID == mask.id ? 17 : 15)
            Circle().fill(mask.role == .input ? ProMapPalette.accent : Color.purple)
                .frame(width: 7, height: 7)
        }
        .frame(width: 26, height: 26)
        .shadow(color: .black.opacity(0.8), radius: 3, y: 1)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("mappingCanvas"))
            .onChanged { value in
                selectedMaskID = mask.id

                let offset: CGSize
                if let dragOffset {
                    offset = dragOffset
                } else {
                    offset = CGSize(width: pointPosition.x - value.location.x,
                                    height: pointPosition.y - value.location.y)
                    dragOffset = offset
                }

                let outputPoint = MappingPoint(Double((value.location.x + offset.width) / max(canvasSize.width, 1)),
                                               Double((value.location.y + offset.height) / max(canvasSize.height, 1)))
                let target = mask.role == .input
                    ? MappingGeometry.inverseMapOutputPoint(outputPoint, corners: surface.corners)
                    : outputPoint
                model.project.updateMask(surfaceID: surface.id, maskID: mask.id) { targetMask in
                    guard targetMask.points.indices.contains(index) else { return }
                    targetMask.points[index] = target.clamped()
                }
            }
            .onEnded { _ in dragOffset = nil }
    }
}

private struct GlobalExclusionHandles: View {
    @ObservedObject var model: ProMapAppModel
    let masks: [MappingMask]
    let canvasSize: CGSize
    @Binding var selectedMaskID: UUID?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(masks.filter { $0.isEnabled || $0.id == selectedMaskID }) { mask in
                MaskBodyDragHandle(model: model, mask: mask, surface: nil,
                                   canvasSize: canvasSize, selectedMaskID: $selectedMaskID)
                MaskEdgeInsertionHandles(model: model, mask: mask, surface: nil,
                                         canvasSize: canvasSize, selectedMaskID: $selectedMaskID)
                ForEach(Array(mask.points.enumerated()), id: \.offset) { item in
                    GlobalExclusionPointHandle(model: model, mask: mask, index: item.offset,
                                               point: item.element, canvasSize: canvasSize,
                                               selectedMaskID: $selectedMaskID)
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }
}

private struct GlobalExclusionPointHandle: View {
    @ObservedObject var model: ProMapAppModel
    let mask: MappingMask
    let index: Int
    let point: MappingPoint
    let canvasSize: CGSize
    @Binding var selectedMaskID: UUID?

    var body: some View {
        ZStack {
            Circle().fill(Color.white).frame(width: 22, height: 22)
            Circle().fill(Color.black.opacity(0.9)).frame(width: 18, height: 18)
            Circle().stroke(ProMapPalette.red, lineWidth: 3)
                .frame(width: selectedMaskID == mask.id ? 17 : 15, height: selectedMaskID == mask.id ? 17 : 15)
            Circle().fill(ProMapPalette.red).frame(width: 7, height: 7)
        }
        .frame(width: 26, height: 26)
        .shadow(color: .black.opacity(0.8), radius: 3, y: 1)
        .position(x: CGFloat(point.x) * canvasSize.width, y: CGFloat(point.y) * canvasSize.height)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("mappingCanvas"))
            .onChanged { value in
                selectedMaskID = mask.id
                let next = MappingPoint(Double(value.location.x / max(canvasSize.width, 1)),
                                        Double(value.location.y / max(canvasSize.height, 1)))
                model.project.updateGlobalExclusion(mask.id) { target in
                    guard target.points.indices.contains(index) else { return }
                    target.points[index] = next.clamped()
                }
            })
        .onTapGesture { selectedMaskID = mask.id }
        .contextMenu {
            Button("Remove point", role: .destructive) {
                model.project.removeGlobalExclusionPoint(maskID: mask.id, index: index)
            }
            .disabled(mask.points.count <= 3)
        }
    }
}

private enum MappingGeometry {
    static func quadPath(_ points: [MappingPoint], size: CGSize) -> Path {
        guard points.count == 4 else { return Path() }
        var path = Path()
        path.move(to: CGPoint(x: CGFloat(points[0].x) * size.width, y: CGFloat(points[0].y) * size.height))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(x: CGFloat(point.x) * size.width, y: CGFloat(point.y) * size.height))
        }
        path.closeSubpath()
        return path
    }

    static func polygonPath(_ points: [CGPoint]) -> Path? {
        guard points.count >= 3 else { return nil }
        var path = Path()
        path.move(to: points[0])
        for point in points.dropFirst() { path.addLine(to: point) }
        path.closeSubpath()
        return path
    }

    static func centroid(_ points: [MappingPoint], size: CGSize) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        var x = 0.0
        var y = 0.0
        for point in points {
            x += point.x
            y += point.y
        }
        let count = Double(points.count)
        return CGPoint(x: CGFloat(x / count) * size.width, y: CGFloat(y / count) * size.height)
    }

    static func mapSourcePoint(_ point: MappingPoint, corners: [MappingPoint]) -> CGPoint {
        let outputPoint = MappingHomography.sourceToOutput(point, corners: corners)
        return CGPoint(x: CGFloat(outputPoint.x), y: CGFloat(outputPoint.y))
    }

    static func inverseMapOutputPoint(_ output: MappingPoint, corners: [MappingPoint]) -> MappingPoint {
        MappingHomography.outputToSource(output, corners: corners)
    }
}

private struct CornerHandle: View {
    let number: Int
    let color: Color
    var body: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.7)).frame(width: 22, height: 22)
            Circle().stroke(color, lineWidth: 2).frame(width: 17, height: 17)
            Text("\(number)").font(.system(size: 8, weight: .bold, design: .rounded)).foregroundStyle(color)
        }
        .frame(width: 28, height: 28)
        .contentShape(Circle())
    }
}

private struct SurfaceInspectorPanel: View {
    @ObservedObject var model: ProMapAppModel
    @Binding var selectedMaskID: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("INSPECTOR").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(ProMapPalette.secondary)
                        Text("Mapping").font(.system(size: 18, weight: .semibold))
                    }
                    Spacer()
                    if let surface = model.project.selectedSurface {
                        Button {
                            model.project.updateSurface(surface.id) { $0.isLocked.toggle() }
                        } label: {
                            Image(systemName: surface.isLocked ? "lock.fill" : "lock.open")
                                .foregroundStyle(surface.isLocked ? ProMapPalette.amber : ProMapPalette.secondary)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain).help(surface.isLocked ? "Unlock mapping surface" : "Lock mapping surface")
                        .contextMenu {
                            TriggerReferenceActions(token: surface.triggerToken, http: model.http)
                        }
                    }
                }

                if let surface = model.project.selectedSurface {
                    HStack(spacing: 5) {
                        ForEach(model.project.surfacesForSelectedOutput) { item in
                            Button {
                                model.project.selectedSurfaceID = item.id
                            } label: {
                                Text(item.name).font(.system(size: 8, weight: .semibold)).lineLimit(1)
                                    .padding(.horizontal, 7).padding(.vertical, 5)
                                    .foregroundStyle(item.id == surface.id ? ProMapPalette.accent : ProMapPalette.secondary)
                                    .background(item.id == surface.id ? ProMapPalette.accent.opacity(0.12) : ProMapPalette.background,
                                                in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    surfaceCard(surface)
                    geometryCard(surface)
                    maskSection(surface, role: .input)
                    maskSection(surface, role: .output)
                    Button(role: .destructive) { model.project.deleteSurface(surface.id) } label: {
                        Label("Delete surface", systemImage: "trash")
                            .font(.system(size: 10, weight: .medium)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain).foregroundStyle(ProMapPalette.red)
                } else {
                    VStack(spacing: 9) {
                        Image(systemName: "viewfinder").font(.system(size: 24, weight: .light)).foregroundStyle(ProMapPalette.secondary)
                        Text("No surface selected").font(.system(size: 11, weight: .semibold))
                        Text("Add a surface to begin mapping.").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(20)
                }
                globalExclusionsCard
            }
            .padding(14)
        }
        .background(ProMapPalette.panel)
    }

    private func surfaceCard(_ surface: ProjectionSurface) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("SURFACE", trailing: "\(model.project.surfacesForSelectedOutput.count) on output")
            TextField("Surface name", text: surfaceBinding(surface.id, \.name))
                .textFieldStyle(.roundedBorder).font(.system(size: 11, weight: .semibold))
            HStack(spacing: 8) {
                Menu {
                    Button("No source") { model.project.updateSurface(surface.id) { $0.sourceID = nil } }
                    ForEach(model.project.document.media) { asset in
                        Button(asset.name) {
                            model.project.updateSurface(surface.id) { $0.sourceID = asset.id; $0.isVisible = true }
                            if asset.kind == .ndi { model.project.selectedMediaID = asset.id }
                            model.project.setBlackout(false)
                        }
                    }
                } label: {
                    Label(surface.sourceID.flatMap { id in model.project.document.media.first(where: { $0.id == id })?.name } ?? "Assign source",
                          systemImage: "play.rectangle")
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
                .menuStyle(.borderlessButton).font(.system(size: 10, weight: .medium))
                Toggle("Visible", isOn: surfaceBinding(surface.id, \.isVisible))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small).help("Surface visibility")
            }
            HStack(spacing: 8) {
                Menu {
                    Button("No image mask") { model.project.updateSurface(surface.id) { $0.alphaMaskSourceID = nil } }
                    ForEach(model.project.document.media.filter { $0.kind == .image }) { media in
                        Button(media.name) { model.project.updateSurface(surface.id) { $0.alphaMaskSourceID = media.id } }
                    }
                } label: {
                    Label(surface.alphaMaskSourceID.flatMap { id in model.project.document.media.first(where: { $0.id == id })?.name } ?? "Image alpha mask",
                          systemImage: "circle.lefthalf.filled")
                        .font(.system(size: 9, weight: .medium)).lineLimit(1)
                }
                .menuStyle(.borderlessButton).frame(maxWidth: .infinity, alignment: .leading)
                Toggle("Luma", isOn: surfaceBinding(surface.id, \.alphaMaskUsesLuminance))
                    .toggleStyle(.checkbox).font(.system(size: 9)).disabled(surface.alphaMaskSourceID == nil)
            }
            HStack(spacing: 8) {
                Text("Opacity").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary)
                Slider(value: surfaceBinding(surface.id, \.opacity), in: 0...1)
                Text("\(Int(surface.opacity * 100))%").font(.system(size: 9, design: .monospaced)).frame(width: 34, alignment: .trailing)
            }
            Button {
                model.project.toggleSurfaceFlash(surface.id)
            } label: {
                Label(model.project.calibrationFlashingSurfaceID == surface.id ? "Stop identification flash" : "Flash surface to identify",
                      systemImage: model.project.calibrationFlashingSurfaceID == surface.id ? "stop.fill" : "light.beacon.max.fill")
                    .font(.system(size: 9, weight: .medium))
            }
            .buttonStyle(InspectorActionStyle())
            if model.project.document.settings.mappingLocked || surface.isLocked {
                Label("Geometry locked", systemImage: "lock.fill").font(.system(size: 9, weight: .medium)).foregroundStyle(ProMapPalette.amber)
            }
        }
        .padding(11).background(ProMapPalette.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
    }

    private func geometryCard(_ surface: ProjectionSurface) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("FOUR-CORNER KEYSTONE", trailing: "X / Y · 0–1")
            ForEach(Array(surface.corners.enumerated()), id: \.offset) { item in
                HStack(spacing: 7) {
                    Text("P\(item.offset + 1)").font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(ProMapPalette.accent).frame(width: 22, alignment: .leading)
                    TextField("X", value: cornerBinding(surface.id, index: item.offset, axis: 0), format: .number.precision(.fractionLength(3)))
                    TextField("Y", value: cornerBinding(surface.id, index: item.offset, axis: 1), format: .number.precision(.fractionLength(3)))
                    Button { model.project.resetCorner(surfaceID: surface.id, index: item.offset) } label: {
                        Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(ProMapPalette.secondary)
                    }
                    .buttonStyle(.plain).help("Reset corner P\(item.offset + 1)")
                    .disabled(surface.isLocked || model.project.document.settings.mappingLocked)
                }
                .textFieldStyle(.roundedBorder).font(.system(size: 10, design: .monospaced))
                .disabled(surface.isLocked || model.project.document.settings.mappingLocked)
            }
            HStack(spacing: 6) {
                Button("Reset") { model.project.resetCorners(surface.id) }.buttonStyle(InspectorActionStyle())
                Spacer(minLength: 0)
                Button { model.project.moveSurface(surface.id, dx: -0.01, dy: 0) } label: { Image(systemName: "arrow.left") }.help("Move left")
                Button { model.project.moveSurface(surface.id, dx: 0.01, dy: 0) } label: { Image(systemName: "arrow.right") }.help("Move right")
                Button { model.project.moveSurface(surface.id, dx: 0, dy: -0.01) } label: { Image(systemName: "arrow.up") }.help("Move up")
                Button { model.project.moveSurface(surface.id, dx: 0, dy: 0.01) } label: { Image(systemName: "arrow.down") }.help("Move down")
            }
            HStack(spacing: 6) {
                Button("Scale −") { model.project.scaleSurface(surface.id, by: 0.98) }.buttonStyle(InspectorActionStyle())
                Button("Scale +") { model.project.scaleSurface(surface.id, by: 1.02) }.buttonStyle(InspectorActionStyle())
                Button("Rotate −") { model.project.rotateSurface(surface.id, degrees: -2) }.buttonStyle(InspectorActionStyle())
                Button("Rotate +") { model.project.rotateSurface(surface.id, degrees: 2) }.buttonStyle(InspectorActionStyle())
            }
            .disabled(surface.isLocked || model.project.document.settings.mappingLocked)
        }
        .padding(11).background(ProMapPalette.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
    }

    private func maskSection(_ surface: ProjectionSurface, role: MaskRole) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                sectionTitle(role == .input ? "INPUT MASKS" : "OUTPUT MASKS", trailing: "\(surface.masks.filter { $0.role == role }.count)")
                Spacer()
                Button {
                    selectedMaskID = model.project.addMask(to: surface.id, role: role)
                } label: {
                    Image(systemName: "plus.circle.fill").foregroundStyle(role == .input ? ProMapPalette.accent : Color.purple)
                }
                .buttonStyle(.plain).help("Add polygon \(role.title.lowercased())")
            }
            ForEach(surface.masks.filter { $0.role == role }) { mask in
                MaskEditorCard(
                    mask: mask,
                    selected: selectedMaskID == mask.id,
                    name: maskBinding(surfaceID: surface.id, maskID: mask.id, \.name),
                    enabled: maskBinding(surfaceID: surface.id, maskID: mask.id, \.isEnabled),
                    operation: maskBinding(surfaceID: surface.id, maskID: mask.id, \.operation),
                    inverted: maskBinding(surfaceID: surface.id, maskID: mask.id, \.isInverted),
                    feather: maskBinding(surfaceID: surface.id, maskID: mask.id, \.feather),
                    expansion: maskBinding(surfaceID: surface.id, maskID: mask.id, \.expansion),
                    strength: maskBinding(surfaceID: surface.id, maskID: mask.id, \.strength),
                    pointBinding: { index, axis in maskPointBinding(surfaceID: surface.id, maskID: mask.id, index: index, axis: axis) },
                    onSelect: { selectedMaskID = mask.id },
                    onRemovePoint: { index in model.project.removeMaskPoint(surfaceID: surface.id, maskID: mask.id, index: index) },
                    onReset: { model.project.resetMask(surfaceID: surface.id, maskID: mask.id) },
                    onDelete: {
                        if selectedMaskID == mask.id { selectedMaskID = nil }
                        model.project.removeMask(surfaceID: surface.id, maskID: mask.id)
                    },
                    triggerToken: mask.triggerToken,
                    http: model.http
                )
            }
            if surface.masks.filter({ $0.role == role }).isEmpty {
                Text(role == .input ? "Masks before warping · source coordinates" : "Masks after warping · projector coordinates")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11).background(ProMapPalette.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
    }

    private var globalExclusionsCard: some View {
        let exclusions = model.project.globalExclusionsForSelectedOutput
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("OUTPUT EXCLUSIONS", trailing: "\(exclusions.count)")
                Spacer()
                Button { selectedMaskID = model.project.addGlobalExclusion() } label: { Image(systemName: "plus.circle.fill").foregroundStyle(ProMapPalette.red) }
                    .buttonStyle(.plain).help("Add an exclusion to \(model.project.selectedOutput?.name ?? "this output")")
            }
            Text("Projector-space zones for \(model.project.selectedOutput?.name ?? "the selected output") only.")
                .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
            ForEach(exclusions) { mask in
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Toggle("", isOn: globalMaskBinding(mask.id, \.isEnabled)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        TextField("Exclusion name", text: globalMaskBinding(mask.id, \.name)).textFieldStyle(.plain).font(.system(size: 10, weight: .medium))
                        Button { model.project.resetGlobalExclusion(mask.id) } label: {
                            Image(systemName: "arrow.counterclockwise").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                        }.buttonStyle(.plain).help("Reset exclusion polygon")
                        Button {
                            if selectedMaskID == mask.id { selectedMaskID = nil }
                            model.project.removeGlobalExclusion(mask.id)
                        } label: {
                            Image(systemName: "trash").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                        }.buttonStyle(.plain).help("Delete exclusion")
                    }
                    HStack {
                        Text("Feather").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                        Slider(value: globalMaskBinding(mask.id, \.feather), in: 0...0.08)
                        Menu {
                            TriggerReferenceActions(token: mask.triggerToken, http: model.http)
                        } label: {
                            Text("API")
                        }
                        .menuStyle(.borderlessButton)
                    }
                    HStack {
                        Text("Fade").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                        Slider(value: globalMaskBinding(mask.id, \.strength), in: 0...1)
                    }
                    HStack {
                        Text("Expand").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                        Slider(value: globalMaskBinding(mask.id, \.expansion), in: -0.05...0.05)
                        Text(String(format: "%+.3f", mask.expansion)).font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
                    }
                    HStack {
                        Text("\(mask.points.count) points · drag inside to move; hover an edge midpoint + to insert; right-click a point to remove")
                            .font(.system(size: 8)).foregroundStyle(ProMapPalette.secondary)
                    }
                }
                .contextMenu { TriggerReferenceActions(token: mask.triggerToken, http: model.http) }
                .onTapGesture { selectedMaskID = mask.id }
                .padding(8).background(ProMapPalette.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(11).background(ProMapPalette.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
    }

    private func sectionTitle(_ title: String, trailing: String? = nil) -> some View {
        HStack {
            Text(title).font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(ProMapPalette.secondary)
            Spacer()
            if let trailing { Text(trailing).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(ProMapPalette.secondary) }
        }
    }

    private func surfaceBinding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<ProjectionSurface, Value>) -> Binding<Value> {
        let fallback = ProjectionSurface(name: "Surface", outputID: ProjectionOutput.mainID)[keyPath: keyPath]
        return Binding(get: { model.project.document.surfaces.first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback },
                set: { value in model.project.updateSurface(id) { $0[keyPath: keyPath] = value } })
    }

    private func cornerBinding(_ id: UUID, index: Int, axis: Int) -> Binding<Double> {
        Binding(get: {
            guard let point = model.project.document.surfaces.first(where: { $0.id == id })?.corners[safe: index] else { return 0 }
            return axis == 0 ? point.x : point.y
        }, set: { value in
            guard let surface = model.project.document.surfaces.first(where: { $0.id == id }), surface.corners.indices.contains(index) else { return }
            var point = surface.corners[index]
            if axis == 0 { point.x = value } else { point.y = value }
            model.project.updateCorner(surfaceID: id, index: index, point: point)
        })
    }

    private func maskBinding<Value>(surfaceID: UUID, maskID: UUID, _ keyPath: WritableKeyPath<MappingMask, Value>) -> Binding<Value> {
        let fallback = MappingMask.rectangle(name: "Mask", role: .input)[keyPath: keyPath]
        return Binding(get: {
            model.project.document.surfaces.first(where: { $0.id == surfaceID })?.masks.first(where: { $0.id == maskID })?[keyPath: keyPath] ?? fallback
        }, set: { value in model.project.updateMask(surfaceID: surfaceID, maskID: maskID) { $0[keyPath: keyPath] = value } })
    }

    private func maskPointBinding(surfaceID: UUID, maskID: UUID, index: Int, axis: Int) -> Binding<Double> {
        Binding(get: {
            guard let point = model.project.document.surfaces.first(where: { $0.id == surfaceID })?.masks.first(where: { $0.id == maskID })?.points[safe: index] else { return 0 }
            return axis == 0 ? point.x : point.y
        }, set: { value in
            model.project.updateMask(surfaceID: surfaceID, maskID: maskID) { mask in
                guard mask.points.indices.contains(index) else { return }
                if axis == 0 { mask.points[index].x = value } else { mask.points[index].y = value }
            }
        })
    }

    private func globalMaskBinding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<MappingMask, Value>) -> Binding<Value> {
        let fallback = MappingMask.rectangle(name: "Exclusion", role: .output)[keyPath: keyPath]
        return Binding(get: { model.project.document.globalExclusions.first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback },
                set: { value in model.project.updateGlobalExclusion(id) { $0[keyPath: keyPath] = value } })
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
    }
}

private struct MaskEditorCard: View {
    let mask: MappingMask
    let selected: Bool
    @Binding var name: String
    @Binding var enabled: Bool
    @Binding var operation: MaskOperation
    @Binding var inverted: Bool
    @Binding var feather: Double
    @Binding var expansion: Double
    @Binding var strength: Double
    let pointBinding: (Int, Int) -> Binding<Double>
    let onSelect: () -> Void
    let onRemovePoint: (Int) -> Void
    let onReset: () -> Void
    let onDelete: () -> Void
    let triggerToken: String
    let http: ExternalControlServer
    @State private var pointsExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Toggle("", isOn: $enabled).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                TextField("Mask name", text: $name).textFieldStyle(.plain).font(.system(size: 10, weight: .semibold))
                    .onTapGesture(perform: onSelect)
                Button(action: onReset) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                }
                .buttonStyle(.plain).help("Reset mask to a rectangle")
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash").font(.system(size: 9)).foregroundStyle(ProMapPalette.red)
                }
                .buttonStyle(.plain).help("Delete mask")
                Menu {
                    ForEach(MaskOperation.allCases) { operation in
                        Button(operation.title) { self.operation = operation }
                    }
                    Divider()
                    TriggerReferenceActions(token: triggerToken, http: http)
                } label: { Image(systemName: "ellipsis").foregroundStyle(ProMapPalette.secondary).frame(width: 23, height: 23) }
                    .menuStyle(.borderlessButton)
            }
            HStack(spacing: 7) {
                Menu { ForEach(MaskOperation.allCases) { value in Button(value.title) { operation = value } } }
                    label: { Text(operation.title).font(.system(size: 9, weight: .medium)).foregroundStyle(ProMapPalette.accent) }
                    .menuStyle(.borderlessButton)
                Toggle("Invert", isOn: $inverted).toggleStyle(.checkbox).font(.system(size: 9))
                Spacer()
                Menu {
                    TriggerReferenceActions(token: triggerToken, http: http)
                } label: {
                    Text("API")
                }
                .menuStyle(.borderlessButton)
            }
            HStack(spacing: 7) {
                Text("Soft edge").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                Slider(value: $feather, in: 0...0.08)
                Text(String(format: "%.3f", mask.feather)).font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
            }
            HStack(spacing: 7) {
                Text("Expand / contract").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                Slider(value: $expansion, in: -0.05...0.05)
                Text(String(format: "%+.3f", mask.expansion)).font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
            }
            HStack(spacing: 7) {
                Text("Mask opacity").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                Slider(value: $strength, in: 0...1)
                Text("\(Int(mask.strength * 100))%").font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
            }
            DisclosureGroup(isExpanded: $pointsExpanded) {
                VStack(spacing: 4) {
                    ForEach(mask.points.indices, id: \.self) { index in
                        HStack(spacing: 5) {
                            Text("\(index + 1)").font(.system(size: 8, weight: .bold)).foregroundStyle(ProMapPalette.secondary).frame(width: 18)
                            TextField("x", value: pointBinding(index, 0), format: .number.precision(.fractionLength(3)))
                            TextField("y", value: pointBinding(index, 1), format: .number.precision(.fractionLength(3)))
                            Button { onRemovePoint(index) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).help("Remove point P\(index + 1)")
                                .disabled(mask.points.count <= 3)
                        }
                        .textFieldStyle(.roundedBorder).font(.system(size: 9, design: .monospaced))
                    }
                }
                .padding(.top, 6)
            } label: {
                Text("Polygon points · \(mask.points.count)")
            }
            .font(.system(size: 9, weight: .medium)).foregroundStyle(ProMapPalette.secondary)
            Text("Drag a point to reshape; drag inside the mask to move it. Hover an edge midpoint + to insert; right-click a point to remove.")
                .font(.system(size: 8)).foregroundStyle(ProMapPalette.secondary)
        }
        .padding(8)
        .background(selected ? ProMapPalette.accent.opacity(0.08) : ProMapPalette.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(selected ? ProMapPalette.accent.opacity(0.35) : ProMapPalette.border, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 7)).onTapGesture(perform: onSelect)
        .contextMenu { TriggerReferenceActions(token: triggerToken, http: http) }
    }

}

private struct InspectorActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 9, weight: .medium))
            .foregroundStyle(ProMapPalette.secondary)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(configuration.isPressed ? ProMapPalette.raised : ProMapPalette.background, in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct ScenesWorkspacePanel: View {
    @ObservedObject var model: ProMapAppModel
    @State private var sceneName = ""

    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 12)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("PLAYBACK").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(ProMapPalette.secondary)
                    Text("Scenes & cues").font(.system(size: 17, weight: .semibold))
                }
                Spacer()
                Button { model.project.captureScene(name: sceneName.isEmpty ? nil : sceneName); sceneName = "" } label: {
                    Label("Capture current scene", systemImage: "plus")
                }
                .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent))
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            Rectangle().fill(ProMapPalette.border).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        TextField("Scene name (optional)", text: $sceneName).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        Text("Scenes capture sources, visibility, and global exclusion zones—not physical mapping. Capture or update each scene after setting the zone state you want.")
                            .font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.project.document.scenes.isEmpty {
                        emptyScenes
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                            ForEach(model.project.document.scenes) { scene in sceneCard(scene) }
                        }
                    }
                }
                .padding(18)
            }
            HStack(spacing: 10) {
                Button { model.project.previousCue() } label: { Label("Previous", systemImage: "backward.end.fill") }
                    .buttonStyle(ToolbarButtonStyle())
                Button { model.project.nextCue() } label: { Label("Next cue", systemImage: "forward.end.fill") }
                    .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent))
                Spacer()
                Text(model.project.document.cues.isEmpty ? "No cue list" :
                        (model.project.cueIndex < 0 ? "Ready · \(model.project.document.cues.count) cues" :
                            "Cue \(model.project.cueIndex + 1) of \(model.project.document.cues.count)"))
                    .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(ProMapPalette.panel)
        }
        .background(ProMapPalette.background)
    }

    private var emptyScenes: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.stack.badge.plus").font(.system(size: 28, weight: .light)).foregroundStyle(ProMapPalette.secondary)
            Text("No scenes captured").font(.system(size: 13, weight: .semibold))
            Text("Set up your surface assignments, then capture a scene to recall them in a service.")
                .font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
            Button("Capture scene") { model.project.captureScene(name: sceneName.isEmpty ? nil : sceneName); sceneName = "" }
                .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent))
        }
        .frame(maxWidth: .infinity).padding(34)
        .background(ProMapPalette.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private func sceneCard(_ scene: ProjectionScene) -> some View {
        let activeOutputZoneCount = model.project.globalExclusions(
            for: model.project.selectedOutputID,
            from: scene.globalExclusions ?? model.project.document.globalExclusions
        ).filter(\.isEnabled).count
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                ZStack {
                    RoundedRectangle(cornerRadius: 7).fill(ProMapPalette.accent.opacity(0.12))
                    Image(systemName: "rectangle.stack.fill").foregroundStyle(ProMapPalette.accent)
                }
                .frame(width: 32, height: 32)
                Spacer()
                Menu {
                    ForEach(TransitionStyle.allCases) { style in
                        Button(style.rawValue) { updateScene(scene.id) { $0.transition = style } }
                    }
                    Menu("Wipe direction") {
                        ForEach(WipeDirection.allCases) { direction in
                            Button(direction.rawValue) { updateScene(scene.id) { $0.wipeDirection = direction } }
                        }
                    }
                    Divider()
                    TriggerReferenceActions(token: scene.triggerToken, http: model.http)
                    Button("Add to cue list") { model.project.addCue(for: scene) }
                    Button("Update from current state") { model.project.updateSceneFromCurrentState(scene.id) }
                    Divider()
                    Button("Delete scene", role: .destructive) { model.project.document.scenes.removeAll { $0.id == scene.id } }
                } label: { Image(systemName: "ellipsis").foregroundStyle(ProMapPalette.secondary).frame(width: 24, height: 24) }
                    .menuStyle(.borderlessButton)
            }
            Text(scene.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            HStack(spacing: 7) {
                Text(scene.transition.rawValue.uppercased()).font(.system(size: 8, weight: .bold)).tracking(0.4)
                Text("·")
                Text(String(format: "%.1fs", scene.duration))
                Text("·")
                Text("\(scene.surfaceStates.filter(\.isVisible).count) visible surfaces")
                Text("\(activeOutputZoneCount) zones on selected output")
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
            HStack(spacing: 7) {
                Text("Duration").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                Slider(value: Binding(get: { scene.duration }, set: { value in updateScene(scene.id) { $0.duration = value } }), in: 0...5)
                Text(String(format: "%.1fs", scene.duration)).font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
            }
            if scene.transition == .dipToColor {
                ColorPicker("Dip colour", selection: sceneColorBinding(scene.id), supportsOpacity: false)
                    .font(.system(size: 9))
            }
            HStack(spacing: 7) {
                Button { model.project.recallScene(scene.id) } label: { Label("TAKE", systemImage: "play.fill") }
                    .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent)).frame(maxWidth: .infinity)
                Button("Add cue") { model.project.addCue(for: scene) }.buttonStyle(InspectorActionStyle())
            }
        }
        .padding(13).background(ProMapPalette.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ProMapPalette.border, lineWidth: 1))
        .contextMenu {
            TriggerReferenceActions(token: scene.triggerToken, http: model.http)
        }
    }

    private func updateScene(_ id: UUID, _ update: (inout ProjectionScene) -> Void) {
        guard let index = model.project.document.scenes.firstIndex(where: { $0.id == id }) else { return }
        update(&model.project.document.scenes[index])
    }

    private func sceneColorBinding(_ id: UUID) -> Binding<Color> {
        Binding(get: {
            guard let color = model.project.document.scenes.first(where: { $0.id == id })?.dipColor else { return .black }
            return Color(red: color.red, green: color.green, blue: color.blue)
        }, set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.deviceRGB) else { return }
            updateScene(id) { $0.dipColor = CodableColor(red: Double(rgb.redComponent),
                                                        green: Double(rgb.greenComponent),
                                                        blue: Double(rgb.blueComponent), alpha: 1) }
        })
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
    }
}

private struct CueInspectorPanel: View {
    @ObservedObject var model: ProMapAppModel
    @State private var editingCueID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("CUE LIST").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(ProMapPalette.secondary)
                    Text("Service order").font(.system(size: 17, weight: .semibold))
                }
                Spacer()
                Text("\(model.project.document.cues.count)").font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(ProMapPalette.secondary)
            }
            .padding(14)
            Rectangle().fill(ProMapPalette.border).frame(height: 1)
            if model.project.document.cues.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "list.number").font(.system(size: 22, weight: .light)).foregroundStyle(ProMapPalette.secondary)
                    Text("Cue list is empty").font(.system(size: 11, weight: .semibold))
                    Text("Use Add cue on a scene to build the running order.")
                        .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(20)
            } else {
                List {
                    ForEach(Array(model.project.document.cues.enumerated()), id: \.element.id) { item in
                        let index = item.offset
                        let cue = item.element
                        HStack(spacing: 6) {
                            Button {
                                model.project.goToCue(index)
                            } label: {
                                HStack(spacing: 9) {
                                    Text(String(format: "%02d", index + 1)).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(cue.name).font(.system(size: 11, weight: index == model.project.cueIndex ? .semibold : .medium))
                                        Text(cue.description.isEmpty ? "Scene cue" : cue.description).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    if index == model.project.cueIndex { Image(systemName: "play.fill").font(.system(size: 8)).foregroundStyle(ProMapPalette.accent) }
                                }
                                .padding(.vertical, 5)
                            }
                            .buttonStyle(.plain)
                            Button { editingCueID = cue.id } label: {
                                Image(systemName: editingCueID == cue.id ? "pencil.circle.fill" : "pencil.circle")
                                    .font(.system(size: 13)).foregroundStyle(ProMapPalette.secondary)
                            }
                            .buttonStyle(.plain).help("Edit cue settings")
                        }
                        .contextMenu {
                            TriggerReferenceActions(token: cue.triggerToken, http: model.http)
                            Divider()
                            Button("Edit cue") { editingCueID = cue.id }
                            Button("Move up") { moveCue(index, by: -1) }
                            Button("Move down") { moveCue(index, by: 1) }
                            Button("Remove cue", role: .destructive) { model.project.removeCue(cue.id) }
                        }
                    }
                    .onMove(perform: moveCues)
                }
                .listStyle(.plain)
                .frame(maxHeight: .infinity)
                if let cue = model.project.document.cues.first(where: { $0.id == editingCueID }) {
                    CueSettingsCard(model: model, cue: cue, onDone: {
                        if model.project.previewSceneID == cue.sceneID { model.project.previewScene(nil) }
                        editingCueID = nil
                    })
                        .padding(.horizontal, 12).padding(.vertical, 8)
                }
            }
            Rectangle().fill(ProMapPalette.border).frame(height: 1)
            HStack(spacing: 8) {
                Button { model.project.previousCue() } label: { Image(systemName: "backward.end.fill") }
                    .buttonStyle(ToolbarButtonStyle())
                Button { model.project.nextCue() } label: { Label("GO", systemImage: "play.fill") }
                    .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent)).frame(maxWidth: .infinity)
            }
            .padding(12)
        }
        .background(ProMapPalette.panel)
    }

    private func moveCue(_ index: Int, by offset: Int) {
        let target = index + offset
        guard model.project.document.cues.indices.contains(index), model.project.document.cues.indices.contains(target) else { return }
        let activeCueID = model.project.document.cues.indices.contains(model.project.cueIndex)
            ? model.project.document.cues[model.project.cueIndex].id : nil
        model.project.document.cues.swapAt(index, target)
        model.project.cueIndex = activeCueID.flatMap { id in model.project.document.cues.firstIndex(where: { $0.id == id }) } ?? -1
    }

    private func moveCues(from source: IndexSet, to destination: Int) {
        let activeCueID = model.project.document.cues.indices.contains(model.project.cueIndex)
            ? model.project.document.cues[model.project.cueIndex].id : nil
        model.project.document.cues.move(fromOffsets: source, toOffset: destination)
        model.project.cueIndex = activeCueID.flatMap { id in model.project.document.cues.firstIndex(where: { $0.id == id }) } ?? -1
    }
}

private struct CueSettingsCard: View {
    @ObservedObject var model: ProMapAppModel
    let cue: ProjectionCue
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("CUE SETTINGS").font(.system(size: 8, weight: .bold)).tracking(0.6).foregroundStyle(ProMapPalette.secondary)
                Spacer()
                Button {
                    model.project.previewScene(model.project.previewSceneID == cue.sceneID ? nil : cue.sceneID)
                } label: {
                    Label(model.project.previewSceneID == cue.sceneID ? "Stop preview" : "Preview",
                          systemImage: model.project.previewSceneID == cue.sceneID ? "stop.fill" : "eye")
                        .font(.system(size: 8, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(ProMapPalette.accent)
                Button("Done", action: onDone)
                    .font(.system(size: 8, weight: .medium)).buttonStyle(.plain).foregroundStyle(ProMapPalette.accent)
            }
            if model.project.previewSceneID == cue.sceneID {
                if model.project.document.settings.livePreviewEnabled {
                    MetalOutputView(project: model.project, deck: model.mediaDeck, ndi: model.ndi,
                                    outputID: model.project.selectedOutputID,
                                    frameRate: model.project.document.settings.previewFrameRate,
                                    renderScale: model.project.document.settings.previewRenderScale, isPreview: true)
                        .aspectRatio(CGFloat(model.project.selectedOutput?.width ?? 1920) /
                                     CGFloat(max(model.project.selectedOutput?.height ?? 1080, 1)), contentMode: .fit)
                        .frame(maxWidth: .infinity).frame(height: 112)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(ProMapPalette.border, lineWidth: 1))
                } else {
                    Label("Live preview disabled in Performance settings", systemImage: "eye.slash")
                        .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                        .frame(maxWidth: .infinity).frame(height: 112)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            TextField("Cue name", text: cueBinding(\.name)).textFieldStyle(.roundedBorder)
            TextField("Description", text: cueBinding(\.description)).textFieldStyle(.roundedBorder)
            TextField("Operator notes", text: cueBinding(\.notes)).textFieldStyle(.roundedBorder)
            Toggle("Timed advance", isOn: Binding(get: { cue.waitSeconds != nil }, set: { enabled in
                updateCue(cue.id) { $0.waitSeconds = enabled ? ($0.waitSeconds ?? 30) : nil }
            }))
            .font(.system(size: 9))
            if let wait = cue.waitSeconds {
                Stepper("Advance after \(Int(wait)) s", value: Binding(get: { Int(cue.waitSeconds ?? wait) }, set: { seconds in
                    updateCue(cue.id) { $0.waitSeconds = Double(seconds) }
                }), in: 1...3600)
                .font(.system(size: 9))
            }
            Toggle("Custom transition duration", isOn: Binding(get: { cue.transitionDuration != nil }, set: { enabled in
                updateCue(cue.id) { $0.transitionDuration = enabled ? ($0.transitionDuration ?? 0.5) : nil }
            }))
            .font(.system(size: 9))
            if let duration = cue.transitionDuration {
                Stepper("Transition · \(String(format: "%.1f", duration)) s", value: Binding(get: { cue.transitionDuration ?? duration }, set: { value in
                    updateCue(cue.id) { $0.transitionDuration = value }
                }), in: 0...10, step: 0.1)
                .font(.system(size: 9))
            }
            Picker("At end of list", selection: cueBinding(\.endBehavior)) {
                ForEach(CueEndBehavior.allCases) { behavior in Text(behavior.rawValue).tag(behavior) }
            }
            .font(.system(size: 9))
        }
        .padding(9)
        .background(ProMapPalette.raised.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
    }

    private func cueBinding<Value>(_ keyPath: WritableKeyPath<ProjectionCue, Value>) -> Binding<Value> {
        Binding(get: { cue[keyPath: keyPath] }, set: { value in updateCue(cue.id) { $0[keyPath: keyPath] = value } })
    }

    private func updateCue(_ id: UUID, _ update: (inout ProjectionCue) -> Void) {
        guard let index = model.project.document.cues.firstIndex(where: { $0.id == id }) else { return }
        update(&model.project.document.cues[index])
    }
}

private struct DiagnosticsWorkspacePanel: View {
    @ObservedObject var model: ProMapAppModel
    @ObservedObject private var metrics = RenderDiagnostics.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SYSTEM STATUS").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(ProMapPalette.secondary)
                        Text("Diagnostics").font(.system(size: 18, weight: .semibold))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(updatedAtLabel).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                        Button { copyDiagnosticReport() } label: {
                            Label("Copy report & logs", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(InspectorActionStyle())
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    MetricTile(title: "OUTPUT FPS", value: outputMetric(metrics.measuredFPS),
                               detail: outputDetail("Target \(model.project.document.settings.outputFrameRate) fps"), symbol: "speedometer")
                    MetricTile(title: "CPU SUBMISSION", value: model.outputs.openOutputIDs.isEmpty ? "Idle" : metricMilliseconds(metrics.averageSubmissionMilliseconds),
                               detail: outputDetail("Render command preparation"), symbol: "clock")
                    MetricTile(title: "GPU TIME", value: metrics.averageGPUTimingMilliseconds.map { String(format: "%.2f ms", $0) }
                                ?? (model.outputs.openOutputIDs.isEmpty ? "Idle" : "Sampling…"),
                               detail: outputDetail("Metal command buffer timing"), symbol: "gauge.with.dots.needle.67percent")
                    MetricTile(title: "PROCESS CPU", value: metrics.processCPUPercent.map { String(format: "%.1f%%", $0) } ?? "Sampling…",
                               detail: "One CPU core = 100%", symbol: "cpu")
                    MetricTile(title: "PHYS FOOTPRINT", value: metrics.physicalFootprintBytes.map { String(format: "%.0f MB", Double($0) / 1_048_576) } ?? "Sampling…",
                               detail: metrics.residentMemoryBytes.map { "Resident \(String(format: "%.0f MB", Double($0) / 1_048_576))" } ?? "Resident memory sampling…",
                               symbol: "memorychip")
                    MetricTile(title: "LATE SUBMISSIONS", value: model.outputs.openOutputIDs.isEmpty ? "Idle" : "\(metrics.lateSubmissions)",
                               detail: outputDetail("Over target frame interval"), symbol: "exclamationmark.triangle")
                    MetricTile(title: "DROPPED FRAMES", value: "\(metrics.droppedFrames)", detail: "Skipped under GPU backpressure", symbol: "rectangle.slash")
                    MetricTile(title: "ACTIVE GPU", value: metrics.activeGPU, detail: "Metal device", symbol: "cpu")
                }
                VStack(alignment: .leading, spacing: 11) {
                    diagnosticRow("GPU utilization", "Not exposed by the selected Metal counter set")
                    diagnosticRow("VRAM usage", "Not reported by this GPU driver")
                    diagnosticRow("Source-frame memory estimate", String(format: "%.1f MB", estimatedSourceMemoryMB))
                    diagnosticRow("Displays", "\(model.project.physicalDisplays.count) connected · \(model.outputs.openOutputIDs.count) projector window(s) open")
                    diagnosticRow("Output state", model.outputs.status)
                    diagnosticRow("NDI runtime", model.ndi.runtimeAvailable ? "Loaded" : model.ndi.status)
                    diagnosticRow("NDI discovery", "\(model.ndi.sources.count) source(s) · \(model.ndi.localNetworkPermissionStatus.title)")
                    diagnosticRow("NDI receiver", model.ndi.status)
                    diagnosticRow("NDI receiver counters", model.ndi.receiverDiagnostics)
                    diagnosticRow("NDI video format", model.ndi.hasVideoFrame
                        ? "\(model.ndi.resolution) · \(model.ndi.frameRate) · alpha \(model.ndi.hasAlpha ? "yes" : "no")"
                        : "Waiting for the first decoded frame")
                    diagnosticRow("NDI preview", model.ndi.previewStatus)
                    diagnosticRow("NDI preview counters", model.ndi.previewDiagnostics)
                    diagnosticRow("Media library", "\(model.project.document.media.count) source(s) · \(activeMedia.count) visible")
                    diagnosticRow("Program state", "\(model.project.isBlackout ? "BLACKOUT" : "PROGRAM") · \(model.project.isFrozen ? "frozen" : "running")")
                    diagnosticRow("Editor preview renderer", editorPreviewRendererStatus)
                    diagnosticRow("Output routing", outputRoutingSummary)
                    diagnosticRow("Surface mapping", surfaceRoutingSummary)
                    if activeMedia.isEmpty {
                        diagnosticRow("Visible media decoders", "No visible source is assigned to a surface")
                    } else {
                        ForEach(activeMedia) { asset in
                            diagnosticRow(asset.name, asset.kind == .ndi
                                ? (model.ndi.hasVideoFrame ? "NDI · receiving frames" : model.ndi.status)
                                : (model.mediaDeck.decoderStatus[asset.id] ?? "Waiting for decoder status"))
                        }
                    }
                    diagnosticRow("Output windows", model.outputs.status)
                    diagnosticRow("HTTP control", model.http.status)
                    diagnosticRow("HTTP bind", model.project.document.settings.httpEnabled
                        ? "\(model.project.document.settings.httpBindAddress):\(model.project.document.settings.httpPort)"
                        : "Disabled")
                }
                .padding(14).background(ProMapPalette.panel, in: RoundedRectangle(cornerRadius: 10))
                Text("Unavailable hardware counters are shown as unavailable; ProMap does not estimate GPU utilization or VRAM.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
        }
        .background(ProMapPalette.background)
        .onAppear { metrics.startSystemSampling() }
    }

    private func diagnosticRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(ProMapPalette.secondary)
            Spacer(minLength: 10)
            Text(value).font(.system(size: 10, weight: .medium)).multilineTextAlignment(.trailing).lineLimit(3)
        }
    }

    private var updatedAtLabel: String {
        guard let date = metrics.reportUpdatedAt else { return "Collecting live system data…" }
        return "Updated \(DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .medium))"
    }

    private func outputMetric(_ value: Double) -> String {
        guard !model.outputs.openOutputIDs.isEmpty else { return "Idle" }
        return value > 0 ? String(format: "%.1f", value) : "Sampling…"
    }

    private func metricMilliseconds(_ value: Double) -> String {
        value > 0 ? String(format: "%.2f ms", value) : "Sampling…"
    }

    private func outputDetail(_ detail: String) -> String {
        model.outputs.openOutputIDs.isEmpty ? "Open a projector window to collect render metrics" : detail
    }

    private var editorPreviewRendererStatus: String {
        guard let entry = AppEventLog.shared.latestEntry(containing: "Editor preview surface") else {
            return "Waiting for renderer diagnostics"
        }
        return entry.components(separatedBy: "] ").last ?? entry
    }

    private var outputRoutingSummary: String {
        model.project.document.outputs.map { output in
            let displayName: String
            if let displayID = output.displayID {
                displayName = model.project.physicalDisplays.first(where: { $0.id == displayID })?.name ?? "display disconnected"
            } else {
                displayName = "unassigned"
            }
            let state = model.outputs.openOutputIDs.contains(output.id) ? "window open" : "window closed"
            return "\(output.name) → \(displayName) (\(output.isEnabled ? "enabled" : "disabled"), \(state))"
        }.joined(separator: "; ")
    }

    private var surfaceRoutingSummary: String {
        model.project.document.surfaces.map { surface in
            let sourceName = surface.sourceID.flatMap { sourceID in
                model.project.document.media.first(where: { $0.id == sourceID })?.name
            } ?? "no source"
            return "\(surface.name) → \(sourceName) (\(surface.isVisible ? "visible" : "hidden"))"
        }.joined(separator: "; ")
    }

    private func copyDiagnosticReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnosticReport, forType: .string)
    }

    private var diagnosticReport: String {
        let settings = model.project.document.settings
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let generatedAt = ISO8601DateFormatter().string(from: Date())
        let physicalFootprint = metrics.physicalFootprintBytes.map { String(format: "%.0f MB", Double($0) / 1_048_576) } ?? "not sampled"
        let residentMemory = metrics.residentMemoryBytes.map { String(format: "%.0f MB", Double($0) / 1_048_576) } ?? "not sampled"
        let cpu = metrics.processCPUPercent.map { String(format: "%.1f%%", $0) } ?? "not sampled"
        let gpuTime = metrics.averageGPUTimingMilliseconds.map { String(format: "%.2f ms", $0) } ?? "no recent GPU sample"
        let mediaLines = model.project.document.media.map { asset in
            let type = asset.kind == .ndi ? "NDI" : "Media"
            let status = asset.kind == .ndi
                ? (model.ndi.hasVideoFrame ? "Receiving frames" : model.ndi.status)
                : (model.mediaDeck.decoderStatus[asset.id] ?? "No decoder status")
            return "  - \(asset.name) [\(type)]: \(status)"
        }
        return ([
            "ProMap Diagnostic Report",
            "Generated: \(generatedAt)",
            "App: \(version) (\(build))",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "",
            "Rendering",
            "  GPU: \(metrics.activeGPU)",
            "  Output: \(model.outputs.status) · \(model.outputs.openOutputIDs.count) window(s)",
            "  FPS: \(metrics.measuredFPS > 0 ? String(format: "%.1f", metrics.measuredFPS) : "idle") · target \(settings.outputFrameRate)",
            "  CPU submission: \(metricMilliseconds(metrics.averageSubmissionMilliseconds))",
            "  GPU time: \(gpuTime)",
            "  Process CPU: \(cpu) · physical footprint: \(physicalFootprint) · resident: \(residentMemory)",
            "  Late submissions: \(metrics.lateSubmissions) · dropped frames: \(metrics.droppedFrames)",
            "  Frame-buffer estimate: \(String(format: "%.1f MB", estimatedSourceMemoryMB))",
            "  Program state: \(model.project.isBlackout ? "BLACKOUT" : "PROGRAM") · \(model.project.isFrozen ? "frozen" : "running")",
            "  Output routing: \(outputRoutingSummary)",
            "  Surface mapping: \(surfaceRoutingSummary)",
            "  Editor preview renderer: \(editorPreviewRendererStatus)",
            "",
            "NDI",
            "  Runtime: \(model.ndi.runtimeAvailable ? "loaded" : "unavailable")",
            "  Status: \(model.ndi.status)",
            "  Local Network: \(model.ndi.localNetworkPermissionStatus.title) — \(model.ndi.localNetworkPermissionStatus.detail)",
            "  Discovered sources: \(model.ndi.sources.count)",
            "  Receiver: \(model.ndi.receiverDiagnostics)",
            "  Video: \(model.ndi.hasVideoFrame ? "\(model.ndi.resolution) · \(model.ndi.frameRate)" : "no frame received")",
            "  Preview: \(model.ndi.previewStatus) · \(model.ndi.previewDiagnostics)",
            "",
            "Media",
            "  Library: \(model.project.document.media.count) asset(s) · \(activeMedia.count) visible",
            mediaLines.isEmpty ? "  No media assets" : mediaLines.joined(separator: "\n"),
            "",
            "Displays",
            "  Physical displays: \(model.project.physicalDisplays.count)",
            "  Configured outputs: \(model.project.document.outputs.count)",
            "",
            "Recent application events (latest 120)",
            AppEventLog.shared.recentEntries(limit: 120).isEmpty
                ? "  No diagnostic events recorded"
                : AppEventLog.shared.recentEntries(limit: 120).map { "  \($0)" }.joined(separator: "\n"),
            "Full log file: \(AppEventLog.shared.logFilePath ?? "unavailable")",
            "",
            "HTTP external control",
            "  Enabled: \(settings.httpEnabled)",
            "  Bind: \(settings.httpBindAddress):\(settings.httpPort)",
            "  Status: \(model.http.status)"
        ]).joined(separator: "\n")
    }

    private var activeMedia: [MediaAsset] {
        let activeIDs = Set(model.project.document.surfaces.filter(\.isVisible).compactMap(\.sourceID))
        return model.project.document.media.filter { activeIDs.contains($0.id) }
    }

    private var estimatedSourceMemoryMB: Double {
        Double(model.mediaDeck.estimatedFrameBufferBytes + model.ndi.estimatedFrameBufferBytes) / 1_048_576
    }
}

private struct MetricTile: View {
    let title: String
    let value: String
    let detail: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 8, weight: .bold)).tracking(0.8).foregroundStyle(ProMapPalette.secondary)
                Spacer()
                Image(systemName: symbol).foregroundStyle(ProMapPalette.accent).font(.system(size: 12))
            }
            Text(value).font(.system(size: 18, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.75)
            Text(detail).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).lineLimit(1)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(ProMapPalette.panel, in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct QuickSettingsPanel: View {
    @ObservedObject var model: ProMapAppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("QUICK CONTROLS").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(ProMapPalette.secondary)
                Text("Operator").font(.system(size: 18, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("OUTPUT SAFETY").font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(ProMapPalette.secondary)
                Toggle("Blackout on launch", isOn: setting(\.blackoutOnLaunch))
                Toggle("Lock all mapping", isOn: setting(\.mappingLocked))
                Toggle("Hide advanced controls", isOn: setting(\.operatorMode))
                Toggle("Reopen output on display reconnect", isOn: setting(\.autoReconnectDisplays))
            }
            .font(.system(size: 10)).padding(12).background(ProMapPalette.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 8) {
                Text("ACTIVE OUTPUTS").font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(ProMapPalette.secondary)
                ForEach(model.project.document.outputs) { output in
                    HStack {
                        Image(systemName: output.displayID == nil ? "rectangle" : "display")
                            .foregroundStyle(output.displayID == nil ? ProMapPalette.secondary : ProMapPalette.accent)
                        Text(output.name).font(.system(size: 10, weight: .medium))
                        Spacer()
                        Text(model.outputs.openOutputIDs.contains(output.id) ? "OPEN" : "CLOSED")
                            .font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
                    }
                }
                Button("Open projector windows") { model.outputs.openAssignedOutputs() }
                    .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent))
            }
            .padding(12).background(ProMapPalette.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
            Spacer()
            Text("Change display assignments, NDI, HTTP control and rendering preferences in the Settings sections.")
                .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ProMapPalette.panel)
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<ProMapSettings, Value>) -> Binding<Value> {
        Binding(get: { model.project.document.settings[keyPath: keyPath] },
                set: { value in model.project.updateSettings { $0[keyPath: keyPath] = value } })
    }
}

private enum SettingsCategory: String, CaseIterable, Identifiable {
    case general = "General"
    case permissions = "Permissions"
    case rendering = "Rendering"
    case outputs = "Outputs"
    case ndi = "NDI"
    case external = "External Control"
    case appearance = "Appearance"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .permissions: "checkmark.shield"
        case .rendering: "sparkles.tv"
        case .outputs: "display.2"
        case .ndi: "dot.radiowaves.left.and.right"
        case .external: "network"
        case .appearance: "circle.lefthalf.filled"
        }
    }
}

private struct NetworkAddress: Identifiable, Hashable {
    var name: String
    var address: String
    var id: String { "\(name)-\(address)" }
}

struct SettingsWorkspaceView: View {
    @ObservedObject var model: ProMapAppModel
    var embedded = false
    @State private var category: SettingsCategory = .general
    @State private var showCustomOutput = false
    @State private var customOutputName = "Virtual Output"
    @State private var customWidth = 1920
    @State private var customHeight = 1080

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PREFERENCES").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(ProMapPalette.secondary)
                    Text("Settings").font(.system(size: 17, weight: .semibold))
                }
                Spacer()
                Picker("Category", selection: $category) {
                    ForEach(SettingsCategory.allCases) { item in Text(item.rawValue).tag(item) }
                }
                .pickerStyle(.segmented).frame(maxWidth: 650)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            Rectangle().fill(ProMapPalette.border).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch category {
                    case .general: generalSettings
                    case .permissions: permissionsSettings
                    case .rendering: renderingSettings
                    case .outputs: outputSettings
                    case .ndi: ndiSettings
                    case .external: externalSettings
                    case .appearance: appearanceSettings
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .background(ProMapPalette.background)
        .alert("Add virtual output", isPresented: $showCustomOutput) {
            TextField("Output name", text: $customOutputName)
            TextField("Width", value: $customWidth, format: .number)
            TextField("Height", value: $customHeight, format: .number)
            Button("Add") { model.project.addOutput(name: customOutputName, width: customWidth, height: customHeight) }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Creates an independent logical canvas. Assign a physical display when one is available.")
        }
    }

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard("PROJECT & RECOVERY", symbol: "doc.text") {
                settingRow("Project name") {
                    TextField("Name", text: Binding(get: { model.project.document.name }, set: { model.project.document.name = $0 }))
                        .textFieldStyle(.roundedBorder).frame(width: 240)
                }
                settingRow("Autosave interval") {
                    Stepper(autosaveIntervalLabel,
                            value: setting(\.autosaveSeconds), in: 600...7_200, step: 300).frame(width: 190)
                }
                settingRow("Recovery snapshot") {
                    Text(model.project.recoveryAvailable ? "Available · restored at launch" : "Active · saved locally")
                        .font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary)
                }
                HStack(spacing: 8) {
                    Button("New project") { model.project.newProject() }.buttonStyle(InspectorActionStyle())
                    Button("Open…") { model.project.openProject() }.buttonStyle(InspectorActionStyle())
                    Button("Save as…") { model.project.saveProject() }.buttonStyle(InspectorActionStyle())
                }
            }
            settingsCard("OUTPUT SAFETY", symbol: "shield") {
                settingToggle("Start in blackout", keyPath: \.blackoutOnLaunch,
                              detail: "Projector output always starts black until restored by the operator.")
                settingRow("Blackout fade time") {
                    Stepper("\(String(format: "%.1f", model.project.document.settings.blackoutFadeDuration)) s",
                            value: setting(\.blackoutFadeDuration), in: 0...10, step: 0.1)
                        .frame(width: 150)
                }
                Text("Used when blackout is toggled and at the end of a cue list. Set to 0 for an instant cut.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                settingToggle("Restore output when projector reconnects", keyPath: \.autoReconnectDisplays,
                              detail: "Reconnect only to the previously assigned display; never reroute to another screen.")
                settingToggle("Lock mapping during live operation", keyPath: \.mappingLocked,
                              detail: "Prevents corner, move, scale and rotation edits.")
                settingToggle("Operator mode", keyPath: \.operatorMode,
                              detail: "Keeps the live interface focused on sources, scenes and blackout controls.")
            }
            settingsCard("SCENE TRANSITIONS", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                settingRow("Default duration") {
                    Stepper("\(String(format: "%.1f", model.project.document.settings.defaultTransitionDuration)) s",
                            value: setting(\.defaultTransitionDuration), in: 0...10, step: 0.1)
                        .frame(width: 150)
                }
                Text("New scenes use this duration; each scene and cue can override it.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
            }
        }
    }

    private var permissionsSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard("LOCAL NETWORK ACCESS · NDI", symbol: "dot.radiowaves.left.and.right") {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: localNetworkPermissionSymbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(localNetworkPermissionColor)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.ndi.localNetworkPermissionStatus.title)
                            .font(.system(size: 10, weight: .semibold))
                        Text(model.ndi.localNetworkPermissionStatus.detail)
                            .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    Button {
                        model.ndi.requestLocalNetworkPermission()
                    } label: {
                        Label(model.ndi.localNetworkPermissionStatus.isDenied ? "Check again" : "Request / check access",
                              systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(InspectorActionStyle())
                    Button {
                        openPrivacySecuritySettings()
                    } label: {
                        Label("Open Privacy & Security", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(InspectorActionStyle())
                }
                Text("ProMap browses for the declared _ndi._tcp Bonjour service to start macOS's Local Network flow and verify that NDI discovery is permitted. On macOS 15 or later, the first browse can show a system prompt; earlier releases do not have this per-app privacy switch.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("If access was denied, enable ProMap under System Settings → Privacy & Security → Local Network, then run the check again. The browser reports permission for Bonjour discovery; it does not guarantee an NDI sender is currently online.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            settingsCard("FILES, DISPLAYS & HTTP CONTROL", symbol: "checkmark.shield") {
                permissionExplanation("Media files", "Importing through the file chooser grants access to the files you select; Full Disk Access is not required.")
                permissionExplanation("Projector outputs", "ProMap opens its own display windows. Screen Recording permission is not required.")
                permissionExplanation("HTTP external control", "Incoming TCP control does not use the Local Network privacy grant. If another device cannot connect, check the HTTP listener status, bind address, port and macOS Firewall.")
                permissionExplanation("Other privacy access", "This build does not require Camera, Microphone or Accessibility permission.")
            }
        }
    }

    private var renderingSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard("PERFORMANCE PROFILE", symbol: "speedometer") {
                settingToggle("Low latency render queue", keyPath: \.lowLatencyRenderingEnabled,
                              detail: "Limits Metal to one frame in flight. If the GPU falls behind, stale frames are dropped instead of queued.")
                settingToggle("Live editor preview", keyPath: \.livePreviewEnabled,
                              detail: "Off by default to keep the output responsive. Enable the separate editor/scene preview when you need it; projector outputs are unaffected.")
                settingRow("Output frame rate") {
                    Picker("FPS", selection: setting(\.outputFrameRate)) {
                        Text("15 fps").tag(15)
                        Text("24 fps").tag(24)
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 260)
                }
                settingRow("Output render scale") {
                    Picker("Output render scale", selection: setting(\.outputRenderScale)) {
                        Text("50% · fastest").tag(0.5)
                        Text("75% · balanced").tag(0.75)
                        Text("100% · native").tag(1.0)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 320)
                }
                settingRow("Preview frame rate") {
                    Picker("Preview FPS", selection: setting(\.previewFrameRate)) {
                        Text("6").tag(6)
                        Text("10").tag(10)
                        Text("12").tag(12)
                        Text("15").tag(15)
                        Text("20").tag(20)
                        Text("30").tag(30)
                    }
                    .labelsHidden().frame(width: 260)
                }
                settingRow("Preview render scale") {
                    Picker("Preview render scale", selection: setting(\.previewRenderScale)) {
                        Text("25%").tag(0.25)
                        Text("50%").tag(0.5)
                        Text("75%").tag(0.75)
                        Text("100%").tag(1.0)
                    }
                    .labelsHidden().frame(width: 260)
                }
                settingRow("Output resolution") {
                    Text("Per canvas; scale lowers internal render resolution")
                        .font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary).multilineTextAlignment(.trailing)
                }
                Text("For lowest load, disable live preview, use the low latency queue, set preview to 6 fps, and lower output scale only if needed. Output frame rate remains independent of preview.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
                settingRow("Metal GPU") {
                    Text(RenderDiagnostics.shared.activeGPU).font(.system(size: 10, weight: .medium)).lineLimit(1)
                }
            }
            settingsCard("MEDIA", symbol: "film") {
                settingRow("Decoding") { Text("AVFoundation hardware-accelerated decoding when available").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary) }
                settingRow("Playback") { Text("Local videos loop by default and remain muted; there is no audio routing").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary) }
                settingRow("Rendering") { Text("Metal projective warping · black outside surfaces · scaled render targets").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary) }
            }
            settingsCard("CALIBRATION", symbol: "scope") {
                settingRow("Outline brightness") {
                    Slider(value: setting(\.calibrationOutlineBrightness), in: 0...1)
                        .frame(width: 190)
                    Text("\(Int(model.project.document.settings.calibrationOutlineBrightness * 100))%")
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
                }
                settingRow("Outline thickness") {
                    Slider(value: setting(\.calibrationOutlineThickness), in: 0.001...0.05)
                        .frame(width: 190)
                    Text(String(format: "%.3f", model.project.document.settings.calibrationOutlineThickness))
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
                }
                Text("Use the mapping toolbar for test patterns. Flash a surface from its inspector; projector ID patterns show the assigned output name and identifier.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var outputSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard("CONNECTED DISPLAYS", symbol: "display.2") {
                if model.project.physicalDisplays.isEmpty {
                    Text("No external display detected. Connect a projector using the MacBook Pro's HDMI/Thunderbolt adapter.")
                        .font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(model.project.physicalDisplays) { display in
                        HStack(spacing: 9) {
                            Image(systemName: "display").foregroundStyle(ProMapPalette.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(display.name).font(.system(size: 10, weight: .semibold))
                                Text("\(display.width) × \(display.height) · \(display.refreshRate > 0 ? String(format: "%.0f Hz", display.refreshRate) : "refresh rate unknown")")
                                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                            }
                            Spacer()
                            Text(String(display.id.prefix(8))).font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
                        }
                    }
                }
            }
            settingsCard("VIRTUAL OUTPUT CANVASES", symbol: "rectangle.on.rectangle") {
                ForEach(model.project.document.outputs) { output in outputAssignmentRow(output) }
                HStack {
                    Button { showCustomOutput = true } label: { Label("Add virtual output", systemImage: "plus") }
                        .buttonStyle(ToolbarButtonStyle(tint: ProMapPalette.accent))
                    Spacer()
                    Button("Open assigned outputs") { model.outputs.openAssignedOutputs() }.buttonStyle(InspectorActionStyle())
                    Button("Close all") { model.outputs.closeAll() }.buttonStyle(InspectorActionStyle())
                }
                Text("Use Stack on the mapping canvas to copy its sources and surfaces into an independent canvas. Stack outputs start disabled and unassigned; enable one, assign another display, then open assigned outputs. Turning one off closes its projector renderer. Video and NDI decoding are shared with the original output.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(model.outputs.status).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
            }
            settingsCard("RECONNECTION", symbol: "arrow.trianglehead.2.clockwise") {
                settingToggle("Reopen only the original display", keyPath: \.autoReconnectDisplays,
                              detail: "A missing projector is never automatically replaced by a different display.")
                Text("Fullscreen output windows are borderless, black before first render, and independent of the control window.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func outputAssignmentRow(_ output: ProjectionOutput) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                TextField("Output name", text: outputBinding(output.id, \.name)).textFieldStyle(.roundedBorder).font(.system(size: 10, weight: .semibold))
                Toggle("Enabled", isOn: outputBinding(output.id, \.isEnabled)).labelsHidden().toggleStyle(.switch).controlSize(.small)
                Button { model.project.removeOutput(output.id) } label: { Image(systemName: "trash").foregroundStyle(ProMapPalette.secondary) }
                    .buttonStyle(.plain).disabled(model.project.document.outputs.count <= 1)
            }
            HStack {
                Picker("Physical display", selection: outputBinding(output.id, \.displayID)) {
                    Text("Unassigned / preview only").tag(String?.none)
                    ForEach(model.project.physicalDisplays) { display in
                        Text("\(display.name) · \(display.width)×\(display.height) · \(display.refreshRate > 0 ? String(format: "%.0f Hz", display.refreshRate) : "—")")
                            .tag(Optional(display.id))
                    }
                }
                .font(.system(size: 10)).frame(maxWidth: .infinity)
                HStack(spacing: 3) {
                    TextField("W", value: outputBinding(output.id, \.width), format: .number).frame(width: 48)
                    Text("×").foregroundStyle(ProMapPalette.secondary)
                    TextField("H", value: outputBinding(output.id, \.height), format: .number).frame(width: 48)
                }
                .textFieldStyle(.roundedBorder).font(.system(size: 9, design: .monospaced))
            }
            HStack(spacing: 7) {
                Text("Brightness").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                Slider(value: outputBinding(output.id, \.brightness), in: 0...1)
                Text("\(Int(output.brightness * 100))%").font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
            }
            HStack(spacing: 7) {
                Text("Opacity").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                Slider(value: outputBinding(output.id, \.opacity), in: 0...1)
                Text("\(Int(output.opacity * 100))%").font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
            }
            DisclosureGroup("Canvas background & colour correction") {
                VStack(alignment: .leading, spacing: 7) {
                    ColorPicker("Canvas background", selection: outputBackgroundBinding(output.id), supportsOpacity: false)
                        .font(.system(size: 9))
                    outputSlider("Contrast", value: outputBinding(output.id, \.contrast), range: 0.5...1.5,
                                 label: String(format: "%.2f", output.contrast))
                    outputSlider("Saturation", value: outputBinding(output.id, \.saturation), range: 0...2,
                                 label: String(format: "%.2f", output.saturation))
                    outputSlider("Gamma", value: outputBinding(output.id, \.gamma), range: 0.5...2,
                                 label: String(format: "%.2f", output.gamma))
                    outputSlider("Temperature", value: outputBinding(output.id, \.temperature), range: -1...1,
                                 label: String(format: "%+.2f", output.temperature))
                }
                .padding(.top, 5)
            }
            .font(.system(size: 9, weight: .medium)).foregroundStyle(ProMapPalette.secondary)
            if let assigned = output.displayID, !model.project.physicalDisplays.contains(where: { $0.id == assigned }) {
                Label("Assigned display disconnected · assignment preserved", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.amber)
            }
            ForEach(model.project.document.surfaces.filter { $0.outputID == output.id }) { surface in
                HStack(spacing: 6) {
                    Image(systemName: "viewfinder").font(.system(size: 9)).foregroundStyle(ProMapPalette.accent)
                    Text(surface.name).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                }
            }
        }
        .padding(10).background(ProMapPalette.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
    }

    private func outputSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, label: String) -> some View {
        HStack(spacing: 7) {
            Text(title).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).frame(width: 72, alignment: .leading)
            Slider(value: value, in: range)
            Text(label).font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary).frame(width: 36, alignment: .trailing)
        }
    }

    private var ndiSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard("OPTIONAL NDI INPUT", symbol: "dot.radiowaves.left.and.right") {
                settingToggle("Enable NDI subsystem", keyPath: \.ndiEnabled,
                              detail: "ProMap continues to run normally when the official NDI runtime is absent.")
                HStack {
                    Circle().fill(model.ndi.runtimeAvailable ? ProMapPalette.accent : ProMapPalette.secondary).frame(width: 7, height: 7)
                    Text(model.ndi.status).font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary).lineLimit(2)
                    Spacer()
                    Text("\(model.ndi.sources.count) found").font(.system(size: 9, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
                }
                Text("Live receiver · \(model.ndi.receiverDiagnostics)")
                    .font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.ndi.previewSource != nil {
                    Text("Preview receiver · \(model.ndi.previewDiagnostics)")
                        .font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button {
                        model.ndi.requestLocalNetworkPermissionAndReconnect()
                    } label: {
                        Label("Request permission & retry", systemImage: "network")
                    }
                    .buttonStyle(InspectorActionStyle())
                    Button {
                        openPrivacySecuritySettings()
                    } label: {
                        Label("Open Local Network settings", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(InspectorActionStyle())
                }
                Text("Local Network · \(model.ndi.localNetworkPermissionStatus.title)")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(model.ndi.localNetworkPermissionStatus.isDenied ? ProMapPalette.amber : ProMapPalette.secondary)
                Text(model.ndi.localNetworkPermissionStatus.detail)
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.ndi.status.localizedCaseInsensitiveContains("waiting for video") {
                    Text("The source is connected but has not sent a video frame. In FreeShow, enable NDI on the intended output and make that output active (Present).")
                        .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
                }
                settingRow("Bandwidth") {
                    Picker("Bandwidth", selection: setting(\.ndiBandwidth)) {
                        Text("Highest quality").tag("Highest quality")
                        Text("Lowest bandwidth").tag("Lowest bandwidth")
                    }.labelsHidden().frame(width: 190)
                }
                settingRow("Unavailable source") {
                    Picker("Fallback", selection: setting(\.ndiFallback)) {
                        ForEach(NDIFallback.allCases) { fallback in Text(fallback.rawValue).tag(fallback) }
                    }.labelsHidden().frame(width: 180)
                }
                settingRow("Fallback media") {
                    Picker("Fallback media", selection: setting(\.ndiFallbackMediaID)) {
                        Text("Choose media…").tag(UUID?.none)
                        ForEach(model.project.document.media.filter { $0.kind != .ndi }) { media in Text(media.name).tag(Optional(media.id)) }
                    }.labelsHidden().frame(width: 190)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Additional NDI host IPs").font(.system(size: 10, weight: .medium))
                    TextField("192.168.1.25, 10.0.0.20", text: setting(\.ndiExtraIPs)).textFieldStyle(.roundedBorder)
                    Text("The official NDI finder accepts extra host IPs. macOS selects the route/interface for each source; manual NDI URLs are available from Add Source.")
                        .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    TextField("Manual source name", text: $sourceName).textFieldStyle(.roundedBorder)
                    TextField("NDI URL (optional)", text: $sourceURL).textFieldStyle(.roundedBorder)
                    Button("Add") {
                        if let id = model.project.addNDISource(name: sourceName, url: sourceURL) {
                            model.ndi.stopPreview()
                            model.project.selectMedia(id)
                        }
                        sourceName = ""; sourceURL = ""
                    }.buttonStyle(InspectorActionStyle())
                }
                .font(.system(size: 9))
                if !model.ndi.sources.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("DISCOVERED SOURCES").font(.system(size: 8, weight: .bold)).tracking(0.6).foregroundStyle(ProMapPalette.secondary)
                        ForEach(model.ndi.sources) { source in
                            HStack {
                                Text(source.name).font(.system(size: 9, weight: .medium))
                                Spacer()
                                Text(source.url).font(.system(size: 8, design: .monospaced)).foregroundStyle(ProMapPalette.secondary).lineLimit(1)
                                Button(model.ndi.previewSource?.id == source.id ? "Stop" : "Preview") {
                                    model.ndi.preview(source, highestBandwidth: model.project.document.settings.ndiBandwidth == "Highest quality")
                                }
                                .buttonStyle(InspectorActionStyle())
                                Button("Use") {
                                    if let id = model.project.addNDISource(name: source.name, url: source.url) {
                                        model.ndi.stopPreview()
                                        model.project.selectMedia(id)
                                    }
                                }
                                .buttonStyle(InspectorActionStyle())
                                .help("Assign and connect this source to the selected surface")
                            }
                        }
                    }
                }
            }
            settingsCard("SDK AVAILABILITY", symbol: "shippingbox") {
                Text("NDI's macOS SDK/runtime is not bundled. Install the official Apple SDK/runtime, accept its license, and use an Intel-compatible x86_64 runtime. ProMap loads it dynamically for video-only input; discovery and receiving remain optional.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @State private var sourceName = ""
    @State private var sourceURL = ""

    private var externalSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard("HTTP CONTROL SERVER", symbol: "network") {
                settingToggle("Enable HTTP control", keyPath: \.httpEnabled,
                              detail: "One listener serves per-item triggers and authenticated control routes for FreeShow, Companion, or your own controller.")
                settingRow("Listen on port") {
                    TextField("8765", value: Binding(get: { Int(model.project.document.settings.httpPort) },
                        set: { value in model.project.updateSettings { $0.httpPort = UInt16(clamping: value) } }), format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 90)
                }
                settingRow("Network interface / IP") {
                    Picker("Bind address", selection: setting(\.httpBindAddress)) {
                        Text("This Mac only · 127.0.0.1").tag("127.0.0.1")
                        Text("All interfaces · 0.0.0.0").tag("0.0.0.0")
                        ForEach(networkAddresses) { address in Text("\(address.name) · \(address.address)").tag(address.address) }
                    }
                    .labelsHidden().frame(maxWidth: 260)
                }
                settingRow("Server status") {
                    HStack(spacing: 7) {
                        Text(model.http.status).font(.system(size: 9))
                            .foregroundStyle(model.http.isRunning ? ProMapPalette.accent : ProMapPalette.secondary)
                            .multilineTextAlignment(.trailing)
                        if model.project.document.settings.httpEnabled && !model.http.isRunning {
                            Button("Retry") { model.http.start() }.buttonStyle(InspectorActionStyle())
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("API authentication token").font(.system(size: 10, weight: .medium))
                    HStack {
                        Text(model.project.document.settings.httpToken).font(.system(size: 9, design: .monospaced)).lineLimit(1).textSelection(.enabled)
                        Spacer()
                        Button("Copy") { copy(model.project.document.settings.httpToken) }.buttonStyle(InspectorActionStyle())
                        Button("Regenerate") { model.project.updateSettings { $0.httpToken = UUID().uuidString.lowercased() } }
                            .buttonStyle(InspectorActionStyle())
                    }
                    Text("Element trigger tokens are item-specific credentials. The FreeShow POST route uses the token in JSON; management routes require this API token.")
                        .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            settingsCard("QUICK SETUP · API CONTROL", symbol: "bolt.horizontal") {
                apiInstruction(1, title: "Enable and start the server",
                               detail: "Turn on HTTP control above and wait for the status to say Listening.")
                apiInstruction(2, title: "Use the right address",
                               detail: "127.0.0.1 is for this Mac. For another computer, select this Mac's LAN address (or All interfaces) and allow the port through macOS Firewall.")
                HStack(spacing: 8) {
                    Text(model.http.universalURL()).font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(ProMapPalette.accent).textSelection(.enabled).lineLimit(2)
                    Spacer(minLength: 4)
                    Button("Copy URL") { copy(model.http.universalURL()) }.buttonStyle(InspectorActionStyle())
                }
                apiInstruction(3, title: "Choose what to trigger",
                               detail: "Right-click a source, scene, cue, surface, or mask and copy its trigger token, shared POST URL, or ready-to-use JSON body.")
                apiExample("POST \(model.http.universalURL())")
                apiExample("Content-Type: application/json")
                apiExample("{\"triggerToken\":\"<copied-item-token>\",\"fadeMs\":500}")
                Text("For this shared trigger route, use the item's trigger token; the API authentication token above is only needed for management GET routes. Omit fadeMs for an immediate trigger.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
                apiExample("curl -X POST '\(model.http.universalURL())' -H 'Content-Type: application/json' -d '{\"triggerToken\":\"<item-token>\"}'")
            }
            settingsCard("FREESHOW · FUNCTIONS / ACTIONS", symbol: "point.3.connected.trianglepath.dotted") {
                Text("Set up one HTTP emitter in FreeShow, then make one template and one action for each ProMap control you want to trigger (for example, a Cross scene, Ceiling scene, or blackout control). Each action can be clicked directly or attached to a slide/shortcut.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
                apiInstruction(1, title: "Copy a ProMap action",
                               detail: "In ProMap, right-click the target element and choose Copy FreeShow API URL and Copy FreeShow JSON body. Each element has its own trigger token.")
                apiInstruction(2, title: "Create the HTTP emitter",
                               detail: "In FreeShow's Functions drawer, open Manage emitters (bottom right) and add an HTTP emitter. Set its receiver signal location to the copied ProMap URL and method to POST. FreeShow sends emitter data as application/json.")
                apiInstruction(3, title: "Make a template per action",
                               detail: "In the emitter template, add a field named triggerToken and set its value to the copied item token. FreeShow turns the named fields into the JSON body automatically. Optionally add fadeMs with a value such as 500. Repeat with one template for every scene, source, mask, cue, or surface action.")
                apiInstruction(4, title: "Add a Function action",
                               detail: "In FreeShow's Functions tab, add an Emit data action, select the ProMap HTTP emitter and matching template, then name the action (for example, Take Cross Scene). Test it by clicking the action.")
                apiInstruction(5, title: "Trigger it during a show",
                               detail: "Use the Function action directly, assign it a shortcut/custom scenario, or right-click a slide and attach the action so it runs with that slide.")
                Text("Optional fadeMs is milliseconds (0–60000). For a remote FreeShow computer, use ProMap's LAN URL—not 127.0.0.1—and keep the chosen bind address, port, and firewall rule consistent.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Link("FreeShow Actions guide", destination: URL(string: "https://freeshow.app/docs/actions")!)
                    Link("FreeShow API reference", destination: URL(string: "https://freeshow.app/api")!)
                }
                .font(.system(size: 9, weight: .medium))
            }
            settingsCard("QUICK API ROUTES", symbol: "curlybraces") {
                apiExample("POST \(model.http.universalURL())")
                apiExample("JSON {\"triggerToken\":\"…\",\"fadeMs\":800}")
                apiExample("GET /trigger/{element-trigger-token}")
                apiExample("GET /api/blackout?state=on&token=…")
                apiExample("GET /api/clear?token=…")
                apiExample("GET /api/freeze?state=toggle&token=…")
                apiExample("GET /api/next-cue?token=…")
                apiExample("GET /api/scene/<scene-id>/take?token=…")
                apiExample("GET /api/mask/<mask-id>/toggle?token=…")
                Text("Right-click any source, scene, cue, surface or mask to copy its trigger token, the shared FreeShow URL and JSON body, or a direct Companion GET URL.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var appearanceSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard("CONTROL SURFACE", symbol: "circle.lefthalf.filled") {
                Text("ProMap uses a high-contrast dark control surface for booth operation. Layout is fixed to keep the media browser, mapping preview and inspector visible together.")
                    .font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
                settingRow("Interface scaling") { Text("System appearance scale").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary) }
                settingRow("Panel layout") { Text("Sources · Preview · Mapping inspector").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary) }
            }
            settingsCard("ABOUT THIS BUILD", symbol: "info.circle") {
                settingRow("Target hardware") { Text("2019 16-inch Intel MacBook Pro").font(.system(size: 10)) }
                settingRow("Architecture") { Text("x86_64 · Metal · AVFoundation").font(.system(size: 10, design: .monospaced)) }
                settingRow("Minimum macOS") { Text("macOS 12 Monterey").font(.system(size: 10)) }
            }
        }
    }

    private var localNetworkPermissionColor: Color {
        if model.ndi.localNetworkPermissionStatus.isAllowed { return ProMapPalette.accent }
        if model.ndi.localNetworkPermissionStatus.isDenied { return ProMapPalette.red }
        return ProMapPalette.amber
    }

    private var localNetworkPermissionSymbol: String {
        if model.ndi.localNetworkPermissionStatus.isAllowed { return "checkmark.circle.fill" }
        if model.ndi.localNetworkPermissionStatus.isDenied { return "xmark.octagon.fill" }
        return "network"
    }

    private func permissionExplanation(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .medium))
            Text(detail).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func apiInstruction(_ number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text("\(number)")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(ProMapPalette.accent)
                .frame(width: 18, height: 18)
                .background(ProMapPalette.accent.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 10, weight: .semibold))
                Text(detail).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func openPrivacySecuritySettings() {
        let settingsURL = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 13
            ? "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocalNetwork"
            : "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
        guard let url = URL(string: settingsURL) else { return }
        NSWorkspace.shared.open(url)
    }

    private func settingsCard<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(ProMapPalette.accent).font(.system(size: 11))
                Text(title).font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(ProMapPalette.secondary)
            }
            content()
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(ProMapPalette.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ProMapPalette.border, lineWidth: 1))
    }

    private var autosaveIntervalLabel: String {
        let minutes = model.project.document.settings.autosaveSeconds / 60
        return minutes.isMultiple(of: 60) ? "\(minutes / 60) hour\(minutes == 60 ? "" : "s")" : "\(minutes) minutes"
    }

    private func settingRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(ProMapPalette.text)
            Spacer(minLength: 10)
            content()
        }
    }

    private func settingToggle(_ title: String, keyPath: WritableKeyPath<ProMapSettings, Bool>, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 10, weight: .medium))
                Text(detail).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 5)
            Toggle(title, isOn: setting(keyPath)).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<ProMapSettings, Value>) -> Binding<Value> {
        Binding(get: { model.project.document.settings[keyPath: keyPath] },
                set: { value in model.project.updateSettings { $0[keyPath: keyPath] = value } })
    }

    private func outputBinding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<ProjectionOutput, Value>) -> Binding<Value> {
        Binding(get: { model.project.document.outputs.first(where: { $0.id == id })![keyPath: keyPath] },
                set: { value in model.project.updateOutput(id) { $0[keyPath: keyPath] = value } })
    }

    private func outputBackgroundBinding(_ id: UUID) -> Binding<Color> {
        Binding(get: {
            guard let background = model.project.document.outputs.first(where: { $0.id == id })?.background else { return .black }
            return Color(red: background.red, green: background.green, blue: background.blue)
        }, set: { color in
            guard let components = NSColor(color).usingColorSpace(.deviceRGB) else { return }
            model.project.updateOutput(id) { output in
                output.background = CodableColor(red: Double(components.redComponent),
                                                 green: Double(components.greenComponent),
                                                 blue: Double(components.blueComponent), alpha: 1)
            }
        })
    }

    private var networkAddresses: [NetworkAddress] {
        var addresses = [NetworkAddress]()
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return addresses }
        defer { freeifaddrs(head) }
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let item = current {
            let value = item.pointee
            if let address = value.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
               (value.ifa_flags & UInt32(IFF_UP)) != 0, (value.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    addresses.append(NetworkAddress(name: String(cString: value.ifa_name), address: String(cString: host)))
                }
            }
            current = value.ifa_next
        }
        return Array(Set(addresses)).sorted { $0.name < $1.name }
    }

    private func apiExample(_ value: String) -> some View {
        Text(value).font(.system(size: 9, design: .monospaced)).foregroundStyle(ProMapPalette.accent)
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}
