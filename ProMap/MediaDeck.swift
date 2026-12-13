import AVFoundation
import Combine
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

@MainActor
final class MediaDeck: ObservableObject {
    private final class Entry {
        var asset: MediaAsset
        let player: AVPlayer?
        let videoOutput: AVPlayerItemVideoOutput?
        let stillFrame: CVPixelBuffer?
        var lastFrame: CVPixelBuffer?
        var endObserver: NSObjectProtocol?

        init(asset: MediaAsset, player: AVPlayer?, videoOutput: AVPlayerItemVideoOutput?, stillFrame: CVPixelBuffer?) {
            self.asset = asset
            self.player = player
            self.videoOutput = videoOutput
            self.stillFrame = stillFrame
            self.lastFrame = stillFrame
        }

        deinit {
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        }
    }

    @Published private(set) var decoderStatus: [UUID: String] = [:]
    private var entries: [UUID: Entry] = [:]
    private var activeIDs = Set<UUID>()
    private var liveIDs = Set<UUID>()
    private var previewIDs = Set<UUID>()
    private var isFrozen = false

    var estimatedFrameBufferBytes: UInt64 {
        entries.values.reduce(0) { total, entry in
            guard let frame = entry.stillFrame ?? entry.lastFrame else { return total }
            return total + UInt64(CVPixelBufferGetBytesPerRow(frame)) * UInt64(CVPixelBufferGetHeight(frame))
        }
    }

    func synchronize(assets: [MediaAsset]) {
        let validIDs = Set(assets.filter { $0.kind != .ndi }.map(\.id))
        for id in entries.keys where !validIDs.contains(id) { entries.removeValue(forKey: id) }

        for asset in assets where asset.kind != .ndi {
            if let entry = entries[asset.id] {
                let loopSettingChanged = entry.asset.loops != asset.loops
                entry.asset = asset
                entry.player?.isMuted = !asset.audioEnabled || (previewIDs.contains(asset.id) && !liveIDs.contains(asset.id))
                if loopSettingChanged {
                    if let observer = entry.endObserver { NotificationCenter.default.removeObserver(observer) }
                    entry.endObserver = nil
                    if asset.loops, let player = entry.player, let item = player.currentItem {
                        entry.endObserver = NotificationCenter.default.addObserver(
                            forName: .AVPlayerItemDidPlayToEndTime,
                            object: item,
                            queue: .main
                        ) { [weak player] _ in
                            player?.seek(to: .zero) { _ in player?.play() }
                        }
                    }
                }
                continue
            }
            let url = URL(fileURLWithPath: asset.path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                decoderStatus[asset.id] = "Missing file"
                continue
            }
            if asset.kind == .image {
                guard let frame = Self.makeStillFrame(url: url) else {
                    decoderStatus[asset.id] = "Unsupported image"
                    continue
                }
                entries[asset.id] = Entry(asset: asset, player: nil, videoOutput: nil, stillFrame: frame)
                decoderStatus[asset.id] = "Ready"
            } else {
                let player = AVPlayer(url: url)
                player.actionAtItemEnd = .pause
                player.isMuted = !asset.audioEnabled
                let attributes: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                ]
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
                player.currentItem?.add(output)
                let entry = Entry(asset: asset, player: player, videoOutput: output, stillFrame: nil)
                if asset.loops {
                    entry.endObserver = NotificationCenter.default.addObserver(
                        forName: .AVPlayerItemDidPlayToEndTime,
                        object: player.currentItem,
                        queue: .main
                    ) { [weak player] _ in
                        player?.seek(to: .zero) { _ in player?.play() }
                    }
                }
                entries[asset.id] = entry
                decoderStatus[asset.id] = "Ready"
            }
        }
    }

    func updateAudio(assetID: UUID, enabled: Bool) {
        entries[assetID]?.player?.isMuted = !enabled || (previewIDs.contains(assetID) && !liveIDs.contains(assetID))
    }

    func setActive(_ ids: Set<UUID>, previewIDs: Set<UUID> = []) {
        let active = ids.union(previewIDs)
        for id in activeIDs.subtracting(active) { pause(assetID: id) }
        if !isFrozen {
            for id in active.subtracting(activeIDs) { play(assetID: id) }
        } else {
            for id in previewIDs.subtracting(ids) where !activeIDs.contains(id) { play(assetID: id) }
        }
        activeIDs = active
        liveIDs = ids
        self.previewIDs = previewIDs
        for id in active {
            guard let entry = entries[id], let player = entry.player else { continue }
            player.isMuted = !entry.asset.audioEnabled || (previewIDs.contains(id) && !ids.contains(id))
        }
    }

    func setFrozen(_ frozen: Bool) {
        guard frozen != isFrozen else { return }
        isFrozen = frozen
        if frozen {
            for id in liveIDs { pause(assetID: id) }
            for id in previewIDs.subtracting(liveIDs) { play(assetID: id) }
        }
        else { for id in activeIDs { play(assetID: id) } }
    }

    func play(assetID: UUID) {
        guard let entry = entries[assetID] else { return }
        if let player = entry.player {
            player.isMuted = !entry.asset.audioEnabled || (previewIDs.contains(assetID) && !liveIDs.contains(assetID))
            player.play()
            decoderStatus[assetID] = "Playing"
        }
    }

    func pause(assetID: UUID) {
        entries[assetID]?.player?.pause()
        if entries[assetID] != nil { decoderStatus[assetID] = "Paused" }
    }

    func pauseAll() {
        for (id, entry) in entries {
            entry.player?.pause()
            decoderStatus[id] = entry.stillFrame == nil ? "Paused" : "Ready"
        }
    }

    func frame(for assetID: UUID) -> CVPixelBuffer? {
        guard let entry = entries[assetID] else { return nil }
        guard let output = entry.videoOutput, let player = entry.player, let item = player.currentItem else {
            return entry.stillFrame
        }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard itemTime.isValid, output.hasNewPixelBuffer(forItemTime: itemTime),
              let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else {
            return entry.lastFrame
        }
        guard item.status == .readyToPlay else { return entry.lastFrame }
        entry.lastFrame = pixelBuffer
        return pixelBuffer
    }

    func seek(assetID: UUID, seconds: Double) {
        guard let player = entries[assetID]?.player else { return }
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
    }

    private static func makeStillFrame(url: URL) -> CVPixelBuffer? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        let result = CVPixelBufferCreate(kCFAllocatorDefault, image.width, image.height,
                                         kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixelBuffer)
        guard result == kCVReturnSuccess, let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let address = CVPixelBufferGetBaseAddress(pixelBuffer),
              let context = CGContext(data: address, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little
                                        .union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)).rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixelBuffer
    }
}
