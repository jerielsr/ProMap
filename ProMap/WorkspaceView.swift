import AppKit
import Darwin
import SwiftUI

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
                Label("Projector", systemImage: "display")
            }
            .buttonStyle(ToolbarButtonStyle(tint: model.outputs.openOutputIDs.isEmpty ? nil : ProMapPalette.accent))
            .help("Open assigned fullscreen outputs")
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
                        MediaSourceRow(model: model, asset: asset)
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
                            if !model.project.document.media.contains(where: { $0.kind == .ndi && $0.path == source.name }) {
                                Button {
                                    model.project.addNDISource(name: source.name, url: source.url)
                                    if let id = model.project.selectedMediaID { model.project.selectMedia(id) }
                                } label: {
                                    HStack(spacing: 9) {
                                        Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(ProMapPalette.accent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(source.name).lineLimit(1).font(.system(size: 11, weight: .medium))
                                            Text(source.url.isEmpty ? "Available on network" : source.url)
                                                .lineLimit(1).font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "plus.circle").foregroundStyle(ProMapPalette.secondary)
                                    }
                                    .padding(.horizontal, 12).padding(.vertical, 9)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 9).padding(.bottom, 12)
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
                model.project.addNDISource(name: sourceName, url: sourceURL)
                if let id = model.project.selectedMediaID { model.project.selectMedia(id) }
                sourceName = ""; sourceURL = ""
            }
            Button("Cancel", role: .cancel) { sourceName = ""; sourceURL = "" }
        } message: {
            Text("Choose a discovered source above, or enter its advertised name or connection URL.")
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
                        if asset.kind == .video, let status = deck.decoderStatus[asset.id] {
                            Text("· \(status.uppercased())").font(.system(size: 8, weight: .medium))
                        }
                    }
                    .foregroundStyle(ProMapPalette.secondary)
                }
                Spacer(minLength: 0)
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
                Button(asset.audioEnabled ? "Mute source audio" : "Enable source audio") {
                    if let index = model.project.document.media.firstIndex(where: { $0.id == asset.id }) {
                        model.project.document.media[index].audioEnabled.toggle()
                        model.mediaDeck.updateAudio(assetID: asset.id, enabled: model.project.document.media[index].audioEnabled)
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
            }
            .padding(.horizontal, 18).padding(.vertical, 13)
            Rectangle().fill(ProMapPalette.border).frame(height: 1)
            MappingPreview(model: model, selectedMaskID: $selectedMaskID)
                .padding(18)
            HStack(spacing: 14) {
                Label("Drag corners for four-point keystone", systemImage: "arrow.up.left.and.arrow.down.right")
                Text("·")
                Text("Coordinates are normalized to the output")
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
                MetalOutputView(project: model.project, deck: model.mediaDeck, ndi: model.ndi,
                                outputID: model.project.selectedOutputID,
                                frameRate: model.project.document.settings.outputFrameRate, isPreview: true)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                MappingOverlay(model: model, selectedMaskID: $selectedMaskID)
                    .frame(width: size.width, height: size.height)
                    .coordinateSpace(name: "mappingCanvas")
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

private struct MappingOverlay: View {
    @ObservedObject var model: ProMapAppModel
    @Binding var selectedMaskID: UUID?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                MappingArtwork(surfaces: model.project.surfacesForSelectedOutput,
                               media: model.project.document.media,
                               globalExclusions: model.project.document.globalExclusions,
                               calibrationPattern: model.project.calibrationPattern,
                               selectedSurfaceID: model.project.selectedSurfaceID)
                if let surface = model.project.selectedSurface {
                    if !model.project.document.settings.operatorMode {
                        SurfaceCornerHandles(model: model, surface: surface, canvasSize: size)
                        SurfaceMaskHandles(model: model, surface: surface, canvasSize: size,
                                           selectedMaskID: $selectedMaskID)
                        GlobalExclusionHandles(model: model, masks: model.project.document.globalExclusions,
                                               canvasSize: size, selectedMaskID: $selectedMaskID)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if !model.project.document.settings.mappingLocked { model.project.selectedSurfaceID = model.project.selectedSurfaceID ?? model.project.surfacesForSelectedOutput.first?.id } }
        }
        .allowsHitTesting(!model.project.isFrozen && !model.project.document.settings.mappingLocked && !model.project.document.settings.operatorMode)
    }
}

private struct MappingArtwork: View {
    let surfaces: [ProjectionSurface]
    let media: [MediaAsset]
    let globalExclusions: [MappingMask]
    let calibrationPattern: CalibrationPattern
    let selectedSurfaceID: UUID?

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
            }
            for mask in globalExclusions where mask.isEnabled {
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

private struct SurfaceCornerHandles: View {
    @ObservedObject var model: ProMapAppModel
    let surface: ProjectionSurface
    let canvasSize: CGSize

    var body: some View {
        ForEach(Array(surface.corners.enumerated()), id: \.offset) { item in
            let index = item.offset
            let point = item.element
            CornerHandle(number: index + 1, color: ProMapPalette.accent)
                .position(x: CGFloat(point.x) * canvasSize.width, y: CGFloat(point.y) * canvasSize.height)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("mappingCanvas"))
                    .onChanged { value in
                        model.project.updateCorner(surfaceID: surface.id, index: index,
                            point: MappingPoint(Double(value.location.x / max(canvasSize.width, 1)),
                                                Double(value.location.y / max(canvasSize.height, 1))))
                    })
                .onTapGesture { model.project.selectedSurfaceID = surface.id }
                .allowsHitTesting(!surface.isLocked)
        }
    }
}

private struct SurfaceMaskHandles: View {
    @ObservedObject var model: ProMapAppModel
    let surface: ProjectionSurface
    let canvasSize: CGSize
    @Binding var selectedMaskID: UUID?

    var body: some View {
        ForEach(surface.masks.filter(\.isEnabled)) { mask in
            ForEach(Array(mask.points.enumerated()), id: \.offset) { item in
                SurfaceMaskPointHandle(model: model, surface: surface, mask: mask,
                                       index: item.offset, point: item.element,
                                       canvasSize: canvasSize, selectedMaskID: $selectedMaskID)
            }
        }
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

    private var displayPoint: CGPoint {
        mask.role == .input
            ? MappingGeometry.mapSourcePoint(point, corners: surface.corners)
            : CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
    }

    var body: some View {
        Circle().fill(mask.role == .input ? ProMapPalette.accent : Color.purple)
            .overlay(Circle().stroke(Color.black.opacity(0.8), lineWidth: 1))
            .frame(width: selectedMaskID == mask.id ? 9 : 6, height: selectedMaskID == mask.id ? 9 : 6)
            .position(x: displayPoint.x * canvasSize.width, y: displayPoint.y * canvasSize.height)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("mappingCanvas"))
                .onChanged { value in
                    selectedMaskID = mask.id
                    let outputPoint = MappingPoint(Double(value.location.x / max(canvasSize.width, 1)),
                                                   Double(value.location.y / max(canvasSize.height, 1)))
                    let target = mask.role == .input
                        ? MappingGeometry.inverseMapOutputPoint(outputPoint, corners: surface.corners)
                        : outputPoint
                    model.project.updateMask(surfaceID: surface.id, maskID: mask.id) { targetMask in
                        guard targetMask.points.indices.contains(index) else { return }
                        targetMask.points[index] = target.clamped()
                    }
                })
            .onTapGesture { selectedMaskID = mask.id }
            .allowsHitTesting(!surface.isLocked)
    }
}

private struct GlobalExclusionHandles: View {
    @ObservedObject var model: ProMapAppModel
    let masks: [MappingMask]
    let canvasSize: CGSize
    @Binding var selectedMaskID: UUID?

    var body: some View {
        ForEach(masks.filter(\.isEnabled)) { mask in
            ForEach(Array(mask.points.enumerated()), id: \.offset) { item in
                GlobalExclusionPointHandle(model: model, mask: mask, index: item.offset,
                                           point: item.element, canvasSize: canvasSize,
                                           selectedMaskID: $selectedMaskID)
            }
        }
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
        Circle().fill(ProMapPalette.red)
            .overlay(Circle().stroke(Color.black.opacity(0.8), lineWidth: 1))
            .frame(width: selectedMaskID == mask.id ? 9 : 6, height: selectedMaskID == mask.id ? 9 : 6)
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
        guard corners.count == 4 else { return CGPoint(x: point.x, y: point.y) }
        let topX = corners[0].x + (corners[1].x - corners[0].x) * point.x
        let topY = corners[0].y + (corners[1].y - corners[0].y) * point.x
        let bottomX = corners[3].x + (corners[2].x - corners[3].x) * point.x
        let bottomY = corners[3].y + (corners[2].y - corners[3].y) * point.x
        return CGPoint(x: CGFloat(topX + (bottomX - topX) * point.y),
                       y: CGFloat(topY + (bottomY - topY) * point.y))
    }

    static func inverseMapOutputPoint(_ output: MappingPoint, corners: [MappingPoint]) -> MappingPoint {
        guard corners.count == 4 else { return output }
        var uv = MappingPoint(0.5, 0.5)
        for _ in 0..<8 {
            let predicted = mapSourcePoint(uv, corners: corners)
            let errorX = predicted.x - output.x
            let errorY = predicted.y - output.y
            let epsilon = 0.001
            let dx = mapSourcePoint(MappingPoint(uv.x + epsilon, uv.y), corners: corners)
            let dy = mapSourcePoint(MappingPoint(uv.x, uv.y + epsilon), corners: corners)
            let a = (dx.x - predicted.x) / epsilon
            let b = (dy.x - predicted.x) / epsilon
            let c = (dx.y - predicted.y) / epsilon
            let d = (dy.y - predicted.y) / epsilon
            let determinant = a * d - b * c
            if abs(determinant) < 0.000001 { break }
            uv.x -= (d * errorX - b * errorY) / determinant
            uv.y -= (a * errorY - c * errorX) / determinant
        }
        return uv.clamped()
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
                    globalExclusionsCard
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(20)
                }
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
                            model.project.isBlackout = false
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
                Button { model.project.addMask(to: surface.id, role: role) } label: {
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
                    onDelete: { model.project.removeMask(surfaceID: surface.id, maskID: mask.id) },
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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("GLOBAL EXCLUSIONS", trailing: "\(model.project.document.globalExclusions.count)")
                Spacer()
                Button { model.project.addGlobalExclusion() } label: { Image(systemName: "plus.circle.fill").foregroundStyle(ProMapPalette.red) }
                    .buttonStyle(.plain).help("Add output-space exclusion")
            }
            ForEach(model.project.document.globalExclusions) { mask in
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Toggle("", isOn: globalMaskBinding(mask.id, \.isEnabled)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        TextField("Exclusion name", text: globalMaskBinding(mask.id, \.name)).textFieldStyle(.plain).font(.system(size: 10, weight: .medium))
                        Button { model.project.document.globalExclusions.removeAll { $0.id == mask.id } } label: {
                            Image(systemName: "trash").font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary)
                        }.buttonStyle(.plain)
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
                }
                .contextMenu { TriggerReferenceActions(token: mask.triggerToken, http: model.http) }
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
        Binding(get: { model.project.document.surfaces.first(where: { $0.id == id })?[keyPath: keyPath] ?? model.project.document.surfaces[0][keyPath: keyPath] },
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
        Binding(get: {
            model.project.document.surfaces.first(where: { $0.id == surfaceID })?.masks.first(where: { $0.id == maskID })?[keyPath: keyPath] ?? model.project.document.surfaces[0].masks.first(where: { $0.id == maskID })![keyPath: keyPath]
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
        Binding(get: { model.project.document.globalExclusions.first(where: { $0.id == id })?[keyPath: keyPath] ?? model.project.document.globalExclusions[0][keyPath: keyPath] },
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
    let onDelete: () -> Void
    let triggerToken: String
    let http: ExternalControlServer

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Toggle("", isOn: $enabled).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                TextField("Mask name", text: $name).textFieldStyle(.plain).font(.system(size: 10, weight: .semibold))
                    .onTapGesture(perform: onSelect)
                Menu {
                    ForEach(MaskOperation.allCases) { operation in
                        Button(operation.title) { self.operation = operation }
                    }
                    Divider()
                    TriggerReferenceActions(token: triggerToken, http: http)
                    Divider()
                    Button("Delete mask", role: .destructive, action: onDelete)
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
            DisclosureGroup("Polygon points · \(mask.points.count)") {
                VStack(spacing: 4) {
                    ForEach(mask.points.indices, id: \.self) { index in
                        HStack(spacing: 5) {
                            Text("\(index + 1)").font(.system(size: 8, weight: .bold)).foregroundStyle(ProMapPalette.secondary).frame(width: 18)
                            TextField("x", value: pointBinding(index, 0), format: .number.precision(.fractionLength(3)))
                            TextField("y", value: pointBinding(index, 1), format: .number.precision(.fractionLength(3)))
                        }
                        .textFieldStyle(.roundedBorder).font(.system(size: 9, design: .monospaced))
                    }
                }
                .padding(.top, 6)
            }
            .font(.system(size: 9, weight: .medium)).foregroundStyle(ProMapPalette.secondary)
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
                        Text("Scenes recall sources and visibility—not physical mapping.")
                            .font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary)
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
        VStack(alignment: .leading, spacing: 12) {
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
                MetalOutputView(project: model.project, deck: model.mediaDeck, ndi: model.ndi,
                                outputID: model.project.selectedOutputID, frameRate: 15, isPreview: true)
                    .aspectRatio(CGFloat(model.project.selectedOutput?.width ?? 1920) /
                                 CGFloat(max(model.project.selectedOutput?.height ?? 1080, 1)), contentMode: .fit)
                    .frame(maxWidth: .infinity).frame(height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(ProMapPalette.border, lineWidth: 1))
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
                VStack(alignment: .leading, spacing: 3) {
                    Text("SYSTEM STATUS").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(ProMapPalette.secondary)
                    Text("Diagnostics").font(.system(size: 18, weight: .semibold))
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    MetricTile(title: "OUTPUT FPS", value: metrics.measuredFPS > 0 ? String(format: "%.1f", metrics.measuredFPS) : "—",
                               detail: "Target \(model.project.document.settings.outputFrameRate) fps", symbol: "speedometer")
                    MetricTile(title: "CPU SUBMISSION", value: metrics.averageSubmissionMilliseconds > 0 ? String(format: "%.2f ms", metrics.averageSubmissionMilliseconds) : "—",
                               detail: "Render command preparation", symbol: "clock")
                    MetricTile(title: "GPU TIME", value: metrics.averageGPUTimingMilliseconds.map { String(format: "%.2f ms", $0) } ?? "—",
                               detail: "Metal command buffer timing", symbol: "gauge.with.dots.needle.67percent")
                    MetricTile(title: "PROCESS CPU", value: metrics.processCPUPercent.map { String(format: "%.1f%%", $0) } ?? "—",
                               detail: "Process CPU share", symbol: "cpu")
                    MetricTile(title: "MEMORY", value: metrics.residentMemoryBytes.map { String(format: "%.0f MB", Double($0) / 1_048_576) } ?? "—",
                               detail: "Resident process memory", symbol: "memorychip")
                    MetricTile(title: "LATE SUBMISSIONS", value: "\(metrics.lateSubmissions)", detail: "Over target frame interval", symbol: "exclamationmark.triangle")
                    MetricTile(title: "DROPPED FRAMES", value: "\(metrics.droppedFrames)", detail: "Skipped under GPU backpressure", symbol: "rectangle.slash")
                    MetricTile(title: "ACTIVE GPU", value: metrics.activeGPU, detail: "Metal device", symbol: "cpu")
                }
                VStack(alignment: .leading, spacing: 11) {
                    diagnosticRow("GPU utilization", "Not exposed by the selected Metal counter set")
                    diagnosticRow("VRAM usage", "Not reported by this GPU driver")
                    diagnosticRow("Source-frame memory estimate", String(format: "%.1f MB", estimatedSourceMemoryMB))
                    diagnosticRow("Physical displays", "\(model.project.physicalDisplays.count) connected")
                    diagnosticRow("NDI runtime", model.ndi.status)
                    diagnosticRow("NDI format", "\(model.ndi.resolution) · \(model.ndi.frameRate)")
                    if activeMedia.isEmpty {
                        diagnosticRow("Active media decoders", "None")
                    } else {
                        ForEach(activeMedia) { asset in
                            diagnosticRow(asset.name, asset.kind == .ndi
                                ? (model.ndi.isConnected ? "NDI · connected" : "NDI · waiting")
                                : (model.mediaDeck.decoderStatus[asset.id] ?? "AVFoundation · ready"))
                        }
                    }
                    diagnosticRow("Output windows", model.outputs.status)
                    diagnosticRow("HTTP control", model.http.status)
                }
                .padding(14).background(ProMapPalette.panel, in: RoundedRectangle(cornerRadius: 10))
                Text("Unavailable hardware counters are shown as unavailable; ProMap does not estimate GPU utilization or VRAM.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
        }
        .background(ProMapPalette.background)
    }

    private func diagnosticRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(ProMapPalette.secondary)
            Spacer(minLength: 10)
            Text(value).font(.system(size: 10, weight: .medium)).multilineTextAlignment(.trailing).lineLimit(2)
        }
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
    case rendering = "Rendering"
    case outputs = "Outputs"
    case ndi = "NDI"
    case external = "External Control"
    case appearance = "Appearance"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: "gearshape"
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
                .pickerStyle(.segmented).frame(maxWidth: 500)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            Rectangle().fill(ProMapPalette.border).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch category {
                    case .general: generalSettings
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
                    Stepper("\(model.project.document.settings.autosaveSeconds) seconds",
                            value: setting(\.autosaveSeconds), in: 15...300, step: 15).frame(width: 190)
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

    private var renderingSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard("PERFORMANCE PROFILE", symbol: "speedometer") {
                settingRow("Output frame rate") {
                    Picker("FPS", selection: setting(\.outputFrameRate)) {
                        Text("30 fps · performance").tag(30)
                        Text("60 fps · smooth motion").tag(60)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 260)
                }
                settingRow("Preview frame rate") {
                    Text("Shares the output render loop").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary)
                }
                settingRow("Output resolution") {
                    Text("Set per virtual canvas; physical displays use native mode")
                        .font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary).multilineTextAlignment(.trailing)
                }
                settingRow("Metal GPU") {
                    Text(RenderDiagnostics.shared.activeGPU).font(.system(size: 10, weight: .medium)).lineLimit(1)
                }
            }
            settingsCard("MEDIA", symbol: "film") {
                settingRow("Decoding") { Text("AVFoundation hardware-accelerated decoding when available").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary) }
                settingRow("Playback") { Text("Local videos loop by default; source audio is muted by default").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary) }
                settingRow("Rendering") { Text("Metal projective warping · black outside surfaces").font(.system(size: 10)).foregroundStyle(ProMapPalette.secondary) }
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
                settingRow("Bandwidth") {
                    Picker("Bandwidth", selection: setting(\.ndiBandwidth)) {
                        Text("Highest quality").tag("Highest quality")
                        Text("Lowest bandwidth").tag("Lowest bandwidth")
                    }.labelsHidden().frame(width: 190)
                }
                settingRow("Audio") { Toggle("Enable NDI audio", isOn: setting(\.ndiAudioEnabled)).labelsHidden().toggleStyle(.switch).controlSize(.small) }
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
                        model.project.addNDISource(name: sourceName, url: sourceURL)
                        if let id = model.project.selectedMediaID { model.project.selectMedia(id) }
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
                                Button("Add") { model.project.addNDISource(name: source.name, url: source.url) }.buttonStyle(InspectorActionStyle())
                            }
                        }
                    }
                }
            }
            settingsCard("SDK AVAILABILITY", symbol: "shippingbox") {
                Text("NDI's macOS SDK/runtime is not bundled. Install the official Apple SDK, accept its license, and use an Intel-compatible x86_64 runtime. ProMap loads the runtime dynamically; discovery, decoding and audio remain optional.")
                    .font(.system(size: 9)).foregroundStyle(ProMapPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @State private var sourceName = ""
    @State private var sourceURL = ""

    private var externalSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard("COMPANION / FREESHOW HTTP API", symbol: "network") {
                settingToggle("Enable HTTP control", keyPath: \.httpEnabled,
                              detail: "FreeShow sends JSON to one shared POST URL; Companion can use direct GET triggers. Both can switch sources, toggle masks, freeze and blackout.")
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
                    Text(model.http.status).font(.system(size: 9)).foregroundStyle(model.http.isRunning ? ProMapPalette.accent : ProMapPalette.secondary)
                        .multilineTextAlignment(.trailing)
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
            settingsCard("QUICK API ROUTES", symbol: "curlybraces") {
                apiExample("POST \(model.http.universalURL())")
                apiExample("JSON {\"triggerToken\":\"…\",\"fadeMs\":800}")
                apiExample("GET /trigger/{element-trigger-token}")
                apiExample("GET /api/blackout?state=on&token=…")
                apiExample("GET /api/clear?token=…")
                apiExample("GET /api/freeze?state=toggle&token=…")
                apiExample("GET /api/next-cue?token=…")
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
