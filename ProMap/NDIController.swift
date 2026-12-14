import Combine
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Network

enum LocalNetworkPermissionStatus: Equatable {
    case notChecked
    case checking
    case allowed(serviceCount: Int)
    case denied
    case waiting(String)
    case failed(String)

    var title: String {
        switch self {
        case .notChecked: "Not checked"
        case .checking: "Checking local network access…"
        case .allowed: "Bonjour access is available"
        case .denied: "Local Network access is blocked"
        case .waiting: "Waiting for network connectivity"
        case .failed: "Local Network check failed"
        }
    }

    var detail: String {
        switch self {
        case .notChecked:
            "Run a Bonjour check to request access from macOS if it has not been decided yet."
        case .checking:
            "ProMap is starting an NDI Bonjour browse. Accept the macOS prompt if it appears."
        case .allowed(let serviceCount):
            serviceCount == 0
                ? "Bonjour browsing is permitted; no NDI services are visible right now."
                : "Bonjour browsing is permitted; \(serviceCount) NDI service\(serviceCount == 1 ? "" : "s") visible."
        case .denied:
            "Enable ProMap under System Settings → Privacy & Security → Local Network, then check again."
        case .waiting(let message):
            "Bonjour cannot browse yet: \(message)"
        case .failed(let message):
            "Bonjour browse failed: \(message)"
        }
    }

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    var isDenied: Bool {
        if case .denied = self { return true }
        return false
    }
}

struct NDISourceChoice: Identifiable, Equatable {
    var name: String
    var url: String
    var id: String { "\(name)|\(url)" }
}

final class NDIController: ObservableObject {
    @Published private(set) var status = "NDI is disabled"
    @Published private(set) var sources: [NDISourceChoice] = []
    @Published private(set) var isConnected = false
    @Published private(set) var resolution = "—"
    @Published private(set) var frameRate = "—"
    @Published private(set) var hasAlpha = false
    @Published private(set) var runtimeAvailable = false
    @Published private(set) var hasVideoFrame = false
    @Published private(set) var previewSource: NDISourceChoice?
    @Published private(set) var previewStatus = "Choose an NDI source to preview"
    @Published private(set) var previewResolution = "—"
    @Published private(set) var previewImage: CGImage?
    @Published private(set) var previewHasVideoFrame = false
    @Published private(set) var receiverDiagnostics = "Receiver idle"
    @Published private(set) var previewDiagnostics = "Preview idle"
    @Published private(set) var localNetworkPermissionStatus = LocalNetworkPermissionStatus.notChecked
    @Published private(set) var localNetworkNDIServiceCount = 0

    private let discoveryQueue = DispatchQueue(label: "org.promap.ndi.discovery", qos: .utility)
    private let receiverQueue = DispatchQueue(label: "org.promap.ndi.receiver", qos: .userInitiated)
    private let previewQueue = DispatchQueue(label: "org.promap.ndi.preview", qos: .userInitiated)
    private let localNetworkPermissionQueue = DispatchQueue(label: "org.promap.local-network-permission", qos: .utility)
    private let frameLock = NSLock()
    private let receiverGenerationLock = NSLock()
    private let previewGenerationLock = NSLock()
    private let previewCIContext = CIContext(options: [.useSoftwareRenderer: false])
    private var finder: UnsafeMutableRawPointer?
    private var discoveryTimer: DispatchSourceTimer?
    private var discoveryGeneration = 0
    private var localNetworkProbeGeneration = 0
    private var localNetworkBrowser: NWBrowser?
    private var receiver: UnsafeMutableRawPointer?
    private var receiverGeneration = 0
    private var previewReceiver: UnsafeMutableRawPointer?
    private var previewGeneration = 0
    private var isEnabled = false
    private var configuredExtraIPs = ""
    private var currentName = ""
    private var currentURL = ""
    private var currentHighestBandwidth = true
    private var latestFrame: CVPixelBuffer?
    private var pixelBufferPool: CVPixelBufferPool?
    private var pixelBufferPoolDimensions: (width: Int32, height: Int32)?
    private var lastFrameTime = Date.distantPast

    var estimatedFrameBufferBytes: UInt64 {
        frameLock.lock()
        defer { frameLock.unlock() }
        guard let latestFrame else { return 0 }
        return UInt64(CVPixelBufferGetBytesPerRow(latestFrame)) * UInt64(CVPixelBufferGetHeight(latestFrame))
    }

    func checkLocalNetworkPermissionIfNeeded() {
        guard case .notChecked = localNetworkPermissionStatus else { return }
        requestLocalNetworkPermission()
    }

    func requestLocalNetworkPermission() {
        localNetworkProbeGeneration &+= 1
        let generation = localNetworkProbeGeneration
        localNetworkPermissionStatus = .checking
        localNetworkNDIServiceCount = 0

        let previousBrowser = localNetworkBrowser
        localNetworkBrowser = nil
        previousBrowser?.cancel()

        let browser = NWBrowser(
            for: .bonjour(type: "_ndi._tcp", domain: nil),
            using: .tcp
        )
        browser.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                guard let self, self.localNetworkProbeGeneration == generation else { return }
                self.updateLocalNetworkPermissionStatus(for: state)
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async {
                guard let self, self.localNetworkProbeGeneration == generation else { return }
                self.localNetworkNDIServiceCount = results.count
                if self.localNetworkPermissionStatus.isAllowed {
                    self.localNetworkPermissionStatus = .allowed(serviceCount: results.count)
                }
            }
        }
        localNetworkBrowser = browser
        browser.start(queue: localNetworkPermissionQueue)
    }

    private func updateLocalNetworkPermissionStatus(for state: NWBrowser.State) {
        switch state {
        case .setup:
            localNetworkPermissionStatus = .checking
        case .ready:
            localNetworkPermissionStatus = .allowed(serviceCount: localNetworkNDIServiceCount)
        case .waiting(let error):
            localNetworkPermissionStatus = Self.isLocalNetworkPermissionDenied(error)
                ? .denied : .waiting(error.localizedDescription)
        case .failed(let error):
            localNetworkPermissionStatus = Self.isLocalNetworkPermissionDenied(error)
                ? .denied : .failed(error.localizedDescription)
        case .cancelled:
            break
        @unknown default:
            localNetworkPermissionStatus = .failed("Unknown Bonjour browser state")
        }
    }

    private static func isLocalNetworkPermissionDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error {
            // Apple documents DNSServiceErr_PolicyDenied (-65570) as the
            // Bonjour signal that Local Network access has been denied.
            return Int(code) == -65_570
        }
        return false
    }

    func configure(enabled: Bool, extraIPs: String = "") {
        guard enabled != isEnabled || extraIPs != configuredExtraIPs else { return }
        let wasEnabled = isEnabled
        isEnabled = enabled
        configuredExtraIPs = extraIPs
        guard enabled else {
            stop()
            status = "NDI is disabled"
            return
        }
        let initialization = ProMapNDIInitialize()
        guard initialization == 1 else {
            runtimeAvailable = false
            status = String(cString: ProMapNDIStatusMessage(initialization))
            return
        }
        if wasEnabled {
            stop()
            isEnabled = true
        }
        let normalizedExtraIPs = extraIPs.trimmingCharacters(in: .whitespacesAndNewlines)
        discoveryQueue.async { [weak self] in self?.startDiscovery(extraIPs: normalizedExtraIPs) }
    }

    func connect(name: String, url: String = "", highestBandwidth: Bool = true) {
        guard isEnabled else {
            status = "Enable NDI in Settings first"
            return
        }
        guard currentName != name || currentURL != url || currentHighestBandwidth != highestBandwidth else { return }
        let generation = advanceReceiverGeneration()
        currentName = name
        currentURL = url
        currentHighestBandwidth = highestBandwidth
        isConnected = false
        hasVideoFrame = false
        resolution = "—"
        frameRate = "—"
        hasAlpha = false
        status = "Connecting to \(name)…"
        receiverDiagnostics = "Creating receiver for \(name)"
        frameLock.lock()
        latestFrame = nil
        lastFrameTime = .distantPast
        frameLock.unlock()
        receiverQueue.async { [weak self] in
            guard let self else { return }
            if let receiver = self.receiver {
                ProMapNDIReceiverDestroy(receiver)
                self.receiver = nil
            }
            guard self.isReceiverGenerationCurrent(generation) else { return }
            let created: UnsafeMutableRawPointer? = name.withCString { namePointer in
                if url.isEmpty {
                    return ProMapNDIReceiverCreate(namePointer, nil, highestBandwidth ? 1 : 0)
                }
                return url.withCString { urlPointer in
                    ProMapNDIReceiverCreate(namePointer, urlPointer, highestBandwidth ? 1 : 0)
                }
            }
            guard let created else {
                DispatchQueue.main.async {
                    guard self.isReceiverGenerationCurrent(generation) else { return }
                    self.status = "NDI receiver could not be created"
                    self.receiverDiagnostics = "Receiver creation failed for \(name)"
                }
                return
            }
            self.receiver = created
            DispatchQueue.main.async {
                guard self.isReceiverGenerationCurrent(generation) else { return }
                self.receiverDiagnostics = "Receiver created for \(name); waiting for video"
            }
            self.captureLoop(receiver: created, generation: generation, sourceName: name)
        }
    }

    func frame(fallback: NDIFallback) -> CVPixelBuffer? {
        let isTransportConnected = isConnected
        frameLock.lock()
        defer { frameLock.unlock() }
        guard let latestFrame else { return nil }
        // Keep rendering the most recent frame through a brief NDI transport
        // reconnect. FreeShow can take a moment to re-advertise its source,
        // while the last decoded frame is still a valid surface input.
        let frameIsRecent = Date().timeIntervalSince(lastFrameTime) < 2.5
        if isTransportConnected || frameIsRecent || fallback == .holdLastFrame { return latestFrame }
        return nil
    }

    func preview(_ source: NDISourceChoice, highestBandwidth: Bool = true) {
        guard isEnabled else {
            previewStatus = "Enable NDI in Settings to preview sources"
            return
        }
        if previewSource?.id == source.id {
            stopPreview()
            return
        }

        let generation = advancePreviewGeneration()
        previewSource = source
        previewStatus = "Connecting to \(source.name)…"
        previewResolution = "—"
        previewImage = nil
        previewHasVideoFrame = false
        previewDiagnostics = "Creating preview receiver for \(source.name)"
        previewQueue.async { [weak self] in
            guard let self else { return }
            if let receiver = self.previewReceiver {
                ProMapNDIReceiverDestroy(receiver)
                self.previewReceiver = nil
            }
            guard self.isPreviewGenerationCurrent(generation) else { return }
            let created: UnsafeMutableRawPointer? = source.name.withCString { namePointer in
                if source.url.isEmpty {
                    return ProMapNDIReceiverCreate(namePointer, nil, highestBandwidth ? 1 : 0)
                }
                return source.url.withCString { urlPointer in
                    ProMapNDIReceiverCreate(namePointer, urlPointer, highestBandwidth ? 1 : 0)
                }
            }
            guard let created else {
                DispatchQueue.main.async {
                    guard self.isPreviewGenerationCurrent(generation) else { return }
                    self.previewStatus = "Could not create an NDI receiver for \(source.name)"
                    self.previewDiagnostics = "Preview receiver creation failed for \(source.name)"
                }
                return
            }
            self.previewReceiver = created
            DispatchQueue.main.async {
                guard self.isPreviewGenerationCurrent(generation) else { return }
                self.previewDiagnostics = "Preview receiver created for \(source.name); waiting for video"
            }
            self.previewCaptureLoop(receiver: created, generation: generation, sourceName: source.name)
        }
    }

    func stopPreview() {
        _ = advancePreviewGeneration()
        previewSource = nil
        previewStatus = "Choose an NDI source to preview"
        previewResolution = "—"
        previewImage = nil
        previewHasVideoFrame = false
        previewDiagnostics = "Preview stopped"
        previewQueue.async { [weak self] in
            guard let self else { return }
            if let receiver = self.previewReceiver { ProMapNDIReceiverDestroy(receiver) }
            self.previewReceiver = nil
        }
    }

    func disconnectReceiver() {
        guard !currentName.isEmpty else { return }
        _ = advanceReceiverGeneration()
        currentName = ""
        currentURL = ""
        isConnected = false
        hasVideoFrame = false
        resolution = "—"
        frameRate = "—"
        hasAlpha = false
        let remainsEnabled = isEnabled
        receiverQueue.async { [weak self] in
            guard let self else { return }
            if let receiver = self.receiver { ProMapNDIReceiverDestroy(receiver) }
            self.receiver = nil
            self.frameLock.lock()
            self.latestFrame = nil
            self.lastFrameTime = .distantPast
            self.frameLock.unlock()
            DispatchQueue.main.async {
                self.status = remainsEnabled ? "NDI ready · no active input" : "NDI is disabled"
            }
        }
    }

    func stop() {
        isEnabled = false
        stopPreview()
        _ = advanceReceiverGeneration()
        currentName = ""
        currentURL = ""
        isConnected = false
        hasVideoFrame = false
        resolution = "—"
        frameRate = "—"
        hasAlpha = false
        discoveryQueue.async { [weak self] in
            guard let self else { return }
            self.discoveryGeneration &+= 1
            self.discoveryTimer?.cancel()
            self.discoveryTimer = nil
            if let finder = self.finder { ProMapNDIFindDestroy(finder) }
            self.finder = nil
        }
        receiverQueue.async { [weak self] in
            guard let self else { return }
            if let receiver = self.receiver { ProMapNDIReceiverDestroy(receiver) }
            self.receiver = nil
            self.frameLock.lock()
            self.latestFrame = nil
            self.lastFrameTime = .distantPast
            self.frameLock.unlock()
            DispatchQueue.main.async {
                self.sources = []
            }
        }
    }

    private func startDiscovery(extraIPs: String) {
        let result = ProMapNDIInitialize()
        guard result == 1 else {
            let message = String(cString: ProMapNDIStatusMessage(result))
            DispatchQueue.main.async {
                self.runtimeAvailable = false
                self.status = message
            }
            return
        }
        discoveryGeneration &+= 1
        let generation = discoveryGeneration
        let finder = extraIPs.isEmpty
            ? ProMapNDIFindCreate()
            : extraIPs.withCString { ProMapNDIFindCreateWithExtraIPs($0) }
        guard let finder else {
            DispatchQueue.main.async {
                self.runtimeAvailable = true
                self.status = "NDI runtime ready; discovery could not start"
            }
            return
        }
        self.finder = finder
        let timer = DispatchSource.makeTimerSource(queue: discoveryQueue)
        timer.schedule(deadline: .now(), repeating: .seconds(2), leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self, self.discoveryGeneration == generation, let finder = self.finder else { return }
            _ = ProMapNDIFindWaitForSources(finder, 500)
            let count = max(0, ProMapNDIFindCopySources(finder))
            var found: [NDISourceChoice] = []
            if count > 0 {
                for index in 0..<count {
                    guard let namePointer = ProMapNDIFindSourceNameAt(UInt32(index)) else { continue }
                    let name = String(cString: namePointer)
                    let url = ProMapNDIFindSourceURLAt(UInt32(index)).map(String.init(cString:)) ?? ""
                    found.append(NDISourceChoice(name: name, url: url))
                }
            }
            ProMapNDIFreeCopiedSources()
            DispatchQueue.main.async {
                self.runtimeAvailable = true
                self.sources = found
                if !found.contains(where: { $0.name == self.currentName }) && !self.currentName.isEmpty {
                    if !self.isConnected {
                        self.status = "Waiting for \(self.currentName) to reconnect…"
                    }
                } else if self.currentName.isEmpty {
                    self.status = "NDI ready · \(found.count) source\(found.count == 1 ? "" : "s") found"
                }
            }
        }
        discoveryTimer = timer
        timer.resume()
        DispatchQueue.main.async {
            self.runtimeAvailable = true
            self.status = "NDI ready · discovering sources"
        }
    }

    private func captureLoop(receiver: UnsafeMutableRawPointer, generation: Int, sourceName: String) {
        var lastUIUpdate = Date.distantPast
        var latestResolution = "—"
        var latestFrameRate = "—"
        var latestHasAlpha = false
        var capturedVideoFrames = 0
        var convertedVideoFrames = 0
        var conversionFailures = 0
        var lastCaptureResult: Int32 = 0
        while isReceiverGenerationCurrent(generation) {
            var video = ProMapNDIVideoFrame()
            var handle: UnsafeMutableRawPointer?
            let result = ProMapNDIReceiverCapture(receiver, &video, &handle, 100)
            lastCaptureResult = result
            if result == 1, let handle {
                capturedVideoFrames += 1
                if isReceiverGenerationCurrent(generation),
                   let pixelBuffer = copyVideoFrame(video, into: &pixelBufferPool, dimensions: &pixelBufferPoolDimensions) {
                    convertedVideoFrames += 1
                    frameLock.lock()
                    latestFrame = pixelBuffer
                    lastFrameTime = Date()
                    frameLock.unlock()
                    let fps = video.frameRateDenominator > 0
                        ? Double(video.frameRateNumerator) / Double(video.frameRateDenominator) : 0
                    latestResolution = "\(video.width) × \(video.height)"
                    latestFrameRate = fps > 0 ? String(format: "%.2f fps", fps) : "—"
                    latestHasAlpha = video.hasAlpha
                } else {
                    conversionFailures += 1
                }
                ProMapNDIReceiverFreeFrame(receiver, handle)
            }
            guard isReceiverGenerationCurrent(generation) else { break }

            let now = Date()
            guard now.timeIntervalSince(lastUIUpdate) > 0.5 else { continue }
            lastUIUpdate = now
            let connectionCount = ProMapNDIReceiverConnectionCount(receiver)
            frameLock.lock()
            let hasFrame = latestFrame != nil
            let frameIsFresh = hasFrame && now.timeIntervalSince(lastFrameTime) < 2.5
            frameLock.unlock()
            let connected = frameIsFresh || connectionCount > 0
            let status: String
            if frameIsFresh {
                status = "Receiving \(sourceName)"
            } else if connected && hasFrame {
                status = "Connected to \(sourceName) · holding last frame"
            } else if connected {
                status = "Connected to \(sourceName) · waiting for video"
            } else {
                status = "Waiting for \(sourceName) to reconnect…"
            }
            let displayedResolution = hasFrame ? latestResolution : "—"
            let displayedFrameRate = hasFrame ? latestFrameRate : "—"
            let displayedHasAlpha = hasFrame && latestHasAlpha
            let diagnostics = "connections \(connectionCount) · video \(capturedVideoFrames) · converted \(convertedVideoFrames) · failures \(conversionFailures) · last result \(lastCaptureResult)"
            DispatchQueue.main.async {
                guard self.isReceiverGenerationCurrent(generation) else { return }
                if self.isConnected != connected { self.isConnected = connected }
                if self.hasVideoFrame != hasFrame { self.hasVideoFrame = hasFrame }
                if self.resolution != displayedResolution { self.resolution = displayedResolution }
                if self.frameRate != displayedFrameRate { self.frameRate = displayedFrameRate }
                if self.hasAlpha != displayedHasAlpha { self.hasAlpha = displayedHasAlpha }
                if self.receiverDiagnostics != diagnostics { self.receiverDiagnostics = diagnostics }
                if self.status != status { self.status = status }
            }
        }
        if self.receiver == receiver { self.receiver = nil }
        ProMapNDIReceiverDestroy(receiver)
    }

    private func advanceReceiverGeneration() -> Int {
        receiverGenerationLock.lock()
        defer { receiverGenerationLock.unlock() }
        receiverGeneration &+= 1
        return receiverGeneration
    }

    private func isReceiverGenerationCurrent(_ generation: Int) -> Bool {
        receiverGenerationLock.lock()
        defer { receiverGenerationLock.unlock() }
        return receiverGeneration == generation
    }

    private func advancePreviewGeneration() -> Int {
        previewGenerationLock.lock()
        defer { previewGenerationLock.unlock() }
        previewGeneration &+= 1
        return previewGeneration
    }

    private func isPreviewGenerationCurrent(_ generation: Int) -> Bool {
        previewGenerationLock.lock()
        defer { previewGenerationLock.unlock() }
        return previewGeneration == generation
    }

    private func previewCaptureLoop(receiver: UnsafeMutableRawPointer, generation: Int, sourceName: String) {
        var previewPool: CVPixelBufferPool?
        var previewPoolDimensions: (width: Int32, height: Int32)?
        var latestFrameTime = Date.distantPast
        var latestResolution = "—"
        var lastImageUpdate = Date.distantPast
        var lastStatusUpdate = Date.distantPast
        var capturedVideoFrames = 0
        var convertedVideoFrames = 0
        var conversionFailures = 0
        var lastCaptureResult: Int32 = 0

        while isPreviewGenerationCurrent(generation) {
            var video = ProMapNDIVideoFrame()
            var handle: UnsafeMutableRawPointer?
            let result = ProMapNDIReceiverCapture(receiver, &video, &handle, 100)
            lastCaptureResult = result
            if result == 1, let handle {
                capturedVideoFrames += 1
                if isPreviewGenerationCurrent(generation),
                   let pixelBuffer = copyVideoFrame(video, into: &previewPool, dimensions: &previewPoolDimensions) {
                    convertedVideoFrames += 1
                    let now = Date()
                    latestFrameTime = now
                    latestResolution = "\(video.width) × \(video.height)"
                    if now.timeIntervalSince(lastImageUpdate) >= 0.12,
                       let image = makePreviewImage(from: pixelBuffer) {
                        lastImageUpdate = now
                        let displayedResolution = latestResolution
                        DispatchQueue.main.async {
                            guard self.isPreviewGenerationCurrent(generation) else { return }
                            self.previewImage = image
                            self.previewHasVideoFrame = true
                            self.previewResolution = displayedResolution
                            self.previewStatus = "Receiving live frames from \(sourceName)"
                        }
                    }
                } else {
                    conversionFailures += 1
                }
                ProMapNDIReceiverFreeFrame(receiver, handle)
            }

            guard isPreviewGenerationCurrent(generation) else { break }
            let now = Date()
            guard now.timeIntervalSince(lastStatusUpdate) >= 0.5 else { continue }
            lastStatusUpdate = now
            let connectionCount = ProMapNDIReceiverConnectionCount(receiver)
            let frameIsFresh = now.timeIntervalSince(latestFrameTime) < 2.5
            let connected = frameIsFresh || connectionCount > 0
            let status = frameIsFresh
                ? "Receiving live frames from \(sourceName)"
                : (connected ? "Connected to \(sourceName) · waiting for video" : "Connecting to \(sourceName)…")
            let diagnostics = "connections \(connectionCount) · video \(capturedVideoFrames) · converted \(convertedVideoFrames) · failures \(conversionFailures) · last result \(lastCaptureResult)"
            DispatchQueue.main.async {
                guard self.isPreviewGenerationCurrent(generation) else { return }
                self.previewStatus = status
                self.previewDiagnostics = diagnostics
                if !frameIsFresh { self.previewResolution = "—" }
            }
        }
        if self.previewReceiver == receiver { self.previewReceiver = nil }
        ProMapNDIReceiverDestroy(receiver)
    }

    private func makePreviewImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let scale = min(CGFloat(1), min(CGFloat(640) / image.extent.width, CGFloat(360) / image.extent.height))
        let scaledImage = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return previewCIContext.createCGImage(scaledImage, from: scaledImage.extent.integral)
    }

    private func copyVideoFrame(_ frame: ProMapNDIVideoFrame,
                                into pool: inout CVPixelBufferPool?,
                                dimensions: inout (width: Int32, height: Int32)?) -> CVPixelBuffer? {
        guard frame.width > 0, frame.height > 0, frame.width <= 8192, frame.height <= 8192,
              frame.stride >= frame.width * 4, let data = frame.data else { return nil }
        if pool == nil || dimensions?.width != frame.width || dimensions?.height != frame.height {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: Int(frame.width),
                kCVPixelBufferHeightKey: Int(frame.height),
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferMetalCompatibilityKey: true
            ]
            var newPool: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &newPool) == kCVReturnSuccess else {
                pool = nil
                dimensions = nil
                return nil
            }
            pool = newPool
            dimensions = (frame.width, frame.height)
        }
        var output: CVPixelBuffer?
        guard let pool,
              CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess,
              let output else { return nil }
        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let destination = CVPixelBufferGetBaseAddress(output) else { return nil }
        let targetStride = CVPixelBufferGetBytesPerRow(output)
        for row in 0..<Int(frame.height) {
            let destinationRow = destination.advanced(by: row * targetStride)
            memcpy(destinationRow,
                   UnsafeRawPointer(data).advanced(by: row * Int(frame.stride)),
                   min(targetStride, Int(frame.width) * 4))
            if !frame.hasAlpha {
                // NDIlib_recv_color_format_BGRX_BGRA returns BGRX for sources
                // without alpha. The X byte is padding, not transparency; set
                // it opaque before exposing the data as a BGRA pixel buffer.
                let destinationBytes = destinationRow.assumingMemoryBound(to: UInt8.self)
                for pixel in 0..<Int(frame.width) {
                    destinationBytes[pixel * 4 + 3] = 255
                }
            }
        }
        return output
    }
}
