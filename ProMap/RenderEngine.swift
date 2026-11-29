import AppKit
import AVFoundation
import Combine
import CoreVideo
import Metal
import MetalKit
import QuartzCore

final class MetalRenderer: NSObject, ObservableObject, MTKViewDelegate {
    @Published private(set) var gpuName = "Metal device unavailable"
    @Published private(set) var renderingAvailable = false
    @Published private(set) var presentedFPS = 0.0
    @Published private(set) var presentedFPSByOutputID: [UUID: Double] = [:]
    @Published private(set) var latePresentationPercentByOutputID: [UUID: Double] = [:]
    @Published private(set) var gpuTimeMillisecondsByOutputID: [UUID: Double] = [:]
    @Published private(set) var gpuTimingStatusByOutputID: [UUID: String] = [:]
    @Published private(set) var cpuFrameBuildMillisecondsByOutputID: [UUID: Double] = [:]

    private(set) var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var fastNDIPipeline: MTLRenderPipelineState?
    private var fallbackTexture: MTLTexture?
    private var textureCache: CVMetalTextureCache?
    private struct ViewRenderTarget {
        let session: RenderSession
        let outputID: UUID
        let isProjectorOutput: Bool
    }
    private var sessionsByView: [ObjectIdentifier: ViewRenderTarget] = [:]
    private let sessionsLock = NSLock()
    private var previewSessionSubscriptions: [ObjectIdentifier: (sessionID: ObjectIdentifier, cancellable: AnyCancellable)] = [:]
    private let texturePruneLock = NSLock()
    private var lastTexturePruneTime: CFTimeInterval = 0
    private let frameRateLock = NSLock()
    private let gpuTimingLock = NSLock()
    private let cpuTimingLock = NSLock()
    private struct FrameRateCounter {
        var outputID: UUID
        var isProjectorOutput: Bool
        var intervalStart: CFTimeInterval
        var frameCount: Int
        var measuredFPS: Double
        var lastSampleTime: CFTimeInterval
        var targetFramesPerSecond: Double
        var lastPresentedTime: CFTimeInterval?
        var measuredIntervals: Int
        var lateIntervals: Int
        var latePresentationPercent: Double
    }
    private var frameRateCounters: [ObjectIdentifier: FrameRateCounter] = [:]
    private struct GPUTimingCounter {
        var outputID: UUID
        var isProjectorOutput: Bool
        var windowStart: CFTimeInterval
        var totalMilliseconds: Double
        var sampleCount: Int
        var averageMilliseconds: Double?
        var lastSampleTime: CFTimeInterval
    }
    private var gpuTimingCounters: [ObjectIdentifier: GPUTimingCounter] = [:]
    private var gpuTimingStatusesByView: [ObjectIdentifier: (outputID: UUID, isProjectorOutput: Bool, message: String)] = [:]
    private var cpuFrameBuildByView: [ObjectIdentifier: (outputID: UUID, milliseconds: Double)] = [:]
    private var lastCPUFrameBuildPublishTime: CFTimeInterval = 0

    var usesLowPowerGPU: Bool? { device?.isLowPower }

    private struct CachedTexture {
        let texture: MTLTexture
        let cvTexture: CVMetalTexture?
        let frameSequence: UInt64?
        let isOpaqueSource: Bool

        init(texture: MTLTexture, cvTexture: CVMetalTexture?, frameSequence: UInt64? = nil, isOpaqueSource: Bool = false) {
            self.texture = texture
            self.cvTexture = cvTexture
            self.frameSequence = frameSequence
            self.isOpaqueSource = isOpaqueSource
        }
    }

    private struct FrameRateAggregate {
        let fps: Double
        let latePercent: Double
    }

    private let textureLock = NSLock()
    private var textures: [UUID: CachedTexture] = [:]
    private var failedTextureIDs: Set<UUID> = []
    private struct FastMaskGeometryKey: Equatable {
        let corners: [NormalizedPoint]
        let maskPoints: [NormalizedPoint]
    }
    private struct FastMaskGeometry {
        let key: FastMaskGeometryKey
        // Each vertex is two float4 values: output/source coordinates, then clip W.
        let packedVertices: [SIMD4<Float>]
        let vertexCount: Int
    }
    private let fastMaskGeometryLock = NSLock()
    private var fastMaskGeometryBySurfaceID: [UUID: FastMaskGeometry] = [:]

    override init() {
        super.init()

        let devices = MTLCopyAllDevices()
        guard let selectedDevice = devices.first(where: { !$0.isLowPower })
            ?? devices.first
            ?? MTLCreateSystemDefaultDevice()
        else {
            gpuName = "No compatible Metal GPU found"
            return
        }

        device = selectedDevice
        gpuName = selectedDevice.name
        commandQueue = selectedDevice.makeCommandQueue()

        if let commandQueue = commandQueue {
            _ = commandQueue
        } else {
            gpuName = "Could not create a Metal command queue"
            return
        }

        var createdTextureCache: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(
            kCFAllocatorDefault,
            nil,
            selectedDevice,
            nil,
            &createdTextureCache
        )
        if cacheStatus == kCVReturnSuccess {
            textureCache = createdTextureCache
        }

        let fallbackDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        fallbackDescriptor.usage = .shaderRead
        if let texture = selectedDevice.makeTexture(descriptor: fallbackDescriptor) {
            let white: [UInt8] = [255, 255, 255, 255]
            white.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: base, bytesPerRow: 4)
                }
            }
            fallbackTexture = texture
        }

        guard
            let library = selectedDevice.makeDefaultLibrary(),
            let vertexFunction = library.makeFunction(name: "surfaceVertex"),
            let fragmentFunction = library.makeFunction(name: "texturedFragment")
        else {
            gpuName = "Metal shader library could not be loaded"
            return
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        do {
            pipeline = try selectedDevice.makeRenderPipelineState(descriptor: descriptor)
            let fastDescriptor = MTLRenderPipelineDescriptor()
            fastDescriptor.vertexFunction = library.makeFunction(name: "fastMappingVertex")
            fastDescriptor.fragmentFunction = library.makeFunction(name: "fastNDIFragment")
            fastDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            fastDescriptor.colorAttachments[0].isBlendingEnabled = true
            fastDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            fastDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            fastDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            fastDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            fastNDIPipeline = try? selectedDevice.makeRenderPipelineState(descriptor: fastDescriptor)
            renderingAvailable = true
        } catch {
            gpuName = "Metal pipeline error: \(error.localizedDescription)"
        }
    }

    func makeView(
        session: RenderSession,
        outputID: UUID = ProjectionOutput.mainID,
        frame: CGRect = .zero,
        preferredFramesPerSecond: Int = 60,
        previewScale: Double = 1,
        continuesRenderingWhenEmpty: Bool = false,
        isProjectorOutput: Bool = false,
        onClose: (() -> Void)? = nil
    ) -> MTKView {
        let view = OutputMetalView(frame: frame, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.isProjectorView = isProjectorOutput
        view.continuesRenderingWhenEmpty = continuesRenderingWhenEmpty
        view.setPreviewScale(previewScale)
        view.framebufferOnly = !(isProjectorOutput && (NDIOutputService.shared.isEnabled || SyphonOutputService.shared.isEnabled))
        view.desiredFramesPerSecond = max(preferredFramesPerSecond, 1)
        view.preferredFramesPerSecond = preferredFramesPerSecond
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.closeOutput = onClose
        updateSession(
            for: view,
            session: session,
            outputID: outputID,
            isProjectorOutput: isProjectorOutput,
            continuesRenderingWhenEmpty: continuesRenderingWhenEmpty
        )
        view.delegate = self
        return view
    }

    func updateSession(
        for view: MTKView,
        session: RenderSession,
        outputID: UUID = ProjectionOutput.mainID,
        isProjectorOutput: Bool = false,
        previewScale: Double = 1,
        continuesRenderingWhenEmpty: Bool = false
    ) {
        let viewID = ObjectIdentifier(view)
        sessionsLock.lock()
        sessionsByView[viewID] = ViewRenderTarget(
            session: session,
            outputID: outputID,
            isProjectorOutput: isProjectorOutput
        )
        sessionsLock.unlock()
        (view as? OutputMetalView)?.continuesRenderingWhenEmpty = continuesRenderingWhenEmpty
        if !isProjectorOutput {
            if previewSessionSubscriptions[viewID]?.sessionID != ObjectIdentifier(session) {
                previewSessionSubscriptions[viewID]?.cancellable.cancel()
                let previewView = view as? OutputMetalView
                let sessionChanges = session.objectWillChange.map { _ in () }
                let subscription = Publishers.Merge(sessionChanges, session.renderInvalidation)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak previewView] _ in
                        previewView?.wakeForRender()
                    }
                previewSessionSubscriptions[viewID] = (
                    sessionID: ObjectIdentifier(session),
                    cancellable: subscription
                )
            }
            (view as? OutputMetalView)?.wakeForRender()
        }
        (view as? OutputMetalView)?.setPreviewScale(previewScale)
    }

    func updatePreviewFrameRate(for view: MTKView, preferredFramesPerSecond: Int) {
        guard let previewView = view as? OutputMetalView else { return }
        let desiredRate = max(preferredFramesPerSecond, 1)
        previewView.desiredFramesPerSecond = desiredRate
        previewView.preferredFramesPerSecond = desiredRate
    }

    func releaseView(_ view: MTKView) {
        let viewID = ObjectIdentifier(view)
        previewSessionSubscriptions.removeValue(forKey: viewID)?.cancellable.cancel()
        sessionsLock.lock()
        sessionsByView.removeValue(forKey: viewID)
        sessionsLock.unlock()
        gpuTimingLock.lock()
        gpuTimingCounters.removeValue(forKey: ObjectIdentifier(view))
        gpuTimingStatusesByView.removeValue(forKey: ObjectIdentifier(view))
        let remainingGPUTimes = Self.gpuTimesByOutput(gpuTimingCounters)
        let remainingGPUStatuses = Self.gpuStatusesByOutput(gpuTimingStatusesByView)
        gpuTimingLock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.gpuTimeMillisecondsByOutputID = remainingGPUTimes
            self?.gpuTimingStatusByOutputID = remainingGPUStatuses
        }
        cpuTimingLock.lock()
        cpuFrameBuildByView.removeValue(forKey: ObjectIdentifier(view))
        let remainingCPUFrameBuild = Dictionary(grouping: cpuFrameBuildByView.values, by: \.outputID)
            .mapValues { $0.map(\.milliseconds).max() ?? 0 }
        cpuTimingLock.unlock()
        DispatchQueue.main.async { [weak self] in self?.cpuFrameBuildMillisecondsByOutputID = remainingCPUFrameBuild }
        frameRateLock.lock()
        frameRateCounters.removeValue(forKey: ObjectIdentifier(view))
        let aggregates = Self.frameRatesByOutput(frameRateCounters)
        let currentMaximum = aggregates.values.map(\.fps).max() ?? 0
        let ratesByOutput = aggregates.mapValues(\.fps)
        let latePercentByOutput = aggregates.mapValues(\.latePercent)
        frameRateLock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.presentedFPS = currentMaximum
            self?.presentedFPSByOutputID = ratesByOutput
            self?.latePresentationPercentByOutputID = latePercentByOutput
        }
        view.isPaused = true
        view.delegate = nil
    }

    private func renderTarget(for view: MTKView) -> ViewRenderTarget? {
        sessionsLock.lock()
        defer { sessionsLock.unlock() }
        return sessionsByView[ObjectIdentifier(view)]
    }

    private func activeSessions() -> [RenderSession] {
        sessionsLock.lock()
        let entries = Array(sessionsByView.values.map(\.session))
        sessionsLock.unlock()
        var seen = Set<ObjectIdentifier>()
        return entries.filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    func estimatedTextureMemoryBytes() -> UInt64 {
        textureLock.lock()
        defer { textureLock.unlock() }
        return textures.values.reduce(UInt64(0)) { total, cached in
            total + UInt64(cached.texture.allocatedSize)
        }
    }

    private static func gpuTimesByOutput(_ counters: [ObjectIdentifier: GPUTimingCounter]) -> [UUID: Double] {
        var times: [UUID: Double] = [:]
        for (outputID, samples) in Dictionary(grouping: counters.values, by: \.outputID) {
            let projectorSamples = samples.filter(\.isProjectorOutput)
            for sample in projectorSamples.isEmpty ? samples : projectorSamples {
                guard let average = sample.averageMilliseconds else { continue }
                times[outputID] = max(times[outputID] ?? 0, average)
            }
        }
        return times
    }

    private func recordGPUTime(_ milliseconds: Double, for viewID: ObjectIdentifier, outputID: UUID, isProjectorOutput: Bool) {
        let now = CACurrentMediaTime()
        gpuTimingLock.lock()
        var counter = gpuTimingCounters[viewID] ?? GPUTimingCounter(
            outputID: outputID,
            isProjectorOutput: isProjectorOutput,
            windowStart: now,
            totalMilliseconds: 0,
            sampleCount: 0,
            averageMilliseconds: nil,
            lastSampleTime: now
        )
        counter.outputID = outputID
        counter.isProjectorOutput = isProjectorOutput
        gpuTimingStatusesByView[viewID] = (outputID, isProjectorOutput, "Metal GPU timestamps available")
        counter.totalMilliseconds += milliseconds
        counter.sampleCount += 1
        counter.lastSampleTime = now
        let elapsed = now - counter.windowStart
        if elapsed >= 1.0 {
            counter.averageMilliseconds = counter.totalMilliseconds / Double(max(counter.sampleCount, 1))
            counter.windowStart = now
            counter.totalMilliseconds = 0
            counter.sampleCount = 0
        }
        gpuTimingCounters[viewID] = counter
        gpuTimingCounters = gpuTimingCounters.filter { now - $0.value.lastSampleTime <= 2 }
        let timesByOutput = Self.gpuTimesByOutput(gpuTimingCounters)
        let gpuStatuses = elapsed >= 0.5 ? Self.gpuStatusesByOutput(gpuTimingStatusesByView) : nil
        gpuTimingLock.unlock()
        if let gpuStatuses {
            DispatchQueue.main.async { [weak self] in
                self?.gpuTimeMillisecondsByOutputID = timesByOutput
                self?.gpuTimingStatusByOutputID = gpuStatuses
            }
        }
    }

    private func recordMissingGPUTimestamp(for viewID: ObjectIdentifier, outputID: UUID, isProjectorOutput: Bool) {
        let message = "Metal completed the frame without GPU timestamps"
        gpuTimingLock.lock()
        let shouldPublish = gpuTimingStatusesByView[viewID]?.message != message
        gpuTimingStatusesByView[viewID] = (outputID, isProjectorOutput, message)
        let statuses = Self.gpuStatusesByOutput(gpuTimingStatusesByView)
        gpuTimingLock.unlock()
        guard shouldPublish else { return }
        DispatchQueue.main.async { [weak self] in self?.gpuTimingStatusByOutputID = statuses }
    }

    private static func gpuStatusesByOutput(
        _ statuses: [ObjectIdentifier: (outputID: UUID, isProjectorOutput: Bool, message: String)]
    ) -> [UUID: String] {
        var result: [UUID: String] = [:]
        for (outputID, entries) in Dictionary(grouping: statuses.values, by: \.outputID) {
            let projectors = entries.filter(\.isProjectorOutput)
            let selected = projectors.isEmpty ? entries : projectors
            result[outputID] = selected.first?.message
        }
        return result
    }

    private func recordCPUFrameBuild(_ milliseconds: Double, for viewID: ObjectIdentifier, outputID: UUID) {
        let now = CACurrentMediaTime()
        cpuTimingLock.lock()
        cpuFrameBuildByView[viewID] = (outputID, milliseconds)
        guard now - lastCPUFrameBuildPublishTime >= 1.0 else {
            cpuTimingLock.unlock()
            return
        }
        lastCPUFrameBuildPublishTime = now
        let values = Dictionary(grouping: cpuFrameBuildByView.values, by: \.outputID)
            .mapValues { $0.map(\.milliseconds).max() ?? 0 }
        cpuTimingLock.unlock()
        DispatchQueue.main.async { [weak self] in self?.cpuFrameBuildMillisecondsByOutputID = values }
    }

    private static func frameRatesByOutput(_ counters: [ObjectIdentifier: FrameRateCounter]) -> [UUID: FrameRateAggregate] {
        Dictionary(grouping: counters.values, by: \.outputID).mapValues { samples in
            let projectorSamples = samples.filter(\.isProjectorOutput)
            let selectedSamples = projectorSamples.isEmpty ? samples : projectorSamples
            return FrameRateAggregate(
                fps: selectedSamples.map(\.measuredFPS).max() ?? 0,
                latePercent: selectedSamples.map(\.latePresentationPercent).max() ?? 0
            )
        }
    }

    private static func maximumFrameRate(_ counters: [ObjectIdentifier: FrameRateCounter]) -> Double {
        frameRatesByOutput(counters).values.map(\.fps).max() ?? 0
    }

    private func pruneUnusedTexturesIfNeeded() {
        let now = CACurrentMediaTime()
        texturePruneLock.lock()
        guard now - lastTexturePruneTime >= 2 else {
            texturePruneLock.unlock()
            return
        }
        lastTexturePruneTime = now
        texturePruneLock.unlock()

        let snapshots = activeSessions().map { $0.snapshot() }
        let sourceIDs = Set(snapshots.flatMap { snapshot in
            let sourceByReference = Dictionary(
                snapshot.sourceCatalog.map { ($0.reference, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let directSurfaceIDs = snapshot.surfaces.compactMap { surface -> UUID? in
                guard let reference = surface.sourcePath else { return nil }
                return sourceByReference[reference]?.id
            }
            let fallbackMediaIDs = snapshot.sourceCatalog.compactMap { $0.ndiFallbackMediaSource?.id }
            return snapshot.layers.map { $0.source.id } + directSurfaceIDs + fallbackMediaIDs
        })
        pruneUnusedTextures(keeping: sourceIDs)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard
            let commandQueue,
            let target = renderTarget(for: view),
            let commandBuffer = commandQueue.makeCommandBuffer(),
            let passDescriptor = view.currentRenderPassDescriptor,
            let drawable = view.currentDrawable
        else { return }

        let frameBuildStartTime = CACurrentMediaTime()
        let snapshot = target.session.snapshot()
        let hasRenderableContent = pipeline != nil
            && Self.hasRenderableContent(in: snapshot, outputID: target.outputID)
        passDescriptor.colorAttachments[0].loadAction = .clear
        passDescriptor.colorAttachments[0].storeAction = .store
        passDescriptor.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        guard let outputEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return
        }
        var encoder = outputEncoder

        var blankPreviewGeneration: UInt64?
        if !target.isProjectorOutput, let previewView = view as? OutputMetalView {
            previewView.preferredFramesPerSecond = hasRenderableContent
                ? previewView.desiredFramesPerSecond
                : 1
            blankPreviewGeneration = hasRenderableContent || previewView.continuesRenderingWhenEmpty
                ? nil
                : previewView.renderGeneration
        }
        if hasRenderableContent, let pipeline {
                pruneUnusedTexturesIfNeeded()
                var inFlightCVTextures: [CVMetalTexture] = []
                let pattern = snapshot.calibrationPattern
                let hasSoloLayers = snapshot.layers.contains { $0.isEnabled && $0.isSolo }
                let enabledLayers = snapshot.layers
                    .filter { $0.isEnabled && (!hasSoloLayers || $0.isSolo) }
                    .suffix(snapshot.maximumActiveLayers)
                    .map { $0 }
                let layersByReference = Dictionary(grouping: enabledLayers, by: { $0.source.reference })
                let sourceByReference = Dictionary(
                    snapshot.sourceCatalog.map { ($0.reference, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                let outputSize = SIMD2<Float>(Float(drawable.texture.width), Float(drawable.texture.height))
                let activeSurfaces = snapshot.surfaces.filter {
                    ($0.outputID ?? ProjectionOutput.mainID) == target.outputID
                        && $0.isVisible && !$0.isBlackout && $0.hasUsableGeometry
                }.suffix(snapshot.maximumVisibleSurfaces)
                for surface in activeSurfaces {
                    let content = surface.contentTransform?.sanitized() ?? .identity
                    var contentParameters = SIMD4<Float>(
                        Float(content.zoomX),
                        Float(content.zoomY),
                        Float(content.offsetX),
                        Float(content.offsetY)
                    )
                    var contentRotation = Float(content.rotationDegrees * .pi / 180)
                    var contentFlips: UInt32 = 0
                    if content.isFlippedHorizontally { contentFlips |= 1 }
                    if content.isFlippedVertically { contentFlips |= 2 }
                    var contentSkew = SIMD4<Float>(
                        Float(content.skewX),
                        Float(content.skewY),
                        0,
                        0
                    )
                    guard surface.hasUsableGeometry,
                          let transform = ProjectiveTransform.make(
                            from: surface.corners,
                            to: ProjectionSurface.rectanglePoints
                          ) else { continue }

                    let assignedLayers: [RenderLayer]
                    if pattern != .off {
                        assignedLayers = []
                    } else if let sourcePath = surface.sourcePath {
                        if let sourceLayers = layersByReference[sourcePath] {
                            assignedLayers = sourceLayers.filter { $0.isEnabled && (!hasSoloLayers || $0.isSolo) }
                        } else if let source = sourceByReference[sourcePath] {
                            assignedLayers = [RenderLayer(source: source)]
                        } else {
                            assignedLayers = []
                        }
                    } else if surface.usesLayerStack {
                        assignedLayers = enabledLayers
                    } else {
                        assignedLayers = []
                    }

                    let drawSources: [(
                        CachedTexture,
                        Float,
                        [SurfaceEffect],
                        VisualGenerator?,
                        SurfaceContentTransform,
                        Bool
                    )]
                    if pattern != .off {
                        guard let fallbackTexture else { continue }
                        drawSources = [(
                            CachedTexture(texture: fallbackTexture, cvTexture: nil),
                            1,
                            [],
                            nil,
                            .identity,
                            false
                        )]
                    } else {
                        drawSources = assignedLayers.compactMap { layer in
                            guard layer.opacity > 0, let cached = texture(for: layer.source) else { return nil }
                            if let cvTexture = cached.cvTexture { inFlightCVTextures.append(cvTexture) }
                            return (
                                cached,
                                Float(layer.opacity),
                                snapshot.visualEffectsEnabled ? layer.effectStack ?? [] : [],
                                layer.source.generator,
                                layer.contentTransform?.sanitized() ?? .identity,
                                layer.source.kind == .ndi
                            )
                        }
                    }
                    guard !drawSources.isEmpty else { continue }

                    let homography = transform.map(Float.init)
                    let vertexData = quadVertices(for: surface)
                    guard !vertexData.isEmpty else { continue }
                    let colorCorrection = snapshot.visualEffectsEnabled
                        ? surface.colorCorrection?.sanitized() ?? .neutral
                        : .neutral
                    let surfaceEffects = snapshot.visualEffectsEnabled
                        ? (surface.effectStack ?? []).filter(\.isEnabled)
                        : []
                    let fastMappingCandidate = fastNDIPipeline != nil
                        && content == .identity
                        && surfaceEffects.isEmpty
                        && colorCorrection == .neutral
                        && pattern == .off
                        && drawSources.allSatisfy { source in
                            let (_, _, effects, generator, layerContent, isNDI) = source
                            return isNDI
                                && generator == nil
                                && layerContent == .identity
                                && effects.allSatisfy { !$0.isEnabled }
                        }
                    // Cache triangulated masks and use clip-space W for perspective-correct UV interpolation.
                    let fastMaskGeometry = fastMappingCandidate
                        ? fastMappingGeometry(for: surface, outputToSource: transform)
                        : nil
                    let useFastSurface = fastMappingCandidate && fastMaskGeometry != nil
                    var flattenedMaskPoints: [SIMD2<Float>] = []
                    if useFastSurface {
                        flattenedMaskPoints = [SIMD2<Float>(repeating: 0)]
                    } else {
                        if surface.maskPoints.count >= 3 {
                            flattenedMaskPoints = surface.maskPoints.prefix(32).map {
                                SIMD2<Float>(Float($0.x), Float($0.y))
                            }
                        }
                    }
                    guard !flattenedMaskPoints.isEmpty else { continue }

                    let bindSurfaceParameters: (MTLRenderCommandEncoder, [SIMD4<Float>]) -> Void
                    if useFastSurface {
                        bindSurfaceParameters = { _, _ in }
                    } else {
                        var maskPointCount = UInt32(flattenedMaskPoints.count)
                        var colorAdjustments = SIMD4<Float>(
                            Float(colorCorrection.contrast),
                            Float(colorCorrection.saturation),
                            Float(colorCorrection.exposure),
                            Float(colorCorrection.gamma)
                        )
                        var rgbGain = SIMD3<Float>(
                            Float(colorCorrection.redGain),
                            Float(colorCorrection.greenGain),
                            Float(colorCorrection.blueGain)
                        )
                        var colorLooks: UInt32 = 0
                        if colorCorrection.isGrayscale { colorLooks |= 1 }
                        if colorCorrection.isSepia { colorLooks |= 2 }
                        if colorCorrection.isInverted { colorLooks |= 4 }
                        bindSurfaceParameters = { renderEncoder, vertices in
                            vertices.withUnsafeBytes { bytes in
                                if let base = bytes.baseAddress {
                                    renderEncoder.setVertexBytes(base, length: bytes.count, index: 0)
                                }
                            }
                            homography.withUnsafeBytes { bytes in
                                if let base = bytes.baseAddress {
                                    renderEncoder.setFragmentBytes(base, length: bytes.count, index: 0)
                                }
                            }
                            var outputSizeCopy = outputSize
                            withUnsafeBytes(of: &outputSizeCopy) { bytes in
                                if let base = bytes.baseAddress {
                                    renderEncoder.setFragmentBytes(base, length: bytes.count, index: 1)
                                }
                            }
                            flattenedMaskPoints.withUnsafeBytes { bytes in
                                if let base = bytes.baseAddress {
                                    renderEncoder.setFragmentBytes(base, length: bytes.count, index: 2)
                                }
                            }
                            renderEncoder.setFragmentBytes(&maskPointCount, length: MemoryLayout<UInt32>.size, index: 3)
                            renderEncoder.setFragmentBytes(&colorAdjustments, length: MemoryLayout<SIMD4<Float>>.size, index: 5)
                            renderEncoder.setFragmentBytes(&rgbGain, length: MemoryLayout<SIMD3<Float>>.size, index: 6)
                            renderEncoder.setFragmentBytes(&colorLooks, length: MemoryLayout<UInt32>.size, index: 7)
                            renderEncoder.setFragmentBytes(&contentParameters, length: MemoryLayout<SIMD4<Float>>.size, index: 16)
                            renderEncoder.setFragmentBytes(&contentRotation, length: MemoryLayout<Float>.size, index: 17)
                            renderEncoder.setFragmentBytes(&contentFlips, length: MemoryLayout<UInt32>.size, index: 18)
                            renderEncoder.setFragmentBytes(&contentSkew, length: MemoryLayout<SIMD4<Float>>.size, index: 29)
                        }
                    }
                    for (cachedTexture, layerOpacity, layerEffects, generator, layerContent, isNDISource) in drawSources {
                        let sceneTransitionOpacity = Float(snapshot.surfaceTransitionOpacityByID[surface.id] ?? 1)
                        let useFastNDIMapping = useFastSurface && isNDISource
                        if useFastNDIMapping,
                           let fastMaskGeometry,
                           let fastNDIPipeline {
                            encoder.setRenderPipelineState(fastNDIPipeline)
                            fastMaskGeometry.packedVertices.withUnsafeBytes { bytes in
                                if let base = bytes.baseAddress {
                                    encoder.setVertexBytes(base, length: bytes.count, index: 0)
                                }
                            }
                            var fastSettings = SIMD4<Float>(
                                layerOpacity * Float(surface.opacity) * sceneTransitionOpacity,
                                Float(surface.brightness * snapshot.outputIntensity),
                                0,
                                0
                            )
                            var sourceIsOpaque: UInt32 = cachedTexture.isOpaqueSource ? 1 : 0
                            encoder.setFragmentTexture(cachedTexture.texture, index: 0)
                            encoder.setFragmentBytes(&fastSettings, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
                            encoder.setFragmentBytes(&sourceIsOpaque, length: MemoryLayout<UInt32>.size, index: 1)
                            encoder.drawPrimitives(
                                type: .triangle,
                                vertexStart: 0,
                                vertexCount: fastMaskGeometry.vertexCount
                            )
                            continue
                        }

                        encoder.setRenderPipelineState(pipeline)
                        bindSurfaceParameters(encoder, vertexData)
                        let activeEffects = (layerEffects.filter(\.isEnabled) + surfaceEffects)
                            .prefix(SurfaceEffect.maximumStackSize * 2)
                        var effectParameters: [SIMD4<Float>] = activeEffects.map { effect in
                            let kind: Float
                            let primary: Double
                            switch effect.kind {
                            case .blur:
                                kind = 1
                                primary = effect.radius
                            case .chromaKey:
                                kind = 2
                                primary = effect.threshold
                            case .brightness:
                                kind = 3
                                primary = effect.threshold * 2
                            case .saturation:
                                kind = 4
                                primary = effect.threshold * 2
                            case .grayscale: kind = 5; primary = 0
                            case .sepia: kind = 6; primary = 0
                            case .invert: kind = 7; primary = 0
                            case .pixelate:
                                kind = 8
                                primary = max(effect.radius, 1)
                            case .hueRotation:
                                kind = 9
                                primary = effect.radius
                            case .tint:
                                kind = 10
                                primary = effect.threshold
                            case .sharpen:
                                kind = 11
                                primary = effect.radius
                            case .vignette:
                                kind = 12
                                primary = effect.threshold
                            case .lumaKey:
                                kind = 13
                                primary = effect.threshold
                            case .threshold:
                                kind = 14
                                primary = effect.threshold
                            }
                            return SIMD4<Float>(kind, Float(primary), Float(effect.softness), 0)
                        }
                        var effectColors: [SIMD4<Float>] = activeEffects.map { effect in
                            SIMD4<Float>(
                                Float(effect.keyColor.red),
                                Float(effect.keyColor.green),
                                Float(effect.keyColor.blue),
                                1
                            )
                        }
                        let effectCountValue = UInt32(effectParameters.count)
                        if effectParameters.isEmpty {
                            effectParameters = [SIMD4<Float>(repeating: 0)]
                            effectColors = [SIMD4<Float>(repeating: 0)]
                        }
                        effectParameters.withUnsafeBytes { bytes in
                            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 8)
                        }
                        effectColors.withUnsafeBytes { bytes in
                            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 9)
                        }
                        var effectCount = effectCountValue
                        encoder.setFragmentBytes(&effectCount, length: MemoryLayout<UInt32>.size, index: 10)

                        var settings = SIMD4<Float>(
                            layerOpacity * Float(surface.opacity) * sceneTransitionOpacity,
                            Float(surface.brightness * snapshot.outputIntensity),
                            pattern.shaderValue,
                            snapshot.visualEffectsEnabled ? 1 : 0
                        )
                        encoder.setFragmentTexture(cachedTexture.texture, index: 0)
                        encoder.setFragmentBytes(&settings, length: MemoryLayout<SIMD4<Float>>.size, index: 4)
                        var generatorParameters = SIMD4<Float>(repeating: 0)
                        var generatorPrimaryColor = SIMD4<Float>(repeating: 0)
                        var generatorSecondaryColor = SIMD4<Float>(repeating: 0)
                        if let generator {
                            generatorParameters = SIMD4<Float>(
                                generator.kind.shaderValue,
                                Float(generator.speed),
                                Float(generator.scale),
                                Float(CACurrentMediaTime())
                            )
                            generatorPrimaryColor = SIMD4<Float>(
                                Float(generator.primaryColor.red),
                                Float(generator.primaryColor.green),
                                Float(generator.primaryColor.blue),
                                Float(generator.directionDegrees * .pi / 180)
                            )
                            generatorSecondaryColor = SIMD4<Float>(
                                Float(generator.secondaryColor.red),
                                Float(generator.secondaryColor.green),
                                Float(generator.secondaryColor.blue),
                                1
                            )
                        }
                        encoder.setFragmentBytes(&generatorParameters, length: MemoryLayout<SIMD4<Float>>.size, index: 23)
                        encoder.setFragmentBytes(&generatorPrimaryColor, length: MemoryLayout<SIMD4<Float>>.size, index: 24)
                        encoder.setFragmentBytes(&generatorSecondaryColor, length: MemoryLayout<SIMD4<Float>>.size, index: 25)
                        var layerContentParameters = SIMD4<Float>(
                            Float(layerContent.zoomX),
                            Float(layerContent.zoomY),
                            Float(layerContent.offsetX),
                            Float(layerContent.offsetY)
                        )
                        encoder.setFragmentBytes(&layerContentParameters, length: MemoryLayout<SIMD4<Float>>.size, index: 26)
                        var layerContentRotation = Float(layerContent.rotationDegrees * .pi / 180)
                        encoder.setFragmentBytes(&layerContentRotation, length: MemoryLayout<Float>.size, index: 27)
                        var layerContentFlips: UInt32 = 0
                        if layerContent.isFlippedHorizontally { layerContentFlips |= 1 }
                        if layerContent.isFlippedVertically { layerContentFlips |= 2 }
                        encoder.setFragmentBytes(&layerContentFlips, length: MemoryLayout<UInt32>.size, index: 28)
                        var sourceFlags: UInt32 = cachedTexture.isOpaqueSource ? 2 : 0
                        var layerContentSkewAndSourceFlags = SIMD4<Float>(
                            Float(layerContent.skewX),
                            Float(layerContent.skewY),
                            Float(sourceFlags),
                            0
                        )
                        encoder.setFragmentBytes(
                            &layerContentSkewAndSourceFlags,
                            length: MemoryLayout<SIMD4<Float>>.size,
                            index: 30
                        )
                        encoder.drawPrimitives(
                            type: .triangleStrip,
                            vertexStart: 0,
                            vertexCount: vertexData.count
                        )
                    }
                }
                if !inFlightCVTextures.isEmpty {
                    commandBuffer.addCompletedHandler { _ in
                        withExtendedLifetime(inFlightCVTextures) {}
                    }
                }
        }

        encoder.endEncoding()
        if target.isProjectorOutput, !view.framebufferOnly {
            SyphonOutputService.shared.publishFrame(drawable.texture, commandBuffer: commandBuffer, outputID: target.outputID)
        }
        let ndiOutput = NDIOutputService.shared
        if target.isProjectorOutput,
           !view.framebufferOnly,
           let renderDevice = device,
           let buffer = ndiOutput.beginFrameCapture(
                for: target.outputID,
                device: renderDevice,
                width: drawable.texture.width,
                height: drawable.texture.height
           ) {
            let width = drawable.texture.width
            let height = drawable.texture.height
            let bytesPerRow = width * 4
            let byteCount = bytesPerRow * height
            if let blitEncoder = commandBuffer.makeBlitCommandEncoder() {
                blitEncoder.copy(
                    from: drawable.texture,
                    sourceSlice: 0,
                    sourceLevel: 0,
                    sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                    sourceSize: MTLSize(width: width, height: height, depth: 1),
                    to: buffer,
                    destinationOffset: 0,
                    destinationBytesPerRow: bytesPerRow,
                    destinationBytesPerImage: byteCount
                )
                blitEncoder.endEncoding()
                commandBuffer.addCompletedHandler { commandBuffer in
                    guard commandBuffer.status == .completed else {
                        ndiOutput.cancelFrameCapture()
                        return
                    }
                    ndiOutput.sendCapturedFrame(buffer, width: width, height: height, outputID: target.outputID)
                }
            } else {
                ndiOutput.cancelFrameCapture()
            }
        }
        let viewID = ObjectIdentifier(view)
        let targetFramesPerSecond = max(view.preferredFramesPerSecond, 1)
        let outputID = target.outputID
        if target.isProjectorOutput || hasRenderableContent {
            drawable.addPresentedHandler { [weak self] _ in
                self?.recordPresentedFrame(
                    for: viewID,
                    targetFramesPerSecond: targetFramesPerSecond,
                    isProjectorOutput: target.isProjectorOutput
                )
            }
        }
        commandBuffer.addCompletedHandler { [weak self] completedBuffer in
            if let blankPreviewGeneration,
               let previewView = view as? OutputMetalView {
                previewView.pauseAfterEmptyFrame(generation: blankPreviewGeneration)
            }
            guard completedBuffer.status == .completed else { return }
            guard target.isProjectorOutput || hasRenderableContent else { return }
            guard completedBuffer.gpuStartTime > 0,
                  completedBuffer.gpuEndTime > completedBuffer.gpuStartTime else {
                self?.recordMissingGPUTimestamp(
                    for: viewID,
                    outputID: outputID,
                    isProjectorOutput: target.isProjectorOutput
                )
                return
            }
            let gpuMilliseconds = (completedBuffer.gpuEndTime - completedBuffer.gpuStartTime) * 1_000
            self?.recordGPUTime(
                gpuMilliseconds,
                for: viewID,
                outputID: outputID,
                isProjectorOutput: target.isProjectorOutput
            )
        }
        commandBuffer.present(drawable)
        if target.isProjectorOutput || hasRenderableContent {
            recordCPUFrameBuild(
                (CACurrentMediaTime() - frameBuildStartTime) * 1_000,
                for: viewID,
                outputID: outputID
            )
        }
        commandBuffer.commit()
    }

    private func recordPresentedFrame(for viewID: ObjectIdentifier, targetFramesPerSecond: Int, isProjectorOutput: Bool) {
        let now = CACurrentMediaTime()
        sessionsLock.lock()
        let outputID = sessionsByView[viewID]?.outputID ?? ProjectionOutput.mainID
        sessionsLock.unlock()
        frameRateLock.lock()
        var counter = frameRateCounters[viewID] ?? FrameRateCounter(
            outputID: outputID,
            isProjectorOutput: isProjectorOutput,
            intervalStart: now,
            frameCount: 0,
            measuredFPS: 0,
            lastSampleTime: now,
            targetFramesPerSecond: Double(max(targetFramesPerSecond, 1)),
            lastPresentedTime: nil,
            measuredIntervals: 0,
            lateIntervals: 0,
            latePresentationPercent: 0
        )
        counter.outputID = outputID
        counter.isProjectorOutput = isProjectorOutput
        counter.targetFramesPerSecond = Double(max(targetFramesPerSecond, 1))
        if let lastPresentedTime = counter.lastPresentedTime {
            let presentationInterval = max(now - lastPresentedTime, 0)
            let expectedInterval = 1 / counter.targetFramesPerSecond
            counter.measuredIntervals += 1
            if presentationInterval > expectedInterval * 1.5 {
                counter.lateIntervals += 1
            }
        }
        counter.lastPresentedTime = now
        counter.frameCount += 1
        let elapsed = now - counter.intervalStart
        guard elapsed >= 1.0 else {
            frameRateCounters[viewID] = counter
            frameRateLock.unlock()
            return
        }
        counter.measuredFPS = Double(counter.frameCount) / elapsed
        counter.latePresentationPercent = counter.measuredIntervals > 0
            ? Double(counter.lateIntervals) / Double(counter.measuredIntervals) * 100
            : 0
        counter.intervalStart = now
        counter.frameCount = 0
        counter.measuredIntervals = 0
        counter.lateIntervals = 0
        counter.lastSampleTime = now
        frameRateCounters[viewID] = counter
        frameRateCounters = frameRateCounters.filter { now - $0.value.lastSampleTime <= 1.5 }
        let aggregates = Self.frameRatesByOutput(frameRateCounters)
        let currentMaximum = aggregates.values.map(\.fps).max() ?? 0
        let ratesByOutput = aggregates.mapValues(\.fps)
        let latePercentByOutput = aggregates.mapValues(\.latePercent)
        frameRateLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.presentedFPS = currentMaximum
            self?.presentedFPSByOutputID = ratesByOutput
            self?.latePresentationPercentByOutputID = latePercentByOutput
        }
    }

    private static func hasRenderableContent(in snapshot: RenderSnapshot, outputID: UUID) -> Bool {
        guard !snapshot.isBlackout, snapshot.outputIntensity > 0 else { return false }
        let hasSoloLayers = snapshot.layers.contains { $0.isEnabled && $0.isSolo }
        let activeLayers = snapshot.layers
            .filter { $0.isEnabled && (!hasSoloLayers || $0.isSolo) }
            .suffix(snapshot.maximumActiveLayers)
        let activeLayerReferences = Set(activeLayers.map { $0.source.reference })
        let surfaces = snapshot.surfaces.filter {
            ($0.outputID ?? ProjectionOutput.mainID) == outputID
                && $0.isVisible
                && !$0.isBlackout
                && $0.hasUsableGeometry
        }.suffix(snapshot.maximumVisibleSurfaces)
        guard !surfaces.isEmpty else { return false }
        if snapshot.calibrationPattern != .off { return true }

        for surface in surfaces {
            if surface.usesLayerStack && surface.sourcePath == nil && !activeLayers.isEmpty {
                return true
            }
            guard let sourcePath = surface.sourcePath else { continue }
            if activeLayerReferences.contains(sourcePath)
                || (!snapshot.layers.contains(where: { $0.source.reference == sourcePath })
                    && snapshot.sourceCatalog.contains(where: { $0.reference == sourcePath })) {
                return true
            }
        }
        return false
    }

    private func quadVertices(for surface: RenderSurface) -> [SIMD4<Float>] {
        guard surface.corners.count == 4 else { return [] }
        let vertices: [(NormalizedPoint, NormalizedPoint)] = [
            (surface.corners[0], NormalizedPoint(0, 0)),
            (surface.corners[1], NormalizedPoint(1, 0)),
            (surface.corners[3], NormalizedPoint(0, 1)),
            (surface.corners[2], NormalizedPoint(1, 1))
        ]
        return vertices.map { output, source in
            SIMD4<Float>(Float(output.x), Float(output.y), Float(source.x), Float(source.y))
        }
    }

    private func fastMappingGeometry(
        for surface: RenderSurface,
        outputToSource: [Double]
    ) -> FastMaskGeometry? {
        let key = FastMaskGeometryKey(
            corners: surface.corners,
            maskPoints: Array(surface.maskPoints.prefix(32))
        )
        fastMaskGeometryLock.lock()
        if let cached = fastMaskGeometryBySurfaceID[surface.id], cached.key == key {
            fastMaskGeometryLock.unlock()
            return cached
        }
        fastMaskGeometryLock.unlock()

        guard outputToSource.count == 9,
              let vertices = maskedSurfaceVertices(for: surface) else { return nil }
        var packedVertices: [SIMD4<Float>] = []
        packedVertices.reserveCapacity(vertices.count * 2)
        for vertex in vertices {
            let x = Double(vertex.x)
            let y = Double(vertex.y)
            let denominator = outputToSource[6] * x + outputToSource[7] * y + outputToSource[8]
            guard denominator.isFinite, abs(denominator) > 0.000001 else { return nil }
            let clipW = Float(1 / denominator)
            guard clipW.isFinite else { return nil }
            packedVertices.append(vertex)
            packedVertices.append(SIMD4<Float>(clipW, 0, 0, 0))
        }
        let geometry = FastMaskGeometry(
            key: key,
            packedVertices: packedVertices,
            vertexCount: vertices.count
        )
        fastMaskGeometryLock.lock()
        fastMaskGeometryBySurfaceID[surface.id] = geometry
        fastMaskGeometryLock.unlock()
        return geometry
    }

    private func maskedSurfaceVertices(for surface: RenderSurface) -> [SIMD4<Float>]? {
        var points = Array(surface.maskPoints.prefix(32))
        guard points.count >= 3,
              points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              let sourceToOutput = ProjectiveTransform.make(
                from: ProjectionSurface.rectanglePoints,
                to: surface.corners
              ) else { return nil }

        var removedPoint = true
        while removedPoint && points.count > 3 {
            removedPoint = false
            for index in points.indices {
                let previous = points[(index + points.count - 1) % points.count]
                let current = points[index]
                let next = points[(index + 1) % points.count]
                let incomingX = current.x - previous.x
                let incomingY = current.y - previous.y
                let outgoingX = next.x - current.x
                let outgoingY = next.y - current.y
                let cross = incomingX * outgoingY - incomingY * outgoingX
                let distanceSquared = incomingX * incomingX + incomingY * incomingY
                if distanceSquared < 0.0000000001 || abs(cross) < 0.00000001 {
                    points.remove(at: index)
                    removedPoint = true
                    break
                }
            }
        }
        guard points.count >= 3, abs(ProjectiveTransform.signedArea(points)) > 0.000001,
              isSimpleMaskPolygon(points),
              let triangles = triangulatedMask(points) else { return nil }

        var vertices: [SIMD4<Float>] = []
        vertices.reserveCapacity(triangles.count * 3)
        for triangle in triangles {
            for pointIndex in [triangle.0, triangle.1, triangle.2] {
                let source = points[pointIndex]
                guard let output = ProjectiveTransform.apply(sourceToOutput, to: source),
                      output.x.isFinite, output.y.isFinite else { return nil }
                vertices.append(SIMD4<Float>(
                    Float(output.x),
                    Float(output.y),
                    Float(source.x),
                    Float(source.y)
                ))
            }
        }
        return vertices.isEmpty ? nil : vertices
    }

    private func triangulatedMask(_ points: [NormalizedPoint]) -> [(Int, Int, Int)]? {
        let winding = ProjectiveTransform.signedArea(points) > 0 ? 1.0 : -1.0
        var remaining = Array(points.indices)
        var triangles: [(Int, Int, Int)] = []
        triangles.reserveCapacity(points.count - 2)

        while remaining.count > 3 {
            var foundEar = false
            for cursor in remaining.indices {
                let previousIndex = remaining[(cursor + remaining.count - 1) % remaining.count]
                let currentIndex = remaining[cursor]
                let nextIndex = remaining[(cursor + 1) % remaining.count]
                let previous = points[previousIndex]
                let current = points[currentIndex]
                let next = points[nextIndex]
                let turn = cross(previous, current, next) * winding
                guard turn > 0.00000001 else { continue }

                let containsAnotherPoint = remaining.contains { candidateIndex in
                    guard candidateIndex != previousIndex,
                          candidateIndex != currentIndex,
                          candidateIndex != nextIndex else { return false }
                    return isInsideTriangle(points[candidateIndex], previous, current, next, winding: winding)
                }
                guard !containsAnotherPoint else { continue }

                triangles.append((previousIndex, currentIndex, nextIndex))
                remaining.remove(at: cursor)
                foundEar = true
                break
            }
            guard foundEar else { return nil }
        }

        guard remaining.count == 3 else { return nil }
        triangles.append((remaining[0], remaining[1], remaining[2]))
        return triangles
    }

    private func isSimpleMaskPolygon(_ points: [NormalizedPoint]) -> Bool {
        for firstIndex in points.indices {
            let firstNext = (firstIndex + 1) % points.count
            for secondIndex in points.indices where secondIndex > firstIndex {
                let secondNext = (secondIndex + 1) % points.count
                if firstIndex == secondIndex || firstNext == secondIndex || secondNext == firstIndex {
                    continue
                }
                if segmentsIntersect(
                    points[firstIndex], points[firstNext],
                    points[secondIndex], points[secondNext]
                ) { return false }
            }
        }
        return true
    }

    private func segmentsIntersect(
        _ a: NormalizedPoint,
        _ b: NormalizedPoint,
        _ c: NormalizedPoint,
        _ d: NormalizedPoint
    ) -> Bool {
        let abC = cross(a, b, c)
        let abD = cross(a, b, d)
        let cdA = cross(c, d, a)
        let cdB = cross(c, d, b)
        let epsilon = 0.00000001
        if abs(abC) <= epsilon && isOnSegment(c, a, b, epsilon: epsilon) { return true }
        if abs(abD) <= epsilon && isOnSegment(d, a, b, epsilon: epsilon) { return true }
        if abs(cdA) <= epsilon && isOnSegment(a, c, d, epsilon: epsilon) { return true }
        if abs(cdB) <= epsilon && isOnSegment(b, c, d, epsilon: epsilon) { return true }
        return (abC > 0) != (abD > 0) && (cdA > 0) != (cdB > 0)
    }

    private func isOnSegment(
        _ point: NormalizedPoint,
        _ start: NormalizedPoint,
        _ end: NormalizedPoint,
        epsilon: Double
    ) -> Bool {
        point.x >= min(start.x, end.x) - epsilon
            && point.x <= max(start.x, end.x) + epsilon
            && point.y >= min(start.y, end.y) - epsilon
            && point.y <= max(start.y, end.y) + epsilon
    }

    private func isInsideTriangle(
        _ point: NormalizedPoint,
        _ first: NormalizedPoint,
        _ second: NormalizedPoint,
        _ third: NormalizedPoint,
        winding: Double
    ) -> Bool {
        let epsilon = -0.00000001
        return cross(first, second, point) * winding >= epsilon
            && cross(second, third, point) * winding >= epsilon
            && cross(third, first, point) * winding >= epsilon
    }

    private func cross(_ first: NormalizedPoint, _ second: NormalizedPoint, _ third: NormalizedPoint) -> Double {
        (second.x - first.x) * (third.y - first.y)
            - (second.y - first.y) * (third.x - first.x)
    }

    private func texture(for source: MediaSource) -> CachedTexture? {
        if source.kind == .ndi {
            if !source.isCaptureConnected,
               source.ndiFallbackMode == .fallbackMedia,
               let fallbackMediaSource = source.ndiFallbackMediaSource {
                return texture(for: fallbackMediaSource)
            }
        }

        textureLock.lock()
        defer { textureLock.unlock() }

        if source.kind == .generator {
            guard let fallbackTexture else { return nil }
            return CachedTexture(texture: fallbackTexture, cvTexture: nil)
        }

        if let cached = textures[source.id] {
            switch source.kind {
            case .image, .generator:
                return cached
            case .capture, .ndi, .syphon:
                let canRenderHeldNDIFrame = source.kind == .ndi && source.ndiFallbackMode == .holdLastFrame
                guard source.isCaptureConnected || canRenderHeldNDIFrame else {
                    textures.removeValue(forKey: source.id)
                    return nil
                }
                if source.latestCaptureFrame?.sequence == cached.frameSequence { return cached }
            case .video:
                break
            }
        }
        guard !failedTextureIDs.contains(source.id), let device else { return textures[source.id] }

        if source.kind == .image, let image = source.image {
            do {
                let loader = MTKTextureLoader(device: device)
                let texture = try loader.newTexture(cgImage: image, options: [
                    .SRGB: false,
                    .textureUsage: MTLTextureUsage.shaderRead.rawValue
                ])
                let cached = CachedTexture(texture: texture, cvTexture: nil)
                textures[source.id] = cached
                return cached
            } catch {
                failedTextureIDs.insert(source.id)
                return nil
            }
        }

        guard let textureCache else { return textures[source.id] }

        let pixelBuffer: CVPixelBuffer?
        let frameSequence: UInt64?
        var isOpaqueSource = false
        switch source.kind {
        case .capture, .ndi, .syphon:
            let frame = source.latestCaptureFrame
            pixelBuffer = frame?.pixelBuffer
            frameSequence = frame?.sequence
            isOpaqueSource = frame.map { !$0.hasAlpha } ?? false
        case .video:
            guard let videoOutput = source.videoOutput else { return textures[source.id] }
            let itemTime = videoOutput.itemTime(forHostTime: CACurrentMediaTime())
            if videoOutput.hasNewPixelBuffer(forItemTime: itemTime) {
                var displayTime = CMTime.invalid
                pixelBuffer = videoOutput.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime)
            } else {
                return textures[source.id]
            }
            frameSequence = nil
        case .image, .generator:
            return textures[source.id]
        }

        guard let pixelBuffer else { return textures[source.id] }
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            CVPixelBufferGetWidth(pixelBuffer),
            CVPixelBufferGetHeight(pixelBuffer),
            0,
            &cvTexture
        )
        if status == kCVReturnSuccess,
           let cvTexture,
           let metalTexture = CVMetalTextureGetTexture(cvTexture) {
            textures[source.id] = CachedTexture(
                texture: metalTexture,
                cvTexture: cvTexture,
                frameSequence: frameSequence,
                isOpaqueSource: isOpaqueSource
            )
        }

        return textures[source.id]
    }

    private func pruneUnusedTextures(keeping sourceIDs: Set<UUID>) {
        textureLock.lock()
        textures = textures.filter { sourceIDs.contains($0.key) }
        failedTextureIDs.formIntersection(sourceIDs)
        textureLock.unlock()
    }
}

private final class OutputMetalView: MTKView {
    var closeOutput: (() -> Void)?
    var isProjectorView = false
    var continuesRenderingWhenEmpty = false
    var desiredFramesPerSecond = 10
    private var previewScale = 1.0
    private(set) var renderGeneration: UInt64 = 0

    func wakeForRender() {
        renderGeneration &+= 1
        isPaused = false
    }

    func pauseAfterEmptyFrame(generation: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  !self.isProjectorView,
                  !self.continuesRenderingWhenEmpty,
                  self.renderGeneration == generation else { return }
            self.isPaused = true
        }
    }

    func setPreviewScale(_ scale: Double) {
        previewScale = min(max(scale.isFinite ? scale : 1, 0.25), 1)
        autoResizeDrawable = isProjectorView || previewScale >= 0.999
        updatePreviewDrawableSize()
    }

    override func layout() {
        super.layout()
        updatePreviewDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updatePreviewDrawableSize()
    }

    private func updatePreviewDrawableSize() {
        guard !isProjectorView, previewScale < 0.999 else { return }
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let width = max(1, Int((bounds.width * backingScale * previewScale).rounded(.up)))
        let height = max(1, Int((bounds.height * backingScale * previewScale).rounded(.up)))
        let newSize = CGSize(width: width, height: height)
        if drawableSize != newSize {
            drawableSize = newSize
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard closeOutput != nil else { return super.menu(for: event) }
        let menu = NSMenu()
        let closeItem = NSMenuItem(title: "Close Output", action: #selector(closeOutputFromMenu), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)
        return menu
    }

    @objc private func closeOutputFromMenu(_ sender: Any?) {
        closeOutput?()
    }
}

final class ProjectorOutputController: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var activeOutputTitle: String?
    @Published private(set) var isVirtualOutput = false
    @Published private(set) var activeOutputID: UUID?
    @Published private(set) var openOutputIDs: Set<UUID> = []
    @Published private(set) var isOutputFrozen = false

    private struct OpenOutput {
        let window: NSWindow
        let title: String
        let isVirtual: Bool
    }

    private let renderer: MetalRenderer
    private let session: RenderSession
    private var windowsByOutputID: [UUID: OpenOutput] = [:]
    private var openOrder: [UUID] = []
    private var pendingPhysicalOutputIDs = Set<UUID>()
    private var outputAboveMenuBar = UserDefaults.standard.bool(forKey: "outputAboveMenuBar")
    private var outputFrameRate = UserDefaults.standard.object(forKey: "outputFrameRate") as? Int ?? 60
    private var preventsSleepWhileOpen = UserDefaults.standard.object(forKey: "preventSleepWhileOutputOpen") as? Bool ?? true
    private var displaySleepActivity: NSObjectProtocol?

    init(renderer: MetalRenderer, session: RenderSession) {
        self.renderer = renderer
        self.session = session
        super.init()
    }

    func setOutputAboveMenuBar(_ enabled: Bool) {
        outputAboveMenuBar = enabled
        applyWindowLevel()
    }

    func setOutputFrameRate(_ framesPerSecond: Int) {
        let validRates = [24, 25, 30, 50, 60]
        let selectedRate = validRates.contains(framesPerSecond) ? framesPerSecond : 60
        guard outputFrameRate != selectedRate else { return }
        outputFrameRate = selectedRate
        for output in windowsByOutputID.values {
            (output.window.contentView as? MTKView)?.preferredFramesPerSecond = selectedRate
        }
    }

    func setOutputFrozen(_ frozen: Bool) {
        guard isOutputFrozen != frozen else { return }
        isOutputFrozen = frozen
        for output in windowsByOutputID.values {
            (output.window.contentView as? MTKView)?.isPaused = frozen
        }
    }

    func setNDIOutputEnabled(_ enabled: Bool) {
        for output in windowsByOutputID.values {
            (output.window.contentView as? MTKView)?.framebufferOnly = !(enabled || SyphonOutputService.shared.isEnabled)
        }
    }

    func setSyphonOutputEnabled(_ enabled: Bool) {
        for output in windowsByOutputID.values {
            (output.window.contentView as? MTKView)?.framebufferOnly = !(enabled || NDIOutputService.shared.isEnabled)
        }
    }

    func setPreventSleepWhileOutputOpen(_ enabled: Bool) {
        preventsSleepWhileOpen = enabled
        refreshDisplaySleepActivity()
    }

    private func refreshDisplaySleepActivity() {
        let shouldPreventSleep = preventsSleepWhileOpen && !windowsByOutputID.isEmpty
        if shouldPreventSleep, displaySleepActivity == nil {
            displaySleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled],
                reason: "ProMap is showing a live projection output"
            )
        } else if !shouldPreventSleep, let displaySleepActivity {
            ProcessInfo.processInfo.endActivity(displaySleepActivity)
            self.displaySleepActivity = nil
        }
    }

    deinit {
        if let displaySleepActivity {
            ProcessInfo.processInfo.endActivity(displaySleepActivity)
        }
    }

    private func applyWindowLevel() {
        for output in windowsByOutputID.values {
            output.window.level = outputAboveMenuBar && !output.isVirtual ? .screenSaver : .normal
        }
    }

    func reconcilePhysicalOutputs(with connectedScreens: [NSScreen]) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.reconcilePhysicalOutputs(with: connectedScreens) }
            return
        }

        let screensByDisplayID = Dictionary(
            connectedScreens.compactMap { screen -> (String, NSScreen)? in
                guard let displayID = Self.displayID(for: screen) else { return nil }
                return (displayID, screen)
            },
            uniquingKeysWith: { _, newest in newest }
        )

        for (outputID, openedOutput) in Array(windowsByOutputID) {
            guard let savedOutput = session.outputs.first(where: { $0.id == outputID }) else {
                close(outputID: outputID)
                continue
            }
            guard let displayID = savedOutput.displayID else {
                pendingPhysicalOutputIDs.remove(outputID)
                if !openedOutput.isVirtual { close(outputID: outputID) }
                continue
            }
            guard let screen = screensByDisplayID[displayID] else {
                if openedOutput.isVirtual {
                    pendingPhysicalOutputIDs.insert(outputID)
                } else {
                    pendingPhysicalOutputIDs.insert(outputID)
                    close(outputID: outputID, preservingReopenIntent: true)
                }
                continue
            }

            pendingPhysicalOutputIDs.remove(outputID)
            if openedOutput.isVirtual {
                close(outputID: outputID)
                open(on: screen, outputID: outputID)
                continue
            }
            let width = Int(screen.frame.width * screen.backingScaleFactor)
            let height = Int(screen.frame.height * screen.backingScaleFactor)
            _ = session.ensurePhysicalOutput(
                displayID: displayID,
                name: screen.localizedName,
                width: width,
                height: height
            )
            let window = openedOutput.window
            window.title = "ProMap Output — \(screen.localizedName)"
            window.setFrame(screen.frame, display: true)
            windowsByOutputID[outputID] = OpenOutput(
                window: window,
                title: screen.localizedName,
                isVirtual: false
            )
        }

        for outputID in Array(pendingPhysicalOutputIDs) {
            guard let savedOutput = session.outputs.first(where: { $0.id == outputID }),
                  let displayID = savedOutput.displayID,
                  let screen = screensByDisplayID[displayID] else { continue }
            pendingPhysicalOutputIDs.remove(outputID)
            open(on: screen, outputID: outputID)
        }
    }

    private static func displayID(for screen: NSScreen) -> String? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (screen.deviceDescription[key] as? NSNumber)?.stringValue
    }

    func open(on screen: NSScreen) {
        open(on: screen, outputID: ProjectionOutput.mainID)
    }

    func open(on screen: NSScreen, outputID: UUID) {
        close(outputID: outputID)
        let outputWindow = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        outputWindow.title = "ProMap Output"
        outputWindow.delegate = self
        outputWindow.isReleasedWhenClosed = false
        outputWindow.isOpaque = true
        outputWindow.backgroundColor = .black
        outputWindow.collectionBehavior = [.fullScreenAuxiliary, .stationary]
        outputWindow.setFrame(screen.frame, display: true)
        outputWindow.level = outputAboveMenuBar ? .screenSaver : .normal
        outputWindow.contentView = renderer.makeView(
            session: session,
            outputID: outputID,
            frame: CGRect(origin: .zero, size: screen.frame.size),
            preferredFramesPerSecond: outputFrameRate,
            isProjectorOutput: true,
            onClose: { [weak self] in self?.close(outputID: outputID) }
        )
        windowsByOutputID[outputID] = OpenOutput(window: outputWindow, title: screen.localizedName, isVirtual: false)
        openOrder.removeAll { $0 == outputID }
        openOrder.append(outputID)
        if isOutputFrozen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak outputWindow] in
                (outputWindow?.contentView as? MTKView)?.isPaused = true
            }
        }
        refreshActiveOutputState()
        refreshDisplaySleepActivity()
        outputWindow.orderFrontRegardless()
    }

    func openVirtual(width: Int, height: Int) {
        openVirtual(width: width, height: height, outputID: ProjectionOutput.mainID)
    }

    func openVirtual(width: Int, height: Int, outputID: UUID) {
        close(outputID: outputID)
        if session.outputs.first(where: { $0.id == outputID })?.displayID != nil {
            pendingPhysicalOutputIDs.insert(outputID)
        }
        let nominalSize = NSSize(width: width, height: height)
        let windowSize = NSSize(width: 960, height: 540)
        let outputWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        outputWindow.title = "Virtual Output — \(width) × \(height)"
        outputWindow.delegate = self
        outputWindow.isReleasedWhenClosed = false
        outputWindow.isOpaque = true
        outputWindow.backgroundColor = .black
        // Keep virtual previews below the output picker and other operator controls.
        outputWindow.level = .normal
        outputWindow.contentAspectRatio = NSSize(width: width, height: height)
        outputWindow.minSize = NSSize(width: 480, height: 270)
        outputWindow.center()

        let outputView = renderer.makeView(
            session: session,
            outputID: outputID,
            frame: CGRect(origin: .zero, size: windowSize),
            preferredFramesPerSecond: outputFrameRate,
            isProjectorOutput: true,
            onClose: { [weak self] in self?.close(outputID: outputID) }
        )
        outputView.autoResizeDrawable = false
        outputView.drawableSize = nominalSize
        outputWindow.contentView = outputView
        let title = "Virtual Output \(width) × \(height)"
        windowsByOutputID[outputID] = OpenOutput(window: outputWindow, title: title, isVirtual: true)
        openOrder.removeAll { $0 == outputID }
        openOrder.append(outputID)
        if isOutputFrozen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak outputWindow] in
                (outputWindow?.contentView as? MTKView)?.isPaused = true
            }
        }
        refreshActiveOutputState()
        refreshDisplaySleepActivity()
        outputWindow.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard let activeOutputID else { return }
        close(outputID: activeOutputID)
    }

    func close(outputID: UUID) {
        close(outputID: outputID, preservingReopenIntent: false)
    }

    private func close(outputID: UUID, preservingReopenIntent: Bool) {
        if !preservingReopenIntent { pendingPhysicalOutputIDs.remove(outputID) }
        guard let closingOutput = windowsByOutputID.removeValue(forKey: outputID) else { return }
        openOrder.removeAll { $0 == outputID }
        if let outputView = closingOutput.window.contentView as? MTKView {
            renderer.releaseView(outputView)
        }
        closingOutput.window.delegate = nil
        closingOutput.window.orderOut(nil)
        closingOutput.window.close()
        if windowsByOutputID.isEmpty { setOutputFrozen(false) }
        refreshActiveOutputState()
        refreshDisplaySleepActivity()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              let outputID = windowsByOutputID.first(where: { $0.value.window === closingWindow })?.key,
              let closingOutput = windowsByOutputID.removeValue(forKey: outputID) else { return }
        if !closingOutput.isVirtual,
           let displayID = session.outputs.first(where: { $0.id == outputID })?.displayID,
           !NSScreen.screens.contains(where: { Self.displayID(for: $0) == displayID }) {
            pendingPhysicalOutputIDs.insert(outputID)
        } else {
            pendingPhysicalOutputIDs.remove(outputID)
        }
        if let outputView = closingOutput.window.contentView as? MTKView {
            renderer.releaseView(outputView)
        }
        openOrder.removeAll { $0 == outputID }
        if windowsByOutputID.isEmpty { setOutputFrozen(false) }
        refreshActiveOutputState()
        refreshDisplaySleepActivity()
    }

    private func refreshActiveOutputState() {
        openOutputIDs = Set(windowsByOutputID.keys)
        let lastOpenID = openOrder.last(where: { windowsByOutputID[$0] != nil })
        activeOutputID = lastOpenID
        activeOutputTitle = lastOpenID.flatMap { windowsByOutputID[$0]?.title }
        isVirtualOutput = lastOpenID.flatMap { windowsByOutputID[$0]?.isVirtual } ?? false
    }
}
