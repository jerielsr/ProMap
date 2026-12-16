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
            "ProMap requests local-network access at startup when NDI is enabled."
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
    private static let maximumFramePoolBytes: UInt64 = 512 * 1_024 * 1_024
    private static let maximumFramePoolBuffers = 8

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
    private let previewImageUpdateLock = NSLock()
    private let previewCIContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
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
    private var currentPreviewHighestBandwidth = true
    private var reconnectAfterNetworkAccess = false
    private var pendingPreviewImage: CGImage?
    private var pendingPreviewResolution: String?
    private var pendingPreviewSourceName: String?
    private var pendingPreviewGeneration: Int?
    private var previewImageUpdateScheduled = false
    private var latestFrame: CVPixelBuffer?
    private var latestFrameHasAlpha = false
    private var pixelBufferPool: CVPixelBufferPool?
    private var pixelBufferPoolDimensions: (width: Int32, height: Int32)?
    private var pixelBufferPoolAllocationThreshold = 0
    private var lastFrameTime = Date.distantPast

    var estimatedFrameBufferBytes: UInt64 {
        frameLock.lock()
        defer { frameLock.unlock() }
        guard let latestFrame else { return 0 }
        return UInt64(CVPixelBufferGetBytesPerRow(latestFrame)) * UInt64(CVPixelBufferGetHeight(latestFrame))
    }

    func checkLocalNetworkPermissionIfNeeded() {
        guard case .notChecked = localNetworkPermissionStatus else { return }
        // If the permission prompt is accepted, rebuild an active receiver that
        // may have started before local-network access became available.
        reconnectAfterNetworkAccess = true
        requestLocalNetworkPermission()
    }

    func requestLocalNetworkPermission() {
        localNetworkProbeGeneration &+= 1
        let generation = localNetworkProbeGeneration
        localNetworkPermissionStatus = .checking
        localNetworkNDIServiceCount = 0
        AppEventLog.shared.record("NDI", "Starting Local Network permission check for Bonjour service _ndi._tcp")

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
                let previousCount = self.localNetworkNDIServiceCount
                self.localNetworkNDIServiceCount = results.count
                if self.localNetworkPermissionStatus.isAllowed {
                    self.localNetworkPermissionStatus = .allowed(serviceCount: results.count)
                }
                if previousCount != results.count {
                    AppEventLog.shared.record("NDI", "Local Network Bonjour browse found \(results.count) NDI service(s)")
                }
            }
        }
        localNetworkBrowser = browser
        browser.start(queue: localNetworkPermissionQueue)
    }

    func requestLocalNetworkPermissionAndReconnect() {
        reconnectAfterNetworkAccess = true
        requestLocalNetworkPermission()
    }

    private func updateLocalNetworkPermissionStatus(for state: NWBrowser.State) {
        let previousStatus = localNetworkPermissionStatus
        switch state {
        case .setup:
            localNetworkPermissionStatus = .checking
        case .ready:
            localNetworkPermissionStatus = .allowed(serviceCount: localNetworkNDIServiceCount)
            if reconnectAfterNetworkAccess || (!currentName.isEmpty && !isConnected) {
                reconnectAfterNetworkAccess = false
                reconnectActiveReceivers()
            }
        case .waiting(let error):
            let denied = Self.isLocalNetworkPermissionDenied(error)
            localNetworkPermissionStatus = denied ? .denied : .waiting(error.localizedDescription)
            if denied { reconnectAfterNetworkAccess = false }
        case .failed(let error):
            localNetworkPermissionStatus = Self.isLocalNetworkPermissionDenied(error)
                ? .denied : .failed(error.localizedDescription)
            reconnectAfterNetworkAccess = false
        case .cancelled:
            break
        @unknown default:
            localNetworkPermissionStatus = .failed("Unknown Bonjour browser state")
        }
        if localNetworkPermissionStatus != previousStatus {
            AppEventLog.shared.record("NDI", "Local Network permission state: \(localNetworkPermissionStatus.title) · \(localNetworkPermissionStatus.detail)")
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

    private func reconnectActiveReceivers() {
        if !currentName.isEmpty {
            let name = currentName
            let url = currentURL
            let highestBandwidth = currentHighestBandwidth
            currentName = ""
            connect(name: name, url: url, highestBandwidth: highestBandwidth)
        }
        if let source = previewSource {
            let highestBandwidth = currentPreviewHighestBandwidth
            stopPreview()
            preview(source, highestBandwidth: highestBandwidth)
        }
    }

    func configure(enabled: Bool, extraIPs: String = "") {
        guard enabled != isEnabled || extraIPs != configuredExtraIPs else { return }
        let wasEnabled = isEnabled
        isEnabled = enabled
        configuredExtraIPs = extraIPs
        AppEventLog.shared.record("NDI", "Configuration changed: enabled=\(enabled), extra IPs configured=\(!extraIPs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)")
        guard enabled else {
            stop()
            status = "NDI is disabled"
            return
        }
        let initialization = ProMapNDIInitialize()
        guard initialization == 1 else {
            runtimeAvailable = false
            status = String(cString: ProMapNDIStatusMessage(initialization))
            AppEventLog.shared.record("NDI", "Runtime initialization failed: \(status)")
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
        AppEventLog.shared.record("NDI", "Starting program receiver for \(name); advertised URL present=\(!url.isEmpty); highest bandwidth=\(highestBandwidth)")
        frameLock.lock()
        latestFrame = nil
        latestFrameHasAlpha = false
        lastFrameTime = .distantPast
        frameLock.unlock()
        receiverQueue.async { [weak self] in
            self?.startReceiver(name: name, url: url, highestBandwidth: highestBandwidth,
                                generation: generation, retryAttempt: 0)
        }
    }

    private func startReceiver(name: String, url: String, highestBandwidth: Bool,
                               generation: Int, retryAttempt: Int) {
        guard isReceiverGenerationCurrent(generation) else { return }
        if let receiver {
            ProMapNDIReceiverDestroy(receiver)
            self.receiver = nil
        }

        // NDI source URLs can change when a sender restarts. Alternate between
        // the advertised URL and name-based discovery on retries so a stale
        // address does not leave the receiver waiting forever.
        let connectionURL = retryAttempt.isMultiple(of: 2) ? url : ""
        let created: UnsafeMutableRawPointer? = name.withCString { namePointer in
            guard !connectionURL.isEmpty else {
                return ProMapNDIReceiverCreate(namePointer, nil, highestBandwidth ? 1 : 0)
            }
            return connectionURL.withCString { urlPointer in
                ProMapNDIReceiverCreate(namePointer, urlPointer, highestBandwidth ? 1 : 0)
            }
        }
        guard let created else {
            AppEventLog.shared.record("NDI", "Program receiver creation failed for \(name) using \(connectionURL.isEmpty ? "source name" : "advertised URL")")
            scheduleReceiverRetry(name: name, url: url, highestBandwidth: highestBandwidth,
                                  generation: generation, retryAttempt: retryAttempt + 1,
                                  reason: "Receiver creation failed")
            return
        }

        receiver = created
        AppEventLog.shared.record("NDI", "Program receiver created for \(name) using \(connectionURL.isEmpty ? "source name" : "advertised URL"); waiting for video")
        DispatchQueue.main.async {
            guard self.isReceiverGenerationCurrent(generation) else { return }
            self.receiverDiagnostics = "Receiver created for \(name); waiting for video"
        }
        captureLoop(receiver: created, generation: generation, sourceName: name,
                    url: url, highestBandwidth: highestBandwidth, retryAttempt: retryAttempt)
    }

    private func scheduleReceiverRetry(name: String, url: String, highestBandwidth: Bool,
                                       generation: Int, retryAttempt: Int, reason: String) {
        guard isReceiverGenerationCurrent(generation) else { return }
        let delay = min(pow(2.0, Double(min(max(retryAttempt - 1, 0), 5))), 30)
        let delaySeconds = Int(delay)
        AppEventLog.shared.record("NDI", "Program receiver retry \(retryAttempt) for \(name) in \(delaySeconds)s: \(reason)")
        DispatchQueue.main.async {
            guard self.isReceiverGenerationCurrent(generation) else { return }
            self.status = "\(reason) · retrying in \(delaySeconds)s"
            self.receiverDiagnostics = "\(reason) · attempt \(retryAttempt)"
        }
        receiverQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.startReceiver(name: name, url: url, highestBandwidth: highestBandwidth,
                                generation: generation, retryAttempt: retryAttempt)
        }
    }

    func frame(fallback: NDIFallback) -> CVPixelBuffer? {
        frameWithAlpha(fallback: fallback)?.pixelBuffer
    }

    func frameWithAlpha(fallback: NDIFallback) -> (pixelBuffer: CVPixelBuffer, hasAlpha: Bool)? {
        let isTransportConnected = isConnected
        frameLock.lock()
        defer { frameLock.unlock() }
        guard let latestFrame else { return nil }
        // Keep rendering the most recent frame through a brief NDI transport
        // reconnect. FreeShow can take a moment to re-advertise its source,
        // while the last decoded frame is still a valid surface input.
        let frameIsRecent = Date().timeIntervalSince(lastFrameTime) < 2.5
        if isTransportConnected || frameIsRecent || fallback == .holdLastFrame {
            return (latestFrame, latestFrameHasAlpha)
        }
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

        currentPreviewHighestBandwidth = highestBandwidth
        let generation = advancePreviewGeneration()
        clearPendingPreviewImage()
        previewSource = source
        previewStatus = "Connecting to \(source.name)…"
        previewResolution = "—"
        previewImage = nil
        previewHasVideoFrame = false
        previewDiagnostics = "Creating preview receiver for \(source.name)"
        AppEventLog.shared.record("NDI", "Starting thumbnail preview receiver for \(source.name); advertised URL present=\(!source.url.isEmpty); highest bandwidth=\(highestBandwidth)")
        previewQueue.async { [weak self] in
            self?.startPreviewReceiver(source: source, highestBandwidth: highestBandwidth,
                                       generation: generation, retryAttempt: 0)
        }
    }

    private func startPreviewReceiver(source: NDISourceChoice, highestBandwidth: Bool,
                                      generation: Int, retryAttempt: Int) {
        guard isPreviewGenerationCurrent(generation) else { return }
        if let receiver = previewReceiver {
            ProMapNDIReceiverDestroy(receiver)
            previewReceiver = nil
        }

        // A sender can advertise a different URL after restarting. Try its
        // current URL first, then retry by source name through NDI discovery.
        let connectionURL = retryAttempt.isMultiple(of: 2) ? source.url : ""
        let created: UnsafeMutableRawPointer? = source.name.withCString { namePointer in
            guard !connectionURL.isEmpty else {
                return ProMapNDIReceiverCreate(namePointer, nil, highestBandwidth ? 1 : 0)
            }
            return connectionURL.withCString { urlPointer in
                ProMapNDIReceiverCreate(namePointer, urlPointer, highestBandwidth ? 1 : 0)
            }
        }
        guard let created else {
            AppEventLog.shared.record("NDI", "Thumbnail preview receiver creation failed for \(source.name) using \(connectionURL.isEmpty ? "source name" : "advertised URL")")
            schedulePreviewRetry(source: source, highestBandwidth: highestBandwidth,
                                 generation: generation, retryAttempt: retryAttempt + 1,
                                 reason: "Preview receiver creation failed")
            return
        }

        previewReceiver = created
        AppEventLog.shared.record("NDI", "Thumbnail preview receiver created for \(source.name) using \(connectionURL.isEmpty ? "source name" : "advertised URL")")
        DispatchQueue.main.async {
            guard self.isPreviewGenerationCurrent(generation) else { return }
            let route = connectionURL.isEmpty ? "source name" : "advertised URL"
            self.previewDiagnostics = "Preview receiver created via \(route); waiting for video"
        }
        previewCaptureLoop(receiver: created, generation: generation, source: source,
                           highestBandwidth: highestBandwidth, retryAttempt: retryAttempt)
    }

    private func schedulePreviewRetry(source: NDISourceChoice, highestBandwidth: Bool,
                                      generation: Int, retryAttempt: Int, reason: String) {
        guard isPreviewGenerationCurrent(generation) else { return }
        let delay = min(pow(2.0, Double(min(max(retryAttempt - 1, 0), 5))), 30)
        let delaySeconds = Int(delay)
        AppEventLog.shared.record("NDI", "Thumbnail preview retry \(retryAttempt) for \(source.name) in \(delaySeconds)s: \(reason)")
        DispatchQueue.main.async {
            guard self.isPreviewGenerationCurrent(generation) else { return }
            self.previewStatus = "\(reason) · retrying in \(delaySeconds)s"
            self.previewDiagnostics = "\(reason) · attempt \(retryAttempt)"
        }
        previewQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.startPreviewReceiver(source: source, highestBandwidth: highestBandwidth,
                                       generation: generation, retryAttempt: retryAttempt)
        }
    }

    func stopPreview() {
        _ = advancePreviewGeneration()
        clearPendingPreviewImage()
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
            self.latestFrameHasAlpha = false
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
            self.latestFrameHasAlpha = false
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

    private func captureLoop(receiver: UnsafeMutableRawPointer, generation: Int, sourceName: String,
                             url: String, highestBandwidth: Bool, retryAttempt: Int) {
        var lastUIUpdate = Date.distantPast
        var noConnectionSince: Date?
        var shouldRetryReceiver = false
        var currentRetryAttempt = retryAttempt
        var latestResolution = "—"
        var latestFrameRate = "—"
        var latestHasAlpha = false
        var capturedVideoFrames = 0
        var convertedVideoFrames = 0
        var conversionFailures = 0
        var poolExhaustions = 0
        var lastCaptureResult: Int32 = 0
        var didLogFirstFrame = false
        var lastLoggedStatus: String?
        while isReceiverGenerationCurrent(generation) {
            var video = ProMapNDIVideoFrame()
            var handle: UnsafeMutableRawPointer?
            let result = ProMapNDIReceiverCapture(receiver, &video, &handle, 100)
            lastCaptureResult = result
            if result == 1, let handle {
                autoreleasepool {
                    capturedVideoFrames += 1
                    if isReceiverGenerationCurrent(generation) {
                        var poolExhausted = false
                        if let pixelBuffer = copyVideoFrame(video, into: &pixelBufferPool,
                                                            dimensions: &pixelBufferPoolDimensions,
                                                            allocationThreshold: &pixelBufferPoolAllocationThreshold,
                                                            poolExhausted: &poolExhausted,
                                                            normalizeOpaqueAlpha: false) {
                            convertedVideoFrames += 1
                            if !didLogFirstFrame {
                                didLogFirstFrame = true
                                AppEventLog.shared.record("NDI", "Program receiver decoded first frame for \(sourceName): \(video.width)x\(video.height), stride=\(video.stride), FourCC=0x\(String(video.fourCC, radix: 16)), alpha=\(video.hasAlpha)")
                            }
                            frameLock.lock()
                            latestFrame = pixelBuffer
                            latestFrameHasAlpha = video.hasAlpha
                            lastFrameTime = Date()
                            frameLock.unlock()
                            noConnectionSince = nil
                            currentRetryAttempt = 0
                            let fps = video.frameRateDenominator > 0
                                ? Double(video.frameRateNumerator) / Double(video.frameRateDenominator) : 0
                            latestResolution = "\(video.width) × \(video.height)"
                            latestFrameRate = fps > 0 ? String(format: "%.2f fps", fps) : "—"
                            latestHasAlpha = video.hasAlpha
                        } else if poolExhausted {
                            poolExhaustions += 1
                            if poolExhaustions == 1 || poolExhaustions.isMultiple(of: 120) {
                                AppEventLog.shared.record("NDI", "Program receiver dropped frame: bounded pixel-buffer pool is full (\(poolExhaustions) drops); input=\(video.width)x\(video.height)")
                            }
                        } else {
                            conversionFailures += 1
                            if conversionFailures == 1 || conversionFailures.isMultiple(of: 120) {
                                AppEventLog.shared.record("NDI", "Program receiver frame conversion failed for \(sourceName); failures=\(conversionFailures), input=\(video.width)x\(video.height), stride=\(video.stride), data present=\(video.data != nil)")
                            }
                        }
                    }
                    ProMapNDIReceiverFreeFrame(receiver, handle)
                }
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
            if connected {
                noConnectionSince = nil
            } else {
                noConnectionSince = noConnectionSince ?? now
                if let noConnectionSince, now.timeIntervalSince(noConnectionSince) >= 12 {
                    shouldRetryReceiver = true
                    break
                }
            }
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
            let diagnostics = "connections \(connectionCount) · video \(capturedVideoFrames) · converted \(convertedVideoFrames) · pool drops \(poolExhaustions) · failures \(conversionFailures) · last result \(lastCaptureResult)"
            if status != lastLoggedStatus {
                lastLoggedStatus = status
                AppEventLog.shared.record("NDI", "Program receiver state: \(status); connections=\(connectionCount), captured=\(capturedVideoFrames), converted=\(convertedVideoFrames), failures=\(conversionFailures), capture result=\(lastCaptureResult)")
            }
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
        if shouldRetryReceiver, isReceiverGenerationCurrent(generation) {
            scheduleReceiverRetry(name: sourceName, url: url, highestBandwidth: highestBandwidth,
                                  generation: generation, retryAttempt: currentRetryAttempt + 1,
                                  reason: "No NDI connection or video")
        }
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

    private func previewCaptureLoop(receiver: UnsafeMutableRawPointer, generation: Int,
                                    source: NDISourceChoice, highestBandwidth: Bool,
                                    retryAttempt: Int) {
        var previewPool: CVPixelBufferPool?
        var previewPoolDimensions: (width: Int32, height: Int32)?
        var previewPoolAllocationThreshold = 0
        var latestFrameTime = Date.distantPast
        var noConnectionSince: Date?
        var shouldRetryReceiver = false
        var currentRetryAttempt = retryAttempt
        var latestResolution = "—"
        var lastImageUpdate = Date.distantPast
        var lastStatusUpdate = Date.distantPast
        var capturedVideoFrames = 0
        var convertedVideoFrames = 0
        var conversionFailures = 0
        var poolExhaustions = 0
        var lastCaptureResult: Int32 = 0
        var didLogFirstFrame = false
        var lastLoggedStatus: String?

        while isPreviewGenerationCurrent(generation) {
            var video = ProMapNDIVideoFrame()
            var handle: UnsafeMutableRawPointer?
            let result = ProMapNDIReceiverCapture(receiver, &video, &handle, 100)
            lastCaptureResult = result
            if result == 1, let handle {
                autoreleasepool {
                    capturedVideoFrames += 1
                    if isPreviewGenerationCurrent(generation) {
                        var poolExhausted = false
                        if let pixelBuffer = copyVideoFrame(video, into: &previewPool,
                                                            dimensions: &previewPoolDimensions,
                                                            allocationThreshold: &previewPoolAllocationThreshold,
                                                            poolExhausted: &poolExhausted) {
                            convertedVideoFrames += 1
                            if !didLogFirstFrame {
                                didLogFirstFrame = true
                                AppEventLog.shared.record("NDI", "Thumbnail preview decoded first frame for \(source.name): \(video.width)x\(video.height), stride=\(video.stride), FourCC=0x\(String(video.fourCC, radix: 16)), alpha=\(video.hasAlpha)")
                            }
                            let now = Date()
                            latestFrameTime = now
                            noConnectionSince = nil
                            currentRetryAttempt = 0
                            latestResolution = "\(video.width) × \(video.height)"
                            if now.timeIntervalSince(lastImageUpdate) >= 0.12,
                               let image = makePreviewImage(from: pixelBuffer) {
                                lastImageUpdate = now
                                enqueuePreviewImage(image, resolution: latestResolution,
                                                    sourceName: source.name, generation: generation)
                            }
                        } else if poolExhausted {
                            poolExhaustions += 1
                            if poolExhaustions == 1 || poolExhaustions.isMultiple(of: 120) {
                                AppEventLog.shared.record("NDI", "Thumbnail preview dropped frame: bounded pixel-buffer pool is full (\(poolExhaustions) drops); input=\(video.width)x\(video.height)")
                            }
                        } else {
                            conversionFailures += 1
                            if conversionFailures == 1 || conversionFailures.isMultiple(of: 120) {
                                AppEventLog.shared.record("NDI", "Thumbnail preview frame conversion failed for \(source.name); failures=\(conversionFailures), input=\(video.width)x\(video.height), stride=\(video.stride), data present=\(video.data != nil)")
                            }
                        }
                    }
                    ProMapNDIReceiverFreeFrame(receiver, handle)
                }
            }

            guard isPreviewGenerationCurrent(generation) else { break }
            let now = Date()
            guard now.timeIntervalSince(lastStatusUpdate) >= 0.5 else { continue }
            lastStatusUpdate = now
            let connectionCount = ProMapNDIReceiverConnectionCount(receiver)
            let frameIsFresh = now.timeIntervalSince(latestFrameTime) < 2.5
            let connected = frameIsFresh || connectionCount > 0
            if connected {
                noConnectionSince = nil
            } else {
                noConnectionSince = noConnectionSince ?? now
                if let noConnectionSince, now.timeIntervalSince(noConnectionSince) >= 12 {
                    shouldRetryReceiver = true
                    break
                }
            }
            let status = frameIsFresh
                ? "Receiving live frames from \(source.name)"
                : (connected ? "Connected to \(source.name) · waiting for video" : "Connecting to \(source.name)…")
            let diagnostics = "connections \(connectionCount) · video \(capturedVideoFrames) · converted \(convertedVideoFrames) · pool drops \(poolExhaustions) · failures \(conversionFailures) · last result \(lastCaptureResult)"
            if status != lastLoggedStatus {
                lastLoggedStatus = status
                AppEventLog.shared.record("NDI", "Thumbnail preview state: \(status); connections=\(connectionCount), captured=\(capturedVideoFrames), converted=\(convertedVideoFrames), failures=\(conversionFailures), capture result=\(lastCaptureResult)")
            }
            DispatchQueue.main.async {
                guard self.isPreviewGenerationCurrent(generation) else { return }
                self.previewStatus = status
                self.previewDiagnostics = diagnostics
                if !frameIsFresh { self.previewResolution = "—" }
            }
        }
        if self.previewReceiver == receiver { self.previewReceiver = nil }
        ProMapNDIReceiverDestroy(receiver)
        if shouldRetryReceiver, isPreviewGenerationCurrent(generation) {
            schedulePreviewRetry(source: source, highestBandwidth: highestBandwidth,
                                 generation: generation, retryAttempt: currentRetryAttempt + 1,
                                 reason: "No NDI connection or video")
        }
    }

    private func enqueuePreviewImage(_ image: CGImage, resolution: String,
                                     sourceName: String, generation: Int) {
        previewImageUpdateLock.lock()
        pendingPreviewImage = image
        pendingPreviewResolution = resolution
        pendingPreviewSourceName = sourceName
        pendingPreviewGeneration = generation
        let shouldScheduleUpdate = !previewImageUpdateScheduled
        if shouldScheduleUpdate { previewImageUpdateScheduled = true }
        previewImageUpdateLock.unlock()

        guard shouldScheduleUpdate else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.previewImageUpdateLock.lock()
            let latestImage = self.pendingPreviewImage
            let latestResolution = self.pendingPreviewResolution
            let latestSourceName = self.pendingPreviewSourceName
            let latestGeneration = self.pendingPreviewGeneration
            self.pendingPreviewImage = nil
            self.pendingPreviewResolution = nil
            self.pendingPreviewSourceName = nil
            self.pendingPreviewGeneration = nil
            self.previewImageUpdateScheduled = false
            self.previewImageUpdateLock.unlock()

            guard let latestImage, let latestResolution, let latestSourceName, let latestGeneration,
                  self.isPreviewGenerationCurrent(latestGeneration) else { return }
            self.previewImage = latestImage
            self.previewHasVideoFrame = true
            self.previewResolution = latestResolution
            self.previewStatus = "Receiving live frames from \(latestSourceName)"
        }
    }

    private func clearPendingPreviewImage() {
        previewImageUpdateLock.lock()
        pendingPreviewImage = nil
        pendingPreviewResolution = nil
        pendingPreviewSourceName = nil
        pendingPreviewGeneration = nil
        previewImageUpdateLock.unlock()
    }

    private func makePreviewImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let scale = min(CGFloat(1), min(CGFloat(640) / image.extent.width, CGFloat(360) / image.extent.height))
        let scaledImage = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return previewCIContext.createCGImage(scaledImage, from: scaledImage.extent.integral)
    }

    private func copyVideoFrame(_ frame: ProMapNDIVideoFrame,
                                into pool: inout CVPixelBufferPool?,
                                dimensions: inout (width: Int32, height: Int32)?,
                                allocationThreshold: inout Int,
                                poolExhausted: inout Bool,
                                normalizeOpaqueAlpha: Bool = true) -> CVPixelBuffer? {
        poolExhausted = false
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
                allocationThreshold = 0
                return nil
            }
            pool = newPool
            dimensions = (frame.width, frame.height)
            let approximateFrameBytes = UInt64(frame.width) * UInt64(frame.height) * 4
            let budgetBasedLimit = Int(Self.maximumFramePoolBytes / max(approximateFrameBytes, 1))
            allocationThreshold = max(2, min(Self.maximumFramePoolBuffers, budgetBasedLimit))
        }
        var output: CVPixelBuffer?
        guard let pool else { return nil }
        let auxiliaryAttributes: [CFString: Any] = [
            kCVPixelBufferPoolAllocationThresholdKey: allocationThreshold
        ]
        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, pool, auxiliaryAttributes as CFDictionary, &output
        )
        guard result == kCVReturnSuccess, let output else {
            poolExhausted = result == kCVReturnWouldExceedAllocationThreshold
            return nil
        }
        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let destination = CVPixelBufferGetBaseAddress(output) else { return nil }
        let targetStride = CVPixelBufferGetBytesPerRow(output)
        for row in 0..<Int(frame.height) {
            let destinationRow = destination.advanced(by: row * targetStride)
            memcpy(destinationRow,
                   UnsafeRawPointer(data).advanced(by: row * Int(frame.stride)),
                   min(targetStride, Int(frame.width) * 4))
            if normalizeOpaqueAlpha && !frame.hasAlpha {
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
