import XCTest
@testable import ProMap

final class ProjectionModelTests: XCTestCase {
    func testRemoteGETAssignsSurfaceToOutputByUUID() throws {
        let manager = ExternalControlManager()
        let surfaceID = UUID()
        let outputID = UUID()
        let command = manager.commandForGET(
            path: "/v1/surface/\(surfaceID.uuidString)/output",
            query: ["outputID": outputID.uuidString]
        )

        guard case let .assignSurfaceToOutput(actualSurfaceID, actualOutputID) = command else {
            return XCTFail("Expected remote surface output assignment command")
        }
        XCTAssertEqual(actualSurfaceID, surfaceID)
        XCTAssertEqual(actualOutputID, outputID)
    }

    func testRemotePOSTAssignsSurfaceToOutputFromJSONBody() throws {
        let manager = ExternalControlManager()
        let surfaceID = UUID()
        let outputID = UUID()
        let body = try JSONEncoder().encode(["outputID": outputID.uuidString])
        let command = manager.mappingCommandForPOST(
            path: "/v1/surface/\(surfaceID.uuidString)/output",
            body: body
        )

        guard case let .assignSurfaceToOutput(actualSurfaceID, actualOutputID) = command else {
            return XCTFail("Expected remote surface output assignment command")
        }
        XCTAssertEqual(actualSurfaceID, surfaceID)
        XCTAssertEqual(actualOutputID, outputID)
    }

    func testRemoteGETValidatesAllOutputEdgeBlendValues() throws {
        let manager = ExternalControlManager()
        let outputID = UUID()
        let command = manager.commandForGET(
            path: "/v1/output/\(outputID.uuidString)/blend",
            query: ["left": "0.05", "right": "0.1", "top": "0", "bottom": "0.25"]
        )

        guard case let .setOutputEdgeBlend(actualOutputID, left, right, top, bottom) = command else {
            return XCTFail("Expected remote output edge blend command")
        }
        XCTAssertEqual(actualOutputID, outputID)
        XCTAssertEqual(left, 0.05, accuracy: 0.000001)
        XCTAssertEqual(right, 0.1, accuracy: 0.000001)
        XCTAssertEqual(top, 0, accuracy: 0.000001)
        XCTAssertEqual(bottom, 0.25, accuracy: 0.000001)

        let invalidCommand = manager.commandForGET(
            path: "/v1/output/\(outputID.uuidString)/blend",
            query: ["left": "0.3", "right": "0", "top": "0", "bottom": "0"]
        )
        XCTAssertNil(invalidCommand)
    }

    func testRemotePOSTParsesAndBoundsOutputEdgeBlendValues() throws {
        let manager = ExternalControlManager()
        let outputID = UUID()
        let body = try JSONEncoder().encode(["left": 0.05, "right": 0.1, "top": 0.0, "bottom": 0.25])
        let command = manager.mappingCommandForPOST(
            path: "/v1/output/\(outputID.uuidString)/blend",
            body: body
        )

        guard case let .setOutputEdgeBlend(actualOutputID, left, right, top, bottom) = command else {
            return XCTFail("Expected remote output edge blend command")
        }
        XCTAssertEqual(actualOutputID, outputID)
        XCTAssertEqual(left, 0.05, accuracy: 0.000001)
        XCTAssertEqual(right, 0.1, accuracy: 0.000001)
        XCTAssertEqual(top, 0, accuracy: 0.000001)
        XCTAssertEqual(bottom, 0.25, accuracy: 0.000001)

        let invalidBody = try JSONEncoder().encode(["left": 0.3, "right": 0.0, "top": 0.0, "bottom": 0.0])
        XCTAssertNil(manager.mappingCommandForPOST(path: "/v1/output/\(outputID.uuidString)/blend", body: invalidBody))
    }

    func testOutputEdgeBlendUpdatesRespectMappingLock() {
        let session = RenderSession()
        session.setOutputEdgeBlend(ProjectionOutput.mainID, left: 0.05, right: 0.1, top: 0, bottom: 0.02)
        XCTAssertEqual(session.outputs.first?.blendLeft, 0.05)
        XCTAssertEqual(session.outputs.first?.blendRight, 0.1)
        XCTAssertEqual(session.outputs.first?.blendBottom, 0.02)

        session.setMappingLocked(true)
        session.setOutputEdgeBlend(ProjectionOutput.mainID, left: 0.2, right: 0.2, top: 0.2, bottom: 0.2)
        XCTAssertEqual(session.outputs.first?.blendLeft, 0.05)
        XCTAssertEqual(session.outputs.first?.blendRight, 0.1)
        XCTAssertEqual(session.outputs.first?.blendBottom, 0.02)
    }

    func testRectangleHomographyKeepsNormalizedCoordinates() throws {
        let point = NormalizedPoint(0.23, 0.71)
        let mapped = try XCTUnwrap(ProjectiveTransform.outputToSource(point, corners: ProjectionSurface.rectanglePoints))
        XCTAssertEqual(mapped.x, point.x, accuracy: 0.000001)
        XCTAssertEqual(mapped.y, point.y, accuracy: 0.000001)
    }

    func testPerspectiveTransformRoundTripsPoints() throws {
        let corners = [
            NormalizedPoint(0.18, 0.12), NormalizedPoint(0.81, 0.08),
            NormalizedPoint(0.92, 0.87), NormalizedPoint(0.09, 0.94)
        ]
        let sourcePoint = NormalizedPoint(0.38, 0.64)
        let outputPoint = try XCTUnwrap(ProjectiveTransform.sourceToOutput(sourcePoint, corners: corners))
        let restored = try XCTUnwrap(ProjectiveTransform.outputToSource(outputPoint, corners: corners))
        XCTAssertEqual(restored.x, sourcePoint.x, accuracy: 0.000001)
        XCTAssertEqual(restored.y, sourcePoint.y, accuracy: 0.000001)
    }

    func testCrossMaskIncludesArmsAndExcludesCorners() {
        let points = customCrossMaskFixture
        XCTAssertTrue(ProjectiveTransform.contains(NormalizedPoint(0.5, 0.15), in: points))
        XCTAssertTrue(ProjectiveTransform.contains(NormalizedPoint(0.15, 0.5), in: points))
        XCTAssertFalse(ProjectiveTransform.contains(NormalizedPoint(0.1, 0.1), in: points))
        XCTAssertEqual(points.count, 12)
    }

    func testMappingDocumentRoundTripsSurfaceGeometryAndSourcePath() throws {
        var surface = crossSurface()
        surface.sourcePath = "/tmp/cross-loop.mov"
        surface.alphaMaskPath = "/tmp/cross-alpha.png"
        surface.alphaMaskChannel = .luminance
        surface.corners[0] = NormalizedPoint(0.21, 0.17)
        surface.brightness = 0.72
        surface.maskExpansion = -0.025
        surface.colorCorrection = SurfaceColorCorrection(contrast: 1.2, saturation: 0.7, exposure: 0.5, redGain: 1.1)
        surface.contentTransform = SurfaceContentTransform(
            zoomX: 1.8,
            zoomY: 1.2,
            offsetX: 0.1,
            offsetY: -0.05,
            rotationDegrees: 12,
            isFlippedHorizontally: true
        )
        surface.additionalMaskPaths = [
            ProjectionMaskPath(
                name: "Window cutout",
                operation: .exclude,
                points: [
                    NormalizedPoint(0.4, 0.2), NormalizedPoint(0.6, 0.2),
                    NormalizedPoint(0.6, 0.4), NormalizedPoint(0.4, 0.4)
                ]
            ),
            ProjectionMaskPath(
                name: "Window boundary",
                operation: .intersect,
                points: [
                    NormalizedPoint(0.3, 0.3), NormalizedPoint(0.7, 0.3),
                    NormalizedPoint(0.7, 0.7), NormalizedPoint(0.3, 0.7)
                ]
            )
        ]
        let outputExclusion = ProjectionMaskPath(
            name: "Light fitting",
            operation: .exclude,
            points: [
                NormalizedPoint(0.1, 0.1), NormalizedPoint(0.2, 0.1),
                NormalizedPoint(0.2, 0.2), NormalizedPoint(0.1, 0.2)
            ]
        )
        let output = ProjectionOutput(
            name: "Projector 2",
            width: 2560,
            height: 1440,
            exclusionPaths: [outputExclusion],
            exclusionFeather: 0.012
        )
        let original = MappingDocument(surfaces: [surface], outputs: [.main, output])
        let encoded = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(MappingDocument.self, from: encoded)

        XCTAssertEqual(restored.formatVersion, MappingDocument.currentVersion)
        XCTAssertEqual(restored.surfaces, [surface])
        XCTAssertEqual(restored.surfaces.first?.additionalMaskPaths?.last?.operation, .intersect)
        XCTAssertEqual(restored.sourcePaths, ["/tmp/cross-alpha.png", "/tmp/cross-loop.mov"])
        XCTAssertEqual(restored.outputs, [.main, output])
    }

    func testLiveMaskExpansionUpdatesAreClamped() throws {
        let session = RenderSession()
        let surfaceID = session.surfaces[0].id

        var surface = try XCTUnwrap(session.surfaces.first(where: { $0.id == surfaceID }))
        surface.maskExpansion = 0.4
        session.updateSurface(surface)
        XCTAssertEqual(session.surfaces[0].maskExpansion, 0.1)

        surface = try XCTUnwrap(session.surfaces.first(where: { $0.id == surfaceID }))
        surface.maskExpansion = -.infinity
        session.updateSurface(surface)
        XCTAssertEqual(session.surfaces[0].maskExpansion, 0)
    }

    func testAlphaMaskAssignmentPersistsAndCanBeUndone() throws {
        let session = RenderSession()
        let surfaceID = try XCTUnwrap(session.surfaces.first?.id)

        session.setSurfaceAlphaMask("/tmp/luminance-mask.png", on: surfaceID)
        session.setSurfaceAlphaMaskChannel(.luminance, on: surfaceID)
        XCTAssertEqual(session.surfaces.first?.alphaMaskPath, "/tmp/luminance-mask.png")
        XCTAssertEqual(session.surfaces.first?.alphaMaskChannel, .luminance)

        session.undoGeometry()
        XCTAssertEqual(session.surfaces.first?.alphaMaskPath, "/tmp/luminance-mask.png")
        XCTAssertEqual(session.surfaces.first?.alphaMaskChannel, .transparency)
        session.undoGeometry()
        XCTAssertNil(session.surfaces.first?.alphaMaskPath)
        XCTAssertNil(session.surfaces.first?.alphaMaskChannel)
    }

    func testLegacyMappingWithoutColorCorrectionStillLoads() throws {
        let data = Data("""
        {
          "formatVersion": 1,
          "surfaces": [{
            "id": "A7D3AF49-E9F2-4F36-8C34-147A44C06334",
            "name": "Legacy",
            "corners": [{"x":0,"y":0},{"x":1,"y":0},{"x":1,"y":1},{"x":0,"y":1}],
            "maskKind": "Rectangle",
            "maskPoints": [{"x":0,"y":0},{"x":1,"y":0},{"x":1,"y":1},{"x":0,"y":1}],
            "isMaskInverted": false,
            "sourcePath": null,
            "usesLayerStack": false,
            "isVisible": true,
            "isLocked": false,
            "isBlackout": false,
            "brightness": 1,
            "opacity": 1
          }]
        }
        """.utf8)

        let restored = try JSONDecoder().decode(MappingDocument.self, from: data)

        XCTAssertEqual(restored.surfaces.first?.name, "Legacy")
        XCTAssertNil(restored.surfaces.first?.colorCorrection)
        XCTAssertNil(restored.surfaces.first?.contentTransform)
        XCTAssertNil(restored.outputs?.first?.exclusionPaths)
    }

    func testColorCorrectionClampsOutOfRangeValues() {
        let correction = SurfaceColorCorrection(
            contrast: 3,
            saturation: -1,
            exposure: 20,
            gamma: 0,
            redGain: .infinity,
            greenGain: -2,
            blueGain: 8
        ).sanitized()

        XCTAssertEqual(correction.contrast, 2)
        XCTAssertEqual(correction.saturation, 0)
        XCTAssertEqual(correction.exposure, 4)
        XCTAssertEqual(correction.gamma, 0.1)
        XCTAssertEqual(correction.redGain, 1)
        XCTAssertEqual(correction.greenGain, 0)
        XCTAssertEqual(correction.blueGain, 2)
    }

    func testContentTransformClampsZoomPositionAndRotation() {
        let transform = SurfaceContentTransform(
            zoomX: 20,
            zoomY: -2,
            offsetX: 3,
            offsetY: -.infinity,
            rotationDegrees: .nan
        ).sanitized()

        XCTAssertEqual(transform.zoomX, 10)
        XCTAssertEqual(transform.zoomY, 0.1)
        XCTAssertEqual(transform.offsetX, 1)
        XCTAssertEqual(transform.offsetY, 0)
        XCTAssertEqual(transform.rotationDegrees, 0)
    }

    func testHueRotationKeepsNegativeAnglesAndClampsLimits() {
        let effect = SurfaceEffect(kind: .hueRotation, radius: -270).sanitized()
        XCTAssertEqual(effect.radius, -180)
    }

    func testContentAndOutputMaskEditsUndoTogetherWithGeometry() {
        let session = RenderSession()
        let surfaceID = session.surfaces[0].id
        let outputID = ProjectionOutput.mainID
        let exclusion = ProjectionMaskPath(
            name: "Window",
            operation: .exclude,
            points: [
                NormalizedPoint(0.2, 0.2), NormalizedPoint(0.3, 0.2),
                NormalizedPoint(0.3, 0.3), NormalizedPoint(0.2, 0.3)
            ]
        )

        session.updateContentTransform(on: surfaceID) { $0.zoomX = 2 }
        XCTAssertEqual(session.surfaces[0].contentTransform?.zoomX, 2)
        session.undoGeometry()
        XCTAssertNil(session.surfaces[0].contentTransform)

        session.updateOutputMaskConfiguration(outputID) { output in
            output.exclusionPaths = [exclusion]
            output.exclusionFeather = 0.02
        }
        XCTAssertEqual(session.outputs[0].exclusionPaths, [exclusion])
        XCTAssertEqual(session.outputs[0].exclusionFeather, 0.02)
        session.undoGeometry()
        XCTAssertNil(session.outputs[0].exclusionPaths)
        XCTAssertEqual(session.outputs[0].exclusionFeather, 0)
    }

    func testCaptureDeviceReferenceIsStable() {
        let first = MediaSource.captureReference(forDeviceID: "USB Camera / serial 01")
        let second = MediaSource.captureReference(forDeviceID: "USB Camera / serial 01")

        XCTAssertEqual(first, second)
        XCTAssertTrue(first.hasPrefix("capture://"))
        XCTAssertFalse(first.contains("USB Camera"))
    }

    func testNDIReferencesPreserveManualAddressAndLegacyNames() throws {
        let manual = NDISourceDescriptor(name: "Stage Camera", url: "10.0.0.24:5960")
        let restoredManual = try XCTUnwrap(NDISourceDescriptor.descriptor(from: manual.reference))
        XCTAssertEqual(restoredManual.name, manual.name)
        XCTAssertEqual(restoredManual.url, manual.url)

        let discovered = NDISourceDescriptor(name: "Mixer Output", url: "")
        XCTAssertEqual(NDISourceDescriptor.sourceName(from: discovered.reference), discovered.name)
        XCTAssertNil(NDISourceDescriptor.sourceURL(from: discovered.reference))
    }

    func testLegacyShowWithoutColorCorrectionStillLoads() throws {
        let surfaceID = "A7D3AF49-E9F2-4F36-8C34-147A44C06334"
        let data = Data("""
        {
          "formatVersion": 1,
          "surfaces": [{
            "id": "\(surfaceID)", "name": "Legacy",
            "corners": [{"x":0,"y":0},{"x":1,"y":0},{"x":1,"y":1},{"x":0,"y":1}],
            "maskKind": "Rectangle",
            "maskPoints": [{"x":0,"y":0},{"x":1,"y":0},{"x":1,"y":1},{"x":0,"y":1}],
            "isMaskInverted": false, "sourcePath": null, "usesLayerStack": true,
            "isVisible": true, "isLocked": false, "isBlackout": false, "brightness": 1, "opacity": 1
          }],
          "layers": [],
          "scenes": [{
            "id": "3F239BC2-DF72-4EC1-B725-C3D10DDFE866", "name": "Legacy Cue", "layers": [],
            "surfaces": [{
              "surfaceID": "\(surfaceID)", "sourcePath": null, "usesLayerStack": true,
              "isVisible": true, "isBlackout": false, "isMaskInverted": false, "brightness": 1, "opacity": 1
            }]
          }]
        }
        """.utf8)

        let restored = try JSONDecoder().decode(ShowDocument.self, from: data)

        XCTAssertEqual(restored.scenes.first?.name, "Legacy Cue")
        XCTAssertNil(restored.surfaces.first?.colorCorrection)
        XCTAssertNil(restored.scenes.first?.surfaces.first?.colorCorrection)
        XCTAssertNil(restored.scenes.first?.surfaces.first?.isLooping)
    }

    func testShowDocumentRestoresScenesAndPlaybackState() throws {
        var surface = ProjectionSurface(name: "Ceiling")
        surface.colorCorrection = SurfaceColorCorrection(saturation: 0.8, blueGain: 1.2, isInverted: true)
        let layer = SavedLayerState(
            sourcePath: "/tmp/ambient.mov",
            isEnabled: true,
            opacity: 0.8,
            isPlaying: true,
            playbackTime: 12.5,
            playbackRate: 0.75,
            isLooping: true
        )
        let scene = ScenePreset(
            name: "Worship",
            layers: [layer],
            surfaces: [SceneSurfaceState(
                surface: surface,
                isLooping: true,
                isPlaying: true,
                playbackTime: 42.25,
                playbackRate: 1.5
            )]
        )
        let sourceAudio = SavedSourceAudioState(
            sourcePath: "/tmp/ambient.mov",
            audioMuted: true,
            audioVolume: 1,
            isLooping: true,
            isPlaying: true,
            playbackTime: 12.5,
            playbackRate: 0.75
        )
        let show = ShowDocument(surfaces: [surface], layers: [layer], scenes: [scene], sourceAudio: [sourceAudio])
        let restored = try JSONDecoder().decode(ShowDocument.self, from: JSONEncoder().encode(show))

        XCTAssertEqual(restored.formatVersion, ShowDocument.currentVersion)
        XCTAssertEqual(restored.scenes, [scene])
        XCTAssertEqual(restored.layers.first?.playbackTime, 12.5)
        XCTAssertEqual(restored.layers.first?.playbackRate, 0.75)
        XCTAssertEqual(restored.layers.first?.isLooping, true)
        XCTAssertEqual(restored.scenes.first?.surfaces.first?.isLooping, true)
        XCTAssertEqual(restored.scenes.first?.surfaces.first?.isPlaying, true)
        XCTAssertEqual(restored.scenes.first?.surfaces.first?.playbackTime, 42.25)
        XCTAssertEqual(restored.scenes.first?.surfaces.first?.playbackRate, 1.5)
        XCTAssertEqual(restored.sourceAudio, [sourceAudio])
        XCTAssertEqual(restored.mediaPaths, ["/tmp/ambient.mov"])
        XCTAssertEqual(restored.surfaces.first?.colorCorrection, surface.colorCorrection)
        XCTAssertEqual(restored.scenes.first?.surfaces.first?.colorCorrection, surface.colorCorrection)
    }

    func testLayerBlendModePersistsInShowsAndScenes() throws {
        let modes = LayerBlendMode.allCases
        for mode in modes {
            let layer = SavedLayerState(
                sourcePath: "/tmp/texture-\(mode.rawValue.lowercased()).mov",
                blendMode: mode
            )
            let scene = ScenePreset(name: "Blend \(mode.rawValue)", layers: [layer], surfaces: [])
            let show = ShowDocument(surfaces: [], layers: [layer], scenes: [scene])
            let restored = try JSONDecoder().decode(ShowDocument.self, from: JSONEncoder().encode(show))

            XCTAssertEqual(restored.layers.first?.blendMode, mode)
            XCTAssertEqual(restored.scenes.first?.layers.first?.blendMode, mode)
        }
    }

    func testLegacyLayerWithoutBlendModeDecodesWithoutBlendSetting() throws {
        let data = Data("""
        {
          "id": "A7D3AF49-E9F2-4F36-8C34-147A44C06334",
          "sourcePath": "/tmp/legacy.mov",
          "isEnabled": true,
          "opacity": 1,
          "isPlaying": false,
          "playbackTime": 0
        }
        """.utf8)

        let restored = try JSONDecoder().decode(SavedLayerState.self, from: data)

        XCTAssertNil(restored.blendMode)
    }

    func testLayerGroupsPersistAndOlderLayerStatesDecodeWithoutGroup() throws {
        let groupedLayer = SavedLayerState(
            sourcePath: "/tmp/worship-background.mov",
            groupName: "Worship Visuals"
        )
        let scene = ScenePreset(name: "Worship", layers: [groupedLayer], surfaces: [])
        let show = ShowDocument(surfaces: [], layers: [groupedLayer], scenes: [scene])
        let restored = try JSONDecoder().decode(ShowDocument.self, from: JSONEncoder().encode(show))

        XCTAssertEqual(restored.layers.first?.groupName, "Worship Visuals")
        XCTAssertEqual(restored.scenes.first?.layers.first?.groupName, "Worship Visuals")

        let legacyData = Data("""
        {"id":"00000000-0000-0000-0000-000000000001","sourcePath":"/tmp/legacy.mov","isEnabled":true,"opacity":1,"isPlaying":false,"playbackTime":0}
        """.utf8)
        let legacyLayer = try JSONDecoder().decode(SavedLayerState.self, from: legacyData)
        XCTAssertNil(legacyLayer.groupName)
    }

    func testLayerGroupsKeepTracksTogetherWhenReordered() throws {
        let generator = try XCTUnwrap(VisualGenerator.presets.first)
        let source = MediaSource(generator: generator)
        let session = RenderSession()
        let firstID = session.addLayer(source: source)
        let secondID = session.addLayer(source: source)
        let otherID = session.addLayer(source: source)
        session.renameLayer(firstID, to: "Background")
        session.renameLayer(secondID, to: "Texture")
        session.renameLayer(otherID, to: "Foreground")
        session.setLayerGroup("Worship", for: firstID)
        session.setLayerGroup("Worship", for: secondID)

        session.moveLayer(secondID, by: 1)

        XCTAssertEqual(session.layers.map(\.displayName), ["Foreground", "Background", "Texture"])
        XCTAssertEqual(session.layers.suffix(2).compactMap(\.groupName), ["Worship", "Worship"])
        session.renameLayerGroup("Worship", to: "Ambient")
        XCTAssertEqual(session.layers.suffix(2).compactMap(\.groupName), ["Ambient", "Ambient"])
    }

    func testPlaybackRateStateIsClampedToSupportedRange() {
        let layer = SavedLayerState(sourcePath: "/tmp/fast.mov", playbackRate: 3)
        let source = SavedSourceAudioState(
            sourcePath: "/tmp/slow.mov",
            audioMuted: true,
            audioVolume: 1,
            playbackRate: 0.1
        )
        XCTAssertEqual(layer.playbackRate, 2)
        XCTAssertEqual(source.playbackRate, 0.25)
    }

    func testNDIAudioDelayAndMaskAudioStateRoundTripInShow() throws {
        var cross = crossSurface()
        cross.name = "Church Cross"
        cross.sourcePath = "ndi://Camera%20A"
        cross.alphaMaskPath = "/tmp/cross-alpha.png"
        cross.alphaMaskChannel = .transparency
        let surfaceState = SceneSurfaceState(
            surface: cross,
            audioMuted: false,
            audioVolume: 0.65,
            audioDelayMilliseconds: 125
        )
        let layerState = SavedLayerState(
            sourcePath: cross.sourcePath!,
            isAudioMuted: false,
            audioVolume: 0.4,
            audioDelayMilliseconds: 80
        )
        let scene = ScenePreset(name: "Service", layers: [layerState], surfaces: [surfaceState])
        let sourceAudio = SavedSourceAudioState(
            sourcePath: cross.sourcePath!,
            audioMuted: false,
            audioVolume: 0.65,
            audioDelayMilliseconds: 125
        )
        let show = ShowDocument(
            surfaces: [cross],
            layers: [layerState],
            scenes: [scene],
            sourceAudio: [sourceAudio]
        )

        let restored = try JSONDecoder().decode(ShowDocument.self, from: JSONEncoder().encode(show))

        XCTAssertEqual(restored.sourceAudio, [sourceAudio])
        XCTAssertEqual(restored.layers.first?.audioDelayMilliseconds, 80)
        XCTAssertEqual(restored.scenes.first?.surfaces.first?.audioDelayMilliseconds, 125)
        XCTAssertEqual(restored.scenes.first?.surfaces.first?.audioMuted, false)
        XCTAssertEqual(restored.scenes.first?.surfaces.first?.alphaMaskPath, "/tmp/cross-alpha.png")
        XCTAssertEqual(restored.mediaPaths, ["/tmp/cross-alpha.png", cross.sourcePath!])
        let bundled = restored.remappingMediaPaths { "Media/\(URL(fileURLWithPath: $0).lastPathComponent)" }
        XCTAssertEqual(bundled.surfaces.first?.alphaMaskPath, "Media/cross-alpha.png")
        XCTAssertEqual(bundled.scenes.first?.surfaces.first?.alphaMaskPath, "Media/cross-alpha.png")
        XCTAssertEqual(SavedSourceAudioState(
            sourcePath: cross.sourcePath!,
            audioMuted: true,
            audioVolume: 1.2,
            audioDelayMilliseconds: 900
        ).audioDelayMilliseconds, 500)
    }

    func testFreeShowSurfaceRoutesAcceptNamesAndBoundIntensity() {
        let control = ExternalControlManager()

        guard case .setOutputActive(false)? = control.commandForGET(
            path: "/v1/output/active",
            query: ["value": "false"]
        ) else {
            return XCTFail("Expected an output active/blackout command")
        }
        guard case .setOutputIntensity(0.5)? = control.commandForGET(
            path: "/v1/output/intensity",
            query: ["value": "0.5"]
        ) else {
            return XCTFail("Expected a master output intensity command")
        }

        guard case .setSurfaceBlackoutNamed("Church Cross", true)? = control.commandForGET(
            path: "/v1/surface/blackout",
            query: ["name": "Church Cross", "value": "true"]
        ) else {
            return XCTFail("Expected a named surface blackout command")
        }
        guard case .setSurfaceIntensityNamed("Ceiling", 0.5)? = control.commandForGET(
            path: "/v1/surface/intensity",
            query: ["name": "Ceiling", "value": "0.5"]
        ) else {
            return XCTFail("Expected a named surface intensity command")
        }
        XCTAssertNil(control.commandForGET(
            path: "/v1/surface/intensity",
            query: ["name": "Ceiling", "value": "2"]
        ))
    }

    func testCueReorderingAndOperatorMetadataPersist() throws {
        let session = RenderSession()
        let welcome = session.captureScene(named: "Welcome")
        let worship = session.captureScene(named: "Worship")
        session.setSceneOperatorNotes("Start after the walk-in", for: welcome.id)
        session.setSceneAutoAdvance(95, for: welcome.id)
        session.moveScene(welcome.id, by: 1)

        let document = ShowDocument(
            surfaces: session.surfaces,
            layers: session.layers.map(\.savedState),
            scenes: session.scenes
        )
        let restored = try JSONDecoder().decode(ShowDocument.self, from: JSONEncoder().encode(document))

        XCTAssertEqual(session.scenes.map(\.id), [worship.id, welcome.id])
        XCTAssertEqual(restored.scenes.map(\.id), [worship.id, welcome.id])
        XCTAssertEqual(restored.scenes.last?.operatorNotes, "Start after the walk-in")
        XCTAssertEqual(restored.scenes.last?.autoAdvanceAfter, 95)
    }

    func testQuadValidationRejectsCrossedCorners() {
        let crossed = [
            NormalizedPoint(0, 0), NormalizedPoint(1, 1),
            NormalizedPoint(1, 0), NormalizedPoint(0, 1)
        ]
        XCTAssertFalse(ProjectiveTransform.isConvexQuad(crossed))
        XCTAssertTrue(ProjectionSurface.main.hasUsableGeometry)
    }

    func testSceneRecallRestoresCapturedMappingAndOutputIntensity() throws {
        let session = RenderSession()
        var captured = try XCTUnwrap(session.surfaces.first)
        captured.corners[0] = NormalizedPoint(0.14, 0.09)
        captured.maskKind = .polygon
        captured.maskPoints = customCrossMaskFixture
        captured.colorCorrection = SurfaceColorCorrection(saturation: 0.6, isSepia: true)
        session.updateSurface(captured)
        session.setOutputIntensity(0.64)
        let scene = session.captureScene(named: "Worship")

        var changed = captured
        changed.corners[0] = NormalizedPoint(0.04, 0.04)
        changed.maskKind = .rectangle
        changed.maskPoints = ProjectionSurface.rectanglePoints
        changed.colorCorrection = SurfaceColorCorrection(contrast: 1.4)
        session.updateSurface(changed)
        session.setOutputIntensity(0.2)

        session.recallScene(scene, sources: [], transitionDuration: 0)

        XCTAssertEqual(session.surfaces[0].corners, captured.corners)
        XCTAssertEqual(session.surfaces[0].maskKind, captured.maskKind)
        XCTAssertEqual(session.surfaces[0].maskPoints, captured.maskPoints)
        XCTAssertEqual(session.surfaces[0].sourcePath, captured.sourcePath)
        XCTAssertEqual(session.surfaces[0].colorCorrection, captured.colorCorrection)
        XCTAssertEqual(session.outputIntensity, 0.64, accuracy: 0.001)
    }

    func testUpdatingSceneCapturesProgramStateAndPreservesCueMetadata() throws {
        let session = RenderSession()
        let scene = session.captureScene(named: "Worship")
        session.setSceneOperatorNotes("Keep the cross source live", for: scene.id)
        session.setSceneAutoAdvance(75, for: scene.id)

        var changed = try XCTUnwrap(session.surfaces.first)
        changed.sourcePath = "/tmp/cross-still.png"
        changed.brightness = 0.42
        changed.opacity = 0.83
        changed.contentTransform = SurfaceContentTransform(
            zoomX: 1.4,
            zoomY: 0.8,
            offsetX: 0.08,
            offsetY: -0.04,
            rotationDegrees: 7
        )
        changed.alphaMaskPath = "/tmp/cross-alpha.png"
        changed.alphaMaskChannel = .luminance
        session.updateSurface(changed)

        let updated = try XCTUnwrap(session.updateSceneFromCurrentState(scene.id))
        XCTAssertEqual(updated.id, scene.id)
        XCTAssertEqual(updated.name, "Worship")
        XCTAssertEqual(updated.operatorNotes, "Keep the cross source live")
        XCTAssertEqual(updated.autoAdvanceAfter, 75)
        XCTAssertEqual(updated.surfaces.first?.sourcePath, "/tmp/cross-still.png")
        XCTAssertEqual(updated.surfaces.first?.brightness, 0.42)
        XCTAssertEqual(updated.surfaces.first?.opacity, 0.83)
        XCTAssertEqual(updated.surfaces.first?.contentTransform, changed.contentTransform)
        XCTAssertEqual(updated.surfaces.first?.alphaMaskPath, "/tmp/cross-alpha.png")
        XCTAssertEqual(updated.surfaces.first?.alphaMaskChannel, .luminance)

        changed.brightness = 1
        changed.contentTransform = nil
        changed.alphaMaskPath = nil
        changed.alphaMaskChannel = .transparency
        session.updateSurface(changed)
        session.recallScene(updated, sources: [], transitionDuration: 0)

        XCTAssertEqual(session.surfaces.first?.sourcePath, "/tmp/cross-still.png")
        XCTAssertEqual(session.surfaces.first?.brightness, 0.42)
        XCTAssertEqual(session.surfaces.first?.opacity, 0.83)
        XCTAssertEqual(session.surfaces.first?.contentTransform, updated.surfaces.first?.contentTransform)
        XCTAssertEqual(session.surfaces.first?.alphaMaskPath, "/tmp/cross-alpha.png")
        XCTAssertEqual(session.surfaces.first?.alphaMaskChannel, .luminance)
    }

    func testVisualGeneratorReferencesRoundTripAcrossShowFiles() throws {
        for generator in VisualGenerator.presets {
            let reference = generator.reference
            let restoredGenerator = try XCTUnwrap(VisualGenerator(reference: reference))
            XCTAssertEqual(restoredGenerator.title, generator.title)
            XCTAssertEqual(restoredGenerator.kind, generator.kind)
            XCTAssertEqual(restoredGenerator.reference, reference)

            let layer = SavedLayerState(sourcePath: reference)
            let document = ShowDocument(surfaces: [.main], layers: [layer], scenes: [])
            let restoredDocument = try JSONDecoder().decode(ShowDocument.self, from: JSONEncoder().encode(document))
            XCTAssertEqual(restoredDocument.mediaPaths, [reference])
        }
    }

    private func crossSurface() -> ProjectionSurface {
        ProjectionSurface(
            name: "Church Cross",
            maskKind: .polygon,
            maskPoints: customCrossMaskFixture
        )
    }

    private var customCrossMaskFixture: [NormalizedPoint] {
        [
            NormalizedPoint(0.38, 0.04), NormalizedPoint(0.62, 0.04),
            NormalizedPoint(0.62, 0.38), NormalizedPoint(0.96, 0.38),
            NormalizedPoint(0.96, 0.62), NormalizedPoint(0.62, 0.62),
            NormalizedPoint(0.62, 0.96), NormalizedPoint(0.38, 0.96),
            NormalizedPoint(0.38, 0.62), NormalizedPoint(0.04, 0.62),
            NormalizedPoint(0.04, 0.38), NormalizedPoint(0.38, 0.38)
        ]
    }
}
