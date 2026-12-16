import Foundation

struct MappingPoint: Codable, Equatable, Hashable {
    var x: Double
    var y: Double

    init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    func clamped(to range: ClosedRange<Double> = 0...1) -> MappingPoint {
        MappingPoint(min(max(x.isFinite ? x : 0, range.lowerBound), range.upperBound),
                     min(max(y.isFinite ? y : 0, range.lowerBound), range.upperBound))
    }
}

enum MappingHomography {
    static func sourceToOutput(_ point: MappingPoint, corners: [MappingPoint]) -> MappingPoint {
        guard let transform = sourceToOutputMatrix(corners: corners) else { return point }
        return apply(transform, to: point) ?? point
    }

    static func outputToSource(_ point: MappingPoint, corners: [MappingPoint]) -> MappingPoint {
        guard let transform = outputToSourceMatrix(corners: corners) else { return point }
        return apply(transform, to: point) ?? point
    }

    static func outputToSourceMatrix(corners: [MappingPoint]) -> [Double]? {
        guard let forward = sourceToOutputMatrix(corners: corners), forward.count == 9 else { return nil }
        let a = forward[0], b = forward[1], c = forward[2]
        let d = forward[3], e = forward[4], f = forward[5]
        let g = forward[6], h = forward[7], i = forward[8]
        let determinant = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        guard abs(determinant) > 1e-9 else { return nil }
        return [
            (e * i - f * h) / determinant, (c * h - b * i) / determinant, (b * f - c * e) / determinant,
            (f * g - d * i) / determinant, (a * i - c * g) / determinant, (c * d - a * f) / determinant,
            (d * h - e * g) / determinant, (b * g - a * h) / determinant, (a * e - b * d) / determinant
        ]
    }

    private static func sourceToOutputMatrix(corners: [MappingPoint]) -> [Double]? {
        guard corners.count == 4 else { return nil }
        let source = [MappingPoint(0, 0), MappingPoint(1, 0), MappingPoint(1, 1), MappingPoint(0, 1)]
        var matrix = [[Double]]()
        var result = [Double]()
        for index in 0..<4 {
            let u = source[index].x, v = source[index].y
            let x = corners[index].x, y = corners[index].y
            matrix.append([u, v, 1, 0, 0, 0, -u * x, -v * x]); result.append(x)
            matrix.append([0, 0, 0, u, v, 1, -u * y, -v * y]); result.append(y)
        }
        guard let values = solve(matrix, result) else { return nil }
        return [values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], 1]
    }

    private static func apply(_ transform: [Double], to point: MappingPoint) -> MappingPoint? {
        guard transform.count == 9 else { return nil }
        let denominator = transform[6] * point.x + transform[7] * point.y + transform[8]
        guard denominator.isFinite, abs(denominator) > 1e-9 else { return nil }
        let x = (transform[0] * point.x + transform[1] * point.y + transform[2]) / denominator
        let y = (transform[3] * point.x + transform[4] * point.y + transform[5]) / denominator
        guard x.isFinite, y.isFinite else { return nil }
        return MappingPoint(x, y)
    }

    private static func solve(_ matrix: [[Double]], _ vector: [Double]) -> [Double]? {
        guard matrix.count == vector.count else { return nil }
        var values = matrix.enumerated().map { $0.element + [vector[$0.offset]] }
        for column in 0..<vector.count {
            guard let pivot = (column..<vector.count).max(by: { abs(values[$0][column]) < abs(values[$1][column]) }),
                  abs(values[pivot][column]) > 1e-10 else { return nil }
            values.swapAt(column, pivot)
            let scale = values[column][column]
            for index in column...vector.count { values[column][index] /= scale }
            for row in 0..<vector.count where row != column {
                let factor = values[row][column]
                for index in column...vector.count { values[row][index] -= factor * values[column][index] }
            }
        }
        return values.map { $0[vector.count] }
    }
}

enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case video
    case image
    case ndi

    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
}

struct MediaAsset: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var kind: MediaKind
    var path: String
    var ndiURL: String = ""
    var triggerToken: String = UUID().uuidString.lowercased()
    var loops: Bool = true
}

enum MaskRole: String, Codable, CaseIterable, Identifiable {
    case input
    case output

    var id: String { rawValue }
    var title: String { self == .input ? "Input mask" : "Output mask" }
}

enum MaskOperation: String, Codable, CaseIterable, Identifiable {
    case include
    case subtract
    case intersect

    var id: String { rawValue }
    var title: String {
        switch self {
        case .include: "Include"
        case .subtract: "Subtract"
        case .intersect: "Intersect"
        }
    }
}

struct MappingMask: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var role: MaskRole
    // Used by project-level output exclusions. Surface masks remain attached to
    // their owning surface and leave this nil.
    var outputID: UUID? = nil
    var operation: MaskOperation = .include
    var points: [MappingPoint]
    var feather: Double = 0
    var expansion: Double = 0
    var strength: Double = 1
    var isInverted: Bool = false
    var isEnabled: Bool = true
    var triggerToken: String = UUID().uuidString.lowercased()

    static func rectangle(name: String, role: MaskRole) -> MappingMask {
        MappingMask(name: name, role: role, points: [
            MappingPoint(0.08, 0.08), MappingPoint(0.92, 0.08),
            MappingPoint(0.92, 0.92), MappingPoint(0.08, 0.92)
        ])
    }
}

extension MappingMask {
    private enum CodingKeys: String, CodingKey {
        case id, name, role, outputID, operation, points, feather, expansion, strength, isInverted, isEnabled, triggerToken
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decode(String.self, forKey: .name)
        role = try values.decode(MaskRole.self, forKey: .role)
        outputID = try values.decodeIfPresent(UUID.self, forKey: .outputID)
        operation = try values.decodeIfPresent(MaskOperation.self, forKey: .operation) ?? .include
        points = try values.decode([MappingPoint].self, forKey: .points)
        feather = try values.decodeIfPresent(Double.self, forKey: .feather) ?? 0
        expansion = try values.decodeIfPresent(Double.self, forKey: .expansion) ?? 0
        strength = try values.decodeIfPresent(Double.self, forKey: .strength) ?? 1
        isInverted = try values.decodeIfPresent(Bool.self, forKey: .isInverted) ?? false
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        triggerToken = try values.decodeIfPresent(String.self, forKey: .triggerToken) ?? UUID().uuidString.lowercased()
    }
}

struct ProjectionSurface: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var outputID: UUID
    var sourceID: UUID?
    var corners: [MappingPoint] = [
        MappingPoint(0.08, 0.08), MappingPoint(0.92, 0.08),
        MappingPoint(0.92, 0.92), MappingPoint(0.08, 0.92)
    ]
    var masks: [MappingMask] = []
    var alphaMaskSourceID: UUID?
    var alphaMaskUsesLuminance: Bool = false
    var opacity: Double = 1
    var isVisible: Bool = true
    var isLocked: Bool = false
    var triggerToken: String = UUID().uuidString.lowercased()

    mutating func sanitize() {
        if corners.count != 4 {
            corners = [MappingPoint(0.08, 0.08), MappingPoint(0.92, 0.08),
                       MappingPoint(0.92, 0.92), MappingPoint(0.08, 0.92)]
        }
        corners = corners.map { $0.clamped(to: -0.25...1.25) }
        masks = Array(masks.prefix(8)).map { mask in
            var value = mask
            value.points = Array(value.points.prefix(16)).map { $0.clamped() }
            value.feather = min(max(value.feather.isFinite ? value.feather : 0, 0), 0.1)
            value.expansion = min(max(value.expansion.isFinite ? value.expansion : 0, -0.05), 0.05)
            value.strength = min(max(value.strength.isFinite ? value.strength : 1, 0), 1)
            return value
        }
        opacity = min(max(opacity.isFinite ? opacity : 1, 0), 1)
    }
}

struct ProjectionOutput: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var width: Int = 1920
    var height: Int = 1080
    var displayID: String?
    var isEnabled: Bool = true
    var brightness: Double = 1
    var opacity: Double = 1
    var contrast: Double = 1
    var saturation: Double = 1
    var gamma: Double = 1
    var temperature: Double = 0
    var background: CodableColor = .black

    static let mainID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    mutating func sanitize() {
        width = min(max(width, 320), 7680)
        height = min(max(height, 240), 4320)
        brightness = min(max(brightness.isFinite ? brightness : 1, 0), 1)
        opacity = min(max(opacity.isFinite ? opacity : 1, 0), 1)
        contrast = min(max(contrast.isFinite ? contrast : 1, 0.5), 1.5)
        saturation = min(max(saturation.isFinite ? saturation : 1, 0), 2)
        gamma = min(max(gamma.isFinite ? gamma : 1, 0.5), 2)
        temperature = min(max(temperature.isFinite ? temperature : 0, -1), 1)
        background.red = min(max(background.red.isFinite ? background.red : 0, 0), 1)
        background.green = min(max(background.green.isFinite ? background.green : 0, 0), 1)
        background.blue = min(max(background.blue.isFinite ? background.blue : 0, 0), 1)
        background.alpha = min(max(background.alpha.isFinite ? background.alpha : 1, 0), 1)
    }
}

extension ProjectionOutput {
    private enum CodingKeys: String, CodingKey {
        case id, name, width, height, displayID, isEnabled, brightness, opacity, contrast, saturation, gamma, temperature, background
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decode(String.self, forKey: .name)
        width = try values.decodeIfPresent(Int.self, forKey: .width) ?? 1920
        height = try values.decodeIfPresent(Int.self, forKey: .height) ?? 1080
        displayID = try values.decodeIfPresent(String.self, forKey: .displayID)
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        brightness = try values.decodeIfPresent(Double.self, forKey: .brightness) ?? 1
        opacity = try values.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        contrast = try values.decodeIfPresent(Double.self, forKey: .contrast) ?? 1
        saturation = try values.decodeIfPresent(Double.self, forKey: .saturation) ?? 1
        gamma = try values.decodeIfPresent(Double.self, forKey: .gamma) ?? 1
        temperature = try values.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        background = try values.decodeIfPresent(CodableColor.self, forKey: .background) ?? .black
    }
}

struct CodableColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    static let black = CodableColor(red: 0, green: 0, blue: 0, alpha: 1)
    static let white = CodableColor(red: 1, green: 1, blue: 1, alpha: 1)
}

enum CalibrationPattern: String, Codable, CaseIterable, Identifiable {
    case off = "Off"
    case white = "White surface fill"
    case rgb = "RGB bars"
    case checkerboard = "Checkerboard"
    case grid = "Numbered grid"
    case outlines = "Surface outlines"
    case blackLevel = "Black level"
    case projectorID = "Projector identification"

    var id: String { rawValue }
}

enum TransitionStyle: String, Codable, CaseIterable, Identifiable {
    case cut = "Cut"
    case dissolve = "Crossfade"
    case fadeThroughBlack = "Fade through black"
    case dipToColor = "Dip to colour"
    case wipe = "Directional wipe"

    var id: String { rawValue }

    var shaderIndex: Int {
        switch self {
        case .cut: 0
        case .dissolve: 1
        case .fadeThroughBlack: 2
        case .dipToColor: 3
        case .wipe: 4
        }
    }
}

enum WipeDirection: String, Codable, CaseIterable, Identifiable {
    case leftToRight = "Left to right"
    case rightToLeft = "Right to left"
    case topToBottom = "Top to bottom"
    case bottomToTop = "Bottom to top"

    var id: String { rawValue }
    var shaderIndex: Int {
        switch self {
        case .leftToRight: 0
        case .rightToLeft: 1
        case .topToBottom: 2
        case .bottomToTop: 3
        }
    }
}

struct SurfaceSceneState: Codable, Equatable {
    var surfaceID: UUID
    var sourceID: UUID?
    var isVisible: Bool
    var opacity: Double
}

struct ProjectionScene: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var triggerToken: String = UUID().uuidString.lowercased()
    var surfaceStates: [SurfaceSceneState]
    // Optional to preserve the legacy behavior of scenes saved before exclusion zones were scene-scoped.
    var globalExclusions: [MappingMask]? = nil
    var transition: TransitionStyle = .dissolve
    var wipeDirection: WipeDirection = .leftToRight
    var dipColor: CodableColor = .black
    var duration: Double = 0.5
    var notes: String = ""
}

extension ProjectionScene {
    private enum CodingKeys: String, CodingKey {
        case id, name, triggerToken, surfaceStates, globalExclusions, transition, wipeDirection, dipColor, duration, notes
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decode(String.self, forKey: .name)
        triggerToken = try values.decodeIfPresent(String.self, forKey: .triggerToken) ?? UUID().uuidString.lowercased()
        surfaceStates = try values.decode([SurfaceSceneState].self, forKey: .surfaceStates)
        globalExclusions = try values.decodeIfPresent([MappingMask].self, forKey: .globalExclusions)
        transition = try values.decodeIfPresent(TransitionStyle.self, forKey: .transition) ?? .dissolve
        wipeDirection = try values.decodeIfPresent(WipeDirection.self, forKey: .wipeDirection) ?? .leftToRight
        dipColor = try values.decodeIfPresent(CodableColor.self, forKey: .dipColor) ?? .black
        duration = try values.decodeIfPresent(Double.self, forKey: .duration) ?? 0.5
        notes = try values.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }
}

enum SceneExclusionTransition {
    static func blend(from oldMasks: [MappingMask], to newMasks: [MappingMask], progress: Double) -> [MappingMask] {
        let amount = min(max(progress.isFinite ? progress : 1, 0), 1)
        var blended: [MappingMask] = []
        var matchedIDs = Set<UUID>()

        for oldMask in oldMasks {
            guard let newMask = newMasks.first(where: { $0.id == oldMask.id }) else {
                if let fading = faded(oldMask, by: 1 - amount) { blended.append(fading) }
                continue
            }
            matchedIDs.insert(oldMask.id)

            guard oldMask.points.count == newMask.points.count,
                  oldMask.role == newMask.role,
                  oldMask.operation == newMask.operation,
                  oldMask.isInverted == newMask.isInverted else {
                if let fading = faded(oldMask, by: 1 - amount) { blended.append(fading) }
                if let fading = faded(newMask, by: amount) { blended.append(fading) }
                continue
            }

            var mask = newMask
            mask.points = zip(oldMask.points, newMask.points).map { oldPoint, newPoint in
                MappingPoint(oldPoint.x + (newPoint.x - oldPoint.x) * amount,
                             oldPoint.y + (newPoint.y - oldPoint.y) * amount)
            }
            mask.feather = oldMask.feather + (newMask.feather - oldMask.feather) * amount
            mask.expansion = oldMask.expansion + (newMask.expansion - oldMask.expansion) * amount
            let oldStrength = oldMask.isEnabled ? oldMask.strength : 0
            let newStrength = newMask.isEnabled ? newMask.strength : 0
            mask.strength = oldStrength + (newStrength - oldStrength) * amount
            mask.isEnabled = mask.strength > 0.0001
            if mask.isEnabled { blended.append(mask) }
        }

        for newMask in newMasks where !matchedIDs.contains(newMask.id) {
            if let fading = faded(newMask, by: amount) { blended.append(fading) }
        }

        return blended
    }

    private static func faded(_ mask: MappingMask, by amount: Double) -> MappingMask? {
        let strength = (mask.isEnabled ? mask.strength : 0) * amount
        guard strength > 0.0001 else { return nil }
        var result = mask
        result.strength = strength
        result.isEnabled = true
        return result
    }
}

struct ProjectionCue: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var sceneID: UUID
    var triggerToken: String = UUID().uuidString.lowercased()
    var description: String = ""
    var notes: String = ""
    var transitionDuration: Double?
    var waitSeconds: Double?
    var endBehavior: CueEndBehavior = .hold
}

extension ProjectionCue {
    private enum CodingKeys: String, CodingKey {
        case id, name, sceneID, triggerToken, description, notes, transitionDuration, waitSeconds, endBehavior
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decode(String.self, forKey: .name)
        sceneID = try values.decode(UUID.self, forKey: .sceneID)
        triggerToken = try values.decodeIfPresent(String.self, forKey: .triggerToken) ?? UUID().uuidString.lowercased()
        description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
        notes = try values.decodeIfPresent(String.self, forKey: .notes) ?? ""
        transitionDuration = try values.decodeIfPresent(Double.self, forKey: .transitionDuration)
        waitSeconds = try values.decodeIfPresent(Double.self, forKey: .waitSeconds)
        endBehavior = try values.decodeIfPresent(CueEndBehavior.self, forKey: .endBehavior) ?? .hold
    }
}

enum NDIFallback: String, Codable, CaseIterable, Identifiable {
    case holdLastFrame = "Hold last frame"
    case black = "Display black"
    case fallbackMedia = "Fallback media"

    var id: String { rawValue }
}

enum CueEndBehavior: String, Codable, CaseIterable, Identifiable {
    case hold = "Hold at end"
    case loop = "Loop to first cue"
    case blackout = "Blackout at end"

    var id: String { rawValue }
}

struct ProMapSettings: Codable, Equatable {
    var outputFrameRate: Int = 30
    var previewFrameRate: Int = 12
    var outputRenderScale: Double = 0.75
    var previewRenderScale: Double = 0.5
    var livePreviewEnabled: Bool = false
    var lowLatencyRenderingEnabled: Bool = true
    var defaultTransitionDuration: Double = 0.5
    var blackoutFadeDuration: Double = 0.5
    var calibrationOutlineBrightness: Double = 0.85
    var calibrationOutlineThickness: Double = 0.008
    var blackoutOnLaunch: Bool = true
    var autoReconnectDisplays: Bool = false
    var operatorMode: Bool = false
    var mappingLocked: Bool = false
    var autosaveSeconds: Int = 600
    var ndiEnabled: Bool = false
    var ndiBandwidth: String = "Highest quality"
    var ndiExtraIPs: String = ""
    var ndiFallback: NDIFallback = .holdLastFrame
    var ndiFallbackMediaID: UUID?
    var httpEnabled: Bool = false
    var httpPort: UInt16 = 8765
    var httpBindAddress: String = "127.0.0.1"
    var httpToken: String = UUID().uuidString.lowercased()
}

extension ProMapSettings {
    private enum CodingKeys: String, CodingKey {
        case outputFrameRate, previewFrameRate, outputRenderScale, previewRenderScale
        case livePreviewEnabled, lowLatencyRenderingEnabled
        case defaultTransitionDuration, blackoutFadeDuration, calibrationOutlineBrightness, calibrationOutlineThickness
        case blackoutOnLaunch, autoReconnectDisplays, operatorMode
        case mappingLocked, autosaveSeconds, ndiEnabled, ndiBandwidth, ndiExtraIPs
        case ndiFallback, ndiFallbackMediaID, httpEnabled, httpPort, httpBindAddress, httpToken
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        outputFrameRate = try values.decodeIfPresent(Int.self, forKey: .outputFrameRate) ?? 30
        previewFrameRate = try values.decodeIfPresent(Int.self, forKey: .previewFrameRate) ?? 12
        outputRenderScale = try values.decodeIfPresent(Double.self, forKey: .outputRenderScale) ?? 0.75
        previewRenderScale = try values.decodeIfPresent(Double.self, forKey: .previewRenderScale) ?? 0.5
        livePreviewEnabled = try values.decodeIfPresent(Bool.self, forKey: .livePreviewEnabled) ?? false
        lowLatencyRenderingEnabled = try values.decodeIfPresent(Bool.self, forKey: .lowLatencyRenderingEnabled) ?? true
        defaultTransitionDuration = try values.decodeIfPresent(Double.self, forKey: .defaultTransitionDuration) ?? 0.5
        blackoutFadeDuration = try values.decodeIfPresent(Double.self, forKey: .blackoutFadeDuration) ?? 0.5
        calibrationOutlineBrightness = try values.decodeIfPresent(Double.self, forKey: .calibrationOutlineBrightness) ?? 0.85
        calibrationOutlineThickness = try values.decodeIfPresent(Double.self, forKey: .calibrationOutlineThickness) ?? 0.008
        blackoutOnLaunch = try values.decodeIfPresent(Bool.self, forKey: .blackoutOnLaunch) ?? true
        autoReconnectDisplays = try values.decodeIfPresent(Bool.self, forKey: .autoReconnectDisplays) ?? false
        operatorMode = try values.decodeIfPresent(Bool.self, forKey: .operatorMode) ?? false
        mappingLocked = try values.decodeIfPresent(Bool.self, forKey: .mappingLocked) ?? false
        autosaveSeconds = try values.decodeIfPresent(Int.self, forKey: .autosaveSeconds) ?? 600
        ndiEnabled = try values.decodeIfPresent(Bool.self, forKey: .ndiEnabled) ?? false
        ndiBandwidth = try values.decodeIfPresent(String.self, forKey: .ndiBandwidth) ?? "Highest quality"
        ndiExtraIPs = try values.decodeIfPresent(String.self, forKey: .ndiExtraIPs) ?? ""
        ndiFallback = try values.decodeIfPresent(NDIFallback.self, forKey: .ndiFallback) ?? .holdLastFrame
        ndiFallbackMediaID = try values.decodeIfPresent(UUID.self, forKey: .ndiFallbackMediaID)
        httpEnabled = try values.decodeIfPresent(Bool.self, forKey: .httpEnabled) ?? false
        httpPort = try values.decodeIfPresent(UInt16.self, forKey: .httpPort) ?? 8765
        httpBindAddress = try values.decodeIfPresent(String.self, forKey: .httpBindAddress) ?? "127.0.0.1"
        httpToken = try values.decodeIfPresent(String.self, forKey: .httpToken) ?? UUID().uuidString.lowercased()
    }
}

struct ProjectDocument: Codable, Equatable {
    var formatVersion: Int = 1
    var name: String = "Untitled Projection"
    var media: [MediaAsset] = []
    var outputs: [ProjectionOutput] = [
        ProjectionOutput(id: ProjectionOutput.mainID, name: "Projector 1")
    ]
    var surfaces: [ProjectionSurface] = [
        ProjectionSurface(name: "Surface 1", outputID: ProjectionOutput.mainID)
    ]
    var globalExclusions: [MappingMask] = []
    var scenes: [ProjectionScene] = []
    var cues: [ProjectionCue] = []
    var settings: ProMapSettings = ProMapSettings()

    mutating func sanitize() {
        if outputs.isEmpty {
            outputs = [ProjectionOutput(id: ProjectionOutput.mainID, name: "Projector 1")]
        }
        outputs = Array(outputs.prefix(8)).map { output in
            var value = output
            value.sanitize()
            return value
        }
        let outputIDs = Set(outputs.map(\.id))
        surfaces = Array(surfaces.prefix(64)).map { surface in
            var value = surface
            if !outputIDs.contains(value.outputID) { value.outputID = outputs[0].id }
            value.sanitize()
            return value
        }
        globalExclusions = Self.sanitizedGlobalExclusions(globalExclusions, outputIDs: outputs.map(\.id))
        media = Array(media.prefix(256))
        scenes = Array(scenes.prefix(128)).map { scene in
            var value = scene
            value.duration = min(max(value.duration.isFinite ? value.duration : 0.5, 0), 10)
            value.globalExclusions = value.globalExclusions.map {
                Self.sanitizedGlobalExclusions($0, outputIDs: outputs.map(\.id))
            }
            return value
        }
        cues = Array(cues.prefix(256)).map { cue in
            var value = cue
            if let duration = value.transitionDuration {
                value.transitionDuration = min(max(duration.isFinite ? duration : 0.5, 0), 10)
            }
            if let wait = value.waitSeconds {
                value.waitSeconds = wait.isFinite && wait > 0 ? min(max(wait, 1), 3600) : nil
            }
            return value
        }
        if ![15, 24, 30, 60].contains(settings.outputFrameRate) { settings.outputFrameRate = 30 }
        if ![6, 10, 12, 15, 20, 30].contains(settings.previewFrameRate) { settings.previewFrameRate = 12 }
        settings.outputRenderScale = min(max(settings.outputRenderScale.isFinite ? settings.outputRenderScale : 0.75, 0.5), 1)
        settings.previewRenderScale = min(max(settings.previewRenderScale.isFinite ? settings.previewRenderScale : 0.5, 0.25), 1)
        settings.autosaveSeconds = min(max(settings.autosaveSeconds, 600), 7_200)
        settings.defaultTransitionDuration = min(max(settings.defaultTransitionDuration.isFinite ? settings.defaultTransitionDuration : 0.5, 0), 10)
        settings.blackoutFadeDuration = min(max(settings.blackoutFadeDuration.isFinite ? settings.blackoutFadeDuration : 0.5, 0), 10)
        settings.calibrationOutlineBrightness = min(max(settings.calibrationOutlineBrightness.isFinite ? settings.calibrationOutlineBrightness : 0.85, 0), 1)
        settings.calibrationOutlineThickness = min(max(settings.calibrationOutlineThickness.isFinite ? settings.calibrationOutlineThickness : 0.008, 0.001), 0.05)
        settings.httpPort = max(settings.httpPort, 1024)
    }

    private static func sanitizedGlobalExclusions(_ masks: [MappingMask], outputIDs: [UUID]) -> [MappingMask] {
        let validOutputIDs = outputIDs.isEmpty ? [ProjectionOutput.mainID] : outputIDs
        var counts: [UUID: Int] = [:]
        var result: [MappingMask] = []

        for mask in masks {
            // Old projects stored one shared exclusion list. Duplicate those
            // polygons per output on load so the original appearance is kept,
            // while each canvas can now be edited independently.
            let targets: [UUID]
            if let outputID = mask.outputID, validOutputIDs.contains(outputID) {
                targets = [outputID]
            } else if mask.outputID == nil {
                targets = validOutputIDs
            } else {
                targets = [validOutputIDs[0]]
            }

            for (targetIndex, outputID) in targets.enumerated() where (counts[outputID] ?? 0) < 16 {
                var value = mask
                if targetIndex > 0 {
                    value.id = UUID()
                    value.triggerToken = UUID().uuidString.lowercased()
                }
                value.outputID = outputID
                value.points = Array(value.points.prefix(16)).map { $0.clamped() }
                value.feather = min(max(value.feather.isFinite ? value.feather : 0, 0), 0.1)
                value.expansion = min(max(value.expansion.isFinite ? value.expansion : 0, -0.05), 0.05)
                value.strength = min(max(value.strength.isFinite ? value.strength : 1, 0), 1)
                value.role = .output
                counts[outputID, default: 0] += 1
                result.append(value)
            }
        }
        return result
    }
}
