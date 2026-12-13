import Combine
import Darwin
import Foundation
import Metal
import QuartzCore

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
    @Published private(set) var reportUpdatedAt: Date?

    private let lock = NSLock()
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
    private var previousCPUTime: Double?
    private var previousCPUSampleTime: Double?
    private var droppedFrameCount = 0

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
        let didReport = elapsed >= 1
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
        guard didReport else { lock.unlock(); return }
        let active = outputs.values.filter { now - $0.lastReport < 2.5 }
        let fps = active.isEmpty ? 0 : active.map(\.measuredFPS).reduce(0, +) / Double(active.count)
        let average = active.isEmpty ? 0 : active.map(\.averageSubmissionMilliseconds).reduce(0, +) / Double(active.count)
        let late = active.map(\.lateSubmissions).reduce(0, +)
        let gpuTiming = gpuTimeSamples.isEmpty ? nil : gpuTimeSamples.reduce(0, +) / Double(gpuTimeSamples.count)
        gpuTimeSamples.removeAll(keepingCapacity: true)
        let process = Self.processCPUTime()
        let cpuDelta: Double?
        if let process, let previousCPUTime, let previousCPUSampleTime, now > previousCPUSampleTime {
            cpuDelta = max(0, (process - previousCPUTime) / (now - previousCPUSampleTime) * 100)
        } else {
            cpuDelta = nil
        }
        previousCPUTime = process
        previousCPUSampleTime = now
        let residentMemory = Self.residentMemory()
        lock.unlock()
        DispatchQueue.main.async {
            self.measuredFPS = fps
            self.averageSubmissionMilliseconds = average
            self.averageGPUTimingMilliseconds = gpuTiming
            self.lateSubmissions = late
            if let cpuDelta { self.processCPUPercent = cpuDelta }
            if let residentMemory { self.residentMemoryBytes = residentMemory }
            self.reportUpdatedAt = Date()
        }
    }

    func recordGPUTime(milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds > 0 else { return }
        lock.lock()
        gpuTimeSamples.append(milliseconds)
        if gpuTimeSamples.count > 120 { gpuTimeSamples.removeFirst(gpuTimeSamples.count - 120) }
        lock.unlock()
    }

    func recordDroppedFrame() {
        lock.lock()
        droppedFrameCount += 1
        let total = droppedFrameCount
        lock.unlock()
        DispatchQueue.main.async { self.droppedFrames = total }
    }

    private static func processCPUTime() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return user + system
    }

    private static func residentMemory() -> UInt64? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { infoPointer in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), infoPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return UInt64(info.resident_size)
    }
}
