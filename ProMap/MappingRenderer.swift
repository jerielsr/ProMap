import AppKit
import CoreVideo
import Metal
import MetalKit
import QuartzCore
import simd
import SwiftUI

private struct RenderPassTransition {
    var style: TransitionStyle = .cut
    var progress: Double = 1
    var direction: WipeDirection = .leftToRight
    var dipAmount: Double = 0
    var previous: SurfaceSceneState?
}

private struct RenderUniformUpload {
    let buffer: MTLBuffer
    let stride: Int
    private(set) var offset = 0

    mutating func bind(_ values: [Float], encoder: MTLRenderCommandEncoder) -> Bool {
        let byteCount = values.count * MemoryLayout<Float>.size
        guard offset + stride <= buffer.length, byteCount <= stride else { return false }
        values.withUnsafeBytes { bytes in
            buffer.contents().advanced(by: offset).copyMemory(from: bytes.baseAddress!, byteCount: byteCount)
        }
        encoder.setFragmentBuffer(buffer, offset: offset, index: 0)
        offset += stride
        return true
    }
}

final class MappingRenderer: NSObject, MTKViewDelegate {
    private let project: ProjectStore
    private let deck: MediaDeck
    private let ndi: NDIController
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private static let uniformBufferStride = 8_192
    private let uniformBufferSemaphore = DispatchSemaphore(value: 3)
    private var uniformBuffers: [MTLBuffer] = []
    private var nextUniformBufferIndex = 0
    private var textureCache: CVMetalTextureCache?
    private let blackTexture: MTLTexture
    private var drawableSize = CGSize.zero
    var outputID: UUID
    private let isPreview: Bool
    private var didLogFirstDrawable = false
    private var didLogMissingDrawable = false
    private var lastLoggedSurfaceFrameStates: [UUID: String] = [:]

    init?(project: ProjectStore, deck: MediaDeck, ndi: NDIController, outputID: UUID, isPreview: Bool) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "map_vertex"),
              let fragment = library.makeFunction(name: "map_fragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].rgbBlendOperation = .add
        descriptor.colorAttachments[0].alphaBlendOperation = .add
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else { return nil }

        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        textureDescriptor.usage = .shaderRead
        guard let blackTexture = device.makeTexture(descriptor: textureDescriptor) else { return nil }
        let uniformBuffers = (0..<3).compactMap { _ in
            device.makeBuffer(length: 128 * Self.uniformBufferStride, options: .storageModeShared)
        }
        guard uniformBuffers.count == 3 else { return nil }
        var blackPixel: UInt32 = 0xff000000
        blackTexture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &blackPixel, bytesPerRow: 4)

        self.project = project
        self.deck = deck
        self.ndi = ndi
        self.device = device
        self.commandQueue = commandQueue
        self.pipeline = pipeline
        self.sampler = sampler
        self.uniformBuffers = uniformBuffers
        self.blackTexture = blackTexture
        self.outputID = outputID
        self.isPreview = isPreview
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
        RenderDiagnostics.shared.setGPU(device.name)
        super.init()
        AppEventLog.shared.record("Renderer", "Initialized \(isPreview ? "editor preview" : "projector output") renderer for output \(outputID) on \(device.name)")
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        if project.isFrozen && !isPreview { return }
        drawableSize = view.drawableSize
        let submissionStart = CACurrentMediaTime()
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor else {
            if !didLogMissingDrawable {
                didLogMissingDrawable = true
                AppEventLog.shared.record("Renderer", "\(isPreview ? "Editor preview" : "Projector output") has no drawable yet; view=\(view.bounds.width)x\(view.bounds.height), drawable=\(drawableSize.width)x\(drawableSize.height)")
            }
            return
        }
        if !didLogFirstDrawable {
            didLogFirstDrawable = true
            AppEventLog.shared.record("Renderer", "\(isPreview ? "Editor preview" : "Projector output") first drawable: view=\(view.bounds.width)x\(view.bounds.height), drawable=\(drawableSize.width)x\(drawableSize.height), output=\(outputID)")
        }
        guard let command = commandQueue.makeCommandBuffer() else {
            AppEventLog.shared.record("Renderer", "\(isPreview ? "Editor preview" : "Projector output") could not create a Metal command buffer")
            return
        }
        guard uniformBufferSemaphore.wait(timeout: .now()) == .success else {
            if !isPreview { RenderDiagnostics.shared.recordDroppedFrame() }
            return
        }
        let frameUniformBuffer = uniformBuffers[nextUniformBufferIndex]
        nextUniformBufferIndex = (nextUniformBufferIndex + 1) % uniformBuffers.count
        let currentOutput = project.document.outputs.first(where: { $0.id == outputID })
        let canRenderOutput = currentOutput.map { $0.isEnabled || isPreview } ?? false
        if let output = currentOutput, canRenderOutput {
            let blackoutLevel = isPreview && project.previewSceneID != nil ? 1 : project.blackoutOpacity
            pass.colorAttachments[0].clearColor = MTLClearColorMake(
                output.background.red * blackoutLevel,
                output.background.green * blackoutLevel,
                output.background.blue * blackoutLevel,
                output.background.alpha * blackoutLevel + (1 - blackoutLevel)
            )
        } else {
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            uniformBufferSemaphore.signal()
            return
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentSamplerState(sampler, index: 0)
        var retainedTextures: [CVMetalTexture] = []
        var uniformUpload = RenderUniformUpload(buffer: frameUniformBuffer, stride: Self.uniformBufferStride)

        let previewScene = isPreview
            ? project.previewSceneID.flatMap { id in project.document.scenes.first(where: { $0.id == id }) }
            : nil
        let globalExclusions: [MappingMask]
        if let previewScene {
            globalExclusions = previewScene.globalExclusions ?? project.document.globalExclusions
        } else if let previousExclusions = project.transitionFromGlobalExclusions {
            globalExclusions = SceneExclusionTransition.blend(from: previousExclusions,
                                                               to: project.document.globalExclusions,
                                                               progress: project.transitionProgress)
        } else {
            globalExclusions = project.document.globalExclusions
        }
        if (!project.isBlackout || project.blackoutOpacity > 0.0001 || previewScene != nil),
           let output = currentOutput, canRenderOutput {
            let documentSurfaces = project.document.surfaces.filter { $0.outputID == outputID }
            if let previewScene {
                let states = Dictionary(uniqueKeysWithValues: previewScene.surfaceStates.map { ($0.surfaceID, $0) })
                let surfaces = documentSurfaces.map { surface -> ProjectionSurface in
                    guard let state = states[surface.id] else { return surface }
                    var previewSurface = surface
                    previewSurface.sourceID = state.sourceID
                    previewSurface.isVisible = state.isVisible
                    previewSurface.opacity = state.opacity
                    return previewSurface
                }
                for surface in surfaces where surface.isVisible {
                    drawSurface(surface, sourceID: surface.sourceID, visible: true, opacity: surface.opacity,
                                output: output, globalExclusions: globalExclusions,
                                transition: RenderPassTransition(), encoder: encoder,
                                uniformUpload: &uniformUpload, retainedTextures: &retainedTextures)
                }
            } else {
                let surfaces = documentSurfaces
                let previous = Dictionary(uniqueKeysWithValues: project.transitionFrom.map { ($0.surfaceID, $0) })
                let progress = project.transitionProgress
                if project.transitionStyle == .dissolve, !previous.isEmpty {
                    for surface in surfaces {
                        let oldState = previous[surface.id]
                        guard surface.isVisible || oldState?.isVisible == true else { continue }
                        drawSurface(surface, sourceID: surface.sourceID, visible: surface.isVisible,
                                    opacity: surface.opacity, output: output, globalExclusions: globalExclusions,
                                    transition: RenderPassTransition(style: .dissolve, progress: progress,
                                                                    direction: project.transitionDirection, previous: oldState),
                                    encoder: encoder, uniformUpload: &uniformUpload,
                                    retainedTextures: &retainedTextures)
                    }
                } else if project.transitionStyle == .wipe, !previous.isEmpty {
                    for (surfaceID, oldState) in previous where oldState.isVisible {
                        guard let surface = surfaces.first(where: { $0.id == surfaceID }) else { continue }
                        drawSurface(surface, sourceID: oldState.sourceID, visible: true, opacity: oldState.opacity,
                                    output: output, globalExclusions: globalExclusions,
                                    transition: RenderPassTransition(), encoder: encoder,
                                    uniformUpload: &uniformUpload, retainedTextures: &retainedTextures)
                    }
                    for surface in surfaces where surface.isVisible {
                        drawSurface(surface, sourceID: surface.sourceID, visible: true, opacity: surface.opacity,
                                    output: output, globalExclusions: globalExclusions,
                                    transition: RenderPassTransition(style: .wipe, progress: progress,
                                                                    direction: project.transitionDirection),
                                    encoder: encoder, uniformUpload: &uniformUpload,
                                    retainedTextures: &retainedTextures)
                    }
                } else if project.transitionStyle == .dipToColor, !previous.isEmpty {
                    if progress < 0.5 {
                        for (surfaceID, oldState) in previous where oldState.isVisible {
                            guard let surface = surfaces.first(where: { $0.id == surfaceID }) else { continue }
                            drawSurface(surface, sourceID: oldState.sourceID, visible: true, opacity: oldState.opacity,
                                        output: output, globalExclusions: globalExclusions,
                                        transition: RenderPassTransition(style: .dipToColor, progress: progress,
                                            direction: project.transitionDirection, dipAmount: progress * 2),
                                        encoder: encoder, uniformUpload: &uniformUpload,
                                        retainedTextures: &retainedTextures)
                        }
                    } else {
                        for surface in surfaces where surface.isVisible {
                            drawSurface(surface, sourceID: surface.sourceID, visible: true, opacity: surface.opacity,
                                        output: output, globalExclusions: globalExclusions,
                                        transition: RenderPassTransition(style: .dipToColor, progress: progress,
                                            direction: project.transitionDirection, dipAmount: (1 - progress) * 2),
                                        encoder: encoder, uniformUpload: &uniformUpload,
                                        retainedTextures: &retainedTextures)
                        }
                    }
                } else {
                    for surface in surfaces where surface.isVisible {
                        drawSurface(surface, sourceID: surface.sourceID, visible: true, opacity: surface.opacity,
                                    output: output, globalExclusions: globalExclusions,
                                    transition: RenderPassTransition(), encoder: encoder,
                                    uniformUpload: &uniformUpload, retainedTextures: &retainedTextures)
                    }
                }
            }
        }
        encoder.endEncoding()
        command.present(drawable)
        let uniformBufferSemaphore = self.uniformBufferSemaphore
        let shouldRecordGPUTime = !isPreview
        let diagnostics = RenderDiagnostics.shared
        command.addCompletedHandler { completedCommand in
            _ = retainedTextures.count
            if shouldRecordGPUTime, completedCommand.gpuEndTime > completedCommand.gpuStartTime {
                diagnostics.recordGPUTime(milliseconds: (completedCommand.gpuEndTime - completedCommand.gpuStartTime) * 1000)
            }
            uniformBufferSemaphore.signal()
        }
        command.commit()
        if !isPreview {
            RenderDiagnostics.shared.record(outputID: outputID,
                submissionMilliseconds: (CACurrentMediaTime() - submissionStart) * 1000,
                targetFPS: project.document.settings.outputFrameRate)
        }
    }

    @MainActor
    private func drawSurface(_ surface: ProjectionSurface, sourceID: UUID?, visible: Bool, opacity: Double,
                             output: ProjectionOutput, globalExclusions: [MappingMask], transition: RenderPassTransition,
                             encoder: MTLRenderCommandEncoder,
                             uniformUpload: inout RenderUniformUpload,
                             retainedTextures: inout [CVMetalTexture]) {
        guard visible || (transition.style == .dissolve && transition.previous?.isVisible == true) else { return }
        var renderSurface = surface
        renderSurface.sourceID = sourceID
        renderSurface.isVisible = visible
        renderSurface.opacity = opacity
        let asset = sourceID.flatMap { id in project.document.media.first(where: { $0.id == id }) }
        let frame: CVPixelBuffer?
        if let asset, asset.kind == .ndi {
            frame = ndi.frame(fallback: project.document.settings.ndiFallback)
                ?? (project.document.settings.ndiFallback == .fallbackMedia
                    ? project.document.settings.ndiFallbackMediaID.flatMap { deck.frame(for: $0) } : nil)
        } else if let asset {
            frame = deck.frame(for: asset.id)
        } else {
            frame = nil
        }
        let viewName = isPreview ? "Editor preview" : "Projector output"
        let texture: MTLTexture
        let frameState: String
        if let frame {
            let dimensions = "\(CVPixelBufferGetWidth(frame))x\(CVPixelBufferGetHeight(frame))"
            if let sourceTexture = makeTexture(from: frame, retained: &retainedTextures) {
                texture = sourceTexture
                frameState = "\(asset?.name ?? "Source") frame \(dimensions) · Metal texture ready"
            } else {
                texture = blackTexture
                frameState = "\(asset?.name ?? "Source") frame \(dimensions) · Metal texture creation failed"
            }
        } else {
            texture = blackTexture
            frameState = asset.map { "\($0.name) · no decoded frame" } ?? "No source assigned"
        }
        if lastLoggedSurfaceFrameStates[surface.id] != frameState {
            lastLoggedSurfaceFrameStates[surface.id] = frameState
            AppEventLog.shared.record("Renderer", "\(viewName) surface \(surface.name): \(frameState)")
        }

        let previousAsset = transition.previous?.sourceID.flatMap { id in project.document.media.first(where: { $0.id == id }) }
        let previousFrame = previousAsset.flatMap { $0.kind == .ndi ? ndi.frame(fallback: project.document.settings.ndiFallback) : deck.frame(for: $0.id) }
        let previousTexture = previousFrame.flatMap { makeTexture(from: $0, retained: &retainedTextures) } ?? blackTexture

        let alphaFrame = surface.alphaMaskSourceID.flatMap { deck.frame(for: $0) }
        let alphaTexture = alphaFrame.flatMap { makeTexture(from: $0, retained: &retainedTextures) } ?? blackTexture
        var uniforms = makeUniforms(surface: renderSurface, output: output, asset: asset,
                                    globalExclusions: globalExclusions,
                                    previous: transition.previous, transition: transition)
        uniforms[15] = alphaFrame == nil ? 0 : (surface.alphaMaskUsesLuminance ? 2 : 1)
        guard uniformUpload.bind(uniforms, encoder: encoder) else { return }
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentTexture(alphaTexture, index: 1)
        encoder.setFragmentTexture(previousTexture, index: 2)
        encoder.setScissorRect(Self.scissorRect(corners: surface.corners, drawableSize: drawableSize))
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private static func scissorRect(corners: [MappingPoint], drawableSize: CGSize) -> MTLScissorRect {
        let width = max(1, Int(drawableSize.width.rounded(.down)))
        let height = max(1, Int(drawableSize.height.rounded(.down)))
        guard corners.count == 4 else { return MTLScissorRect(x: 0, y: 0, width: width, height: height) }
        let first = corners[0]
        let second = corners[1]
        let third = corners[2]
        let fourth = corners[3]
        let minimumX = min(min(first.x, second.x), min(third.x, fourth.x))
        let maximumX = max(max(first.x, second.x), max(third.x, fourth.x))
        let minimumY = min(min(first.y, second.y), min(third.y, fourth.y))
        let maximumY = max(max(first.y, second.y), max(third.y, fourth.y))
        let x = min(max(Int((minimumX * Double(width)).rounded(.down)), 0), width - 1)
        let y = min(max(Int((minimumY * Double(height)).rounded(.down)), 0), height - 1)
        let maximumPixelX = min(max(Int((maximumX * Double(width)).rounded(.up)), x + 1), width)
        let maximumPixelY = min(max(Int((maximumY * Double(height)).rounded(.up)), y + 1), height)
        return MTLScissorRect(x: x, y: y, width: maximumPixelX - x, height: maximumPixelY - y)
    }

    private func makeTexture(from pixelBuffer: CVPixelBuffer, retained: inout [CVMetalTexture]) -> MTLTexture? {
        guard let cache = textureCache else { return nil }
        var textureReference: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil, .bgra8Unorm,
            CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer), 0, &textureReference
        )
        guard status == kCVReturnSuccess, let textureReference,
              let texture = CVMetalTextureGetTexture(textureReference) else { return nil }
        retained.append(textureReference)
        return texture
    }

    @MainActor
    private func makeUniforms(surface: ProjectionSurface, output: ProjectionOutput, asset: MediaAsset?,
                              globalExclusions: [MappingMask], previous: SurfaceSceneState?,
                              transition: RenderPassTransition) -> [Float] {
        let slotSize = 38
        let inputStart = 16
        let outputStart = inputStart + 8 * slotSize
        let exclusionStart = outputStart + 8 * slotSize
        let colorCorrectionStart = exclusionStart + 32 * slotSize
        let transitionStart = colorCorrectionStart + 8
        let calibrationStart = transitionStart + 12
        var values = [Float](repeating: 0, count: calibrationStart + 4)
        let inverse = Self.inverseHomography(surface.corners) ?? [1, 0, 0, 0, 1, 0, 0, 0, 1]
        for index in 0..<9 { values[index] = Float(inverse[index]) }
        let transitionOverlay = isPreview && project.previewSceneID != nil ? 1 : project.transitionOverlay
        let blackoutLevel = isPreview && project.previewSceneID != nil ? 1 : project.blackoutOpacity
        values[9] = Float(output.brightness * output.opacity * transitionOverlay * blackoutLevel)
        values[10] = Float(CalibrationPattern.allCases.firstIndex(of: project.calibrationPattern) ?? 0)
        values[11] = Float(surface.masks.filter { $0.role == .input && $0.isEnabled }.count)
        values[12] = Float(surface.masks.filter { $0.role == .output && $0.isEnabled }.count)
        values[13] = Float(globalExclusions.filter(\.isEnabled).count)
        values[14] = asset == nil ? 1 : 0
        values[15] = 0
        var inputIndex = 0
        var outputIndex = 0
        for mask in surface.masks where mask.isEnabled {
            if mask.role == .input, inputIndex < 8 {
                Self.encode(mask: mask, at: inputStart + inputIndex * slotSize, into: &values)
                inputIndex += 1
            } else if mask.role == .output, outputIndex < 8 {
                Self.encode(mask: mask, at: outputStart + outputIndex * slotSize, into: &values)
                outputIndex += 1
            }
        }
        for (index, mask) in globalExclusions.filter(\.isEnabled).prefix(32).enumerated() {
            Self.encode(mask: mask, at: exclusionStart + index * slotSize, into: &values)
        }
        values[colorCorrectionStart] = Float(output.contrast)
        values[colorCorrectionStart + 1] = Float(output.saturation)
        values[colorCorrectionStart + 2] = Float(output.gamma)
        values[colorCorrectionStart + 3] = Float(output.temperature)
        values[colorCorrectionStart + 4] = Float(output.background.red)
        values[colorCorrectionStart + 5] = Float(output.background.green)
        values[colorCorrectionStart + 6] = Float(output.background.blue)
        values[colorCorrectionStart + 7] = Float(output.background.alpha)
        values[transitionStart] = Float(transition.style.shaderIndex)
        values[transitionStart + 1] = Float(transition.progress)
        values[transitionStart + 2] = Float(transition.direction.shaderIndex)
        values[transitionStart + 3] = Float(project.transitionColor.red)
        values[transitionStart + 4] = Float(project.transitionColor.green)
        values[transitionStart + 5] = Float(project.transitionColor.blue)
        values[transitionStart + 6] = Float(transition.dipAmount)
        values[transitionStart + 7] = Float(surface.opacity)
        values[transitionStart + 8] = surface.isVisible ? 1 : 0
        values[transitionStart + 9] = Float(previous?.opacity ?? 0)
        values[transitionStart + 10] = previous?.isVisible == true ? 1 : 0
        values[transitionStart + 11] = previous?.sourceID == nil ? 1 : 0
        values[calibrationStart] = project.calibrationFlashingSurfaceID == surface.id ? 1 : 0
        values[calibrationStart + 1] = project.calibrationFlashIsOn ? 1 : 0
        values[calibrationStart + 2] = Float(project.document.settings.calibrationOutlineBrightness)
        values[calibrationStart + 3] = Float(project.document.settings.calibrationOutlineThickness)
        return values
    }

    private static func encode(mask: MappingMask, at offset: Int, into values: inout [Float]) {
        let points = Array(mask.points.prefix(16))
        values[offset] = Float(points.count)
        values[offset + 1] = Float(mask.operation == .subtract ? 1 : mask.operation == .intersect ? 2 : 0)
        values[offset + 2] = mask.isInverted ? 1 : 0
        values[offset + 3] = Float(mask.feather)
        values[offset + 4] = Float(mask.strength)
        values[offset + 5] = Float(mask.expansion)
        for (index, point) in points.enumerated() {
            values[offset + 6 + index * 2] = Float(point.x)
            values[offset + 7 + index * 2] = Float(point.y)
        }
    }

    private static func inverseHomography(_ points: [MappingPoint]) -> [Double]? {
        MappingHomography.outputToSourceMatrix(corners: points)
    }
}

struct MetalOutputView: NSViewRepresentable {
    let project: ProjectStore
    let deck: MediaDeck
    let ndi: NDIController
    let outputID: UUID
    var frameRate: Int = 30
    var renderScale: Double = 1
    var isPreview: Bool = true

    func makeCoordinator() -> MappingRenderer? {
        MappingRenderer(project: project, deck: deck, ndi: ndi, outputID: outputID, isPreview: isPreview)
    }

    func makeNSView(context: Context) -> MTKView {
        let view = ScaledMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.framebufferOnly = true
        view.preferredFramesPerSecond = frameRate
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.autoResizeDrawable = false
        view.renderScale = renderScale
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator?.outputID = outputID
        view.preferredFramesPerSecond = frameRate
        (view as? ScaledMTKView)?.renderScale = renderScale
    }
}

private final class ScaledMTKView: MTKView {
    var renderScale = 1.0 {
        didSet { updateDrawableResolution() }
    }

    override func layout() {
        super.layout()
        updateDrawableResolution()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableResolution()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableResolution()
    }

    private func updateDrawableResolution() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let qualityScale = CGFloat(min(max(renderScale, 0.25), 1))
        let size = CGSize(width: max(1, (bounds.width * scale * qualityScale).rounded()),
                          height: max(1, (bounds.height * scale * qualityScale).rounded()))
        if drawableSize != size { drawableSize = size }
    }
}
