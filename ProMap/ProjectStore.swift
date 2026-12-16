import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

struct PhysicalDisplay: Identifiable, Equatable {
    var id: String
    var name: String
    var width: Int
    var height: Int
    var refreshRate: Double
    var isConnected: Bool { true }
}

@MainActor
final class ProjectStore: ObservableObject {
    @Published var document = ProjectDocument() {
        didSet {
            if oldValue != document { recordDocumentChange(from: oldValue) }
            scheduleAutosave()
        }
    }
    @Published var selectedSurfaceID: UUID?
    @Published var selectedOutputID = ProjectionOutput.mainID
    @Published var selectedMediaID: UUID?
    @Published var isBlackout = true
    @Published var blackoutOpacity: Double = 0
    @Published var isFrozen = false
    @Published var calibrationPattern: CalibrationPattern = .off {
        didSet { if calibrationPattern == .off { stopSurfaceFlash() } }
    }
    @Published var calibrationFlashingSurfaceID: UUID?
    @Published var calibrationFlashIsOn = true
    @Published var previewSceneID: UUID?
    @Published var transitionOverlay: Double = 1
    @Published var transitionProgress: Double = 1
    @Published var transitionStyle: TransitionStyle = .cut
    @Published var transitionDirection: WipeDirection = .leftToRight
    @Published var transitionColor: CodableColor = .black
    @Published var transitionFrom: [SurfaceSceneState] = []
    @Published var transitionFromGlobalExclusions: [MappingMask]?
    @Published var statusMessage = "Ready"
    @Published var recoveryAvailable = false
    @Published var cueIndex: Int = -1
    @Published private(set) var physicalDisplays: [PhysicalDisplay] = []
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    private var autosaveWork: DispatchWorkItem?
    private var transitionWork: DispatchWorkItem?
    private var transitionGeneration = 0
    private var blackoutFadeTimer: DispatchSourceTimer?
    private var blackoutFadeGeneration = 0
    private var cueAdvanceWork: DispatchWorkItem?
    private var cueAdvanceGeneration = 0
    private var maskFadeWork: [UUID: DispatchWorkItem] = [:]
    private var maskFadeGeneration: [UUID: Int] = [:]
    private var isLoading = false
    private var currentProjectURL: URL?
    private var displayObserver: NSObjectProtocol?
    private var calibrationFlashTimer: DispatchSourceTimer?
    private var undoHistory: [ProjectDocument] = []
    private var redoHistory: [ProjectDocument] = []
    private var lastHistoryChange = Date.distantPast
    private var isApplyingHistory = false

    init() {
        selectedSurfaceID = document.surfaces.first?.id
        refreshPhysicalDisplays()
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshPhysicalDisplays() }
        }
    }

    deinit {
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        calibrationFlashTimer?.cancel()
        blackoutFadeTimer?.cancel()
    }

    var selectedSurface: ProjectionSurface? {
        document.surfaces.first(where: { $0.id == selectedSurfaceID })
    }

    var selectedOutput: ProjectionOutput? {
        document.outputs.first(where: { $0.id == selectedOutputID })
    }

    var surfacesForSelectedOutput: [ProjectionSurface] {
        document.surfaces.filter { $0.outputID == selectedOutputID }
    }

    var globalExclusionsForSelectedOutput: [MappingMask] {
        globalExclusions(for: selectedOutputID)
    }

    func globalExclusions(for outputID: UUID, from masks: [MappingMask]? = nil) -> [MappingMask] {
        (masks ?? document.globalExclusions).filter { ($0.outputID ?? ProjectionOutput.mainID) == outputID }
    }

    var canDuplicateSelectedOutputForStacking: Bool {
        guard document.outputs.count < 8 else { return false }
        let surfaceCount = max(surfacesForSelectedOutput.count, 1)
        return document.surfaces.count + surfaceCount <= 64
    }

    func selectOutput(_ id: UUID) {
        selectedOutputID = id
        if !surfacesForSelectedOutput.contains(where: { $0.id == selectedSurfaceID }) {
            selectedSurfaceID = surfacesForSelectedOutput.first?.id
        }
    }

    private func normalizeOutputSelection() {
        if !document.outputs.contains(where: { $0.id == selectedOutputID }) {
            selectedOutputID = document.outputs.first?.id ?? ProjectionOutput.mainID
        }
        if !surfacesForSelectedOutput.contains(where: { $0.id == selectedSurfaceID }) {
            selectedSurfaceID = surfacesForSelectedOutput.first?.id
        }
    }

    func refreshPhysicalDisplays() {
        let refreshedDisplays: [PhysicalDisplay] = NSScreen.screens.compactMap { screen -> PhysicalDisplay? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let displayID = CGDirectDisplayID(number.uint32Value)
            let mode = CGDisplayCopyDisplayMode(displayID)
            let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
            let id = uuid.map { CFUUIDCreateString(nil, $0)! as String } ?? number.stringValue
            return PhysicalDisplay(
                id: id,
                name: screen.localizedName,
                width: mode.map { Int($0.width) } ?? Int(screen.frame.width),
                height: mode.map { Int($0.height) } ?? Int(screen.frame.height),
                refreshRate: mode?.refreshRate ?? 0
            )
        }
        if refreshedDisplays != physicalDisplays {
            let summary = refreshedDisplays.map { "\($0.name) \($0.width)x\($0.height)" }.joined(separator: ", ")
            AppEventLog.shared.record("Display", "Physical displays changed: \(summary.isEmpty ? "none" : summary)")
        }
        physicalDisplays = refreshedDisplays
    }

    func importMedia() {
        let panel = NSOpenPanel()
        panel.title = "Import media"
        panel.prompt = "Import"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .video, .image]
        guard panel.runModal() == .OK else {
            AppEventLog.shared.record("Media", "Import picker cancelled")
            return
        }
        importMedia(urls: panel.urls)
    }

    func importMedia(urls: [URL]) {
        var added: [MediaAsset] = []
        var skippedCount = 0
        for url in urls {
            let ext = url.pathExtension.lowercased()
            let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "bmp"]
            let mediaType = UTType(filenameExtension: ext)
            let isImage = imageExtensions.contains(ext) || mediaType?.conforms(to: .image) == true
            let isVideo = mediaType?.conforms(to: .movie) == true || mediaType?.conforms(to: .video) == true
            guard isImage || isVideo else {
                skippedCount += 1
                AppEventLog.shared.record("Media", "Skipped unsupported import: \(url.lastPathComponent)")
                statusMessage = "Skipped unsupported file: \(url.lastPathComponent)"
                continue
            }
            let kind: MediaKind = isImage ? .image : .video
            let asset = MediaAsset(id: UUID(), name: url.deletingPathExtension().lastPathComponent,
                                   kind: kind, path: url.path)
            added.append(asset)
            AppEventLog.shared.record("Media", "Accepted \(kind.rawValue) import: \(url.lastPathComponent), file exists=\(FileManager.default.fileExists(atPath: url.path))")
        }
        guard !added.isEmpty else {
            if !urls.isEmpty { statusMessage = "No supported media files were imported" }
            AppEventLog.shared.record("Media", "Import finished: 0 added, \(skippedCount) unsupported")
            return
        }
        document.media.append(contentsOf: added)
        guard let first = added.first else { return }
        selectedMediaID = first.id
        if let surfaceID = assignmentSurfaceID {
            selectedSurfaceID = surfaceID
            updateSurface(surfaceID) { surface in
                surface.sourceID = first.id
                surface.isVisible = true
            }
            setBlackout(false)
            statusMessage = "Imported and showing \(first.name)"
        } else {
            statusMessage = "Imported \(added.count) media item\(added.count == 1 ? "" : "s")"
        }
        AppEventLog.shared.record("Media", "Import finished: \(added.count) added, \(skippedCount) unsupported; first item \(first.name) assigned=\(assignmentSurfaceID != nil)")
    }

    @discardableResult
    func addNDISource(name: String, url: String = "") -> UUID? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }
        if let existing = document.media.first(where: { $0.kind == .ndi && $0.path == cleanName }) {
            if let index = document.media.firstIndex(where: { $0.id == existing.id }) {
                document.media[index].ndiURL = url
            }
            selectedMediaID = existing.id
            statusMessage = "Selected NDI source: \(cleanName)"
            return existing.id
        }
        let asset = MediaAsset(name: cleanName, kind: .ndi, path: cleanName, ndiURL: url)
        document.media.append(asset)
        selectedMediaID = asset.id
        statusMessage = "Added NDI source: \(cleanName)"
        return asset.id
    }

    func selectMedia(_ id: UUID, assign: Bool = true) {
        selectedMediaID = id
        guard assign, let surfaceID = assignmentSurfaceID,
              let media = document.media.first(where: { $0.id == id }) else { return }
        selectedSurfaceID = surfaceID
        updateSurface(surfaceID) { surface in
            surface.sourceID = media.id
            surface.isVisible = true
        }
        setBlackout(false)
        statusMessage = "Showing \(media.name)"
    }

    private var assignmentSurfaceID: UUID? {
        if let selectedSurfaceID, document.surfaces.contains(where: { $0.id == selectedSurfaceID }) {
            return selectedSurfaceID
        }
        return surfacesForSelectedOutput.first?.id ?? document.surfaces.first?.id
    }

    func addSurface() {
        let count = document.surfaces.filter { $0.outputID == selectedOutputID }.count + 1
        let surface = ProjectionSurface(name: "Surface \(count)", outputID: selectedOutputID)
        document.surfaces.append(surface)
        selectedSurfaceID = surface.id
        statusMessage = "Added \(surface.name)"
    }

    func duplicateSurface(_ id: UUID) {
        guard let original = document.surfaces.first(where: { $0.id == id }) else { return }
        var copy = original
        copy.id = UUID()
        copy.name += " Copy"
        copy.triggerToken = UUID().uuidString.lowercased()
        copy.isLocked = false
        copy.corners = copy.corners.map { MappingPoint($0.x + 0.02, $0.y + 0.02).clamped(to: -0.25...1.25) }
        copy.masks = copy.masks.map { mask in
            var value = mask
            value.id = UUID()
            value.triggerToken = UUID().uuidString.lowercased()
            return value
        }
        document.surfaces.append(copy)
        selectedSurfaceID = copy.id
    }

    func deleteSurface(_ id: UUID) {
        guard document.surfaces.count > 1 else { return }
        if let surface = document.surfaces.first(where: { $0.id == id }) {
            for mask in surface.masks { cancelMaskFade(mask.id) }
        }
        document.surfaces.removeAll { $0.id == id }
        selectedSurfaceID = document.surfaces.first(where: { $0.outputID == selectedOutputID })?.id
    }

    func updateSurface(_ id: UUID, _ update: (inout ProjectionSurface) -> Void) {
        guard let index = document.surfaces.firstIndex(where: { $0.id == id }) else { return }
        var surface = document.surfaces[index]
        update(&surface)
        surface.sanitize()
        document.surfaces[index] = surface
    }

    func updateSettings(_ update: (inout ProMapSettings) -> Void) {
        update(&document.settings)
        document.settings.autosaveSeconds = min(max(document.settings.autosaveSeconds, 600), 7_200)
    }

    func updateOutput(_ id: UUID, _ update: (inout ProjectionOutput) -> Void) {
        guard let index = document.outputs.firstIndex(where: { $0.id == id }) else { return }
        update(&document.outputs[index])
        document.outputs[index].sanitize()
    }

    func removeMedia(_ id: UUID) {
        document.media.removeAll { $0.id == id }
        for surfaceID in document.surfaces.map(\.id) {
            updateSurface(surfaceID) { surface in
                if surface.sourceID == id { surface.sourceID = nil }
            }
        }
        if selectedMediaID == id { selectedMediaID = nil }
    }

    func moveMedia(_ id: UUID, toIndex destinationIndex: Int) {
        guard let sourceIndex = document.media.firstIndex(where: { $0.id == id }),
              !document.media.isEmpty else { return }
        var media = document.media
        let destination = min(max(destinationIndex, 0), media.count - 1)
        guard sourceIndex != destination else { return }
        let item = media.remove(at: sourceIndex)
        media.insert(item, at: min(destination, media.count))
        document.media = media
    }

    func updateMask(surfaceID: UUID, maskID: UUID, _ update: (inout MappingMask) -> Void) {
        updateSurface(surfaceID) { surface in
            guard let index = surface.masks.firstIndex(where: { $0.id == maskID }) else { return }
            update(&surface.masks[index])
        }
    }

    func removeMask(surfaceID: UUID, maskID: UUID) {
        cancelMaskFade(maskID)
        updateSurface(surfaceID) { $0.masks.removeAll { $0.id == maskID } }
    }

    func removeGlobalExclusion(_ maskID: UUID) {
        cancelMaskFade(maskID)
        document.globalExclusions.removeAll { $0.id == maskID }
    }

    func resetMask(surfaceID: UUID, maskID: UUID) {
        updateMask(surfaceID: surfaceID, maskID: maskID) { mask in
            let reset = MappingMask.rectangle(name: mask.name, role: mask.role)
            mask.operation = reset.operation
            mask.points = reset.points
            mask.feather = reset.feather
            mask.expansion = reset.expansion
            mask.strength = reset.strength
            mask.isInverted = reset.isInverted
            mask.isEnabled = reset.isEnabled
        }
    }

    func resetGlobalExclusion(_ maskID: UUID) {
        guard let index = document.globalExclusions.firstIndex(where: { $0.id == maskID }) else { return }
        let previous = document.globalExclusions[index]
        var reset = MappingMask.rectangle(name: previous.name, role: .output)
        reset.id = previous.id
        reset.outputID = previous.outputID
        reset.triggerToken = previous.triggerToken
        document.globalExclusions[index] = reset
    }

    func insertMaskPoint(surfaceID: UUID, maskID: UUID, before index: Int, point: MappingPoint? = nil) {
        updateMask(surfaceID: surfaceID, maskID: maskID) { mask in
            guard mask.points.count < 16, !mask.points.isEmpty,
                  index >= 0, index <= mask.points.count else { return }
            let nextIndex = index == mask.points.count ? 0 : index
            let previousIndex = (nextIndex + mask.points.count - 1) % mask.points.count
            let previous = mask.points[previousIndex]
            let next = mask.points[nextIndex]
            let midpoint = MappingPoint((previous.x + next.x) / 2, (previous.y + next.y) / 2)
            mask.points.insert((point ?? midpoint).clamped(), at: index)
        }
    }

    func insertGlobalExclusionPoint(maskID: UUID, before index: Int, point: MappingPoint? = nil) {
        guard let maskIndex = document.globalExclusions.firstIndex(where: { $0.id == maskID }) else { return }
        var mask = document.globalExclusions[maskIndex]
        guard mask.points.count < 16, !mask.points.isEmpty,
              index >= 0, index <= mask.points.count else { return }
        let nextIndex = index == mask.points.count ? 0 : index
        let previousIndex = (nextIndex + mask.points.count - 1) % mask.points.count
        let previous = mask.points[previousIndex]
        let next = mask.points[nextIndex]
        let midpoint = MappingPoint((previous.x + next.x) / 2, (previous.y + next.y) / 2)
        mask.points.insert((point ?? midpoint).clamped(), at: index)
        document.globalExclusions[maskIndex] = mask
    }

    func removeMaskPoint(surfaceID: UUID, maskID: UUID, index: Int) {
        updateMask(surfaceID: surfaceID, maskID: maskID) { mask in
            guard mask.points.count > 3, mask.points.indices.contains(index) else { return }
            mask.points.remove(at: index)
        }
    }

    func removeGlobalExclusionPoint(maskID: UUID, index: Int) {
        guard let maskIndex = document.globalExclusions.firstIndex(where: { $0.id == maskID }) else { return }
        guard document.globalExclusions[maskIndex].points.count > 3,
              document.globalExclusions[maskIndex].points.indices.contains(index) else { return }
        document.globalExclusions[maskIndex].points.remove(at: index)
    }

    func updateGlobalExclusion(_ id: UUID, _ update: (inout MappingMask) -> Void) {
        guard let index = document.globalExclusions.firstIndex(where: { $0.id == id }) else { return }
        update(&document.globalExclusions[index])
    }

    func moveMask(surfaceID: UUID, maskID: UUID, dx: Double, dy: Double) {
        guard !document.settings.mappingLocked,
              let surface = document.surfaces.first(where: { $0.id == surfaceID }),
              !surface.isLocked else { return }
        updateMask(surfaceID: surfaceID, maskID: maskID) { mask in
            mask.points = Self.translatedPoints(mask.points, dx: dx, dy: dy, within: 0...1)
        }
    }

    func moveGlobalExclusion(_ maskID: UUID, dx: Double, dy: Double) {
        guard !document.settings.mappingLocked else { return }
        updateGlobalExclusion(maskID) { mask in
            mask.points = Self.translatedPoints(mask.points, dx: dx, dy: dy, within: 0...1)
        }
    }

    func fadeMask(_ id: UUID, enabled: Bool, duration: Double) {
        guard let starting = mask(withID: id) else { return }
        maskFadeWork[id]?.cancel()
        let generation = (maskFadeGeneration[id] ?? 0) + 1
        maskFadeGeneration[id] = generation
        let from = enabled && !starting.isEnabled ? 0 : starting.strength
        if enabled {
            setMaskEnabled(id, true)
            setMaskStrength(id, from)
        }
        let to = enabled ? 1.0 : 0.0
        let seconds = min(max(duration, 0), 10)
        guard seconds > 0 else { setMaskStrength(id, to); return }
        let steps = max(1, Int((seconds * 30).rounded()))
        for step in 1...steps {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.maskFadeGeneration[id] == generation else { return }
                let progress = Double(step) / Double(steps)
                self.setMaskStrength(id, from + (to - from) * progress)
                if step == steps {
                    if !enabled { self.setMaskEnabled(id, false) }
                    self.maskFadeWork[id] = nil
                }
            }
            maskFadeWork[id] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds * Double(step) / Double(steps), execute: work)
        }
    }

    private func mask(withID id: UUID) -> MappingMask? {
        if let mask = document.globalExclusions.first(where: { $0.id == id }) { return mask }
        return document.surfaces.lazy.flatMap(\.masks).first(where: { $0.id == id })
    }

    private func setMaskEnabled(_ id: UUID, _ enabled: Bool) {
        if let index = document.globalExclusions.firstIndex(where: { $0.id == id }) {
            document.globalExclusions[index].isEnabled = enabled
            return
        }
        for surface in document.surfaces where surface.masks.contains(where: { $0.id == id }) {
            updateMask(surfaceID: surface.id, maskID: id) { $0.isEnabled = enabled }
            return
        }
    }

    private func setMaskStrength(_ id: UUID, _ strength: Double) {
        if let index = document.globalExclusions.firstIndex(where: { $0.id == id }) {
            document.globalExclusions[index].strength = min(max(strength, 0), 1)
            return
        }
        for surface in document.surfaces where surface.masks.contains(where: { $0.id == id }) {
            updateMask(surfaceID: surface.id, maskID: id) { $0.strength = min(max(strength, 0), 1) }
            return
        }
    }

    func updateCorner(surfaceID: UUID, index: Int, point: MappingPoint) {
        updateSurface(surfaceID) { surface in
            guard surface.corners.indices.contains(index), !surface.isLocked, !document.settings.mappingLocked else { return }
            surface.corners[index] = point.clamped(to: -0.25...1.25)
        }
    }

    func moveSurface(_ id: UUID, dx: Double, dy: Double) {
        updateSurface(id) { surface in
            guard !surface.isLocked, !document.settings.mappingLocked else { return }
            surface.corners = Self.translatedPoints(surface.corners, dx: dx, dy: dy, within: -0.25...1.25)
        }
    }

    func scaleSurface(_ id: UUID, by factor: Double) {
        updateSurface(id) { surface in
            guard !surface.isLocked, !document.settings.mappingLocked, surface.corners.count == 4 else { return }
            let center = MappingPoint(surface.corners.map(\.x).reduce(0, +) / 4,
                                      surface.corners.map(\.y).reduce(0, +) / 4)
            surface.corners = surface.corners.map { point in
                MappingPoint(center.x + (point.x - center.x) * factor,
                             center.y + (point.y - center.y) * factor).clamped(to: -0.25...1.25)
            }
        }
    }

    func rotateSurface(_ id: UUID, degrees: Double) {
        let radians = degrees * .pi / 180
        updateSurface(id) { surface in
            guard !surface.isLocked, !document.settings.mappingLocked, surface.corners.count == 4 else { return }
            let center = MappingPoint(surface.corners.map(\.x).reduce(0, +) / 4,
                                      surface.corners.map(\.y).reduce(0, +) / 4)
            surface.corners = surface.corners.map { point in
                let x = point.x - center.x
                let y = point.y - center.y
                return MappingPoint(center.x + x * cos(radians) - y * sin(radians),
                                    center.y + x * sin(radians) + y * cos(radians)).clamped(to: -0.25...1.25)
            }
        }
    }

    func resetCorners(_ id: UUID) {
        updateSurface(id) { surface in
            guard !surface.isLocked, !document.settings.mappingLocked else { return }
            surface.corners = [MappingPoint(0.08, 0.08), MappingPoint(0.92, 0.08),
                               MappingPoint(0.92, 0.92), MappingPoint(0.08, 0.92)]
        }
    }

    func resetCorner(surfaceID: UUID, index: Int) {
        let defaults = [MappingPoint(0.08, 0.08), MappingPoint(0.92, 0.08),
                        MappingPoint(0.92, 0.92), MappingPoint(0.08, 0.92)]
        guard defaults.indices.contains(index) else { return }
        updateSurface(surfaceID) { surface in
            guard !surface.isLocked, !document.settings.mappingLocked,
                  surface.corners.indices.contains(index) else { return }
            surface.corners[index] = defaults[index]
        }
    }

    @discardableResult
    func addMask(to surfaceID: UUID, role: MaskRole) -> UUID {
        let id = UUID()
        updateSurface(surfaceID) { surface in
            let count = surface.masks.filter { $0.role == role }.count + 1
            var mask = MappingMask.rectangle(name: "\(role.title) \(count)", role: role)
            mask.id = id
            surface.masks.append(mask)
        }
        return id
    }

    @discardableResult
    func addGlobalExclusion() -> UUID {
        let count = globalExclusionsForSelectedOutput.count + 1
        var mask = MappingMask.rectangle(name: "Exclusion \(count)", role: .output)
        mask.id = UUID()
        mask.outputID = selectedOutputID
        mask.points = [MappingPoint(0.4, 0.35), MappingPoint(0.6, 0.35),
                       MappingPoint(0.6, 0.65), MappingPoint(0.4, 0.65)]
        document.globalExclusions.append(mask)
        return mask.id
    }

    func undo() {
        guard let previous = undoHistory.popLast() else { return }
        redoHistory.append(document)
        isApplyingHistory = true
        document = previous
        isApplyingHistory = false
        normalizeOutputSelection()
        lastHistoryChange = .distantPast
        updateHistoryAvailability()
        statusMessage = "Undid the last project change"
    }

    func redo() {
        guard let next = redoHistory.popLast() else { return }
        undoHistory.append(document)
        isApplyingHistory = true
        document = next
        isApplyingHistory = false
        normalizeOutputSelection()
        lastHistoryChange = .distantPast
        updateHistoryAvailability()
        statusMessage = "Redid the last project change"
    }

    func addOutput(name: String, width: Int = 1920, height: Int = 1080) {
        let output = ProjectionOutput(name: name, width: width, height: height)
        document.outputs.append(output)
        selectedOutputID = output.id
        let surface = ProjectionSurface(name: "Surface 1", outputID: output.id)
        document.surfaces.append(surface)
        selectedSurfaceID = surface.id
    }

    func duplicateOutputForStacking(_ id: UUID) {
        guard let sourceOutput = document.outputs.first(where: { $0.id == id }) else { return }
        let sourceSurfaces = document.surfaces.filter { $0.outputID == id }
        let surfaceCount = max(sourceSurfaces.count, 1)
        guard document.outputs.count < 8 else {
            statusMessage = "A project can contain up to 8 outputs"
            return
        }
        guard document.surfaces.count + surfaceCount <= 64 else {
            statusMessage = "Not enough surface capacity to duplicate this output"
            return
        }

        var updatedDocument = document
        let existingNames = Set(updatedDocument.outputs.map { $0.name.lowercased() })
        let baseName = "\(sourceOutput.name) Stack"
        var outputName = baseName
        var suffix = 2
        while existingNames.contains(outputName.lowercased()) {
            outputName = "\(baseName) \(suffix)"
            suffix += 1
        }

        var stackedOutput = sourceOutput
        stackedOutput.id = UUID()
        stackedOutput.name = outputName
        stackedOutput.displayID = nil
        stackedOutput.isEnabled = false

        let stackedExclusions = updatedDocument.globalExclusions
            .filter { ($0.outputID ?? ProjectionOutput.mainID) == id }
            .map { original -> MappingMask in
                var copy = original
                copy.id = UUID()
                copy.outputID = stackedOutput.id
                copy.triggerToken = UUID().uuidString.lowercased()
                return copy
            }

        let stackedSurfaces: [ProjectionSurface]
        if sourceSurfaces.isEmpty {
            stackedSurfaces = [ProjectionSurface(name: "Surface 1", outputID: stackedOutput.id)]
        } else {
            stackedSurfaces = sourceSurfaces.map { original in
                var copy = original
                copy.id = UUID()
                copy.name += " Stack"
                copy.outputID = stackedOutput.id
                copy.triggerToken = UUID().uuidString.lowercased()
                copy.isLocked = false
                copy.masks = original.masks.map { mask in
                    var copy = mask
                    copy.id = UUID()
                    copy.triggerToken = UUID().uuidString.lowercased()
                    return copy
                }
                return copy
            }
        }

        updatedDocument.outputs.append(stackedOutput)
        updatedDocument.surfaces.append(contentsOf: stackedSurfaces)
        updatedDocument.globalExclusions.append(contentsOf: stackedExclusions)

        // Keep existing scenes and cues in step with the original output's source/visibility state.
        for sceneIndex in updatedDocument.scenes.indices {
            if let sceneExclusions = updatedDocument.scenes[sceneIndex].globalExclusions {
                let sceneStackExclusions = sceneExclusions
                    .filter { ($0.outputID ?? ProjectionOutput.mainID) == id }
                    .map { original -> MappingMask in
                        var copy = original
                        copy.id = UUID()
                        copy.outputID = stackedOutput.id
                        copy.triggerToken = UUID().uuidString.lowercased()
                        return copy
                    }
                updatedDocument.scenes[sceneIndex].globalExclusions?.append(contentsOf: sceneStackExclusions)
            }
            for pair in zip(sourceSurfaces, stackedSurfaces) {
                let original = pair.0
                let copy = pair.1
                let sourceState = updatedDocument.scenes[sceneIndex].surfaceStates.first {
                    $0.surfaceID == original.id
                }
                let sourceID: UUID?
                let isVisible: Bool
                let opacity: Double
                if let sourceState {
                    sourceID = sourceState.sourceID
                    isVisible = sourceState.isVisible
                    opacity = sourceState.opacity
                } else {
                    sourceID = original.sourceID
                    isVisible = original.isVisible
                    opacity = original.opacity
                }
                updatedDocument.scenes[sceneIndex].surfaceStates.append(
                    SurfaceSceneState(surfaceID: copy.id, sourceID: sourceID,
                                      isVisible: isVisible, opacity: opacity)
                )
            }
        }

        document = updatedDocument
        selectedOutputID = stackedOutput.id
        selectedSurfaceID = stackedSurfaces.first?.id
        statusMessage = "Created disabled stack output: \(stackedOutput.name)"
    }

    func removeOutput(_ id: UUID) {
        guard document.outputs.count > 1 else { return }
        let fallbackID = document.outputs.first(where: { $0.id != id })?.id ?? ProjectionOutput.mainID
        document.outputs.removeAll { $0.id == id }
        document.globalExclusions.removeAll { $0.outputID == id }
        for sceneIndex in document.scenes.indices {
            document.scenes[sceneIndex].globalExclusions?.removeAll { $0.outputID == id }
        }
        for surfaceID in document.surfaces.filter({ $0.outputID == id }).map(\.id) {
            updateSurface(surfaceID) { $0.outputID = fallbackID }
        }
        if selectedOutputID == id {
            selectedOutputID = fallbackID
            selectedSurfaceID = surfacesForSelectedOutput.first?.id
        }
    }

    func configureInitialBlackout() {
        cancelBlackoutFade()
        isBlackout = document.settings.blackoutOnLaunch
        blackoutOpacity = isBlackout ? 0 : 1
    }

    func setBlackout(_ value: Bool, duration: Double? = nil) {
        guard isBlackout != value else { return }
        cancelBlackoutFade()
        let generation = blackoutFadeGeneration
        let startOpacity = blackoutOpacity
        let targetOpacity = value ? 0.0 : 1.0
        let fadeDuration = min(max(duration ?? document.settings.blackoutFadeDuration, 0), 10)
        isBlackout = value
        statusMessage = value ? "Output blacked out" : "Output active"
        AppEventLog.shared.record("Output", value ? "Program output entering blackout over \(fadeDuration)s" : "Program output restoring over \(fadeDuration)s")

        guard fadeDuration > 0, abs(startOpacity - targetOpacity) > 0.0001 else {
            blackoutOpacity = targetOpacity
            return
        }

        let startTime = ProcessInfo.processInfo.systemUptime
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16))
        timer.setEventHandler { [weak self] in
            guard let self, self.blackoutFadeGeneration == generation else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - startTime
            let progress = min(max(elapsed / fadeDuration, 0), 1)
            self.blackoutOpacity = startOpacity + (targetOpacity - startOpacity) * progress
            if progress >= 1 {
                self.blackoutOpacity = targetOpacity
                self.blackoutFadeTimer?.cancel()
                self.blackoutFadeTimer = nil
            }
        }
        blackoutFadeTimer = timer
        timer.resume()
    }

    private func cancelBlackoutFade() {
        blackoutFadeGeneration &+= 1
        blackoutFadeTimer?.cancel()
        blackoutFadeTimer = nil
    }

    func previewScene(_ id: UUID?) {
        if let id, !document.scenes.contains(where: { $0.id == id }) { return }
        previewSceneID = id
    }

    func toggleSurfaceFlash(_ surfaceID: UUID) {
        if calibrationFlashingSurfaceID == surfaceID {
            stopSurfaceFlash()
            return
        }
        calibrationFlashTimer?.cancel()
        calibrationFlashingSurfaceID = surfaceID
        calibrationFlashIsOn = true
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(350), repeating: .milliseconds(700))
        timer.setEventHandler { [weak self] in self?.calibrationFlashIsOn.toggle() }
        calibrationFlashTimer = timer
        timer.resume()
    }

    private func stopSurfaceFlash() {
        calibrationFlashTimer?.cancel()
        calibrationFlashTimer = nil
        calibrationFlashingSurfaceID = nil
        calibrationFlashIsOn = true
    }

    func clearOutput() {
        cancelBlackoutFade()
        transitionWork?.cancel()
        transitionGeneration &+= 1
        isBlackout = true
        blackoutOpacity = 0
        transitionFrom = []
        transitionFromGlobalExclusions = nil
        transitionStyle = .cut
        transitionProgress = 1
        transitionOverlay = 1
        document.surfaces = document.surfaces.map { surface in
            var value = surface
            value.sourceID = nil
            return value
        }
        statusMessage = "Output cleared"
    }

    func captureScene(name: String? = nil) {
        let sceneName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let states = document.surfaces.map {
            SurfaceSceneState(surfaceID: $0.id, sourceID: $0.sourceID, isVisible: $0.isVisible, opacity: $0.opacity)
        }
        let scene = ProjectionScene(name: sceneName?.isEmpty == false ? sceneName! : "Scene \(document.scenes.count + 1)",
                                    surfaceStates: states,
                                    globalExclusions: document.globalExclusions,
                                    duration: document.settings.defaultTransitionDuration)
        document.scenes.append(scene)
        statusMessage = "Captured \(scene.name)"
    }

    func updateSceneFromCurrentState(_ id: UUID) {
        guard let index = document.scenes.firstIndex(where: { $0.id == id }) else { return }
        document.scenes[index].surfaceStates = document.surfaces.map {
            SurfaceSceneState(surfaceID: $0.id, sourceID: $0.sourceID, isVisible: $0.isVisible, opacity: $0.opacity)
        }
        document.scenes[index].globalExclusions = document.globalExclusions
        statusMessage = "Updated scene: \(document.scenes[index].name)"
    }

    func recallScene(_ id: UUID, duration: Double? = nil) {
        guard let scene = document.scenes.first(where: { $0.id == id }) else { return }
        previewSceneID = nil
        cancelBlackoutFade()
        let transitionDuration = min(max(duration ?? scene.duration, 0), 10)
        let previousGlobalExclusions = document.globalExclusions
        transitionGeneration &+= 1
        let generation = transitionGeneration
        transitionWork?.cancel()
        transitionOverlay = 1
        transitionProgress = 1
        transitionFrom = []
        transitionFromGlobalExclusions = nil
        transitionDirection = scene.wipeDirection
        transitionColor = scene.dipColor
        if scene.transition == .cut || transitionDuration == 0 {
            apply(scene)
            transitionStyle = .cut
            blackoutOpacity = 1
            isBlackout = false
            statusMessage = "Took \(scene.name)"
            return
        }
        if scene.transition == .fadeThroughBlack {
            transitionStyle = .fadeThroughBlack
            let steps = 18
            let interval = transitionDuration / Double(steps * 2)
            for step in 1...steps {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.transitionGeneration == generation else { return }
                    self.transitionOverlay = 1 - Double(step) / Double(steps)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + interval * Double(step), execute: work)
            }
            let midpoint = DispatchWorkItem { [weak self] in
                guard let self, self.transitionGeneration == generation else { return }
                self.apply(scene)
                self.blackoutOpacity = 1
                self.isBlackout = false
                for step in 1...steps {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, self.transitionGeneration == generation else { return }
                        self.transitionOverlay = Double(step) / Double(steps)
                        if step == steps { self.transitionStyle = .cut }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + interval * Double(step), execute: work)
                }
                self.statusMessage = "Took \(scene.name)"
            }
            transitionWork = midpoint
            DispatchQueue.main.asyncAfter(deadline: .now() + transitionDuration / 2, execute: midpoint)
            return
        }

        transitionFrom = document.surfaces.map {
            SurfaceSceneState(surfaceID: $0.id, sourceID: $0.sourceID, isVisible: $0.isVisible, opacity: $0.opacity)
        }
        if scene.globalExclusions != nil {
            transitionFromGlobalExclusions = previousGlobalExclusions
        }
        transitionStyle = scene.transition
        transitionProgress = 0
        apply(scene)
        blackoutOpacity = 1
        isBlackout = false
        let steps = max(1, Int((transitionDuration * 30).rounded()))
        for step in 1...steps {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.transitionGeneration == generation else { return }
                self.transitionProgress = Double(step) / Double(steps)
                if step == steps {
                    self.transitionFrom = []
                    self.transitionFromGlobalExclusions = nil
                    self.transitionStyle = .cut
                    self.transitionProgress = 1
                    self.statusMessage = "Took \(scene.name)"
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + transitionDuration * Double(step) / Double(steps), execute: work)
        }
    }

    private func apply(_ scene: ProjectionScene) {
        if let globalExclusions = scene.globalExclusions {
            document.globalExclusions = globalExclusions
        }
        for state in scene.surfaceStates {
            updateSurface(state.surfaceID) { surface in
                surface.sourceID = state.sourceID
                surface.isVisible = state.isVisible
                surface.opacity = state.opacity
            }
        }
    }

    func addCue(for scene: ProjectionScene) {
        document.cues.append(ProjectionCue(name: scene.name, sceneID: scene.id))
        statusMessage = "Added cue: \(scene.name)"
    }

    func removeCue(_ id: UUID) {
        guard document.cues.contains(where: { $0.id == id }) else { return }
        let activeCueID = document.cues.indices.contains(cueIndex) ? document.cues[cueIndex].id : nil
        document.cues.removeAll { $0.id == id }
        if activeCueID == id {
            cancelCueAdvance()
            cueIndex = -1
        } else if let activeCueID {
            cueIndex = document.cues.firstIndex(where: { $0.id == activeCueID }) ?? -1
        }
        statusMessage = "Removed cue"
    }

    func goToCue(_ index: Int, duration: Double? = nil) {
        guard document.cues.indices.contains(index) else { return }
        cancelCueAdvance()
        let generation = cueAdvanceGeneration
        cueIndex = index
        let cue = document.cues[index]
        recallScene(cue.sceneID, duration: duration ?? cue.transitionDuration)
        if let waitSeconds = cue.waitSeconds, waitSeconds.isFinite, waitSeconds > 0 {
            let cueID = cue.id
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.cueAdvanceGeneration == generation,
                      let currentIndex = self.document.cues.firstIndex(where: { $0.id == cueID }),
                      self.cueIndex == currentIndex else { return }
                self.cueAdvanceWork = nil
                self.finishCue(at: currentIndex)
            }
            cueAdvanceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + min(waitSeconds, 3600), execute: work)
        }
    }

    func nextCue() {
        guard !document.cues.isEmpty else { return }
        let nextIndex = cueIndex < 0 ? 0 : cueIndex + 1
        if document.cues.indices.contains(nextIndex) {
            goToCue(nextIndex)
        } else {
            cancelCueAdvance()
            applyCueEndBehavior(for: document.cues[max(0, min(cueIndex, document.cues.count - 1))])
        }
    }

    func previousCue() {
        guard !document.cues.isEmpty else { return }
        goToCue(max(cueIndex - 1, 0))
    }

    private func finishCue(at index: Int) {
        guard document.cues.indices.contains(index) else { return }
        let nextIndex = index + 1
        if document.cues.indices.contains(nextIndex) {
            goToCue(nextIndex)
        } else {
            applyCueEndBehavior(for: document.cues[index])
        }
    }

    private func applyCueEndBehavior(for cue: ProjectionCue) {
        switch cue.endBehavior {
        case .hold:
            statusMessage = "Cue list complete · \(cue.name)"
        case .loop:
            goToCue(0)
        case .blackout:
            setBlackout(true)
            statusMessage = "Cue list complete · output blacked out"
        }
    }

    private func cancelCueAdvance() {
        cueAdvanceGeneration &+= 1
        cueAdvanceWork?.cancel()
        cueAdvanceWork = nil
    }

    @discardableResult
    func trigger(token: String, fadeDuration: Double? = nil) -> Bool {
        if let source = document.media.first(where: { $0.triggerToken == token }) {
            let target = selectedSurfaceID ?? surfacesForSelectedOutput.first?.id
            if let target {
                updateSurface(target) { $0.sourceID = source.id; $0.isVisible = true }
                setBlackout(false)
                selectedMediaID = source.id
                statusMessage = "Triggered \(source.name)"
                return true
            }
        }
        if let surface = document.surfaces.first(where: { $0.triggerToken == token }) {
            updateSurface(surface.id) { $0.isVisible.toggle() }
            statusMessage = "Toggled \(surface.name)"
            return true
        }
        for surface in document.surfaces {
            if let mask = surface.masks.first(where: { $0.triggerToken == token }) {
                if let fadeDuration {
                    fadeMask(mask.id, enabled: !mask.isEnabled || mask.strength <= 0.001, duration: fadeDuration)
                } else {
                    updateSurface(surface.id) { target in
                        guard let index = target.masks.firstIndex(where: { $0.id == mask.id }) else { return }
                        target.masks[index].isEnabled.toggle()
                    }
                }
                return true
            }
        }
        if let exclusion = document.globalExclusions.first(where: { $0.triggerToken == token }),
           let index = document.globalExclusions.firstIndex(where: { $0.id == exclusion.id }) {
            if let fadeDuration {
                fadeMask(exclusion.id, enabled: !exclusion.isEnabled || exclusion.strength <= 0.001, duration: fadeDuration)
            } else {
                document.globalExclusions[index].isEnabled.toggle()
            }
            return true
        }
        if let scene = document.scenes.first(where: { $0.triggerToken == token }) {
            recallScene(scene.id, duration: fadeDuration)
            return true
        }
        if let cueIndex = document.cues.firstIndex(where: { $0.triggerToken == token }) {
            goToCue(cueIndex, duration: fadeDuration)
            return true
        }
        return false
    }

    func saveProject() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(document.name).promap"
        panel.allowedContentTypes = [UTType(filenameExtension: "promap") ?? .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try writeProject(to: url)
            currentProjectURL = url
            statusMessage = "Saved \(url.lastPathComponent)"
        } catch { statusMessage = "Save failed: \(error.localizedDescription)" }
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "promap") ?? .json, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var loaded = try JSONDecoder().decode(ProjectDocument.self, from: Data(contentsOf: url))
            loaded.sanitize()
            cancelCueAdvance()
            cancelBlackoutFade()
            transitionWork?.cancel()
            transitionGeneration &+= 1
            isLoading = true
            document = loaded
            isLoading = false
            selectedOutputID = document.outputs.first?.id ?? ProjectionOutput.mainID
            selectedSurfaceID = surfacesForSelectedOutput.first?.id ?? document.surfaces.first?.id
            cueIndex = -1
            previewSceneID = nil
            transitionFrom = []
            transitionFromGlobalExclusions = nil
            transitionStyle = .cut
            transitionProgress = 1
            transitionOverlay = 1
            blackoutOpacity = isBlackout ? 0 : 1
            currentProjectURL = url
            statusMessage = "Opened \(url.lastPathComponent)"
        } catch { statusMessage = "Could not open project: \(error.localizedDescription)" }
    }

    func newProject() {
        cancelCueAdvance()
        cancelBlackoutFade()
        transitionWork?.cancel()
        transitionGeneration &+= 1
        document = ProjectDocument()
        selectedOutputID = ProjectionOutput.mainID
        selectedSurfaceID = document.surfaces.first?.id
        selectedMediaID = nil
        cueIndex = -1
        previewSceneID = nil
        isBlackout = true
        blackoutOpacity = 0
        transitionFrom = []
        transitionFromGlobalExclusions = nil
        transitionStyle = .cut
        isFrozen = false
        calibrationPattern = .off
        statusMessage = "New project"
    }

    func loadRecovery() {
        let url = recoveryURL
        guard let data = try? Data(contentsOf: url),
              var recovered = try? JSONDecoder().decode(ProjectDocument.self, from: data) else { return }
        recovered.sanitize()
        recoveryAvailable = true
        cancelCueAdvance()
        document = recovered
        selectedOutputID = recovered.outputs.first?.id ?? ProjectionOutput.mainID
        selectedSurfaceID = recovered.surfaces.first?.id
        cueIndex = -1
        previewSceneID = nil
        statusMessage = "Recovered the latest autosaved project"
    }

    private var recoveryURL: URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ProMap", isDirectory: true)
        return directory.appendingPathComponent("recovery.promap")
    }

    private func scheduleAutosave() {
        guard !isLoading else { return }
        autosaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            do { try self.writeProject(to: self.recoveryURL) }
            catch { self.statusMessage = "Autosave failed: \(error.localizedDescription)" }
        }
        autosaveWork = work
        let delay = TimeInterval(min(max(document.settings.autosaveSeconds, 600), 7_200))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func recordDocumentChange(from previous: ProjectDocument) {
        guard !isApplyingHistory, !isLoading else { return }
        let now = Date()
        if now.timeIntervalSince(lastHistoryChange) > 0.45 {
            undoHistory.append(previous)
            if undoHistory.count > 80 { undoHistory.removeFirst(undoHistory.count - 80) }
        }
        lastHistoryChange = now
        redoHistory.removeAll(keepingCapacity: true)
        updateHistoryAvailability()
    }

    private func updateHistoryAvailability() {
        canUndo = !undoHistory.isEmpty
        canRedo = !redoHistory.isEmpty
    }

    private static func translatedPoints(_ points: [MappingPoint], dx: Double, dy: Double,
                                         within range: ClosedRange<Double>) -> [MappingPoint] {
        guard !points.isEmpty else { return points }
        let minimumX = points.map(\.x).min() ?? 0
        let maximumX = points.map(\.x).max() ?? 0
        let minimumY = points.map(\.y).min() ?? 0
        let maximumY = points.map(\.y).max() ?? 0
        let offsetX = min(max(dx.isFinite ? dx : 0, range.lowerBound - minimumX), range.upperBound - maximumX)
        let offsetY = min(max(dy.isFinite ? dy : 0, range.lowerBound - minimumY), range.upperBound - maximumY)
        return points.map { MappingPoint($0.x + offsetX, $0.y + offsetY) }
    }

    private func cancelMaskFade(_ id: UUID) {
        maskFadeGeneration[id, default: 0] += 1
        maskFadeWork[id]?.cancel()
        maskFadeWork[id] = nil
    }

    private func writeProject(to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(document).write(to: url, options: .atomic)
    }
}
