import AppKit
import SwiftUI

@MainActor
final class ProjectionWindowManager: ObservableObject {
    @Published private(set) var openOutputIDs = Set<UUID>()
    @Published private(set) var status = "No projector windows open"

    private let project: ProjectStore
    private let deck: MediaDeck
    private let ndi: NDIController
    private var windows: [UUID: NSWindow] = [:]
    private var wasOpenBeforeDisconnect = Set<UUID>()

    init(project: ProjectStore, deck: MediaDeck, ndi: NDIController) {
        self.project = project
        self.deck = deck
        self.ndi = ndi
        NotificationCenter.default.addObserver(self, selector: #selector(displayConfigurationChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func openAssignedOutputs() {
        var opened = 0
        for output in project.document.outputs where output.isEnabled {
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
            guard windows[output.id] == nil else { continue }
            let root = OutputWindowRoot(project: project, deck: deck, ndi: ndi, outputID: output.id)
            let window = NSWindow(contentRect: nativeScreen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: root)
            window.backgroundColor = NSColor.black
            window.isOpaque = true
            window.ignoresMouseEvents = true
            window.isRestorable = false
            window.hidesOnDeactivate = false
            window.level = NSWindow.Level.screenSaver
            window.collectionBehavior = NSWindow.CollectionBehavior.canJoinAllSpaces
                .union(.fullScreenAuxiliary).union(.stationary).union(.ignoresCycle)
            window.setFrame(nativeScreen.frame, display: true)
            window.orderFrontRegardless()
            windows[output.id] = window
            openOutputIDs.insert(output.id)
            opened += 1
        }
        if opened > 0 { status = "\(openOutputIDs.count) projector window\(openOutputIDs.count == 1 ? "" : "s") active" }
        else if openOutputIDs.isEmpty, status.hasPrefix("No projector") { status = "Assign a physical display in Settings → Outputs" }
    }

    func closeOutput(_ id: UUID) {
        windows[id]?.orderOut(nil)
        windows[id]?.close()
        windows[id] = nil
        openOutputIDs.remove(id)
        status = openOutputIDs.isEmpty ? "No projector windows open" : "\(openOutputIDs.count) projector window(s) active"
    }

    func closeAll() {
        for id in Array(windows.keys) { closeOutput(id) }
    }

    @objc private func displayConfigurationChanged() {
        let connected = Set(project.physicalDisplays.map(\.id))
        let assigned = Dictionary(uniqueKeysWithValues: project.document.outputs.map { ($0.id, $0.displayID) })
        for (outputID, window) in Array(windows) {
            guard let displayID = assigned[outputID] ?? nil, !connected.contains(displayID) else { continue }
            wasOpenBeforeDisconnect.insert(outputID)
            window.orderOut(nil)
            window.close()
            windows[outputID] = nil
            openOutputIDs.remove(outputID)
            status = "Projector disconnected — output configuration retained"
        }
        for (outputID, window) in windows {
            guard let displayID = assigned[outputID] ?? nil, connected.contains(displayID),
                  let screen = screen(withID: displayID) else { continue }
            window.setFrame(screen.frame, display: true)
        }
        if project.document.settings.autoReconnectDisplays {
            let ready = wasOpenBeforeDisconnect.filter { id in
                guard let displayID = assigned[id] ?? nil else { return false }
                return connected.contains(displayID)
            }
            if !ready.isEmpty {
                wasOpenBeforeDisconnect.subtract(ready)
                openAssignedOutputs()
            }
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

private struct OutputWindowRoot: View {
    let project: ProjectStore
    let deck: MediaDeck
    let ndi: NDIController
    let outputID: UUID

    var body: some View {
        ZStack {
            MetalOutputView(project: project, deck: deck, ndi: ndi, outputID: outputID,
                            frameRate: project.document.settings.outputFrameRate, isPreview: false)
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

            for mask in project.document.globalExclusions where mask.isEnabled {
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
