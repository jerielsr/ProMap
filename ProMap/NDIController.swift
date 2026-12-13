import AVFoundation
import Combine
import CoreVideo
import Foundation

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

    private let discoveryQueue = DispatchQueue(label: "org.promap.ndi.discovery", qos: .utility)
    private let receiverQueue = DispatchQueue(label: "org.promap.ndi.receiver", qos: .userInitiated)
    private let frameLock = NSLock()
    private let receiverGenerationLock = NSLock()
    private var finder: UnsafeMutableRawPointer?
    private var discoveryTimer: DispatchSourceTimer?
    private var discoveryGeneration = 0
    private var receiver: UnsafeMutableRawPointer?
    private var receiverGeneration = 0
    private var isEnabled = false
    private var configuredExtraIPs = ""
    private var currentName = ""
    private var currentURL = ""
    private var currentHighestBandwidth = true
    private var latestFrame: CVPixelBuffer?
    private var lastFrameTime = Date.distantPast
    private let audioOutput = NDIPlaybackAudio()

    var estimatedFrameBufferBytes: UInt64 {
        frameLock.lock()
        defer { frameLock.unlock() }
        guard let latestFrame else { return 0 }
        return UInt64(CVPixelBufferGetBytesPerRow(latestFrame)) * UInt64(CVPixelBufferGetHeight(latestFrame))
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
        status = "Connecting to \(name)…"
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
                DispatchQueue.main.async { self.status = "NDI receiver could not be created" }
                return
            }
            self.receiver = created
            self.captureLoop(receiver: created, generation: generation, sourceName: name)
        }
    }

    func frame(fallback: NDIFallback) -> CVPixelBuffer? {
        frameLock.lock()
        defer { frameLock.unlock() }
        if Date().timeIntervalSince(lastFrameTime) < 2.5, let latestFrame { return latestFrame }
        if fallback == .holdLastFrame { return latestFrame }
        return nil
    }

    func setAudioEnabled(_ enabled: Bool) {
        audioOutput.setEnabled(enabled)
    }

    func disconnectReceiver() {
        guard !currentName.isEmpty else { return }
        _ = advanceReceiverGeneration()
        currentName = ""
        currentURL = ""
        let remainsEnabled = isEnabled
        receiverQueue.async { [weak self] in
            guard let self else { return }
            if let receiver = self.receiver { ProMapNDIReceiverDestroy(receiver) }
            self.receiver = nil
            self.frameLock.lock()
            self.latestFrame = nil
            self.lastFrameTime = .distantPast
            self.frameLock.unlock()
            self.audioOutput.setEnabled(false)
            DispatchQueue.main.async {
                self.isConnected = false
                self.status = remainsEnabled ? "NDI ready · no active input" : "NDI is disabled"
            }
        }
    }

    func stop() {
        isEnabled = false
        _ = advanceReceiverGeneration()
        currentName = ""
        currentURL = ""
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
            self.audioOutput.setEnabled(false)
            if let receiver = self.receiver { ProMapNDIReceiverDestroy(receiver) }
            self.receiver = nil
            self.frameLock.lock()
            self.latestFrame = nil
            self.lastFrameTime = .distantPast
            self.frameLock.unlock()
            DispatchQueue.main.async {
                self.isConnected = false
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
                    self.status = "Waiting for \(self.currentName) to reconnect…"
                    self.isConnected = false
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
        while isReceiverGenerationCurrent(generation) {
            var video = ProMapNDIVideoFrame()
            var audio = ProMapNDIAudioFrame()
            var handle: UnsafeMutableRawPointer?
            let result = ProMapNDIReceiverCapture(receiver, &video, &audio, &handle, 100)
            if result == 1, let handle {
                if let pixelBuffer = Self.copyVideoFrame(video) {
                    frameLock.lock()
                    latestFrame = pixelBuffer
                    lastFrameTime = Date()
                    frameLock.unlock()
                    let now = Date()
                    if now.timeIntervalSince(lastUIUpdate) > 0.5 {
                        lastUIUpdate = now
                        let fps = video.frameRateDenominator > 0
                            ? Double(video.frameRateNumerator) / Double(video.frameRateDenominator) : 0
                        DispatchQueue.main.async {
                            guard self.isReceiverGenerationCurrent(generation) else { return }
                            self.isConnected = true
                            self.resolution = "\(video.width) × \(video.height)"
                            self.frameRate = fps > 0 ? String(format: "%.2f fps", fps) : "—"
                            self.hasAlpha = video.hasAlpha
                            self.status = "Receiving \(sourceName)"
                        }
                    }
                }
                ProMapNDIReceiverFreeFrame(receiver, handle)
            } else if result == 2, let handle {
                audioOutput.enqueue(audio)
                ProMapNDIReceiverFreeFrame(receiver, handle)
            }
            frameLock.lock()
            let stale = Date().timeIntervalSince(lastFrameTime) > 2.5
            frameLock.unlock()
            if stale && Date().timeIntervalSince(lastUIUpdate) > 1 {
                lastUIUpdate = Date()
                DispatchQueue.main.async {
                    guard self.isReceiverGenerationCurrent(generation) else { return }
                    self.isConnected = false
                    self.status = "Waiting for \(sourceName) to reconnect…"
                }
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

    private static func copyVideoFrame(_ frame: ProMapNDIVideoFrame) -> CVPixelBuffer? {
        guard frame.width > 0, frame.height > 0, frame.width <= 8192, frame.height <= 8192,
              frame.stride >= frame.width * 4, let data = frame.data else { return nil }
        var output: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, Int(frame.width), Int(frame.height),
                                  kCVPixelFormatType_32BGRA, attributes as CFDictionary, &output) == kCVReturnSuccess,
              let output else { return nil }
        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let destination = CVPixelBufferGetBaseAddress(output) else { return nil }
        let targetStride = CVPixelBufferGetBytesPerRow(output)
        for row in 0..<Int(frame.height) {
            memcpy(destination.advanced(by: row * targetStride),
                   UnsafeRawPointer(data).advanced(by: row * Int(frame.stride)),
                   min(targetStride, Int(frame.width) * 4))
        }
        return output
    }
}

private final class NDIPlaybackAudio {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
    private let audioQueue = DispatchQueue(label: "org.promap.ndi.audio", qos: .userInitiated)
    private let enabledLock = NSLock()
    private var requestedEnabled = false
    private var isPlaybackEnabled = false
    private var queuedBuffers = 0

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        engine.mainMixerNode.outputVolume = 1
    }

    func setEnabled(_ value: Bool) {
        enabledLock.lock()
        requestedEnabled = value
        enabledLock.unlock()
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.isPlaybackEnabled = value
            if value {
                do {
                    if !self.engine.isRunning { try self.engine.start() }
                    if !self.player.isPlaying { self.player.play() }
                } catch {
                    self.isPlaybackEnabled = false
                    NSLog("ProMap NDI audio could not start: %@", error.localizedDescription)
                }
            } else {
                self.player.stop()
                self.queuedBuffers = 0
            }
        }
    }

    func enqueue(_ frame: ProMapNDIAudioFrame) {
        enabledLock.lock()
        let shouldPlay = requestedEnabled
        enabledLock.unlock()
        guard shouldPlay, frame.isFloatPlanar, let data = frame.data,
              frame.sampleRate >= 8_000, frame.sampleRate <= 192_000,
              frame.channelCount > 0, frame.channelCount <= 32,
              frame.sampleCount > 0, frame.sampleCount <= 16_384,
              frame.channelStride >= frame.sampleCount * Int32(MemoryLayout<Float>.size),
              let outputBuffer = makeOutputBuffer(frame, data: UnsafeRawPointer(data)) else { return }
        audioQueue.async { [weak self] in
            guard let self, self.isPlaybackEnabled, self.queuedBuffers < 8 else { return }
            self.queuedBuffers += 1
            self.player.scheduleBuffer(outputBuffer) { [weak self] in
                self?.audioQueue.async { [weak self] in
                    guard let self else { return }
                    self.queuedBuffers = max(0, self.queuedBuffers - 1)
                }
            }
            if !self.player.isPlaying { self.player.play() }
        }
    }

    private func makeOutputBuffer(_ frame: ProMapNDIAudioFrame, data: UnsafeRawPointer) -> AVAudioPCMBuffer? {
        let sourceCount = Int(frame.sampleCount)
        let outputCount = Int((Double(sourceCount) * 48_000 / Double(frame.sampleRate)).rounded())
        guard outputCount > 0, outputCount <= 32_768,
              let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(outputCount)),
              let outputChannels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(outputCount)
        let raw = data
        let channelCount = Int(frame.channelCount)
        let stride = Int(frame.channelStride)
        let left = raw.assumingMemoryBound(to: Float.self)
        let right = raw.advanced(by: min(1, channelCount - 1) * stride).assumingMemoryBound(to: Float.self)
        for index in 0..<outputCount {
            let position = min(Double(index) * Double(frame.sampleRate) / 48_000, Double(sourceCount - 1))
            let first = min(Int(position), sourceCount - 1)
            let second = min(first + 1, sourceCount - 1)
            let fraction = Float(position - Double(first))
            let l = left[first] + (left[second] - left[first]) * fraction
            let r = right[first] + (right[second] - right[first]) * fraction
            outputChannels[0][index] = l.isFinite ? l : 0
            outputChannels[1][index] = r.isFinite ? r : 0
        }
        return buffer
    }
}
