import AppKit
import Combine
import SwiftUI

@MainActor
final class ProjectionWindowManager: ObservableObject {
    @Published private(set) var openOutputIDs = Set<UUID>()
    @Published private(set) var status = "No projector windows open"

    private let project: ProjectStore
    private let deck: MediaDeck
    private let ndi: NDIController
    private var windows: [UUID: ProjectionOutputWindow] = [:]
    private var displayIDBeforeDisconnect: [UUID: String] = [:]
    private var displayObserver: NSObjectProtocol?
    private var displayChangeWork: DispatchWorkItem?
    private var documentCancellable: AnyCancellable?
    private var localOutputRightClickMonitor: Any?
    private var globalOutputRightClickMonitor: Any?

    init(project: ProjectStore, deck: MediaDeck, ndi: NDIController) {
        self.project = project
        self.deck = deck
        self.ndi = ndi
        documentCancellable = project.$document
            .receive(on: DispatchQueue.main)
            .sink { [weak self] document in
                guard let self else { return }
                let enabledOutputIDs = Set(document.outputs.filter(\.isEnabled).map(\.id))
                for outputID in self.openOutputIDs.subtracting(enabledOutputIDs) {
                    self.closeOutput(outputID)
                }
            }
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.scheduleDisplayConfigurationChanged() }
        }
    }

    deinit {
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        displayChangeWork?.cancel()
        if let localOutputRightClickMonitor { NSEvent.removeMonitor(localOutputRightClickMonitor) }
        if let globalOutputRightClickMonitor { NSEvent.removeMonitor(globalOutputRightClickMonitor) }
    }

    func openAssignedOutputs() {
        openOutputs(Set(project.document.outputs.filter(\.isEnabled).map(\.id)))
    }

    private func openOutputs(_ outputIDs: Set<UUID>) {
        var opened = 0
        for output in project.document.outputs where output.isEnabled && outputIDs.contains(output.id) {
            guard let displayID = output.displayID else { continue }
            guard let screen = project.physicalDisplays.first(where: { $0.id == displayID }),
                  let nativeScreen = NSScreen.screens.first(where: { candidate in
                      guard let number = candidate.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                      let uuid = CGDisplayCreateUUIDFromDisplayID(CGDirectDisplayID(number.uint32Value))?.takeRetainedValue()
                      let id = uuid.map { CFUUIDCreateString(nil, $0)! as String } ?? number.stringValue
                      return id == displayID
                  }) else {
                status = "\(output.name) is assigned to a disconnected display; assignment was preserved"
                continue
            }
            _ = screen
            let window: ProjectionOutputWindow
            if let existing = windows[output.id] {
                window = existing
                if window.contentView == nil {
                    let root = OutputWindowRoot(project: project, deck: deck, ndi: ndi, outputID: output.id)
                    window.contentView = NSHostingView(rootView: root)
                }
            } else {
                let root = OutputWindowRoot(project: project, deck: deck, ndi: ndi, outputID: output.id)
                window = ProjectionOutputWindow(contentRect: nativeScreen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.closeOutputAction = { [weak self] in self?.closeOutput(output.id) }
                window.animationBehavior = .none
                window.contentView = NSHostingView(rootView: root)
                window.backgroundColor = NSColor.black
                window.isOpaque = true
                window.ignoresMouseEvents = true
                window.isRestorable = false
                window.hidesOnDeactivate = false
                window.level = NSWindow.Level.screenSaver
                window.collectionBehavior = NSWindow.CollectionBehavior.canJoinAllSpaces
                    .union(.fullScreenAuxiliary).union(.stationary).union(.ignoresCycle)
                windows[output.id] = window
            }
            window.setFrame(nativeScreen.frame, display: false)
            window.orderFrontRegardless()
            openOutputIDs.insert(output.id)
            startOutputRightClickMonitoringIfNeeded()
            opened += 1
        }
        if opened > 0 { status = "\(openOutputIDs.count) projector window\(openOutputIDs.count == 1 ? "" : "s") active" }
        else if openOutputIDs.isEmpty, status.hasPrefix("No projector") { status = "Assign a physical display in Settings → Outputs" }
    }

    func closeOutput(_ id: UUID) {
        displayIDBeforeDisconnect.removeValue(forKey: id)
        if let window = windows.removeValue(forKey: id) {
            window.animationBehavior = .none
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        openOutputIDs.remove(id)
        if openOutputIDs.isEmpty { stopOutputRightClickMonitoring() }
        status = openOutputIDs.isEmpty ? "No projector windows open" : "\(openOutputIDs.count) projector window(s) active"
    }

    func closeAll() {
        for id in Array(windows.keys) { closeOutput(id) }
    }

    private func startOutputRightClickMonitoringIfNeeded() {
        // Output windows remain click-through. Local monitoring handles clicks inside ProMap;
        // the global monitor also catches a right-click when another app is underneath an output.
        if localOutputRightClickMonitor == nil {
            localOutputRightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
                guard let self, self.showOutputContextMenu(at: NSEvent.mouseLocation) else { return event }
                return nil
            }
        }
        if globalOutputRightClickMonitor == nil {
            globalOutputRightClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .rightMouseDown) { [weak self] _ in
                let location = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    _ = self?.showOutputContextMenu(at: location)
                }
            }
        }
    }

    private func stopOutputRightClickMonitoring() {
        if let localOutputRightClickMonitor { NSEvent.removeMonitor(localOutputRightClickMonitor) }
        if let globalOutputRightClickMonitor { NSEvent.removeMonitor(globalOutputRightClickMonitor) }
        localOutputRightClickMonitor = nil
        globalOutputRightClickMonitor = nil
    }

    private func showOutputContextMenu(at location: NSPoint) -> Bool {
        guard let window = windows.values.first(where: { $0.isVisible && $0.frame.contains(location) }) else { return false }
        window.showCloseMenu(at: location)
        return true
    }

    private func scheduleDisplayConfigurationChanged() {
        displayChangeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.displayConfigurationChanged() }
        displayChangeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180), execute: work)
    }

    private func displayConfigurationChanged() {
        project.refreshPhysicalDisplays()
        let connected = Set(project.physicalDisplays.map(\.id))
        let assigned = Dictionary(uniqueKeysWithValues: project.document.outputs.map { ($0.id, $0.displayID) })
        for (outputID, window) in Array(windows) {
            guard let displayID = assigned[outputID] ?? nil, !connected.contains(displayID) else { continue }
            displayIDBeforeDisconnect[outputID] = displayID
            window.animationBehavior = .none
            window.orderOut(nil)
            window.contentView = nil
            openOutputIDs.remove(outputID)
            status = "Projector disconnected — output configuration retained"
        }
        if openOutputIDs.isEmpty { stopOutputRightClickMonitoring() }
        for (outputID, window) in windows {
            guard let displayID = assigned[outputID] ?? nil, connected.contains(displayID),
                  let screen = screen(withID: displayID) else { continue }
            window.setFrame(screen.frame, display: true)
        }
        let reconnected = displayIDBeforeDisconnect.filter { connected.contains($0.value) }
        for outputID in reconnected.keys { displayIDBeforeDisconnect.removeValue(forKey: outputID) }
        if project.document.settings.autoReconnectDisplays {
            let safeToRestore = Set(reconnected.compactMap { outputID, originalDisplayID -> UUID? in
                guard let output = project.document.outputs.first(where: { $0.id == outputID }),
                      output.isEnabled, output.displayID == originalDisplayID else { return nil }
                return outputID
            })
            if !safeToRestore.isEmpty { openOutputs(safeToRestore) }
        }
    }

    private func screen(withID displayID: String) -> NSScreen? {
        NSScreen.screens.first { candidate in
            guard let number = candidate.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            let uuid = CGDisplayCreateUUIDFromDisplayID(CGDirectDisplayID(number.uint32Value))?.takeRetainedValue()
            let identifier = uuid.map { CFUUIDCreateString(nil, $0)! as String } ?? number.stringValue
            return identifier == displayID
        }
    }
}

private final class ProjectionOutputWindow: NSWindow {
    var closeOutputAction: (() -> Void)?

    func showCloseMenu(at screenLocation: NSPoint) {
        let menu = NSMenu()
        let closeItem = NSMenuItem(title: "Close Output", action: #selector(closeOutputFromMenu(_:)), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        // Projector windows sit above normal windows. Lower this one while the
        // menu is open so the Close Output action can appear above the output.
        let previousLevel = level
        level = .floating
        defer {
            if isVisible { level = previousLevel }
        }
        menu.popUp(positioning: nil, at: screenLocation, in: nil)
    }

    @objc private func closeOutputFromMenu(_ sender: NSMenuItem) {
        closeOutputAction?()
    }
}

private struct OutputWindowRoot: View {
    @ObservedObject var project: ProjectStore
    let deck: MediaDeck
    let ndi: NDIController
    let outputID: UUID

    var body: some View {
        ZStack {
            MetalOutputView(project: project, deck: deck, ndi: ndi, outputID: outputID,
                            frameRate: project.document.settings.outputFrameRate,
                            renderScale: project.document.settings.outputRenderScale, isPreview: false)
            OutputCalibrationOverlay(project: project, outputID: outputID)
        }
        .background(Color.black)
        .ignoresSafeArea()
    }
}

private struct OutputCalibrationOverlay: View {
    @ObservedObject var project: ProjectStore
    let outputID: UUID

    var body: some View {
        Canvas { context, size in
            guard let output = project.document.outputs.first(where: { $0.id == outputID }) else { return }
            let pattern = project.calibrationPattern
            guard pattern != .off || project.calibrationFlashingSurfaceID != nil else { return }
            let settings = project.document.settings
            let brightness = settings.calibrationOutlineBrightness
            let lineWidth = max(1, CGFloat(settings.calibrationOutlineThickness) * min(size.width, size.height))
            let surfaces = project.document.surfaces.filter { $0.outputID == outputID }

            if pattern == .grid {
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
                    context.stroke(vertical, with: .color(.white.opacity(brightness * 0.48)), lineWidth: max(1, lineWidth * 0.25))
                    context.stroke(horizontal, with: .color(.white.opacity(brightness * 0.48)), lineWidth: max(1, lineWidth * 0.25))
                    let label = Text("\(index * 10)").font(.system(size: max(10, min(size.width, size.height) * 0.018), weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(brightness))
                    context.draw(label, at: CGPoint(x: x + 24, y: 20))
                    context.draw(label, at: CGPoint(x: 24, y: y + 18))
                }
            }

            for surface in surfaces {
                let points = surface.corners.map { CGPoint(x: CGFloat($0.x) * size.width, y: CGFloat($0.y) * size.height) }
                guard points.count == 4 else { continue }
                var path = Path()
                path.move(to: points[0])
                for point in points.dropFirst() { path.addLine(to: point) }
                path.closeSubpath()
                context.stroke(path, with: .color(.white.opacity(brightness)), lineWidth: lineWidth)

                for (index, point) in points.enumerated() {
                    let marker = CGRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24)
                    context.fill(Path(ellipseIn: marker), with: .color(.black.opacity(0.8)))
                    context.stroke(Path(ellipseIn: marker), with: .color(.white.opacity(brightness)), lineWidth: max(1, lineWidth * 0.3))
                    context.draw(Text("\(index + 1)").font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(brightness)), at: point)
                }
                let center = CGPoint(x: points.map(\.x).reduce(0, +) / 4, y: points.map(\.y).reduce(0, +) / 4)
                context.draw(Text("\(surface.name) · \(surface.id.uuidString.prefix(4))")
                    .font(.system(size: max(12, min(size.width, size.height) * 0.022), weight: .bold))
                    .foregroundColor(.white.opacity(brightness)), at: center)
            }

            for mask in project.globalExclusions(for: outputID) where mask.isEnabled {
                let points = mask.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                guard points.count >= 3 else { continue }
                var path = Path()
                path.move(to: points[0])
                for point in points.dropFirst() { path.addLine(to: point) }
                path.closeSubpath()
                context.fill(path, with: .color(.red.opacity(0.2)))
                context.stroke(path, with: .color(.red.opacity(brightness)), lineWidth: max(1, lineWidth * 0.5))
            }

            if pattern == .projectorID {
                let identifier = "\(output.name)  ·  \(output.id.uuidString.prefix(8))"
                context.draw(Text(identifier).font(.system(size: max(18, min(size.width, size.height) * 0.045), weight: .heavy, design: .rounded))
                    .foregroundColor(.white), at: CGPoint(x: size.width / 2, y: size.height / 2))
            }
        }
        .allowsHitTesting(false)
    }
}
