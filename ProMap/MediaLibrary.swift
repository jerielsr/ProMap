import AppKit
import AVFoundation
import Combine
import CoreImage
import CoreGraphics
import CoreAudio
import Foundation
import ImageIO
import Metal
import MediaToolbox

/// Observes and delays a local AVPlayerItem's PCM audio before it reaches the
/// player. The processing callback reuses a preallocated ring buffer so it
/// does not allocate memory on the audio render thread.
private final class LocalVideoAudioTap {
    private final class State {
        private let settingsLock = NSLock()
        private var delayMilliseconds = 0.0
        private var meterValue = 0.0
        private var formatIsSupported = false
        private var sampleRate = 0.0
        private var channelCount = 0
        private var ringCapacity = 0
        private var ring: [Float] = []
        private var writeFrame = 0
        private let capabilityHandler: (Bool, String?) -> Void

        init(delayMilliseconds: Double, capabilityHandler: @escaping (Bool, String?) -> Void) {
            self.delayMilliseconds = delayMilliseconds
            self.capabilityHandler = capabilityHandler
        }

        var level: Double {
            settingsLock.lock()
            defer { settingsLock.unlock() }
            return meterValue
        }

        func setDelayMilliseconds(_ milliseconds: Double) {
            settingsLock.lock()
            delayMilliseconds = milliseconds
            settingsLock.unlock()
        }

        func prepare(format: AudioStreamBasicDescription, maxFrames: Int) -> Bool {
            let isFloat32PCM = format.mFormatID == kAudioFormatLinearPCM
                && format.mBitsPerChannel == 32
                && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            sampleRate = format.mSampleRate
            channelCount = Int(format.mChannelsPerFrame)
            formatIsSupported = isFloat32PCM && sampleRate > 0 && channelCount > 0
            let maxDelayFrames = Int(sampleRate * 0.5)
            ringCapacity = max(1, maxDelayFrames + max(1, maxFrames) + 1)
            ring = formatIsSupported ? Array(repeating: 0, count: ringCapacity * channelCount) : []
            writeFrame = 0
            settingsLock.lock()
            meterValue = 0
            settingsLock.unlock()
            let supported = formatIsSupported
            DispatchQueue.main.async {
                self.capabilityHandler(supported, supported ? nil : "This audio format can't be metered or delayed by ProMap.")
            }
            return formatIsSupported
        }

        func reset() {
            if !ring.isEmpty { ring.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
            writeFrame = 0
        }

        func process(_ audioBuffers: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
            guard formatIsSupported, frameCount > 0, ringCapacity > 0 else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(audioBuffers)
            var totalSamples = 0
            var sumSquares = 0.0
            var channelOffset = 0
            settingsLock.lock()
            let delayMilliseconds = self.delayMilliseconds
            settingsLock.unlock()
            let delayFrames = min(ringCapacity - 1, max(0, Int(delayMilliseconds * sampleRate / 1_000)))

            for frame in 0..<frameCount {
                let delayedFrame = (writeFrame - delayFrames + ringCapacity) % ringCapacity
                channelOffset = 0
                for buffer in buffers {
                    let channelsInBuffer = Int(buffer.mNumberChannels)
                    guard channelsInBuffer > 0,
                          channelOffset + channelsInBuffer <= channelCount,
                          let data = buffer.mData else {
                        channelOffset += channelsInBuffer
                        continue
                    }
                    let samples = data.assumingMemoryBound(to: Float.self)
                    let availableSampleCount = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                    let availableFrameCount = availableSampleCount / channelsInBuffer
                    guard frame < availableFrameCount else {
                        channelOffset += channelsInBuffer
                        continue
                    }
                    let frameOffset = frame * channelsInBuffer
                    for channel in 0..<channelsInBuffer {
                        let ringIndex = (channelOffset + channel) * ringCapacity
                        let rawInput = samples[frameOffset + channel]
                        let input = rawInput.isFinite ? rawInput : 0
                        let output: Float
                        if delayFrames == 0 {
                            output = input
                        } else {
                            output = ring[ringIndex + delayedFrame]
                        }
                        ring[ringIndex + writeFrame] = input
                        samples[frameOffset + channel] = output
                        let value = Double(output)
                        sumSquares += value * value
                        totalSamples += 1
                    }
                    channelOffset += channelsInBuffer
                }
                writeFrame = (writeFrame + 1) % ringCapacity
            }

            let rms = totalSamples > 0 ? sqrt(sumSquares / Double(totalSamples)) : 0
            settingsLock.lock()
            meterValue = min(max(rms, 0), 1)
            settingsLock.unlock()
        }
    }

    private let state: State
    private var audioMix: AVAudioMix?
    private let capabilityHandler: (Bool, String?) -> Void

    init(delayMilliseconds: Double, capabilityHandler: @escaping (Bool, String?) -> Void) {
        self.capabilityHandler = capabilityHandler
        state = State(delayMilliseconds: delayMilliseconds, capabilityHandler: capabilityHandler)
    }

    var level: Double { state.level }

    func setDelayMilliseconds(_ milliseconds: Double) {
        state.setDelayMilliseconds(milliseconds)
    }

    func install(on item: AVPlayerItem, asset: AVAsset) {
        asset.loadValuesAsynchronously(forKeys: ["tracks"]) { [weak self, weak item] in
            guard let self, let item else { return }
            var error: NSError?
            guard asset.statusOfValue(forKey: "tracks", error: &error) == .loaded,
                  let track = asset.tracks(withMediaType: .audio).first else {
                DispatchQueue.main.async { self.capabilityHandler(false, "No audio track was found in this file.") }
                return
            }

            var tap: MTAudioProcessingTap?
            let retainedState = Unmanaged.passRetained(self.state)
            var callbacks = MTAudioProcessingTapCallbacks(
                version: kMTAudioProcessingTapCallbacksVersion_0,
                clientInfo: retainedState.toOpaque(),
                init: { _, clientInfo, tapStorageOut in tapStorageOut.pointee = clientInfo },
                finalize: { tap in
                    let storage = MTAudioProcessingTapGetStorage(tap)
                    Unmanaged<State>.fromOpaque(storage).release()
                },
                prepare: { tap, maxFrames, processingFormat in
                    let storage = MTAudioProcessingTapGetStorage(tap)
                    let state = Unmanaged<State>.fromOpaque(storage).takeUnretainedValue()
                    _ = state.prepare(format: processingFormat.pointee, maxFrames: Int(maxFrames))
                },
                unprepare: { _ in },
                process: { tap, numberFrames, tapFlags, bufferList, numberFramesOut, flagsOut in
                    let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferList, flagsOut, nil, numberFramesOut)
                    guard status == noErr else {
                        numberFramesOut.pointee = 0
                        return
                    }
                    let storage = MTAudioProcessingTapGetStorage(tap)
                    let state = Unmanaged<State>.fromOpaque(storage).takeUnretainedValue()
                    if tapFlags & kMTAudioProcessingTapFlag_StartOfStream != 0 { state.reset() }
                    state.process(bufferList, frameCount: Int(numberFramesOut.pointee))
                }
            )
            let status = MTAudioProcessingTapCreate(
                kCFAllocatorDefault,
                &callbacks,
                kMTAudioProcessingTapCreationFlag_PreEffects,
                &tap
            )
            guard status == noErr, let tap else {
                retainedState.release()
                DispatchQueue.main.async { self.capabilityHandler(false, "ProMap couldn't process this file's audio format.") }
                return
            }

            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [parameters]
            DispatchQueue.main.async {
                self.audioMix = mix
                item.audioMix = mix
                self.capabilityHandler(true, nil)
            }
        }
    }
}

enum MediaImportError: LocalizedError {
    case unsupportedFile(URL)
    case unreadableImage(URL)
    case cannotConfigureCaptureDevice(String)
    case cannotConfigureNDIDevice(String)
    case cannotConfigureSyphonDevice(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFile(let url):
            return "\(url.lastPathComponent) is not a supported image or video file."
        case .unreadableImage(let url):
            return "ProMap could not decode \(url.lastPathComponent)."
        case .cannotConfigureCaptureDevice(let name):
            return "ProMap could not start video capture from \(name)."
        case .cannotConfigureNDIDevice(let name):
            return "ProMap could not connect to the NDI source \(name). Check that it is online and that the NDI runtime is installed."
        case .cannotConfigureSyphonDevice(let name):
            return "ProMap could not connect to the Syphon server \(name). Check that it is still running."
        }
    }
}

struct CapturedVideoFrame {
    let pixelBuffer: CVPixelBuffer
    let sequence: UInt64
    let width: Int
    let height: Int
    let framesPerSecond: Double?
    let hasAlpha: Bool

    init(pixelBuffer: CVPixelBuffer, sequence: UInt64, framesPerSecond: Double? = nil, hasAlpha: Bool = true) {
        self.pixelBuffer = pixelBuffer
        self.sequence = sequence
        width = CVPixelBufferGetWidth(pixelBuffer)
        height = CVPixelBufferGetHeight(pixelBuffer)
        self.framesPerSecond = framesPerSecond.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.hasAlpha = hasAlpha
    }
}

struct CaptureFormatOption: Identifiable, Equatable {
    let width: Int32
    let height: Int32
    let framesPerSecond: Int

    var id: String { "\(width)x\(height)@\(framesPerSecond)" }
    var title: String { "\(width) × \(height) · \(framesPerSecond) fps" }
}

struct AudioOutputDevice: Identifiable, Equatable {
    let uniqueID: String
    let name: String

    var id: String { uniqueID }

    static func availableDevices() -> [AudioOutputDevice] {
        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var deviceIDs = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        let readStatus = deviceIDs.withUnsafeMutableBufferPointer { buffer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddress,
                0,
                nil,
                &dataSize,
                buffer.baseAddress!
            )
        }
        guard readStatus == noErr else { return [] }

        return deviceIDs.compactMap { deviceID in
            guard Self.hasOutputStreams(deviceID),
                  let uniqueID = Self.stringProperty(kAudioDevicePropertyDeviceUID, deviceID: deviceID),
                  let name = Self.stringProperty(kAudioObjectPropertyName, deviceID: deviceID) else { return nil }
            return AudioOutputDevice(uniqueID: uniqueID, name: name)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func deviceID(uniqueID: String) -> AudioDeviceID? {
        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return nil }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        let result = deviceIDs.withUnsafeMutableBufferPointer { buffer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, 0, nil, &dataSize, buffer.baseAddress!)
        }
        guard result == noErr else { return nil }
        return deviceIDs.first { Self.stringProperty(kAudioDevicePropertyDeviceUID, deviceID: $0) == uniqueID }
    }

    static func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, deviceID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString?
        var dataSize = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { valuePointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, valuePointer)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }

    private static func hasOutputStreams(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= MemoryLayout<AudioBufferList>.size else { return false }
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, storage) == noErr else { return false }
        return storage.assumingMemoryBound(to: AudioBufferList.self).pointee.mNumberBuffers > 0
    }
}

private final class CaptureFrameStore: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let lock = NSLock()
    private var latestFrame: CapturedVideoFrame?
    private var sequence: UInt64 = 0

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.lock()
        sequence &+= 1
        latestFrame = CapturedVideoFrame(pixelBuffer: pixelBuffer, sequence: sequence)
        lock.unlock()
    }

    func snapshot() -> CapturedVideoFrame? {
        lock.lock()
        defer { lock.unlock() }
        return latestFrame
    }

    func clear() {
        lock.lock()
        latestFrame = nil
        lock.unlock()
    }
}

final class MediaSource: ObservableObject, Identifiable {
    enum Kind {
        case image
        case video
        case capture
        case ndi
        case syphon
        case generator
    }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "gif"]
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]
    static let supportedExtensions = Array(imageExtensions.union(videoExtensions)).sorted()

    let id = UUID()
    let url: URL
    let kind: Kind
    let image: CGImage?
    let player: AVPlayer?
    let videoOutput: AVPlayerItemVideoOutput?
    private(set) var captureSession: AVCaptureSession?
    let captureDeviceID: String?
    let captureDeviceName: String?
    let ndiSourceName: String?
    private let ndiSourceReference: String?
    let syphonSourceName: String?
    private let syphonSourceReference: String?
    let ndiFallbackMode: NDIFallbackMode?
    private(set) var ndiFallbackMediaSource: MediaSource?
    @Published private(set) var generator: VisualGenerator?
    private(set) var captureDevice: AVCaptureDevice?
    private(set) var captureFormatOptions: [CaptureFormatOption]
    private let captureFrameStore: CaptureFrameStore?
    private let ndiReceiver: NDIReceiver?
    private let syphonReceiver: SyphonReceiver?

    @Published private(set) var isPlaying = false
    @Published private(set) var isLooping = false
    @Published private(set) var playbackRange = VideoPlaybackRange()
    @Published private(set) var playbackTimeSeconds = 0.0
    @Published private(set) var playbackDurationSeconds = 0.0
    @Published private(set) var playbackRate = 1.0
    @Published private(set) var isAudioMuted = true
    @Published private(set) var audioVolume = 1.0
    @Published private(set) var audioDelayMilliseconds = 0.0
    @Published private(set) var audioMeterLevel = 0.0
    @Published private(set) var isAudioDelaySupported = true
    @Published private(set) var audioDelayStatusMessage: String?
    private var masterAudioVolume = 1.0
    private var localVideoAudioTap: LocalVideoAudioTap?
    private var playbackEndObserver: NSObjectProtocol?
    private var playbackProgressObserver: Any?
    private var isHandlingPlaybackBoundary = false
    @Published private(set) var isCaptureConnected = true
    @Published private(set) var captureFormatLabel = "Device Default"
    @Published private(set) var capturePreviewImage: NSImage?
    private var lastCapturePreviewSequence: UInt64 = 0
    private var isCapturePreviewProcessing = false
    private let capturePreviewLock = NSLock()

    private static let capturePreviewContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let capturePreviewQueue = DispatchQueue(label: "ProMap.capture-preview", qos: .utility)

    var title: String { captureDeviceName ?? ndiSourceName ?? syphonSourceName ?? generator?.title ?? url.deletingPathExtension().lastPathComponent }
    var fileExtension: String { kind == .capture || kind == .ndi || kind == .syphon ? "LIVE" : (kind == .generator ? "GEN" : url.pathExtension.uppercased()) }
    var reference: String {
        if let ndiSourceReference { return ndiSourceReference }
        if let syphonSourceReference { return syphonSourceReference }
        if let generator { return generator.reference }
        guard let captureDeviceID else { return url.standardizedFileURL.path }
        return Self.captureReference(forDeviceID: captureDeviceID)
    }
    var latestCaptureFrame: CapturedVideoFrame? { captureFrameStore?.snapshot() ?? ndiReceiver?.snapshot() ?? syphonReceiver?.snapshot() }
    var isShowingNDIFallbackMedia: Bool {
        kind == .ndi && !isCaptureConnected && ndiFallbackMode == .fallbackMedia && ndiFallbackMediaSource != nil
    }
    var liveInputMetadata: String {
        guard let frame = latestCaptureFrame else { return isCaptureConnected ? "Waiting for video" : "No signal" }
        let size = "\(frame.width) × \(frame.height)"
        guard let framesPerSecond = frame.framesPerSecond else { return size }
        return "\(size) · \(framesPerSecond.formatted(.number.precision(.fractionLength(0...2)))) fps"
    }
    private static func availableCaptureFormats(for captureDevice: AVCaptureDevice) -> [CaptureFormatOption] {
        let commonRates = [24, 25, 30, 50, 60]
        var seen = Set<String>()
        return captureDevice.formats.flatMap { format -> [CaptureFormatOption] in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let supportedRates = commonRates.filter { rate in
                format.videoSupportedFrameRateRanges.contains { range in
                    Double(rate) >= range.minFrameRate && Double(rate) <= range.maxFrameRate
                }
            }
            return supportedRates.compactMap { rate in
                let option = CaptureFormatOption(width: dimensions.width, height: dimensions.height, framesPerSecond: rate)
                return seen.insert(option.id).inserted ? option : nil
            }
        }
        .sorted { lhs, rhs in
            if lhs.width * lhs.height != rhs.width * rhs.height { return lhs.width * lhs.height < rhs.width * rhs.height }
            return lhs.framesPerSecond < rhs.framesPerSecond
        }
    }

    static func captureReference(forDeviceID deviceID: String) -> String {
        let encodedID = Data(deviceID.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "capture://\(encodedID)"
    }

    init(url: URL, monitorLocalVideoAudio: Bool = true) throws {
        let fileExtension = url.pathExtension.lowercased()
        self.url = url

        if Self.imageExtensions.contains(fileExtension) {
            guard
                let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
                let decodedImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
            else {
                throw MediaImportError.unreadableImage(url)
            }

            kind = .image
            image = decodedImage
            player = nil
            videoOutput = nil
            captureSession = nil
            captureDeviceID = nil
            captureDeviceName = nil
            ndiSourceName = nil
            ndiSourceReference = nil
            syphonSourceName = nil
            syphonSourceReference = nil
            ndiFallbackMode = nil
            generator = nil
            captureDevice = nil
            captureFormatOptions = []
            captureFrameStore = nil
            ndiReceiver = nil
            syphonReceiver = nil
        } else if Self.videoExtensions.contains(fileExtension) {
            let delayKey = Self.videoAudioPreferenceKey(for: url)
            let item = AVPlayerItem(url: url)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            item.add(output)
            let videoPlayer = AVPlayer(playerItem: item)
            videoPlayer.isMuted = true

            kind = .video
            image = nil
            player = videoPlayer
            videoOutput = output
            captureSession = nil
            captureDeviceID = nil
            captureDeviceName = nil
            ndiSourceName = nil
            ndiSourceReference = nil
            syphonSourceName = nil
            syphonSourceReference = nil
            ndiFallbackMode = nil
            generator = nil
            captureDevice = nil
            captureFormatOptions = []
            captureFrameStore = nil
            ndiReceiver = nil
            syphonReceiver = nil
            isLooping = UserDefaults.standard.bool(forKey: Self.videoLoopPreferenceKey(for: url))
            if let rangeData = UserDefaults.standard.data(forKey: Self.videoPlaybackRangePreferenceKey(for: url)),
               let savedRange = try? JSONDecoder().decode(VideoPlaybackRange.self, from: rangeData) {
                playbackRange = savedRange
            }
            let savedPlaybackRate = UserDefaults.standard.object(forKey: Self.videoPlaybackRatePreferenceKey(for: url)) as? Double ?? 1
            playbackRate = min(max(savedPlaybackRate.isFinite ? savedPlaybackRate : 1, 0.25), 2)
            playbackEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                guard let self, self.player != nil else { return }
                guard self.isPlaying else { return }
                self.handlePlaybackBoundary()
            }
            item.asset.loadValuesAsynchronously(forKeys: ["duration"]) { [weak self, weak item] in
                guard let self, let item else { return }
                var error: NSError?
                guard item.asset.statusOfValue(forKey: "duration", error: &error) == .loaded else { return }
                let duration = item.duration.seconds
                guard duration.isFinite, duration > 0 else { return }
                DispatchQueue.main.async {
                    self.playbackDurationSeconds = duration
                    self.setPlaybackRange(self.playbackRange.clamped(to: duration))
                }
            }
            if monitorLocalVideoAudio {
                let savedDelay = min(max(UserDefaults.standard.double(forKey: delayKey), 0), 500)
                audioDelayMilliseconds = savedDelay
                audioDelayStatusMessage = "Checking clip audio…"
                let audioTap = LocalVideoAudioTap(delayMilliseconds: savedDelay) { [weak self] supported, message in
                    self?.isAudioDelaySupported = supported
                    self?.audioDelayStatusMessage = message
                }
                localVideoAudioTap = audioTap
                audioTap.install(on: item, asset: item.asset)
            }
        } else {
            throw MediaImportError.unsupportedFile(url)
        }
    }

    init(captureDevice: AVCaptureDevice) throws {
        guard let sourceURL = URL(string: Self.captureReference(forDeviceID: captureDevice.uniqueID)) else {
            throw MediaImportError.cannotConfigureCaptureDevice(captureDevice.localizedName)
        }
        url = sourceURL
        kind = .capture
        image = nil
        player = nil
        videoOutput = nil
        captureDeviceID = captureDevice.uniqueID
        captureDeviceName = captureDevice.localizedName
        ndiSourceName = nil
        ndiSourceReference = nil
        syphonSourceName = nil
        syphonSourceReference = nil
        ndiFallbackMode = nil
        generator = nil
        self.captureDevice = captureDevice
        captureFormatOptions = Self.availableCaptureFormats(for: captureDevice)
        isCaptureConnected = captureDevice.isConnected

        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: captureDevice)
        let output = AVCaptureVideoDataOutput()
        let frameStore = CaptureFrameStore()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true

        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw MediaImportError.cannotConfigureCaptureDevice(captureDevice.localizedName)
        }
        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        output.setSampleBufferDelegate(frameStore, queue: DispatchQueue(label: "ProMap.capture.\(captureDevice.uniqueID)"))
        captureSession = session
        captureFrameStore = frameStore
        ndiReceiver = nil
        syphonReceiver = nil
        applySavedCaptureFormat()
        DispatchQueue.global(qos: .userInitiated).async {
            if !session.isRunning { session.startRunning() }
        }
    }

    init(ndiSource: NDISourceDescriptor) throws {
        guard let sourceURL = URL(string: ndiSource.reference) else {
            throw MediaImportError.cannotConfigureNDIDevice(ndiSource.name)
        }
        url = sourceURL
        kind = .ndi
        image = nil
        player = nil
        videoOutput = nil
        captureSession = nil
        captureDeviceID = nil
        captureDeviceName = nil
        ndiSourceName = ndiSource.name
        ndiSourceReference = ndiSource.reference
        syphonSourceName = nil
        syphonSourceReference = nil
        let fallbackMode = NDIFallbackMode(
            rawValue: UserDefaults.standard.string(forKey: "ndiFallbackMode") ?? "black"
        ) ?? .black
        ndiFallbackMode = fallbackMode
        if fallbackMode == .fallbackMedia,
           let path = UserDefaults.standard.string(forKey: "ndiFallbackMediaPath"),
           !path.isEmpty,
           Self.supportedExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()),
           FileManager.default.fileExists(atPath: path) {
            let fallbackSource = try? MediaSource(url: URL(fileURLWithPath: path), monitorLocalVideoAudio: false)
            ndiFallbackMediaSource = fallbackSource
            fallbackSource?.setLooping(true, persistPreference: false)
            fallbackSource?.setPlaybackRate(1, persistPreference: false)
            fallbackSource?.setPlaybackRange(VideoPlaybackRange(), persistPreference: false)
        } else {
            ndiFallbackMediaSource = nil
        }
        generator = nil
        captureDevice = nil
        captureFormatOptions = []
        captureFrameStore = nil
        syphonReceiver = nil
        isCaptureConnected = false

        let bandwidth = NDIReceiveBandwidth(
            rawValue: UserDefaults.standard.string(forKey: "ndiReceiveBandwidth") ?? "full"
        ) ?? .full
        let receiver = try NDIReceiver(source: ndiSource, bandwidth: bandwidth, fallbackMode: fallbackMode)
        ndiReceiver = receiver
        let defaults = UserDefaults.standard
        let muteKey = Self.ndiAudioPreferenceKey("muted", reference: ndiSource.reference)
        let volumeKey = Self.ndiAudioPreferenceKey("volume", reference: ndiSource.reference)
        let delayKey = Self.ndiAudioPreferenceKey("delay", reference: ndiSource.reference)
        restoreAudio(
            isMuted: defaults.object(forKey: muteKey) as? Bool ?? true,
            volume: defaults.object(forKey: volumeKey) as? Double ?? 1
        )
        setAudioDelayMilliseconds(defaults.double(forKey: delayKey))
        receiver.statusHandler = { [weak self] isConnected in
            guard let self else { return }
            self.isCaptureConnected = isConnected
            self.ndiFallbackMediaSource?.setFallbackPlaybackActive(!isConnected && fallbackMode == .fallbackMedia)
            if !isConnected && fallbackMode == .black { self.capturePreviewImage = nil }
        }
        ndiFallbackMediaSource?.setFallbackPlaybackActive(true)
    }

    init(syphonSource: SyphonSourceDescriptor, device: MTLDevice) throws {
        guard let sourceURL = URL(string: syphonSource.reference) else {
            throw MediaImportError.cannotConfigureSyphonDevice(syphonSource.displayName)
        }
        url = sourceURL
        kind = .syphon
        image = nil
        player = nil
        videoOutput = nil
        captureSession = nil
        captureDeviceID = nil
        captureDeviceName = nil
        ndiSourceName = nil
        ndiSourceReference = nil
        syphonSourceName = syphonSource.displayName
        syphonSourceReference = syphonSource.reference
        ndiFallbackMode = .black
        generator = nil
        captureDevice = nil
        captureFormatOptions = []
        captureFrameStore = nil
        ndiReceiver = nil
        isCaptureConnected = false

        let receiver = try SyphonReceiver(source: syphonSource, device: device)
        syphonReceiver = receiver
        receiver.statusHandler = { [weak self] isConnected in
            guard let self else { return }
            self.isCaptureConnected = isConnected
            if !isConnected { self.capturePreviewImage = nil }
        }
    }

    init(generator: VisualGenerator) {
        let configuration = generator.sanitized()
        self.generator = configuration
        url = URL(string: configuration.reference)!
        kind = .generator
        image = nil
        player = nil
        videoOutput = nil
        captureSession = nil
        captureDeviceID = nil
        captureDeviceName = nil
        ndiSourceName = nil
        ndiSourceReference = nil
            syphonSourceName = nil
            syphonSourceReference = nil
        ndiFallbackMode = nil
        captureDevice = nil
        captureFormatOptions = []
        captureFrameStore = nil
        ndiReceiver = nil
            syphonReceiver = nil
    }

    func updateGeneratorConfiguration(_ configuration: VisualGenerator) -> (oldReference: String, newReference: String)? {
        guard kind == .generator, let current = generator else { return nil }
        let updated = configuration.sanitized()
        guard current != updated else { return nil }
        let oldReference = current.reference
        generator = updated
        return (oldReference, updated.reference)
    }

    deinit {
        if let playbackEndObserver { NotificationCenter.default.removeObserver(playbackEndObserver) }
        stopPlaybackProgressObservation()
        stopCapture()
    }

    func togglePlayback() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            playbackTimeSeconds = max(player.currentTime().seconds, 0)
            stopPlaybackProgressObservation()
        } else {
            isPlaying = true
            let currentTime = player.currentTime().seconds
            let outPoint = playbackOutPointSeconds
            let startsOutsideRange = !currentTime.isFinite
                || currentTime < playbackRange.inPoint - 0.05
                || (outPoint > 0 && currentTime >= outPoint - 0.05)
            if startsOutsideRange {
                player.seek(to: CMTime(seconds: playbackRange.inPoint, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                    guard let self, finished, self.isPlaying else { return }
                    self.playbackTimeSeconds = self.playbackRange.inPoint
                    player.playImmediately(atRate: Float(self.playbackRate))
                }
            } else {
                player.playImmediately(atRate: Float(playbackRate))
            }
            startPlaybackProgressObservation()
        }
    }

    func setLooping(_ looping: Bool, persistPreference: Bool = true) {
        guard kind == .video, isLooping != looping else { return }
        isLooping = looping
        if persistPreference {
            UserDefaults.standard.set(looping, forKey: Self.videoLoopPreferenceKey(for: url))
        }
    }

    func setFallbackPlaybackActive(_ active: Bool) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.setFallbackPlaybackActive(active) }
            return
        }
        guard kind == .video, let player, isPlaying != active else { return }
        if active {
            setLooping(true, persistPreference: false)
            togglePlayback()
        } else {
            player.pause()
            isPlaying = false
            playbackTimeSeconds = max(player.currentTime().seconds, 0)
            stopPlaybackProgressObservation()
        }
    }

    var playbackOutPointSeconds: Double { playbackRange.outPoint ?? playbackDurationSeconds }

    func setPlaybackInPoint(_ seconds: Double) {
        guard kind == .video, seconds.isFinite else { return }
        let minimumGap = 1.0 / 600.0
        let currentOutPoint = playbackRange.outPoint
        let upperBound = currentOutPoint ?? (playbackDurationSeconds > 0 ? playbackDurationSeconds : seconds + minimumGap)
        let inPoint = min(max(seconds, 0), max(upperBound - minimumGap, 0))
        setPlaybackRange(VideoPlaybackRange(inPoint: inPoint, outPoint: currentOutPoint))
    }

    func setPlaybackOutPoint(_ seconds: Double) {
        guard kind == .video, seconds.isFinite else { return }
        let minimumGap = 1.0 / 600.0
        let start = playbackRange.inPoint
        let duration = playbackDurationSeconds
        var outPoint = max(seconds, start + minimumGap)
        if duration > 0 { outPoint = min(outPoint, duration) }
        let storedOutPoint = duration > 0 && outPoint >= duration - 0.0001 ? nil : outPoint
        setPlaybackRange(VideoPlaybackRange(inPoint: start, outPoint: storedOutPoint))
    }

    func resetPlaybackRange() {
        setPlaybackRange(VideoPlaybackRange())
    }

    func setPlaybackRange(_ range: VideoPlaybackRange, persistPreference: Bool = true) {
        guard kind == .video else { return }
        let bounded = range.clamped(to: playbackDurationSeconds)
        guard playbackRange != bounded else { return }
        playbackRange = bounded
        if persistPreference, let data = try? JSONEncoder().encode(bounded) {
            UserDefaults.standard.set(data, forKey: Self.videoPlaybackRangePreferenceKey(for: url))
        }
        let currentTime = player?.currentTime().seconds ?? playbackTimeSeconds
        let outPoint = playbackOutPointSeconds
        if !currentTime.isFinite || currentTime < bounded.inPoint || (outPoint > 0 && currentTime >= outPoint) {
            seekPlayback(to: bounded.inPoint)
        }
    }

    func setPlaybackRate(_ rate: Double, persistPreference: Bool = true) {
        guard kind == .video else { return }
        let bounded = min(max(rate.isFinite ? rate : 1, 0.25), 2)
        guard abs(playbackRate - bounded) > 0.0001 else { return }
        playbackRate = bounded
        if isPlaying { player?.playImmediately(atRate: Float(bounded)) }
        if persistPreference {
            UserDefaults.standard.set(bounded, forKey: Self.videoPlaybackRatePreferenceKey(for: url))
        }
    }

    func seekPlayback(to seconds: Double) {
        guard kind == .video, let player, seconds.isFinite else { return }
        let upperBound = playbackOutPointSeconds > 0 ? playbackOutPointSeconds : max(seconds, playbackRange.inPoint)
        let bounded = min(max(seconds, playbackRange.inPoint), upperBound)
        playbackTimeSeconds = bounded
        player.seek(
            to: CMTime(seconds: bounded, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            guard let self, finished, self.isPlaying else { return }
            player.playImmediately(atRate: Float(self.playbackRate))
        }
    }

    func seekPlayback(by seconds: Double) {
        seekPlayback(to: playbackTimeSeconds + seconds)
    }

    func stop() {
        player?.pause()
        player?.seek(to: CMTime(seconds: playbackRange.inPoint, preferredTimescale: 600))
        isPlaying = false
        playbackTimeSeconds = playbackRange.inPoint
        stopPlaybackProgressObservation()
    }

    func makeSilentPreviewCopy(
        isPlaying: Bool,
        at seconds: Double,
        isLooping: Bool? = nil,
        playbackRate: Double? = nil,
        playbackRange: VideoPlaybackRange? = nil
    ) -> MediaSource? {
        guard kind == .video, let copy = try? MediaSource(url: url, monitorLocalVideoAudio: false) else { return nil }
        copy.restoreAudio(isMuted: true, volume: 0)
        copy.setLooping(isLooping ?? self.isLooping, persistPreference: false)
        copy.setPlaybackRate(playbackRate ?? self.playbackRate, persistPreference: false)
        copy.setPlaybackRange(playbackRange ?? self.playbackRange, persistPreference: false)
        copy.restorePlayback(isPlaying: isPlaying, at: seconds)
        return copy
    }

    func restoreAudio(isMuted: Bool, volume: Double) {
        let boundedVolume = min(max(volume.isFinite ? volume : 1, 0), 1)
        self.isAudioMuted = isMuted
        self.audioVolume = boundedVolume
        player?.isMuted = isMuted
        player?.volume = Float(boundedVolume * masterAudioVolume)
        ndiReceiver?.setAudioMuted(isMuted)
        ndiReceiver?.setAudioVolume(boundedVolume)
        if kind == .ndi, let reference = ndiSourceReference {
            let defaults = UserDefaults.standard
            defaults.set(isMuted, forKey: Self.ndiAudioPreferenceKey("muted", reference: reference))
            defaults.set(boundedVolume, forKey: Self.ndiAudioPreferenceKey("volume", reference: reference))
        }
    }

    func setMasterAudioVolume(_ volume: Double) {
        masterAudioVolume = min(max(volume.isFinite ? volume : 1, 0), 1)
        player?.volume = Float(audioVolume * masterAudioVolume)
        ndiReceiver?.setMasterAudioVolume(masterAudioVolume)
    }

    func setAudioOutputDeviceUID(_ uniqueID: String?) {
        player?.audioOutputDeviceUniqueID = uniqueID
        ndiReceiver?.setAudioOutputDeviceUID(uniqueID)
    }

    func setAudioMuted(_ muted: Bool) {
        restoreAudio(isMuted: muted, volume: audioVolume)
    }

    func setAudioVolume(_ volume: Double) {
        restoreAudio(isMuted: isAudioMuted, volume: volume)
    }

    func setAudioDelayMilliseconds(_ milliseconds: Double) {
        let bounded = min(max(milliseconds.isFinite ? milliseconds : 0, 0), 500)
        guard audioDelayMilliseconds != bounded else { return }
        audioDelayMilliseconds = bounded
        ndiReceiver?.setAudioDelayMilliseconds(bounded)
        localVideoAudioTap?.setDelayMilliseconds(bounded)
        if kind == .ndi, let reference = ndiSourceReference {
            UserDefaults.standard.set(bounded, forKey: Self.ndiAudioPreferenceKey("delay", reference: reference))
        } else if kind == .video {
            UserDefaults.standard.set(bounded, forKey: Self.videoAudioPreferenceKey(for: url))
        }
    }

    func refreshAudioMeter() {
        let level: Double
        switch kind {
        case .ndi:
            level = ndiReceiver?.audioMeterLevel ?? 0
        case .video:
            level = localVideoAudioTap?.level ?? 0
        default:
            return
        }
        if abs(audioMeterLevel - level) > 0.008 { audioMeterLevel = level }
    }

    private static func ndiAudioPreferenceKey(_ preference: String, reference: String) -> String {
        "ndiAudio.\(preference).\(reference)"
    }

    private static func videoAudioPreferenceKey(for url: URL) -> String {
        let encodedPath = Data(url.standardizedFileURL.path.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "videoAudio.delay.\(encodedPath)"
    }

    private static func videoLoopPreferenceKey(for url: URL) -> String {
        "videoPlayback.loop.\(Data(url.standardizedFileURL.path.utf8).base64EncodedString())"
    }

    private static func videoPlaybackRatePreferenceKey(for url: URL) -> String {
        "videoPlayback.rate.\(Data(url.standardizedFileURL.path.utf8).base64EncodedString())"
    }

    private static func videoPlaybackRangePreferenceKey(for url: URL) -> String {
        "videoPlayback.range.\(Data(url.standardizedFileURL.path.utf8).base64EncodedString())"
    }

    private func startPlaybackProgressObservation() {
        guard playbackProgressObserver == nil, let player else { return }
        playbackProgressObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self, let player = self.player else { return }
            let seconds = time.seconds
            let duration = player.currentItem?.duration.seconds ?? 0
            if duration.isFinite, duration > 0 { self.playbackDurationSeconds = duration }
            guard seconds.isFinite else { return }
            if self.playbackOutPointSeconds > 0, seconds >= self.playbackOutPointSeconds - 0.03 {
                self.handlePlaybackBoundary()
            } else {
                self.playbackTimeSeconds = max(seconds, self.playbackRange.inPoint)
            }
        }
    }

    private func stopPlaybackProgressObservation() {
        guard let playbackProgressObserver, let player else { return }
        player.removeTimeObserver(playbackProgressObserver)
        self.playbackProgressObserver = nil
    }

    private func handlePlaybackBoundary() {
        guard !isHandlingPlaybackBoundary, let player else { return }
        isHandlingPlaybackBoundary = true
        if isLooping {
            let inPoint = playbackRange.inPoint
            player.seek(to: CMTime(seconds: inPoint, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                guard let self else { return }
                self.isHandlingPlaybackBoundary = false
                guard finished, self.isPlaying, self.isLooping else { return }
                self.playbackTimeSeconds = inPoint
                player.playImmediately(atRate: Float(self.playbackRate))
            }
        } else {
            let outPoint = playbackOutPointSeconds
            player.pause()
            isPlaying = false
            if outPoint > 0 { playbackTimeSeconds = outPoint }
            isHandlingPlaybackBoundary = false
            stopPlaybackProgressObservation()
        }
    }

    private func finishPlayback() {
        isPlaying = false
        if playbackDurationSeconds.isFinite, playbackDurationSeconds > 0 {
            playbackTimeSeconds = playbackOutPointSeconds
        }
        stopPlaybackProgressObservation()
    }

    func setCaptureFormat(_ option: CaptureFormatOption) {
        guard let captureDevice, let captureSession,
              let format = captureDevice.formats.first(where: { format in
                  let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                  return dimensions.width == option.width
                      && dimensions.height == option.height
                      && format.videoSupportedFrameRateRanges.contains {
                          Double(option.framesPerSecond) >= $0.minFrameRate
                              && Double(option.framesPerSecond) <= $0.maxFrameRate
                      }
              }) else { return }
        do {
            try captureDevice.lockForConfiguration()
            captureSession.beginConfiguration()
            captureDevice.activeFormat = format
            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(option.framesPerSecond))
            captureDevice.activeVideoMinFrameDuration = frameDuration
            captureDevice.activeVideoMaxFrameDuration = frameDuration
            captureDevice.unlockForConfiguration()
            captureSession.commitConfiguration()
            captureFormatLabel = option.title
            if let captureDeviceID {
                UserDefaults.standard.set(option.id, forKey: Self.captureFormatDefaultsKey(forDeviceID: captureDeviceID))
            }
        } catch {
            captureFormatLabel = "Format unavailable"
        }
    }

    func updateCaptureConnection(isConnected: Bool) {
        if self.isCaptureConnected && !isConnected {
            captureFrameStore?.clear()
            capturePreviewImage = nil
            capturePreviewLock.lock()
            lastCapturePreviewSequence = 0
            capturePreviewLock.unlock()
            stopCapture()
        }
        isCaptureConnected = isConnected
    }

    func refreshCapturePreview() {
        guard kind == .capture || kind == .syphon else { return }
        let mayShowHeldFrame = kind == .ndi && ndiFallbackMode == .holdLastFrame
        guard (isCaptureConnected || mayShowHeldFrame), let capturedFrame = latestCaptureFrame else {
            if capturePreviewImage != nil {
                capturePreviewImage = nil
                capturePreviewLock.lock()
                lastCapturePreviewSequence = 0
                capturePreviewLock.unlock()
            }
            return
        }
        capturePreviewLock.lock()
        guard capturedFrame.sequence != lastCapturePreviewSequence, !isCapturePreviewProcessing else {
            capturePreviewLock.unlock()
            return
        }
        isCapturePreviewProcessing = true
        capturePreviewLock.unlock()

        Self.capturePreviewQueue.async { [weak self] in
            let preview = Self.makeCapturePreview(from: capturedFrame.pixelBuffer)
            DispatchQueue.main.async {
                guard let self else { return }
                self.capturePreviewLock.lock()
                self.isCapturePreviewProcessing = false
                let mayShowHeldFrame = self.kind == .ndi && self.ndiFallbackMode == .holdLastFrame
                let isCurrentFrame = (self.isCaptureConnected || mayShowHeldFrame)
                    && self.latestCaptureFrame?.sequence == capturedFrame.sequence
                if isCurrentFrame, let preview {
                    self.lastCapturePreviewSequence = capturedFrame.sequence
                    self.capturePreviewImage = preview
                }
                self.capturePreviewLock.unlock()
            }
        }
    }

    private static func makeCapturePreview(from pixelBuffer: CVPixelBuffer) -> NSImage? {
        let sourceImage = CIImage(cvPixelBuffer: pixelBuffer)
        let sourceBounds = sourceImage.extent
        guard sourceBounds.width > 0, sourceBounds.height > 0 else { return nil }
        let previewWidth: CGFloat = 160
        let previewHeight: CGFloat = 90
        let scale = max(previewWidth / sourceBounds.width, previewHeight / sourceBounds.height)
        let scaledImage = sourceImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let crop = CGRect(
            x: scaledImage.extent.midX - previewWidth * 0.5,
            y: scaledImage.extent.midY - previewHeight * 0.5,
            width: previewWidth,
            height: previewHeight
        )
        guard let cgImage = capturePreviewContext.createCGImage(scaledImage, from: crop) else { return nil }
        return NSImage(cgImage: cgImage, size: CGSize(width: previewWidth, height: previewHeight))
    }

    func reconnectCapture(to device: AVCaptureDevice) {
        guard kind == .capture, device.uniqueID == captureDeviceID,
              !isCaptureConnected, let captureFrameStore else { return }
        do {
            let session = AVCaptureSession()
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            guard session.canAddInput(input), session.canAddOutput(output) else {
                throw MediaImportError.cannotConfigureCaptureDevice(device.localizedName)
            }
            session.beginConfiguration()
            session.addInput(input)
            session.addOutput(output)
            session.commitConfiguration()
            output.setSampleBufferDelegate(captureFrameStore, queue: DispatchQueue(label: "ProMap.capture.\(device.uniqueID)"))

            let previousSession = captureSession
            captureSession = session
            captureDevice = device
            captureFormatOptions = Self.availableCaptureFormats(for: device)
            isCaptureConnected = true
            applySavedCaptureFormat()
            DispatchQueue.global(qos: .userInitiated).async {
                if previousSession?.isRunning == true { previousSession?.stopRunning() }
                if !session.isRunning { session.startRunning() }
            }
        } catch {
            isCaptureConnected = false
            NSLog("ProMap capture reconnect failed for %@: %@", device.localizedName, error.localizedDescription)
        }
    }

    private func applySavedCaptureFormat() {
        guard let captureDeviceID,
              let savedID = UserDefaults.standard.string(forKey: Self.captureFormatDefaultsKey(forDeviceID: captureDeviceID)),
              let option = captureFormatOptions.first(where: { $0.id == savedID }) else { return }
        setCaptureFormat(option)
    }

    private static func captureFormatDefaultsKey(forDeviceID id: String) -> String {
        "ProMap.captureFormat.\(id)"
    }

    func stopCapture() {
        ndiReceiver?.stop()
        ndiFallbackMediaSource?.setFallbackPlaybackActive(false)
        syphonReceiver?.stop()
        if let captureSession {
            DispatchQueue.global(qos: .utility).async {
                if captureSession.isRunning { captureSession.stopRunning() }
            }
        }
    }

    func restorePlayback(isPlaying: Bool, at seconds: Double) {
        guard let player else { return }
        let duration = player.currentItem?.duration.seconds ?? 0
        if duration.isFinite, duration > 0 {
            playbackDurationSeconds = duration
            playbackRange = playbackRange.clamped(to: duration)
        }
        let requestedPosition = max(seconds.isFinite ? seconds : 0, playbackRange.inPoint)
        let upperBound = playbackRange.outPoint ?? (duration.isFinite && duration > 0 ? duration : requestedPosition)
        let position = min(requestedPosition, max(upperBound, playbackRange.inPoint))
        playbackTimeSeconds = position
        self.isPlaying = isPlaying
        if isPlaying { startPlaybackProgressObservation() } else { stopPlaybackProgressObservation() }
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            guard let self, finished, self.isPlaying else { return }
            player.playImmediately(atRate: Float(self.playbackRate))
        }
        if !isPlaying { player.pause() }
    }
}

final class MediaLibrary: ObservableObject {
    @Published private(set) var sources: [MediaSource] = []
    @Published private(set) var importMessage: String?
    @Published private(set) var isImporting = false
    @Published private(set) var captureDevices: [AVCaptureDevice] = []
    private var masterAudioVolume = 1.0
    private var audioOutputDeviceUID: String?

    private var deviceObservers: [NSObjectProtocol] = []
    private var pendingCaptureDeviceIDs: Set<String> = []
    private var pendingNDISourceIDs: Set<String> = []
    private var pendingSyphonSourceIDs: Set<String> = []

    init() {
        refreshCaptureDevices()
        deviceObservers = [
            AVCaptureDevice.wasConnectedNotification,
            AVCaptureDevice.wasDisconnectedNotification
        ].map { notification in
            NotificationCenter.default.addObserver(forName: notification, object: nil, queue: .main) { [weak self] _ in
                self?.refreshCaptureDevices()
            }
        }
    }

    deinit {
        deviceObservers.forEach(NotificationCenter.default.removeObserver)
        sources.forEach { $0.stopCapture() }
    }

    func refreshCaptureDevices() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .externalUnknown],
            mediaType: .video,
            position: .unspecified
        )
        captureDevices = discovery.devices
        for source in sources where source.kind == .capture {
            guard let deviceID = source.captureDeviceID else { continue }
            if let connectedDevice = discovery.devices.first(where: { $0.uniqueID == deviceID }) {
                if source.isCaptureConnected {
                    source.updateCaptureConnection(isConnected: true)
                } else {
                    source.reconnectCapture(to: connectedDevice)
                }
            } else {
                source.updateCaptureConnection(isConnected: false)
            }
        }
    }

    func requestCaptureAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            refreshCaptureDevices()
            importMessage = "Choose a camera or USB capture device from the + menu."
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.refreshCaptureDevices()
                    self.importMessage = granted
                        ? "Camera access granted. Choose a live input from the + menu."
                        : "Camera access was denied. Allow ProMap in the camera privacy controls in System Settings (Security & Privacy on macOS 12)."
                }
            }
        case .denied, .restricted:
            importMessage = "Camera access is unavailable. Check the camera privacy controls in System Settings (Security & Privacy on macOS 12)."
        @unknown default:
            importMessage = "ProMap could not determine camera access."
        }
    }

    func addCaptureDevice(_ device: AVCaptureDevice, completion: (() -> Void)? = nil) {
        guard !sources.contains(where: { $0.captureDeviceID == device.uniqueID }),
              pendingCaptureDeviceIDs.insert(device.uniqueID).inserted else {
            completion?()
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            createCaptureSource(device, completion: completion)
        case .notDetermined:
            importMessage = "Requesting camera access…"
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { completion?(); return }
                    if granted {
                        self.createCaptureSource(device, completion: completion)
                    } else {
                        self.pendingCaptureDeviceIDs.remove(device.uniqueID)
                        self.importMessage = "Camera access was denied. Allow ProMap in the camera privacy controls in System Settings (Security & Privacy on macOS 12)."
                        completion?()
                    }
                }
            }
        case .denied, .restricted:
            pendingCaptureDeviceIDs.remove(device.uniqueID)
            importMessage = "Camera access is unavailable. Check the camera privacy controls in System Settings (Security & Privacy on macOS 12)."
            completion?()
        @unknown default:
            pendingCaptureDeviceIDs.remove(device.uniqueID)
            importMessage = "ProMap could not determine camera access."
            completion?()
        }
    }

    func addNDISource(_ ndiSource: NDISourceDescriptor, completion: (() -> Void)? = nil) {
        guard !sources.contains(where: { $0.reference == ndiSource.reference }),
              pendingNDISourceIDs.insert(ndiSource.reference).inserted else {
            completion?()
            return
        }
        isImporting = true
        importMessage = "Connecting to NDI source \(ndiSource.name)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try MediaSource(ndiSource: ndiSource) }
            DispatchQueue.main.async {
                self.isImporting = false
                self.pendingNDISourceIDs.remove(ndiSource.reference)
                switch result {
                case .success(let source):
                    source.setMasterAudioVolume(self.masterAudioVolume)
                    source.setAudioOutputDeviceUID(self.audioOutputDeviceUID)
                    self.sources.append(source)
                    self.importMessage = "NDI input ready: \(ndiSource.name)."
                case .failure(let error):
                    self.importMessage = error.localizedDescription
                }
                completion?()
            }
        }
    }

    func addSyphonSource(_ syphonSource: SyphonSourceDescriptor, device: MTLDevice?, completion: (() -> Void)? = nil) {
        guard !sources.contains(where: { $0.reference == syphonSource.reference }),
              pendingSyphonSourceIDs.insert(syphonSource.reference).inserted else {
            completion?()
            return
        }
        guard let device else {
            pendingSyphonSourceIDs.remove(syphonSource.reference)
            importMessage = "Syphon input needs an available Metal device."
            completion?()
            return
        }
        isImporting = true
        importMessage = "Connecting to Syphon server \(syphonSource.displayName)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try MediaSource(syphonSource: syphonSource, device: device) }
            DispatchQueue.main.async {
                self.isImporting = false
                self.pendingSyphonSourceIDs.remove(syphonSource.reference)
                switch result {
                case .success(let source):
                    source.setMasterAudioVolume(self.masterAudioVolume)
                    source.setAudioOutputDeviceUID(self.audioOutputDeviceUID)
                    self.sources.append(source)
                    self.importMessage = "Syphon input ready: \(syphonSource.displayName)."
                case .failure(let error):
                    self.importMessage = error.localizedDescription
                }
                completion?()
            }
        }
    }

    @discardableResult
    func addGenerator(_ generator: VisualGenerator) -> MediaSource {
        let configuration = generator.sanitized()
        if let existing = sources.first(where: { $0.reference == configuration.reference }) {
            return existing
        }
        let source = MediaSource(generator: configuration)
        sources.append(source)
        importMessage = "Generated visual ready: \(configuration.title)."
        return source
    }

    func restoreGeneratorSources(references: [String], completion: () -> Void = {}) {
        let existingReferences = Set(sources.map(\.reference))
        let configurations = references
            .filter { $0.hasPrefix("generator://") && !existingReferences.contains($0) }
            .compactMap(VisualGenerator.init(reference:))
        configurations.forEach { _ = addGenerator($0) }
        completion()
    }

    func restoreNDISources(references: [String], completion: @escaping () -> Void = {}) {
        let wantedSources = references.compactMap(NDISourceDescriptor.descriptor(from:))
        guard !wantedSources.isEmpty else { completion(); return }
        let matchingSources = wantedSources.compactMap { wanted in
            NDIService.shared.sources.first(where: { $0.name == wanted.name })
                ?? (wanted.url.isEmpty ? nil : wanted)
        }
        let uniqueSources = Dictionary(matchingSources.map { ($0.reference, $0) }, uniquingKeysWith: { first, _ in first }).values
        guard !uniqueSources.isEmpty else { completion(); return }
        var remaining = uniqueSources.count
        for source in uniqueSources {
            addNDISource(source) {
                remaining -= 1
                if remaining == 0 { completion() }
            }
        }
    }

    func restoreSyphonSources(references: [String], device: MTLDevice?, completion: @escaping () -> Void = {}) {
        let wantedReferences = Set(references.filter { SyphonSourceDescriptor.serverID(from: $0) != nil })
        let existingReferences = Set(sources.map(\.reference))
        let wantedSources = SyphonService.shared.sources.filter {
            wantedReferences.contains($0.reference) && !existingReferences.contains($0.reference)
        }
        guard !wantedSources.isEmpty else { completion(); return }
        var remaining = wantedSources.count
        for source in wantedSources {
            addSyphonSource(source, device: device) {
                remaining -= 1
                if remaining == 0 { completion() }
            }
        }
    }

    func restoreCaptureSources(references: [String], completion: @escaping () -> Void) {
        let wanted = Set(references.filter { $0.hasPrefix("capture://") })
        guard !wanted.isEmpty else { completion(); return }
        let existingDeviceIDs = Set(sources.compactMap(\.captureDeviceID))
        let devicesToRestore = captureDevices.filter {
            wanted.contains(MediaSource.captureReference(forDeviceID: $0.uniqueID))
                && !existingDeviceIDs.contains($0.uniqueID)
        }
        guard !devicesToRestore.isEmpty else { completion(); return }

        var remaining = devicesToRestore.count
        for device in devicesToRestore {
            addCaptureDevice(device) {
                remaining -= 1
                if remaining == 0 { completion() }
            }
        }
    }

    private func createCaptureSource(_ device: AVCaptureDevice, completion: (() -> Void)?) {
        isImporting = true
        importMessage = "Starting capture from \(device.localizedName)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try MediaSource(captureDevice: device) }
            DispatchQueue.main.async {
                self.isImporting = false
                self.pendingCaptureDeviceIDs.remove(device.uniqueID)
                switch result {
                case .success(let source):
                    source.setMasterAudioVolume(self.masterAudioVolume)
                    source.setAudioOutputDeviceUID(self.audioOutputDeviceUID)
                    self.sources.append(source)
                    self.importMessage = "Live input ready: \(device.localizedName)."
                case .failure(let error):
                    self.importMessage = error.localizedDescription
                }
                completion?()
            }
        }
    }

    func importFiles(_ urls: [URL], completion: (([MediaSource]) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        isImporting = true
        importMessage = "Importing \(urls.count) item\(urls.count == 1 ? "" : "s")…"

        DispatchQueue.global(qos: .userInitiated).async {
            var imported: [MediaSource] = []
            var failures: [String] = []

            for url in urls {
                do {
                    imported.append(try MediaSource(url: url))
                } catch {
                    failures.append(error.localizedDescription)
                }
            }

            DispatchQueue.main.async {
                imported.forEach {
                    $0.setMasterAudioVolume(self.masterAudioVolume)
                    $0.setAudioOutputDeviceUID(self.audioOutputDeviceUID)
                }
                self.sources.append(contentsOf: imported)
                if failures.isEmpty {
                    self.importMessage = "Imported \(imported.count) item\(imported.count == 1 ? "" : "s")."
                } else {
                    self.importMessage = failures.joined(separator: "\n")
                }
                self.isImporting = false
                completion?(imported)
            }
        }
    }

    func remove(_ source: MediaSource) {
        source.stopCapture()
        sources.removeAll { $0.id == source.id }
    }

    func setMasterAudioVolume(_ volume: Double) {
        masterAudioVolume = min(max(volume.isFinite ? volume : 1, 0), 1)
        sources.forEach { $0.setMasterAudioVolume(masterAudioVolume) }
    }

    func setAudioOutputDevice(_ uniqueID: String?) {
        audioOutputDeviceUID = uniqueID
        sources.forEach { $0.setAudioOutputDeviceUID(uniqueID) }
    }
}

struct RenderLayer: Identifiable {
    var id: UUID
    var source: MediaSource
    var name: String?
    var isEnabled: Bool
    var isSolo: Bool
    var isLocked: Bool
    var opacity: Double
    var groupName: String?
    var contentTransform: SurfaceContentTransform?
    var effectStack: [SurfaceEffect]?

    init(
        id: UUID = UUID(),
        source: MediaSource,
        name: String? = nil,
        isEnabled: Bool = true,
        isSolo: Bool = false,
        isLocked: Bool = false,
        opacity: Double = 1,
        groupName: String? = nil,
        contentTransform: SurfaceContentTransform? = nil,
        effectStack: [SurfaceEffect]? = nil
    ) {
        self.id = id
        self.source = source
        self.name = name.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
        self.isEnabled = isEnabled
        self.isSolo = isSolo
        self.isLocked = isLocked
        self.opacity = min(max(opacity, 0), 1)
        let cleanedGroupName = groupName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.groupName = cleanedGroupName.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
        self.contentTransform = contentTransform?.sanitized()
        self.effectStack = effectStack?.prefix(SurfaceEffect.maximumStackSize).map { $0.sanitized() }
    }

    var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? source.title : trimmed
    }

    var savedState: SavedLayerState {
        let currentTime = source.player?.currentTime().seconds ?? 0
        var state = SavedLayerState(
            id: id,
            sourcePath: source.reference,
            layerName: name,
            isEnabled: isEnabled,
            isSolo: isSolo,
            isLocked: isLocked,
            opacity: opacity,
            groupName: groupName,
            contentTransform: contentTransform,
            isPlaying: source.isPlaying,
            playbackTime: currentTime.isFinite ? max(currentTime, 0) : 0,
            playbackRate: source.kind == .video ? source.playbackRate : nil,
            isAudioMuted: source.isAudioMuted,
            audioVolume: source.audioVolume,
            audioDelayMilliseconds: source.kind == .ndi || source.kind == .video ? source.audioDelayMilliseconds : nil,
            isLooping: source.kind == .video ? source.isLooping : nil
        )
        state.effectStack = effectStack?.prefix(SurfaceEffect.maximumStackSize).map { $0.sanitized() }
        state.playbackRange = source.kind == .video ? source.playbackRange : nil
        return state
    }
}

struct RenderSurface {
    let id: UUID
    let outputID: UUID?
    let corners: [NormalizedPoint]
    let maskPoints: [NormalizedPoint]
    let sourcePath: String?
    let usesLayerStack: Bool
    let isVisible: Bool
    let isBlackout: Bool
    let brightness: Double
    let opacity: Double
    let colorCorrection: SurfaceColorCorrection?
    let effectStack: [SurfaceEffect]?
    let contentTransform: SurfaceContentTransform?

    init(_ surface: ProjectionSurface) {
        id = surface.id
        outputID = surface.outputID
        corners = surface.corners
        maskPoints = surface.maskPoints
        sourcePath = surface.sourcePath
        usesLayerStack = surface.usesLayerStack
        isVisible = surface.isVisible
        isBlackout = surface.isBlackout
        brightness = surface.brightness
        opacity = surface.opacity
        colorCorrection = surface.colorCorrection
        effectStack = surface.effectStack
        contentTransform = surface.contentTransform
    }

    var hasUsableGeometry: Bool {
        ProjectiveTransform.isConvexQuad(corners)
    }
}

struct RenderSnapshot {
    let layers: [RenderLayer]
    let sourceCatalog: [MediaSource]
    let surfaces: [RenderSurface]
    let isBlackout: Bool
    let outputIntensity: Double
    let calibrationPattern: CalibrationPattern
    let surfaceTransitionOpacityByID: [UUID: Double]
    let maximumVisibleSurfaces: Int
    let maximumActiveLayers: Int
    let visualEffectsEnabled: Bool
}

private struct SurfaceGeometrySnapshot: Equatable {
    let id: UUID
    let outputs: [ProjectionOutput]
    let corners: [NormalizedPoint]
    let maskPoints: [NormalizedPoint]
    let additionalMaskPaths: [ProjectionMaskPath]
    let alphaMaskPath: String?
    let alphaMaskChannel: ProjectionAlphaMaskChannel?
    let meshWarp: MeshWarp?
    let contentTransform: SurfaceContentTransform?

    init(_ surface: ProjectionSurface, outputs: [ProjectionOutput]) {
        id = surface.id
        self.outputs = outputs
        corners = surface.corners
        maskPoints = surface.maskPoints
        additionalMaskPaths = surface.additionalMaskPaths ?? []
        alphaMaskPath = surface.alphaMaskPath
        alphaMaskChannel = surface.alphaMaskChannel
        meshWarp = surface.meshWarp
        contentTransform = surface.contentTransform
    }
}

final class RenderSession: ObservableObject {
    let renderInvalidation = PassthroughSubject<Void, Never>()

    @Published private(set) var layers: [RenderLayer] = []
    @Published private(set) var surfaces: [ProjectionSurface] = [.main]
    @Published private(set) var outputs: [ProjectionOutput] = [.main]
    @Published private(set) var isBlackout = false
    @Published private(set) var outputIntensity = 1.0
    @Published private(set) var isMappingLocked = false
    @Published private(set) var calibrationPattern: CalibrationPattern = .off
    @Published private(set) var scenes: [ScenePreset] = []
    @Published private(set) var currentSceneID: UUID?
    @Published private(set) var canUndoGeometry = false
    @Published private(set) var canRedoGeometry = false

    private let lock = NSLock()
    private var renderLayers: [RenderLayer] = []
    private var renderSourceCatalog: [MediaSource] = []
    private var renderSurfaces: [RenderSurface] = [RenderSurface(.main)]
    private var renderOutputs: [ProjectionOutput] = [.main]
    private var renderBlackout = false
    private var renderOutputIntensity = 1.0
    private var renderCalibrationPattern: CalibrationPattern = .off
    private var renderSurfaceTransitionOpacityByID: [UUID: Double] = [:]
    private var renderMaximumVisibleSurfaces = 2
    private var renderMaximumActiveLayers = 2
    private var renderVisualEffectsEnabled = false
    private var sceneTransitionID = UUID()
    private var geometryUndoHistory: [[SurfaceGeometrySnapshot]] = []
    private var geometryRedoHistory: [[SurfaceGeometrySnapshot]] = []
    private var geometryEditSnapshot: [SurfaceGeometrySnapshot]?
    private var stagedPreviewSources: [MediaSource] = []

    func setSourceCatalog(_ sources: [MediaSource]) {
        lock.lock()
        renderSourceCatalog = sources
        lock.unlock()
        // A preview can pause after drawing an empty frame. The source catalog
        // determines whether saved surface references can render, so wake
        // preview renderers when asynchronously restored media becomes ready.
        renderInvalidation.send()
    }

    func setPerformanceOptions(maximumVisibleSurfaces: Int, maximumActiveLayers: Int, visualEffectsEnabled: Bool) {
        let boundedSurfaces = min(max(maximumVisibleSurfaces, 1), 8)
        let boundedLayers = min(max(maximumActiveLayers, 1), 8)
        lock.lock()
        let changed = renderMaximumVisibleSurfaces != boundedSurfaces
            || renderMaximumActiveLayers != boundedLayers
            || renderVisualEffectsEnabled != visualEffectsEnabled
        renderMaximumVisibleSurfaces = boundedSurfaces
        renderMaximumActiveLayers = boundedLayers
        renderVisualEffectsEnabled = visualEffectsEnabled
        lock.unlock()
        if changed { renderInvalidation.send() }
    }

    @discardableResult
    func addLayer(source: MediaSource) -> UUID {
        var updated = layers
        let layer = RenderLayer(source: source)
        updated.append(layer)
        commit(layers: updated, surfaces: surfaces)
        return layer.id
    }

    func setLayerSource(_ source: MediaSource, for layerID: UUID) {
        var updated = layers
        guard let index = updated.firstIndex(where: { $0.id == layerID }),
              !updated[index].isLocked,
              updated[index].source.reference != source.reference else { return }
        let previousSource = updated[index].source
        let previousReference = previousSource.reference
        updated[index].source = source
        commit(layers: updated, surfaces: surfaces)
        if source.kind == .video && !source.isPlaying { source.togglePlayback() }
        let remainsAssigned = updated.contains(where: { $0.source.reference == previousReference })
            || surfaces.contains(where: { !$0.usesLayerStack && $0.sourcePath == previousReference })
        if !remainsAssigned, previousSource.kind == .video {
            previousSource.restorePlayback(isPlaying: false, at: previousSource.playbackTimeSeconds)
        }
    }

    func renameLayer(_ layerID: UUID, to name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !trimmed.isEmpty else { return }
        var updated = layers
        guard let index = updated.firstIndex(where: { $0.id == layerID }), updated[index].displayName != trimmed else { return }
        updated[index].name = trimmed
        commit(layers: updated, surfaces: surfaces)
    }

    func duplicateLayer(_ layerID: UUID) {
        guard let index = layers.firstIndex(where: { $0.id == layerID }) else { return }
        var duplicate = layers[index]
        duplicate.id = UUID()
        duplicate.name = String("\(duplicate.displayName) Copy".prefix(80))
        duplicate.isEnabled = true
        duplicate.isSolo = false
        duplicate.isLocked = false
        var updated = layers
        updated.insert(duplicate, at: index + 1)
        commit(layers: updated, surfaces: surfaces)
    }

    func setLayerGroup(_ groupName: String?, for layerID: UUID) {
        var updated = layers
        guard let sourceIndex = updated.firstIndex(where: { $0.id == layerID }) else { return }
        let cleanedGroupName = groupName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedGroupName = cleanedGroupName.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
        guard updated[sourceIndex].groupName != normalizedGroupName else { return }

        var layer = updated.remove(at: sourceIndex)
        let placementGroup = normalizedGroupName ?? layer.groupName
        layer.groupName = normalizedGroupName
        let targetIndex = placementGroup.flatMap { name in updated.lastIndex(where: { $0.groupName == name }).map { $0 + 1 } }
            ?? min(sourceIndex, updated.count)
        updated.insert(layer, at: targetIndex)
        commit(layers: updated, surfaces: surfaces)
    }

    func renameLayerGroup(_ currentName: String, to newName: String) {
        let cleanedName = String(newName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !cleanedName.isEmpty, currentName != cleanedName else { return }
        var updated = layers
        var didChange = false
        for index in updated.indices where updated[index].groupName == currentName {
            updated[index].groupName = cleanedName
            didChange = true
        }
        guard didChange else { return }
        commit(layers: updated, surfaces: surfaces)
    }

    func setLayerLocked(_ locked: Bool, for layerID: UUID) {
        var updated = layers
        guard let index = updated.firstIndex(where: { $0.id == layerID }), updated[index].isLocked != locked else { return }
        updated[index].isLocked = locked
        commit(layers: updated, surfaces: surfaces)
    }

    func removeLayer(_ layer: RenderLayer) {
        guard let existing = layers.first(where: { $0.id == layer.id }), !existing.isLocked else { return }
        commit(layers: layers.filter { $0.id != layer.id }, surfaces: surfaces)
    }

    func setEnabled(_ enabled: Bool, for layerID: UUID) {
        var updated = layers
        guard let index = updated.firstIndex(where: { $0.id == layerID }) else { return }
        updated[index].isEnabled = enabled
        commit(layers: updated, surfaces: surfaces)
    }

    func setSolo(_ solo: Bool, for layerID: UUID) {
        var updated = layers
        guard let index = updated.firstIndex(where: { $0.id == layerID }), updated[index].isSolo != solo else { return }
        updated[index].isSolo = solo
        commit(layers: updated, surfaces: surfaces)
    }

    func moveLayer(_ layerID: UUID, by offset: Int) {
        guard offset != 0, let sourceIndex = layers.firstIndex(where: { $0.id == layerID }) else { return }
        guard !layers[sourceIndex].isLocked else { return }
        let step = offset > 0 ? 1 : -1
        var updated = layers

        if let groupName = layers[sourceIndex].groupName {
            var lowerBound = sourceIndex
            var upperBound = sourceIndex
            while lowerBound > 0, layers[lowerBound - 1].groupName == groupName { lowerBound -= 1 }
            while upperBound + 1 < layers.count, layers[upperBound + 1].groupName == groupName { upperBound += 1 }

            let isInsideGroup = step > 0 ? sourceIndex < upperBound : sourceIndex > lowerBound
            if isInsideGroup {
                let adjacentIndex = sourceIndex + step
                guard layers.indices.contains(adjacentIndex), !layers[adjacentIndex].isLocked else { return }
                updated.swapAt(sourceIndex, adjacentIndex)
            } else {
                let neighboringIndex = step > 0 ? upperBound + 1 : lowerBound - 1
                guard layers.indices.contains(neighboringIndex),
                      !layers[neighboringIndex].isLocked,
                      !layers[lowerBound...upperBound].contains(where: \.isLocked) else { return }
                let groupLayers = Array(updated[lowerBound...upperBound])
                updated.removeSubrange(lowerBound...upperBound)
                let insertionIndex = step > 0 ? lowerBound + 1 : lowerBound - 1
                updated.insert(contentsOf: groupLayers, at: insertionIndex)
            }
        } else {
            let adjacentIndex = sourceIndex + step
            guard layers.indices.contains(adjacentIndex), !layers[adjacentIndex].isLocked else { return }
            if let neighboringGroup = layers[adjacentIndex].groupName {
                let groupIndices = layers.indices.filter { layers[$0].groupName == neighboringGroup }
                guard let firstGroupIndex = groupIndices.first, let lastGroupIndex = groupIndices.last,
                      !layers[firstGroupIndex...lastGroupIndex].contains(where: \.isLocked) else { return }
                let layer = updated.remove(at: sourceIndex)
                let remainingGroupIndices = updated.indices.filter { updated[$0].groupName == neighboringGroup }
                guard let first = remainingGroupIndices.first, let last = remainingGroupIndices.last else { return }
                updated.insert(layer, at: step > 0 ? last + 1 : first)
            } else {
                updated.swapAt(sourceIndex, adjacentIndex)
            }
        }
        commit(layers: updated, surfaces: surfaces)
    }

    /// Moves a layer above another layer in the top-to-bottom stack presentation.
    /// A group moves as a unit when it is dropped outside itself; dropping within
    /// the same group reorders only that member and keeps the group contiguous.
    func moveLayer(_ layerID: UUID, above targetLayerID: UUID) {
        guard layerID != targetLayerID,
              let sourceIndex = layers.firstIndex(where: { $0.id == layerID }),
              let targetIndex = layers.firstIndex(where: { $0.id == targetLayerID }),
              !layers[sourceIndex].isLocked,
              !layers[targetIndex].isLocked else { return }

        let sourceGroup = layers[sourceIndex].groupName
        let targetGroup = layers[targetIndex].groupName
        var sourceRange = sourceIndex...sourceIndex
        if let sourceGroup {
            while sourceRange.lowerBound > 0,
                  layers[sourceRange.lowerBound - 1].groupName == sourceGroup {
                sourceRange = (sourceRange.lowerBound - 1)...sourceRange.upperBound
            }
            while sourceRange.upperBound + 1 < layers.count,
                  layers[sourceRange.upperBound + 1].groupName == sourceGroup {
                sourceRange = sourceRange.lowerBound...(sourceRange.upperBound + 1)
            }
        }
        guard !layers[sourceRange].contains(where: \.isLocked) else { return }

        let sameGroup = sourceGroup != nil && sourceGroup == targetGroup
        if !sameGroup,
           let targetGroup,
           layers.contains(where: { $0.groupName == targetGroup && $0.isLocked }) {
            return
        }
        let movementRange: ClosedRange<Int>
        if sameGroup {
            movementRange = min(sourceIndex, targetIndex)...max(sourceIndex, targetIndex)
        } else if targetIndex < sourceRange.lowerBound {
            movementRange = targetIndex...sourceRange.lowerBound
        } else {
            movementRange = sourceRange.upperBound...targetIndex
        }
        guard !layers[movementRange].contains(where: \.isLocked) else { return }

        var updated = layers
        if sameGroup {
            let layer = updated.remove(at: sourceIndex)
            guard let adjustedTargetIndex = updated.firstIndex(where: { $0.id == targetLayerID }) else { return }
            updated.insert(layer, at: adjustedTargetIndex + 1)
        } else {
            let movingLayers = Array(updated[sourceRange])
            updated.removeSubrange(sourceRange)
            guard let adjustedTargetIndex = updated.firstIndex(where: { $0.id == targetLayerID }) else { return }
            let insertionIndex: Int
            if let targetGroup {
                insertionIndex = (updated.lastIndex(where: { $0.groupName == targetGroup }) ?? adjustedTargetIndex) + 1
            } else {
                insertionIndex = adjustedTargetIndex + 1
            }
            updated.insert(contentsOf: movingLayers, at: insertionIndex)
        }
        guard updated.map(\.id) != layers.map(\.id) else { return }
        commit(layers: updated, surfaces: surfaces)
    }

    func setOpacity(_ opacity: Double, for layerID: UUID) {
        var updated = layers
        guard let index = updated.firstIndex(where: { $0.id == layerID }), !updated[index].isLocked else { return }
        updated[index].opacity = min(max(opacity, 0), 1)
        commit(layers: updated, surfaces: surfaces)
    }

    func setContentTransform(_ transform: SurfaceContentTransform, for layerID: UUID) {
        var updated = layers
        guard let index = updated.firstIndex(where: { $0.id == layerID }), !updated[index].isLocked else { return }
        let sanitized = transform.sanitized()
        guard updated[index].contentTransform?.sanitized() != sanitized else { return }
        updated[index].contentTransform = sanitized
        commit(layers: updated, surfaces: surfaces)
    }

    func setEffectStack(_ effects: [SurfaceEffect], for layerID: UUID) {
        var updated = layers
        guard let index = updated.firstIndex(where: { $0.id == layerID }), !updated[index].isLocked else { return }
        let sanitized = effects.prefix(SurfaceEffect.maximumStackSize).map { $0.sanitized() }
        updated[index].effectStack = sanitized.isEmpty ? nil : sanitized
        commit(layers: updated, surfaces: surfaces)
    }

    func toggleBlackout() {
        setBlackout(!isBlackout)
    }

    func setBlackout(_ enabled: Bool) {
        guard isBlackout != enabled else { return }
        commit(layers: layers, surfaces: surfaces, blackout: enabled)
    }

    func setOutputIntensity(_ intensity: Double) {
        let bounded = min(max(intensity.isFinite ? intensity : 0, 0), 1)
        guard outputIntensity != bounded else { return }
        lock.lock()
        renderOutputIntensity = bounded
        lock.unlock()
        outputIntensity = bounded
    }

    func setSurfaceActive(_ active: Bool, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }), surface.isVisible != active else { return }
        surface.isVisible = active
        updateSurface(surface)
    }

    func setSurfaceBlackout(_ blackout: Bool, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }), surface.isBlackout != blackout else { return }
        surface.isBlackout = blackout
        updateSurface(surface)
    }

    func setSurfaceIntensity(_ intensity: Double, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }) else { return }
        let bounded = min(max(intensity.isFinite ? intensity : 0, 0), 1)
        guard surface.brightness != bounded else { return }
        surface.brightness = bounded
        updateSurface(surface)
    }

    func setMappingLocked(_ locked: Bool) {
        guard isMappingLocked != locked else { return }
        isMappingLocked = locked
    }

    func addSurface(_ surface: ProjectionSurface) {
        guard !isMappingLocked else { return }
        commit(layers: layers, surfaces: surfaces + [surface])
    }

    func ensurePhysicalOutput(displayID: String, name: String, width: Int, height: Int) -> ProjectionOutput {
        if let existing = outputs.first(where: { $0.displayID == displayID }) {
            var updated = existing
            updated.name = name
            updated.width = width
            updated.height = height
            updateOutput(updated)
            return updated
        }
        if outputs.count == 1, outputs.first?.id == ProjectionOutput.mainID,
           outputs.first?.displayID == nil {
            var main = outputs[0]
            main.name = name
            main.displayID = displayID
            main.width = width
            main.height = height
            setOutputs([main])
            return main
        }
        let output = ProjectionOutput(name: name, displayID: displayID, width: width, height: height)
        setOutputs(outputs + [output])
        return output
    }

    func ensureVirtualOutput(width: Int, height: Int) -> ProjectionOutput {
        if outputs.count == 1, outputs.first?.id == ProjectionOutput.mainID,
           outputs.first?.displayID == nil {
            var main = outputs[0]
            main.name = "Virtual Output \(width) × \(height)"
            main.width = width
            main.height = height
            setOutputs([main])
            return main
        }
        let output = ProjectionOutput(name: "Virtual Output \(width) × \(height)", width: width, height: height)
        setOutputs(outputs + [output])
        return output
    }

    func updateOutput(_ output: ProjectionOutput) {
        var updated = outputs
        guard let index = updated.firstIndex(where: { $0.id == output.id }) else { return }
        updated[index] = output.sanitized()
        setOutputs(updated)
    }

    func removeOutput(_ outputID: UUID) {
        guard !isMappingLocked, outputID != ProjectionOutput.mainID, outputs.contains(where: { $0.id == outputID }) else { return }
        setOutputs(outputs.filter { $0.id != outputID })
        var reassigned = surfaces
        for index in reassigned.indices where reassigned[index].outputID == outputID {
            reassigned[index].outputID = nil
        }
        commit(layers: layers, surfaces: reassigned)
    }

    func assignSurface(_ surfaceID: UUID, to outputID: UUID) {
        guard !isMappingLocked, outputs.contains(where: { $0.id == outputID }),
              var surface = surfaces.first(where: { $0.id == surfaceID }) else { return }
        surface.outputID = outputID == ProjectionOutput.mainID ? nil : outputID
        updateSurface(surface)
    }

    private func setOutputs(_ requestedOutputs: [ProjectionOutput]) {
        var unique: [ProjectionOutput] = []
        var seen = Set<UUID>()
        for output in requestedOutputs.map({ $0.sanitized() }) where seen.insert(output.id).inserted {
            unique.append(output)
        }
        if !seen.contains(ProjectionOutput.mainID) {
            unique.insert(.main, at: 0)
        }
        lock.lock()
        renderOutputs = unique
        lock.unlock()
        outputs = unique
    }

    @discardableResult
    func duplicateSurface(_ surfaceID: UUID) -> UUID? {
        guard !isMappingLocked else { return nil }
        guard var copy = surfaces.first(where: { $0.id == surfaceID }) else { return nil }
        let baseName = "\(copy.name) Copy"
        var name = baseName
        var suffix = 2
        while surfaces.contains(where: { $0.name == name }) {
            name = "\(baseName) \(suffix)"
            suffix += 1
        }
        copy.id = UUID()
        copy.name = name
        copy.isLocked = false
        surfaces.append(copy)
        commit(layers: layers, surfaces: surfaces)
        return copy.id
    }

    func removeSurface(_ surfaceID: UUID) {
        guard !isMappingLocked, surfaces.count > 1 else { return }
        commit(layers: layers, surfaces: surfaces.filter { $0.id != surfaceID })
    }

    func updateSurface(_ surface: ProjectionSurface) {
        var updated = surfaces
        guard let index = updated.firstIndex(where: { $0.id == surface.id }) else { return }
        var sanitizedSurface = surface
        let expansion = sanitizedSurface.maskExpansion ?? 0
        sanitizedSurface.maskExpansion = min(max(expansion.isFinite ? expansion : 0, -0.1), 0.1)
        updated[index] = sanitizedSurface
        commit(layers: layers, surfaces: updated)
    }

    func updateContentTransform(on surfaceID: UUID, _ update: (inout SurfaceContentTransform) -> Void) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }), !isMappingLocked, !surface.isLocked else { return }
        var transform = surface.contentTransform?.sanitized() ?? .identity
        update(&transform)
        transform = transform.sanitized()
        guard (surface.contentTransform?.sanitized() ?? .identity) != transform else { return }
        recordGeometryChange()
        surface.contentTransform = transform == .identity ? nil : transform
        updateSurface(surface)
    }

    func updateCorner(_ cornerIndex: Int, to point: NormalizedPoint, on surfaceID: UUID) {
        guard let surface = surfaces.first(where: { $0.id == surfaceID }),
              !isMappingLocked, !surface.isLocked, surface.corners.indices.contains(cornerIndex) else { return }
        let updatedPoint = point.clamped()
        guard surface.corners[cornerIndex] != updatedPoint else { return }
        var corners = surface.corners
        corners[cornerIndex] = updatedPoint
        applyTransformedCorners(corners, to: surface)
    }

    func setSurfaceCorners(_ corners: [NormalizedPoint], on surfaceID: UUID) {
        guard let surface = surfaces.first(where: { $0.id == surfaceID }),
              !isMappingLocked, !surface.isLocked, corners.count == 4,
              ProjectiveTransform.isConvexQuad(corners) else { return }
        applyTransformedCorners(corners, to: surface)
    }

    /// Moves both corners on one side together so an operator can reshape the
    /// keystone by dragging the edge midpoint instead of targeting two handles.
    func moveSurfaceEdge(_ edgeIndex: Int, to midpoint: NormalizedPoint, on surfaceID: UUID) {
        guard let surface = surfaces.first(where: { $0.id == surfaceID }),
              !isMappingLocked, !surface.isLocked, surface.corners.count == 4,
              (0..<4).contains(edgeIndex) else { return }
        let nextIndex = (edgeIndex + 1) % 4
        let start = surface.corners[edgeIndex]
        let end = surface.corners[nextIndex]
        let currentMidpoint = NormalizedPoint((start.x + end.x) * 0.5, (start.y + end.y) * 0.5)
        let target = midpoint.clamped()
        let dx = target.x - currentMidpoint.x
        let dy = target.y - currentMidpoint.y
        guard abs(dx) > 0.0000001 || abs(dy) > 0.0000001 else { return }

        var corners = surface.corners
        corners[edgeIndex] = NormalizedPoint(start.x + dx, start.y + dy)
        corners[nextIndex] = NormalizedPoint(end.x + dx, end.y + dy)
        applyTransformedCorners(corners, to: surface)
    }

    /// Changes one edge's width while keeping its midpoint fixed.
    /// Positive values widen the edge; negative values narrow it.
    func adjustSurfaceEdgeWidth(_ edgeIndex: Int, by amount: Double, on surfaceID: UUID) {
        guard let surface = surfaces.first(where: { $0.id == surfaceID }),
              !isMappingLocked, !surface.isLocked, surface.corners.count == 4,
              (0..<4).contains(edgeIndex), amount.isFinite, abs(amount) > 0.0000001 else { return }
        let nextIndex = (edgeIndex + 1) % 4
        let start = surface.corners[edgeIndex]
        let end = surface.corners[nextIndex]
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.0001 else { return }
        let halfAmount = amount * 0.5
        let unitX = dx / length
        let unitY = dy / length

        var corners = surface.corners
        corners[edgeIndex] = NormalizedPoint(start.x - unitX * halfAmount, start.y - unitY * halfAmount)
        corners[nextIndex] = NormalizedPoint(end.x + unitX * halfAmount, end.y + unitY * halfAmount)
        applyTransformedCorners(corners, to: surface)
    }

    func adjustHorizontalKeystone(_ amount: Double, on surfaceID: UUID) {
        adjustKeystone(amount, on: surfaceID) { corners, delta in
            guard corners.count == 4 else { return corners }
            var adjusted = corners
            adjusted[0].x += delta
            adjusted[1].x -= delta
            adjusted[2].x += delta
            adjusted[3].x -= delta
            return adjusted
        }
    }

    func adjustVerticalKeystone(_ amount: Double, on surfaceID: UUID) {
        adjustKeystone(amount, on: surfaceID) { corners, delta in
            guard corners.count == 4 else { return corners }
            var adjusted = corners
            adjusted[0].y += delta
            adjusted[1].y -= delta
            adjusted[2].y += delta
            adjusted[3].y -= delta
            return adjusted
        }
    }

    private func adjustKeystone(
        _ amount: Double,
        on surfaceID: UUID,
        transform: ([NormalizedPoint], Double) -> [NormalizedPoint]
    ) {
        guard let surface = surfaces.first(where: { $0.id == surfaceID }),
              !isMappingLocked, !surface.isLocked, amount.isFinite, abs(amount) > 0.0000001 else { return }
        applyTransformedCorners(transform(surface.corners, amount), to: surface)
    }

    func beginGeometryEdit() {
        guard geometryEditSnapshot == nil else { return }
        geometryEditSnapshot = geometrySnapshot()
    }

    func endGeometryEdit() {
        guard let startingSnapshot = geometryEditSnapshot else { return }
        geometryEditSnapshot = nil
        guard startingSnapshot != geometrySnapshot() else { return }
        geometryUndoHistory.append(startingSnapshot)
        trimGeometryHistory()
        geometryRedoHistory.removeAll()
        updateGeometryHistoryAvailability()
    }

    func translateSurface(_ surfaceID: UUID, dx: Double, dy: Double) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }), !isMappingLocked, !surface.isLocked,
              dx.isFinite, dy.isFinite else { return }
        let boundaryPoints = surface.corners
        let minimumX = boundaryPoints.map(\.x).min() ?? 0
        let maximumX = boundaryPoints.map(\.x).max() ?? 1
        let minimumY = boundaryPoints.map(\.y).min() ?? 0
        let maximumY = boundaryPoints.map(\.y).max() ?? 1
        let boundedDX = min(max(dx, -minimumX), 1 - maximumX)
        let boundedDY = min(max(dy, -minimumY), 1 - maximumY)
        guard abs(boundedDX) > 0.0000001 || abs(boundedDY) > 0.0000001 else { return }
        recordGeometryChange()
        surface.corners = surface.corners.map { NormalizedPoint($0.x + boundedDX, $0.y + boundedDY) }
        surface.meshWarp = nil
        updateSurface(surface)
    }

    func scaleSurface(_ surfaceID: UUID, scaleX: Double, scaleY: Double) {
        guard let surface = surfaces.first(where: { $0.id == surfaceID }), !isMappingLocked, !surface.isLocked,
              scaleX.isFinite, scaleY.isFinite, scaleX > 0, scaleY > 0 else { return }
        let center = geometryCenter(surface.corners)
        let transformed = surface.corners.map {
            NormalizedPoint(center.x + ($0.x - center.x) * scaleX, center.y + ($0.y - center.y) * scaleY)
        }
        applyTransformedCorners(transformed, to: surface)
    }

    func rotateSurface(_ surfaceID: UUID, degrees: Double) {
        guard let surface = surfaces.first(where: { $0.id == surfaceID }), !isMappingLocked, !surface.isLocked,
              degrees.isFinite, abs(degrees) > 0.0001 else { return }
        let center = geometryCenter(surface.corners)
        let radians = degrees * .pi / 180
        let cosine = cos(radians)
        let sine = sin(radians)
        let transformed = surface.corners.map { point -> NormalizedPoint in
            let x = point.x - center.x
            let y = point.y - center.y
            return NormalizedPoint(center.x + x * cosine - y * sine, center.y + x * sine + y * cosine)
        }
        applyTransformedCorners(transformed, to: surface)
    }

    func resetCorner(_ cornerIndex: Int, on surfaceID: UUID) {
        guard surfaces.contains(where: { $0.id == surfaceID }),
              ProjectionSurface.rectanglePoints.indices.contains(cornerIndex) else { return }
        updateCorner(cornerIndex, to: ProjectionSurface.rectanglePoints[cornerIndex], on: surfaceID)
    }

    func resetGeometry(on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }),
              !isMappingLocked, !surface.isLocked else { return }
        let meshNeedsReset = surface.meshWarp != nil
        guard surface.corners != ProjectionSurface.rectanglePoints || meshNeedsReset else { return }
        recordGeometryChange()
        surface.corners = ProjectionSurface.rectanglePoints
        surface.meshWarp = nil
        updateSurface(surface)
    }

    func undoGeometry() {
        guard geometryEditSnapshot == nil, let previous = geometryUndoHistory.popLast() else { return }
        geometryRedoHistory.append(geometrySnapshot())
        restoreGeometry(previous)
        updateGeometryHistoryAvailability()
    }

    func redoGeometry() {
        guard geometryEditSnapshot == nil, let next = geometryRedoHistory.popLast() else { return }
        geometryUndoHistory.append(geometrySnapshot())
        restoreGeometry(next)
        updateGeometryHistoryAvailability()
    }

    func updateMaskPoint(_ pointIndex: Int, to point: NormalizedPoint, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }),
              !isMappingLocked, !surface.isLocked, surface.maskPoints.indices.contains(pointIndex) else { return }
        let updatedPoint = point.clamped()
        guard surface.maskPoints[pointIndex] != updatedPoint else { return }
        recordGeometryChange()
        surface.maskPoints[pointIndex] = updatedPoint
        updateSurface(surface)
    }

    func updateMaskPathPoint(_ pathID: UUID, pointIndex: Int, to point: NormalizedPoint, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }),
              !isMappingLocked, !surface.isLocked,
              var maskPaths = surface.additionalMaskPaths,
              let pathIndex = maskPaths.firstIndex(where: { $0.id == pathID }),
              maskPaths[pathIndex].points.indices.contains(pointIndex) else { return }
        let updatedPoint = point.clamped()
        guard maskPaths[pathIndex].points[pointIndex] != updatedPoint else { return }
        recordGeometryChange()
        maskPaths[pathIndex].points[pointIndex] = updatedPoint
        surface.additionalMaskPaths = maskPaths
        updateSurface(surface)
    }

    func addMaskPoint(on surfaceID: UUID) {
        insertMaskPoint(after: 0, on: surfaceID)
    }

    func insertMaskPoint(after edgeIndex: Int, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }), !isMappingLocked, !surface.isLocked,
              surface.maskPoints.count < 32, surface.maskPoints.indices.contains(edgeIndex) else { return }
        let nextIndex = (edgeIndex + 1) % surface.maskPoints.count
        let start = surface.maskPoints[edgeIndex]
        let end = surface.maskPoints[nextIndex]
        recordGeometryChange()
        surface.maskPoints.insert(NormalizedPoint((start.x + end.x) * 0.5, (start.y + end.y) * 0.5), at: edgeIndex + 1)
        surface.maskKind = .polygon
        updateSurface(surface)
    }

    func removeLastMaskPoint(on surfaceID: UUID) {
        guard let surface = surfaces.first(where: { $0.id == surfaceID }) else { return }
        removeMaskPoint(at: surface.maskPoints.count - 1, on: surfaceID)
    }

    func removeMaskPoint(at pointIndex: Int, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }), !isMappingLocked, !surface.isLocked,
              surface.maskPoints.count > 3, surface.maskPoints.indices.contains(pointIndex) else { return }
        recordGeometryChange()
        surface.maskPoints.remove(at: pointIndex)
        surface.maskKind = .polygon
        updateSurface(surface)
    }

    func setCalibrationPattern(_ pattern: CalibrationPattern) {
        commit(layers: layers, surfaces: surfaces, calibration: pattern)
    }

    func setSurfaceSource(_ sourcePath: String?, usesLayerStack: Bool, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }) else { return }
        surface.sourcePath = sourcePath
        surface.usesLayerStack = usesLayerStack
        updateSurface(surface)
    }

    func setSurfaceAlphaMask(_ path: String?, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }), !isMappingLocked, !surface.isLocked,
              surface.alphaMaskPath != path else { return }
        recordGeometryChange()
        surface.alphaMaskPath = path
        surface.alphaMaskChannel = path == nil ? nil : (surface.alphaMaskChannel ?? .transparency)
        updateSurface(surface)
    }

    func setSurfaceAlphaMaskChannel(_ channel: ProjectionAlphaMaskChannel, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }), !isMappingLocked, !surface.isLocked,
              surface.alphaMaskPath != nil, surface.alphaMaskChannel != channel else { return }
        recordGeometryChange()
        surface.alphaMaskChannel = channel
        updateSurface(surface)
    }

    func updateSourceReference(from oldReference: String, to newReference: String) {
        guard oldReference != newReference else { return }
        var updatedSurfaces = surfaces
        var foundReference = false
        for index in updatedSurfaces.indices where updatedSurfaces[index].sourcePath == oldReference {
            updatedSurfaces[index].sourcePath = newReference
            foundReference = true
        }
        for index in updatedSurfaces.indices where updatedSurfaces[index].alphaMaskPath == oldReference {
            updatedSurfaces[index].alphaMaskPath = newReference
            foundReference = true
        }

        let updatedScenes = scenes.map { scene -> ScenePreset in
            var updated = scene
            updated.layers = scene.layers.map { layer in
                var layerState = layer
                if layerState.sourcePath == oldReference {
                    layerState.sourcePath = newReference
                    foundReference = true
                }
                return layerState
            }
            updated.surfaces = scene.surfaces.map { surface in
                var surfaceState = surface
                if surfaceState.sourcePath == oldReference {
                    surfaceState.sourcePath = newReference
                    foundReference = true
                }
                return surfaceState
            }
            return updated
        }
        guard foundReference else { return }
        commit(layers: layers, surfaces: updatedSurfaces)
        scenes = updatedScenes
    }

    func setColorCorrection(_ correction: SurfaceColorCorrection, on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }) else { return }
        surface.colorCorrection = correction.sanitized()
        updateSurface(surface)
    }

    func resetColorCorrection(on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }) else { return }
        surface.colorCorrection = nil
        updateSurface(surface)
    }

    func setEffectStack(_ effects: [SurfaceEffect], on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }) else { return }
        let sanitized = effects.prefix(SurfaceEffect.maximumStackSize).map { $0.sanitized() }
        surface.effectStack = sanitized.isEmpty ? nil : sanitized
        updateSurface(surface)
    }

    func resetEffectStack(on surfaceID: UUID) {
        guard var surface = surfaces.first(where: { $0.id == surfaceID }) else { return }
        surface.effectStack = nil
        updateSurface(surface)
    }

    func replaceMapping(with document: MappingDocument) {
        clearGeometryHistory()
        setOutputs(document.outputs ?? [.main])
        let validSurfaces = sanitizedSurfaces(document.surfaces)
        commit(layers: layers, surfaces: validSurfaces.isEmpty ? [.main] : validSurfaces)
    }

    func captureScene(named name: String) -> ScenePreset {
        let scene = makeSceneSnapshot(named: name)
        scenes.append(scene)
        currentSceneID = scene.id
        return scene
    }

    @discardableResult
    func updateSceneFromCurrentState(_ sceneID: UUID) -> ScenePreset? {
        guard let index = scenes.firstIndex(where: { $0.id == sceneID }) else { return nil }
        let previous = scenes[index]
        let updated = makeSceneSnapshot(
            named: previous.name,
            id: previous.id,
            operatorNotes: previous.operatorNotes,
            autoAdvanceAfter: previous.autoAdvanceAfter
        )
        scenes[index] = updated
        return updated
    }

    private func makeSceneSnapshot(
        named name: String,
        id: UUID = UUID(),
        operatorNotes: String? = nil,
        autoAdvanceAfter: TimeInterval? = nil
    ) -> ScenePreset {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let catalogByPath = Dictionary(snapshot().sourceCatalog.map { ($0.reference, $0) }, uniquingKeysWith: { first, _ in first })
        let surfaceStates = surfaces.map { surface -> SceneSurfaceState in
            guard let path = surface.sourcePath, let source = catalogByPath[path] else {
                return SceneSurfaceState(surface: surface)
            }
            return SceneSurfaceState(
                surface: surface,
                audioMuted: source.isAudioMuted,
                audioVolume: source.audioVolume,
                audioDelayMilliseconds: source.kind == .ndi || source.kind == .video ? source.audioDelayMilliseconds : nil,
                isLooping: source.kind == .video ? source.isLooping : nil,
                isPlaying: source.kind == .video ? source.isPlaying : nil,
                playbackTime: source.kind == .video ? source.playbackTimeSeconds : nil,
                playbackRate: source.kind == .video ? source.playbackRate : nil,
                playbackRange: source.kind == .video ? source.playbackRange : nil
            )
        }
        let scene = ScenePreset(
            id: id,
            name: trimmedName.isEmpty ? "Scene \(scenes.count + 1)" : trimmedName,
            layers: layers.map { layer in
                var state = layer.savedState
                state.isSolo = nil
                state.isLocked = nil
                return state
            },
            surfaces: surfaceStates,
            surfaceSetIsComplete: true,
            isBlackout: isBlackout,
            outputIntensity: outputIntensity,
            operatorNotes: operatorNotes,
            autoAdvanceAfter: autoAdvanceAfter
        )
        return scene
    }

    func removeScene(_ sceneID: UUID) {
        scenes.removeAll { $0.id == sceneID }
        if currentSceneID == sceneID { currentSceneID = nil }
    }

    func moveScene(_ sceneID: UUID, by offset: Int) {
        guard offset != 0, let sourceIndex = scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        let destinationIndex = sourceIndex + offset
        guard scenes.indices.contains(destinationIndex) else { return }
        var updated = scenes
        let scene = updated.remove(at: sourceIndex)
        updated.insert(scene, at: destinationIndex)
        scenes = updated
    }

    func setSceneOperatorNotes(_ notes: String, for sceneID: UUID) {
        guard let index = scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        scenes[index].operatorNotes = String(notes.prefix(2000))
    }

    func setSceneAutoAdvance(_ seconds: TimeInterval?, for sceneID: UUID) {
        guard let index = scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        scenes[index].autoAdvanceAfter = seconds.map { min(max($0.isFinite ? $0 : 0, 0), 3600) }
    }

    func renameScene(_ sceneID: UUID, to name: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, let index = scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        scenes[index].name = trimmedName
    }

    func stepCue(_ direction: Int, sources: [MediaSource]) {
        guard !scenes.isEmpty, direction != 0 else { return }
        let currentIndex = scenes.firstIndex(where: { $0.id == currentSceneID }) ?? (direction > 0 ? -1 : 0)
        let nextIndex = (currentIndex + direction + scenes.count) % scenes.count
        recallScene(scenes[nextIndex], sources: sources)
    }

    func recallScene(
        _ scene: ScenePreset,
        sources: [MediaSource],
        transitionDuration: TimeInterval = 0.35,
        transitionStyle: SceneTransitionStyle = .dissolve,
        transitionCurve: SceneTransitionCurve = .linear
    ) {
        setSourceCatalog(sources)
        let previousLayers = layers
        let currentLockStateByID = Dictionary(layers.map { ($0.id, $0.isLocked) }, uniquingKeysWith: { _, latest in latest })
        let sourcesByPath = Dictionary(sources.map { ($0.reference, $0) }, uniquingKeysWith: { first, _ in first })
        let restoredLayers = scene.layers.compactMap { saved -> RenderLayer? in
            guard let source = sourcesByPath[saved.sourcePath] else { return nil }
            return RenderLayer(
                id: saved.id,
                source: source,
                name: saved.layerName,
                isEnabled: saved.isEnabled,
                isSolo: false,
                isLocked: currentLockStateByID[saved.id] ?? false,
                opacity: saved.opacity,
                groupName: saved.groupName,
                contentTransform: saved.contentTransform,
                effectStack: saved.effectStack
            )
        }
        let restoredSurfaces = makeRestoredSurfaces(for: scene)
        let targetSurfaceStateByID = Dictionary(
            scene.surfaces.map { ($0.surfaceID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let transitioningSurfaceIDs = Set(surfaces.compactMap { current -> UUID? in
            guard let target = targetSurfaceStateByID[current.id] else { return nil }
            let geometryChanged = target.geometry.map { geometry in
                current.corners != geometry.corners
                    || current.maskKind != geometry.maskKind
                    || current.maskPoints != geometry.maskPoints
                    || current.additionalMaskPaths != geometry.additionalMaskPaths
                    || current.maskFeather != geometry.maskFeather
                    || current.maskExpansion != geometry.maskExpansion
                    || current.meshWarp != geometry.meshWarp
            } ?? false
            let hasVisualChange = current.sourcePath != target.sourcePath
                || current.usesLayerStack != target.usesLayerStack
                || current.isVisible != target.isVisible
                || current.isBlackout != target.isBlackout
                || current.isMaskInverted != target.isMaskInverted
                || current.brightness != target.brightness
                || current.opacity != target.opacity
                || current.colorCorrection != target.colorCorrection
                || current.effectStack != target.effectStack
                || current.contentTransform != target.contentTransform
                || current.alphaMaskPath != target.alphaMaskPath
                || (current.alphaMaskChannel ?? .transparency) != (target.alphaMaskChannel ?? .transparency)
                || geometryChanged
            return hasVisualChange ? current.id : nil
        })
        currentSceneID = scene.id

        let targetAudioByPath = Dictionary(
            scene.layers.map { ($0.sourcePath, $0) }
                + scene.surfaces.compactMap { state -> (String, SavedLayerState)? in
                    guard let path = state.sourcePath,
                          state.audioMuted != nil || state.audioVolume != nil || state.audioDelayMilliseconds != nil
                            || state.isLooping != nil || state.isPlaying != nil || state.playbackTime != nil
                            || state.playbackRate != nil || state.playbackRange != nil else { return nil }
                    return (path, SavedLayerState(
                        sourcePath: path,
                        isPlaying: state.isPlaying ?? false,
                        playbackTime: state.playbackTime ?? 0,
                        playbackRate: state.playbackRate,
                        isAudioMuted: state.audioMuted,
                        audioVolume: state.audioVolume,
                        audioDelayMilliseconds: state.audioDelayMilliseconds,
                        isLooping: state.isLooping,
                        playbackRange: state.playbackRange
                    ))
                },
            uniquingKeysWith: { first, _ in first }
        )
        let previousSurfaceAudioPaths = Set(surfaces.compactMap { surface -> String? in
            guard let path = surface.sourcePath,
                  sourcesByPath[path]?.kind == .ndi || sourcesByPath[path]?.kind == .video else { return nil }
            return path
        })
        let targetSurfaceAudioPaths = Set(scene.surfaces.compactMap { state -> String? in
            guard state.audioMuted != nil || state.audioVolume != nil || state.audioDelayMilliseconds != nil else { return nil }
            return state.sourcePath
        })
        let previousAudioPaths = Set(previousLayers.map { $0.source.reference }).union(previousSurfaceAudioPaths)
        let previousVideoPaths = Set(previousLayers.compactMap { $0.source.kind == .video ? $0.source.reference : nil })
            .union(surfaces.compactMap { surface -> String? in
                guard !surface.usesLayerStack,
                      let path = surface.sourcePath,
                      sourcesByPath[path]?.kind == .video else { return nil }
                return path
            })
        let activeVideoPaths = Set(restoredLayers.compactMap { $0.source.kind == .video ? $0.source.reference : nil })
            .union(restoredSurfaces.compactMap { surface -> String? in
                guard !surface.usesLayerStack,
                      let path = surface.sourcePath,
                      sourcesByPath[path]?.kind == .video else { return nil }
                return path
            })
        let audioTracks = sources.compactMap { source -> (
            source: MediaSource,
            start: Double,
            end: Double,
            targetMuted: Bool,
            targetVolume: Double
        )? in
            let target = targetAudioByPath[source.reference]
            guard target != nil || previousAudioPaths.contains(source.reference) || targetSurfaceAudioPaths.contains(source.reference) else { return nil }
            let targetMuted = target?.isAudioMuted ?? true
            let targetVolumeValue = target?.audioVolume ?? source.audioVolume
            let targetVolume = min(max(targetVolumeValue.isFinite ? targetVolumeValue : 1, 0), 1)
            let start = source.isAudioMuted ? 0 : source.audioVolume
            return (
                source,
                start,
                targetMuted ? 0 : targetVolume,
                targetMuted,
                targetVolume
            )
        }

        let transitionID = UUID()
        sceneTransitionID = transitionID
        let targetBlackout = scene.isBlackout ?? isBlackout
        setOutputIntensity(scene.outputIntensity ?? outputIntensity)
        let effectiveTransitionDuration = transitionStyle == .cut ? 0 : max(transitionDuration, 0)
        let shouldFade = effectiveTransitionDuration > 0
            && (!layers.isEmpty || !restoredLayers.isEmpty || !audioTracks.isEmpty || !transitioningSurfaceIDs.isEmpty)
        if shouldFade {
            for track in audioTracks {
                track.source.restoreAudio(isMuted: false, volume: track.start)
            }
        } else {
            for track in audioTracks {
                track.source.restoreAudio(isMuted: track.targetMuted, volume: track.targetVolume)
            }
        }
        for saved in scene.layers {
            guard let source = sourcesByPath[saved.sourcePath] else { continue }
            if let isLooping = saved.isLooping { source.setLooping(isLooping) }
            if let playbackRate = saved.playbackRate { source.setPlaybackRate(playbackRate) }
            if let playbackRange = saved.playbackRange {
                source.setPlaybackRange(playbackRange, persistPreference: false)
            }
            source.restorePlayback(isPlaying: saved.isPlaying, at: saved.playbackTime)
            if let delay = saved.audioDelayMilliseconds { source.setAudioDelayMilliseconds(delay) }
        }
        for state in scene.surfaces {
            guard let path = state.sourcePath, let source = sourcesByPath[path] else { continue }
            if let delay = state.audioDelayMilliseconds { source.setAudioDelayMilliseconds(delay) }
            if let isLooping = state.isLooping { source.setLooping(isLooping) }
            if let playbackRate = state.playbackRate { source.setPlaybackRate(playbackRate) }
            if let playbackRange = state.playbackRange {
                source.setPlaybackRange(playbackRange, persistPreference: false)
            }
            if let isPlaying = state.isPlaying {
                source.restorePlayback(isPlaying: isPlaying, at: state.playbackTime ?? source.playbackTimeSeconds)
            }
        }
        guard shouldFade else {
            commit(layers: restoredLayers, surfaces: restoredSurfaces, blackout: targetBlackout)
            stopVideoPlayback(previousPaths: previousVideoPaths, keeping: activeVideoPaths, sourcesByPath: sourcesByPath)
            return
        }

        let previousHasSoloLayers = layers.contains { $0.isEnabled && $0.isSolo }
        let targetHasSoloLayers = restoredLayers.contains { $0.isEnabled && $0.isSolo }
        let previousVisibleLayerIDs = Set(layers.compactMap { layer -> UUID? in
            guard layer.isEnabled, !previousHasSoloLayers || layer.isSolo else { return nil }
            return layer.id
        })
        let targetVisibleLayerIDs = Set(restoredLayers.compactMap { layer -> UUID? in
            guard layer.isEnabled, !targetHasSoloLayers || layer.isSolo else { return nil }
            return layer.id
        })
        let transitionSoloLayerIDs = previousVisibleLayerIDs.union(targetVisibleLayerIDs)
        let transitionUsesSolo = previousHasSoloLayers || targetHasSoloLayers
        var targetByID = Dictionary(uniqueKeysWithValues: restoredLayers.map { ($0.id, $0) })
        var tracks: [(layer: RenderLayer, start: Double, end: Double, transitionEnabled: Bool)] = []
        var matchedTargetIDs = Set<UUID>()
        for oldLayer in layers {
            if let target = targetByID.removeValue(forKey: oldLayer.id),
               target.source.reference == oldLayer.source.reference {
                matchedTargetIDs.insert(target.id)
                tracks.append((
                    target,
                    oldLayer.isEnabled ? oldLayer.opacity : 0,
                    target.isEnabled ? target.opacity : 0,
                    oldLayer.isEnabled || target.isEnabled
                ))
            } else {
                var fadingLayer = oldLayer
                fadingLayer.isEnabled = oldLayer.isEnabled
                tracks.append((fadingLayer, oldLayer.opacity, 0, oldLayer.isEnabled))
            }
        }
        for target in restoredLayers where !matchedTargetIDs.contains(target.id) {
            var appearingLayer = target
            appearingLayer.opacity = 0
            appearingLayer.isEnabled = true
            tracks.append((appearingLayer, 0, target.isEnabled ? target.opacity : 0, target.isEnabled))
        }

        let frameCount = 18
        for frame in 0...frameCount {
            let progress = Double(frame) / Double(frameCount)
            let transitionProgress = transitionCurve == .easeInOut
                ? progress * progress * (3 - 2 * progress)
                : progress
            DispatchQueue.main.asyncAfter(deadline: .now() + effectiveTransitionDuration * progress) { [weak self] in
                guard let self, self.sceneTransitionID == transitionID else { return }
                if frame == frameCount {
                    for track in audioTracks {
                        track.source.restoreAudio(isMuted: track.targetMuted, volume: track.targetVolume)
                    }
                    self.commit(
                        layers: restoredLayers,
                        surfaces: restoredSurfaces,
                        blackout: targetBlackout,
                        surfaceTransitionOpacityByID: [:],
                        isSceneTransitionFrame: true
                    )
                    self.stopVideoPlayback(previousPaths: previousVideoPaths, keeping: activeVideoPaths, sourcesByPath: sourcesByPath)
                    return
                }
                for track in audioTracks {
                    let fadeOut = max(0, 1 - transitionProgress * 2)
                    let fadeIn = max(0, (transitionProgress - 0.5) * 2)
                    let volume = transitionStyle == .dipToBlack
                        ? track.start * fadeOut + track.end * fadeIn
                        : track.start + (track.end - track.start) * transitionProgress
                    track.source.setAudioVolume(volume)
                }
                let transitioningLayers = tracks.map { track -> RenderLayer in
                    var layer = track.layer
                    let fadeOut = max(0, 1 - transitionProgress * 2)
                    let fadeIn = max(0, (transitionProgress - 0.5) * 2)
                    layer.opacity = transitionStyle == .dipToBlack
                        ? track.start * fadeOut + track.end * fadeIn
                        : track.start + (track.end - track.start) * transitionProgress
                    layer.isEnabled = track.transitionEnabled
                    layer.isSolo = transitionUsesSolo && transitionSoloLayerIDs.contains(layer.id)
                    return layer
                }
                let surfaceOpacity = transitionProgress < 0.5
                    ? 1 - transitionProgress * 2
                    : (transitionProgress - 0.5) * 2
                let transitioningSurfaceOpacityByID = Dictionary(uniqueKeysWithValues: transitioningSurfaceIDs.map {
                    ($0, min(max(surfaceOpacity, 0), 1))
                })
                self.commit(
                    layers: transitioningLayers,
                    surfaces: transitionProgress < 0.5 ? surfaces : restoredSurfaces,
                    surfaceTransitionOpacityByID: transitioningSurfaceOpacityByID,
                    isSceneTransitionFrame: true
                )
            }
        }
    }

    private func stopVideoPlayback(
        previousPaths: Set<String>,
        keeping activePaths: Set<String>,
        sourcesByPath: [String: MediaSource]
    ) {
        for path in previousPaths.subtracting(activePaths) {
            guard let source = sourcesByPath[path], source.kind == .video else { continue }
            source.restorePlayback(isPlaying: false, at: source.playbackTimeSeconds)
        }
    }

    func copyContent(from other: RenderSession) {
        stopStagedPreviewSources()
        let snapshot = other.snapshot()
        setSourceCatalog(snapshot.sourceCatalog)
        let copiedLayers = snapshot.layers.map {
            RenderLayer(
                id: $0.id,
                source: $0.source,
                name: $0.name,
                isEnabled: $0.isEnabled,
                isSolo: $0.isSolo,
                isLocked: $0.isLocked,
                opacity: $0.opacity,
                groupName: $0.groupName,
                contentTransform: $0.contentTransform,
                effectStack: $0.effectStack
            )
        }
        let copiedSurfaces: [ProjectionSurface] = other.surfaces
        commit(
            layers: copiedLayers,
            surfaces: copiedSurfaces,
            blackout: snapshot.isBlackout,
            calibration: snapshot.calibrationPattern
        )
        setOutputIntensity(snapshot.outputIntensity)
        setOutputs(other.outputs)
        scenes = other.scenes
        currentSceneID = other.currentSceneID
    }

    func stageScene(_ scene: ScenePreset, sources: [MediaSource]) {
        stopStagedPreviewSources()
        let savedLayerByPath = Dictionary(scene.layers.map { ($0.sourcePath, $0) }, uniquingKeysWith: { first, _ in first })
        let savedSurfaceByPath = Dictionary(
            scene.surfaces.compactMap { state -> (String, SceneSurfaceState)? in
                guard let path = state.sourcePath,
                      state.isLooping != nil || state.isPlaying != nil || state.playbackTime != nil
                        || state.playbackRate != nil || state.playbackRange != nil else { return nil }
                return (path, state)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let referencedPaths = Set(scene.layers.map(\.sourcePath) + scene.surfaces.compactMap(\.sourcePath))
        let stagedSourceEntries = sources.map { source -> (String, MediaSource) in
            guard referencedPaths.contains(source.reference) else { return (source.reference, source) }
            let savedLayer = savedLayerByPath[source.reference]
            let savedSurface = savedSurfaceByPath[source.reference]
            let isPlaying = savedLayer?.isPlaying ?? savedSurface?.isPlaying ?? source.isPlaying
            let playbackTime = savedLayer?.playbackTime ?? savedSurface?.playbackTime ?? source.playbackTimeSeconds
            let isLooping = savedLayer?.isLooping ?? savedSurface?.isLooping
            let playbackRate = savedLayer?.playbackRate ?? savedSurface?.playbackRate
            let playbackRange = savedLayer?.playbackRange ?? savedSurface?.playbackRange
            guard let stagedSource = source.makeSilentPreviewCopy(
                isPlaying: isPlaying,
                at: playbackTime,
                isLooping: isLooping,
                playbackRate: playbackRate,
                playbackRange: playbackRange
            ) else {
                return (source.reference, source)
            }
            stagedPreviewSources.append(stagedSource)
            return (source.reference, stagedSource)
        }
        let sourcesByPath = Dictionary(stagedSourceEntries, uniquingKeysWith: { first, _ in first })
        setSourceCatalog(Array(sourcesByPath.values))
        let stagedLayers = scene.layers.compactMap { saved -> RenderLayer? in
            guard let source = sourcesByPath[saved.sourcePath] else { return nil }
            return RenderLayer(
                id: saved.id,
                source: source,
                name: saved.layerName,
                isEnabled: saved.isEnabled,
                isSolo: false,
                isLocked: false,
                opacity: saved.opacity,
                groupName: saved.groupName,
                contentTransform: saved.contentTransform,
                effectStack: saved.effectStack
            )
        }
        let stagedSurfaces = makeRestoredSurfaces(for: scene)
        commit(layers: stagedLayers, surfaces: stagedSurfaces, blackout: scene.isBlackout)
        if let outputIntensity = scene.outputIntensity { setOutputIntensity(outputIntensity) }
    }

    private func applying(_ state: SceneSurfaceState, to original: ProjectionSurface) -> ProjectionSurface {
        var surface = state.surfaceSnapshot ?? original
        if let geometry = state.geometry {
            if geometry.corners.count == 4 && ProjectiveTransform.isConvexQuad(geometry.corners) {
                surface.corners = geometry.corners.map { $0.clamped() }
            }
            surface.maskKind = geometry.maskKind
            if geometry.maskPoints.count >= 3 && geometry.maskPoints.count <= 32 {
                surface.maskPoints = geometry.maskPoints.map { $0.clamped() }
            }
            surface.additionalMaskPaths = geometry.additionalMaskPaths?
                .prefix(7)
                .map { path in
                    ProjectionMaskPath(
                        id: path.id,
                        name: path.name,
                        operation: path.operation,
                        points: Array(path.points.prefix(32))
                    )
                }
            surface.maskFeather = geometry.maskFeather.map { min(max($0.isFinite ? $0 : 0, 0), 0.2) }
            surface.maskExpansion = geometry.maskExpansion.map { min(max($0.isFinite ? $0 : 0, -0.2), 0.2) }
            surface.meshWarp = geometry.meshWarp?.sanitized()
        }
        surface.sourcePath = state.sourcePath
        surface.usesLayerStack = state.usesLayerStack
        surface.isVisible = state.isVisible
        surface.isBlackout = state.isBlackout
        surface.isMaskInverted = state.isMaskInverted
        surface.brightness = min(max(state.brightness.isFinite ? state.brightness : 1, 0), 1)
        surface.opacity = min(max(state.opacity.isFinite ? state.opacity : 1, 0), 1)
        surface.colorCorrection = state.colorCorrection?.sanitized()
        surface.effectStack = state.effectStack?
            .prefix(SurfaceEffect.maximumStackSize)
            .map { $0.sanitized() }
        surface.contentTransform = state.contentTransform?.sanitized()
        surface.alphaMaskPath = state.alphaMaskPath
        surface.alphaMaskChannel = state.alphaMaskChannel
        if let outputID = surface.outputID, !outputs.contains(where: { $0.id == outputID }) {
            surface.outputID = nil
        }
        return surface
    }

    private func makeRestoredSurfaces(for scene: ScenePreset) -> [ProjectionSurface] {
        if scene.surfaceSetIsComplete == true {
            return scene.surfaces.compactMap { state in
                guard let original = surfaces.first(where: { $0.id == state.surfaceID })
                        ?? state.surfaceSnapshot else { return nil }
                return applying(state, to: original)
            }
        }

        var restored = surfaces
        for state in scene.surfaces {
            guard let index = restored.firstIndex(where: { $0.id == state.surfaceID }) else { continue }
            restored[index] = applying(state, to: restored[index])
        }
        return restored
    }

    private func stopStagedPreviewSources() {
        stagedPreviewSources.forEach { $0.stop() }
        stagedPreviewSources.removeAll()
    }

    func replaceShow(with document: ShowDocument, sources: [MediaSource]) {
        setSourceCatalog(sources)
        clearGeometryHistory()
        setOutputs(document.outputs ?? [.main])
        let validSurfaces = sanitizedSurfaces(document.surfaces)
        let sourcesByPath = Dictionary(sources.map { ($0.reference, $0) }, uniquingKeysWith: { first, _ in first })
        let restoredLayers = document.layers.compactMap { saved -> RenderLayer? in
            guard let source = sourcesByPath[saved.sourcePath] else { return nil }
            source.restoreAudio(isMuted: saved.isAudioMuted ?? true, volume: saved.audioVolume ?? 1)
            if let delay = saved.audioDelayMilliseconds { source.setAudioDelayMilliseconds(delay) }
            if let isLooping = saved.isLooping { source.setLooping(isLooping) }
            if let playbackRate = saved.playbackRate { source.setPlaybackRate(playbackRate) }
            if let playbackRange = saved.playbackRange {
                source.setPlaybackRange(playbackRange, persistPreference: false)
            }
            source.restorePlayback(isPlaying: saved.isPlaying, at: saved.playbackTime)
            return RenderLayer(
                id: saved.id,
                source: source,
                name: saved.layerName,
                isEnabled: saved.isEnabled,
                isSolo: saved.isSolo ?? false,
                isLocked: saved.isLocked ?? false,
                opacity: saved.opacity,
                groupName: saved.groupName,
                contentTransform: saved.contentTransform,
                effectStack: saved.effectStack
            )
        }
        for saved in document.sourceAudio ?? [] {
            guard let source = sourcesByPath[saved.sourcePath] else { continue }
            source.restoreAudio(isMuted: saved.audioMuted, volume: saved.audioVolume)
            source.setAudioDelayMilliseconds(saved.audioDelayMilliseconds)
            if let isLooping = saved.isLooping { source.setLooping(isLooping) }
            if let playbackRate = saved.playbackRate { source.setPlaybackRate(playbackRate) }
            if let playbackRange = saved.playbackRange {
                source.setPlaybackRange(playbackRange, persistPreference: false)
            }
            if let isPlaying = saved.isPlaying, let playbackTime = saved.playbackTime {
                source.restorePlayback(isPlaying: isPlaying, at: playbackTime)
            }
        }
        commit(layers: restoredLayers, surfaces: validSurfaces.isEmpty ? [.main] : validSurfaces)
        scenes = document.scenes
        currentSceneID = nil
    }

    func hasLayer(sourcePath: String) -> Bool {
        layers.contains { $0.source.reference == sourcePath }
    }

    private func sanitizedSurfaces(_ input: [ProjectionSurface]) -> [ProjectionSurface] {
        input.compactMap { original in
            var surface = original
            guard surface.corners.count == 4, (3...32).contains(surface.maskPoints.count) else { return nil }
            if let outputID = surface.outputID, !outputs.contains(where: { $0.id == outputID }) {
                surface.outputID = nil
            }
            surface.corners = surface.corners.map { $0.clamped() }
            surface.maskPoints = surface.maskPoints.map { $0.clamped() }
            let maskPaths = (surface.additionalMaskPaths ?? []).prefix(7).compactMap { path -> ProjectionMaskPath? in
                guard (3...32).contains(path.points.count) else { return nil }
                return ProjectionMaskPath(
                    id: path.id,
                    name: path.name.isEmpty ? "Mask Path" : path.name,
                    operation: path.operation,
                    points: path.points
                )
            }
            surface.additionalMaskPaths = maskPaths.isEmpty ? nil : maskPaths
            surface.contentTransform = surface.contentTransform?.sanitized()
            surface.maskFeather = min(max(surface.maskFeather ?? 0, 0), 0.05)
            let maskExpansion = surface.maskExpansion ?? 0
            surface.maskExpansion = min(max(maskExpansion.isFinite ? maskExpansion : 0, -0.1), 0.1)
            surface.meshWarp = surface.meshWarp?.sanitized()
            guard surface.hasUsableGeometry else { return nil }
            surface.brightness = min(max(surface.brightness, 0), 1)
            surface.opacity = min(max(surface.opacity, 0), 1)
            surface.colorCorrection = surface.colorCorrection?.sanitized()
            surface.effectStack = surface.effectStack?
                .prefix(SurfaceEffect.maximumStackSize)
                .map { $0.sanitized() }
            return surface
        }
    }

    func snapshot() -> RenderSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return RenderSnapshot(
            layers: renderLayers,
            sourceCatalog: renderSourceCatalog,
            surfaces: renderSurfaces,
            isBlackout: renderBlackout,
            outputIntensity: renderOutputIntensity,
            calibrationPattern: renderCalibrationPattern,
            surfaceTransitionOpacityByID: renderSurfaceTransitionOpacityByID,
            maximumVisibleSurfaces: renderMaximumVisibleSurfaces,
            maximumActiveLayers: renderMaximumActiveLayers,
            visualEffectsEnabled: renderVisualEffectsEnabled
        )
    }

    private func applyTransformedCorners(_ corners: [NormalizedPoint], to original: ProjectionSurface) {
        guard var surface = surfaces.first(where: { $0.id == original.id }) else { return }
        let fittedCorners = fitCornersToCanvas(corners)
        guard ProjectiveTransform.isConvexQuad(fittedCorners), surface.corners != fittedCorners else { return }
        surface.corners = fittedCorners
        surface.meshWarp = nil
        guard surface.hasUsableGeometry else { return }
        recordGeometryChange()
        updateSurface(surface)
    }

    private func fitCornersToCanvas(_ corners: [NormalizedPoint]) -> [NormalizedPoint] {
        guard !corners.isEmpty else { return corners }
        let minX = corners.map(\.x).min() ?? 0
        let maxX = corners.map(\.x).max() ?? 1
        let minY = corners.map(\.y).min() ?? 0
        let maxY = corners.map(\.y).max() ?? 1
        let width = maxX - minX
        let height = maxY - minY
        let scale = min(1, 1 / max(width, 1), 1 / max(height, 1))
        let centerX = (minX + maxX) * 0.5
        let centerY = (minY + maxY) * 0.5
        let scaled = corners.map {
            NormalizedPoint(centerX + ($0.x - centerX) * scale, centerY + ($0.y - centerY) * scale)
        }
        let scaledMinX = scaled.map(\.x).min() ?? 0
        let scaledMaxX = scaled.map(\.x).max() ?? 1
        let scaledMinY = scaled.map(\.y).min() ?? 0
        let scaledMaxY = scaled.map(\.y).max() ?? 1
        let offsetX = scaledMinX < 0 ? -scaledMinX : (scaledMaxX > 1 ? 1 - scaledMaxX : 0)
        let offsetY = scaledMinY < 0 ? -scaledMinY : (scaledMaxY > 1 ? 1 - scaledMaxY : 0)
        return scaled.map { NormalizedPoint($0.x + offsetX, $0.y + offsetY) }
    }

    private func geometryCenter(_ points: [NormalizedPoint]) -> NormalizedPoint {
        guard !points.isEmpty else { return NormalizedPoint(0.5, 0.5) }
        return NormalizedPoint(
            points.reduce(0) { $0 + $1.x } / Double(points.count),
            points.reduce(0) { $0 + $1.y } / Double(points.count)
        )
    }

    private func geometrySnapshot() -> [SurfaceGeometrySnapshot] {
        surfaces.map { SurfaceGeometrySnapshot($0, outputs: outputs) }
    }

    private func recordGeometryChange() {
        guard geometryEditSnapshot == nil else { return }
        geometryUndoHistory.append(geometrySnapshot())
        trimGeometryHistory()
        geometryRedoHistory.removeAll()
        updateGeometryHistoryAvailability()
    }

    private func trimGeometryHistory() {
        let maximumHistoryCount = 100
        if geometryUndoHistory.count > maximumHistoryCount {
            geometryUndoHistory.removeFirst(geometryUndoHistory.count - maximumHistoryCount)
        }
    }

    private func restoreGeometry(_ snapshot: [SurfaceGeometrySnapshot]) {
        let geometryByID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, $0) })
        if let savedOutputs = snapshot.first?.outputs {
            setOutputs(savedOutputs)
        }
        let restoredSurfaces = surfaces.map { current -> ProjectionSurface in
            guard let geometry = geometryByID[current.id] else { return current }
            var restored = current
            restored.corners = geometry.corners
            restored.maskPoints = geometry.maskPoints
            restored.additionalMaskPaths = geometry.additionalMaskPaths.isEmpty ? nil : geometry.additionalMaskPaths
            restored.alphaMaskPath = geometry.alphaMaskPath
            restored.alphaMaskChannel = geometry.alphaMaskChannel
            restored.meshWarp = geometry.meshWarp
            restored.contentTransform = geometry.contentTransform
            return restored
        }
        commit(layers: layers, surfaces: restoredSurfaces)
    }

    private func updateGeometryHistoryAvailability() {
        canUndoGeometry = !geometryUndoHistory.isEmpty
        canRedoGeometry = !geometryRedoHistory.isEmpty
    }

    private func clearGeometryHistory() {
        geometryUndoHistory.removeAll()
        geometryRedoHistory.removeAll()
        geometryEditSnapshot = nil
        updateGeometryHistoryAvailability()
    }

    private func commit(
        layers: [RenderLayer],
        surfaces: [ProjectionSurface],
        blackout: Bool? = nil,
        calibration: CalibrationPattern? = nil,
        surfaceTransitionOpacityByID: [UUID: Double] = [:],
        isSceneTransitionFrame: Bool = false
    ) {
        if !isSceneTransitionFrame {
            sceneTransitionID = UUID()
        }
        lock.lock()
        renderLayers = layers
        renderSurfaces = surfaces.map(RenderSurface.init)
        renderSurfaceTransitionOpacityByID = surfaceTransitionOpacityByID
        if let blackout { renderBlackout = blackout }
        if let calibration { renderCalibrationPattern = calibration }
        let currentBlackout = renderBlackout
        let currentCalibration = renderCalibrationPattern
        lock.unlock()

        self.layers = layers
        self.surfaces = surfaces
        isBlackout = currentBlackout
        calibrationPattern = currentCalibration
    }
}
