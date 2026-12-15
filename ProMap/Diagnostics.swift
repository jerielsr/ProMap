import Combine
import Darwin
import Foundation
import Metal
import OSLog
import QuartzCore

final class AppEventLog {
    static let shared = AppEventLog()

    private let lock = NSLock()
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.promap.app", category: "events")
    private let maximumEntries = 300
    private let maximumFileBytes = 1_048_576
    private var entries: [String] = []
    private let fileURL: URL?

    private init() {
        let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ProMap", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            let url = supportDirectory.appendingPathComponent("ProMap.log")
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               (attributes[.size] as? NSNumber)?.intValue ?? 0 > maximumFileBytes {
                try Data().write(to: url, options: .atomic)
            }
            if !FileManager.default.fileExists(atPath: url.path) {
                try Data().write(to: url, options: .atomic)
            }
            fileURL = url
            if let data = try? Data(contentsOf: url),
               let contents = String(data: data, encoding: .utf8) {
                entries = Array(contents.split(separator: "\n").map(String.init).suffix(maximumEntries))
            }
        } catch {
            fileURL = nil
            logger.error("Could not create diagnostic log file: \(error.localizedDescription, privacy: .public)")
        }
    }

    var logFilePath: String? { fileURL?.path }

    func record(_ category: String, _ message: String) {
        let safeMessage = message.replacingOccurrences(of: "\n", with: " ")
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let entry = "\(timestamp) [\(category)] \(safeMessage)"

        lock.lock()
        entries.append(entry)
        if entries.count > maximumEntries { entries.removeFirst(entries.count - maximumEntries) }
        appendToFile(entry)
        lock.unlock()

        logger.info("[\(category, privacy: .public)] \(safeMessage, privacy: .public)")
    }

    func recentEntries(limit: Int = 120) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(entries.suffix(max(0, limit)))
    }

    func latestEntry(containing text: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return entries.last(where: { $0.localizedCaseInsensitiveContains(text) })
    }

    private func appendToFile(_ entry: String) {
        guard let fileURL else { return }
        let line = Data((entry + "\n").utf8)
        let currentSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
        if currentSize + line.count > maximumFileBytes {
            let retained = entries.suffix(150).joined(separator: "\n") + "\n"
            try? Data(retained.utf8).write(to: fileURL, options: .atomic)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.close()
    }
}

final class RenderDiagnostics: ObservableObject {
    static let shared = RenderDiagnostics()

    @Published private(set) var activeGPU = "Not initialized"
    @Published private(set) var measuredFPS = 0.0
    @Published private(set) var averageSubmissionMilliseconds = 0.0
    @Published private(set) var averageGPUTimingMilliseconds: Double?
    @Published private(set) var lateSubmissions = 0
    @Published private(set) var droppedFrames = 0
    @Published private(set) var processCPUPercent: Double?
    @Published private(set) var residentMemoryBytes: UInt64?
    @Published private(set) var physicalFootprintBytes: UInt64?
    @Published private(set) var reportUpdatedAt: Date?

    private let lock = NSLock()
    private let systemSamplingQueue = DispatchQueue(label: "org.promap.diagnostics.sampler", qos: .utility)
    private struct OutputMetrics {
        var lastReport = CACurrentMediaTime()
        var frameCount = 0
        var totalSubmissionTime = 0.0
        var lateCount = 0
        var measuredFPS = 0.0
        var averageSubmissionMilliseconds = 0.0
        var lateSubmissions = 0
    }
    private var outputs: [UUID: OutputMetrics] = [:]
    private var gpuTimeSamples: [Double] = []
    private var lastGPUTimeSampleTime: CFTimeInterval?
    private var previousCPUTime: Double?
    private var previousCPUSampleTime: Double?
    private var droppedFrameCount = 0
    private var systemSampleTimer: DispatchSourceTimer?
    private var lastMemoryLogTime: CFTimeInterval?
    private var lastLoggedPhysicalFootprint: UInt64?

    func startSystemSampling() {
        lock.lock()
        guard systemSampleTimer == nil else {
            lock.unlock()
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: systemSamplingQueue)
        timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.sampleSystemAndOutputMetrics() }
        systemSampleTimer = timer
        lock.unlock()
        timer.resume()
    }

    func setGPU(_ name: String) {
        DispatchQueue.main.async { self.activeGPU = name }
    }

    func record(outputID: UUID, submissionMilliseconds: Double, targetFPS: Int) {
        lock.lock()
        let now = CACurrentMediaTime()
        var metrics = outputs[outputID] ?? OutputMetrics()
        metrics.frameCount += 1
        metrics.totalSubmissionTime += submissionMilliseconds
        if submissionMilliseconds > 1000 / Double(max(targetFPS, 1)) { metrics.lateCount += 1 }

        let elapsed = now - metrics.lastReport
        if elapsed >= 1 {
            metrics.measuredFPS = Double(metrics.frameCount) / elapsed
            metrics.averageSubmissionMilliseconds = metrics.frameCount > 0
                ? metrics.totalSubmissionTime / Double(metrics.frameCount) : 0
            metrics.lateSubmissions = metrics.lateCount
            metrics.frameCount = 0
            metrics.totalSubmissionTime = 0
            metrics.lateCount = 0
            metrics.lastReport = now
        }
        outputs[outputID] = metrics
        lock.unlock()
    }

    func recordGPUTime(milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds > 0 else { return }
        lock.lock()
        gpuTimeSamples.append(milliseconds)
        lastGPUTimeSampleTime = CACurrentMediaTime()
        if gpuTimeSamples.count > 120 { gpuTimeSamples.removeFirst(gpuTimeSamples.count - 120) }
        lock.unlock()
    }

    func recordDroppedFrame() {
        lock.lock()
        droppedFrameCount += 1
        lock.unlock()
    }

    private func sampleSystemAndOutputMetrics() {
        let now = CACurrentMediaTime()
        let processTime = Self.processCPUTime()
        let memory = Self.processMemory()

        lock.lock()
        let cpuDelta: Double?
        if let processTime, let previousCPUTime, let previousCPUSampleTime, now > previousCPUSampleTime {
            cpuDelta = max(0, (processTime - previousCPUTime) / (now - previousCPUSampleTime) * 100)
        } else {
            cpuDelta = nil
        }
        previousCPUTime = processTime
        previousCPUSampleTime = processTime == nil ? nil : now

        let activeOutputs = outputs.values.filter { now - $0.lastReport < 2.5 }
        let fps = activeOutputs.isEmpty
            ? 0 : activeOutputs.map(\.measuredFPS).reduce(0, +) / Double(activeOutputs.count)
        let submission = activeOutputs.isEmpty
            ? 0 : activeOutputs.map(\.averageSubmissionMilliseconds).reduce(0, +) / Double(activeOutputs.count)
        let late = activeOutputs.map(\.lateSubmissions).reduce(0, +)
        let gpuTiming: Double?
        if let lastGPUTimeSampleTime, now - lastGPUTimeSampleTime < 2.5, !gpuTimeSamples.isEmpty {
            gpuTiming = gpuTimeSamples.reduce(0, +) / Double(gpuTimeSamples.count)
        } else {
            gpuTiming = nil
        }
        let dropped = droppedFrameCount
        let physicalFootprint = memory?.physicalFootprintBytes
        let shouldLogMemory: Bool
        if let physicalFootprint {
            let previousFootprint = lastLoggedPhysicalFootprint ?? 0
            let footprintDelta = physicalFootprint > previousFootprint
                ? physicalFootprint - previousFootprint : previousFootprint - physicalFootprint
            let loggingInterval = physicalFootprint >= 1_073_741_824 ? 15.0 : 60.0
            shouldLogMemory = physicalFootprint >= 536_870_912
                && ((lastMemoryLogTime.map { now - $0 >= loggingInterval } ?? true)
                    || footprintDelta >= 268_435_456)
            if shouldLogMemory {
                lastMemoryLogTime = now
                lastLoggedPhysicalFootprint = physicalFootprint
            }
        } else {
            shouldLogMemory = false
        }
        lock.unlock()

        if shouldLogMemory, let memory {
            AppEventLog.shared.record("Memory", "Process physical footprint \(memory.physicalFootprintBytes / 1_048_576) MB; resident \(memory.residentBytes / 1_048_576) MB")
        }

        DispatchQueue.main.async {
            self.measuredFPS = fps
            self.averageSubmissionMilliseconds = submission
            self.averageGPUTimingMilliseconds = gpuTiming
            self.lateSubmissions = late
            self.droppedFrames = dropped
            self.processCPUPercent = cpuDelta
            self.residentMemoryBytes = memory?.residentBytes
            self.physicalFootprintBytes = memory?.physicalFootprintBytes
            self.reportUpdatedAt = Date()
        }
    }

    private static func processCPUTime() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return user + system
    }

    private struct ProcessMemory {
        var residentBytes: UInt64
        var physicalFootprintBytes: UInt64
    }

    private static func processMemory() -> ProcessMemory? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { infoPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), infoPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return ProcessMemory(residentBytes: UInt64(info.resident_size),
                             physicalFootprintBytes: UInt64(info.phys_footprint))
    }
}
