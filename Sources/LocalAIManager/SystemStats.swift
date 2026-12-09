import CoreGraphics
import Foundation
import IOKit

/// Cheap, read-only readings of how busy the Mac is. None of these needs administrator rights, and
/// none touches Ollama's models: each is a single system call, so sampling every few seconds
/// while a check runs costs next to nothing.
enum SystemStats {
    static var physicalMemory: Int64 { Int64(ProcessInfo.processInfo.physicalMemory) }

    /// Swap in use, in bytes (`vm.swapusage`). Swap growing during a check means memory ran short.
    static func swapUsed() -> Int64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return Int64(usage.xsu_used)
    }

    /// Seconds since the last key press, click or mouse move (`HIDIdleTime`). Nil if it can't be read.
    static func secondsIdle() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber else { return nil }
        return value.doubleValue / 1_000_000_000
    }

    static func screenLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return d["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// You're away: the screen is locked, or nothing was touched for `idleMinutes`.
    static func userAway(idleMinutes: Double = 10) -> Bool {
        screenLocked() || (secondsIdle() ?? 0) >= idleMinutes * 60
    }

    /// How busy the GPU is right now, 0 to 100 ("Device Utilization %" in the IORegistry).
    /// Nil if this Mac doesn't report it. The Neural Engine has no such public reading, so it isn't shown.
    static func gpuUtilization() -> Double? {
        guard let match = IOServiceMatching("IOAccelerator") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = props?.takeRetainedValue() as? [String: Any],
               let perf = dict["PerformanceStatistics"] as? [String: Any],
               let value = (perf["Device Utilization %"] as? NSNumber)?.doubleValue {
                best = max(best ?? 0, value)
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return best
    }
}

extension MemoryPressure.Level {
    var word: String {
        switch self {
        case .normal: return "normal"
        case .warning: return "high"
        case .critical: return "critical"
        }
    }

    var rank: Int {
        switch self {
        case .normal: return 0
        case .warning: return 1
        case .critical: return 2
        }
    }

    init(word: String) {
        switch word {
        case "high": self = .warning
        case "critical": self = .critical
        default: self = .normal
        }
    }
}

/// What the Mac was doing while an app's check ran: numbers only, kept with the test in the log.
struct CheckMetrics: Codable, Equatable {
    var samples: Int
    /// "normal", "high" or "critical": the worst memory pressure seen.
    var peakPressure: String
    /// The most memory Ollama's loaded models used, in bytes.
    var peakModelBytes: Int64?
    /// How much swap grew during the check, in bytes (0 if it didn't).
    var swapGrowthBytes: Int64?
    var gpuAverage: Double?
    var gpuPeak: Double?
    var ramBytes: Int64?
}

/// Samples the Mac every few seconds while a check runs. It only reads (`/api/ps` never loads a model
/// or changes how long one stays in memory).
@MainActor
final class MetricsSampler {
    static let interval: Duration = .seconds(3)

    private var task: Task<Void, Never>?
    private var samples = 0
    private var worst = MemoryPressure.Level.normal
    private var peakModel: Int64 = 0
    private var swapStart: Int64?
    private var swapPeak: Int64 = 0
    private var gpu: [Double] = []

    func start() {
        swapStart = SystemStats.swapUsed()
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sample()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    private func sample() async {
        samples += 1
        let level = MemoryPressure.level()
        if level.rank > worst.rank { worst = level }
        if let swap = SystemStats.swapUsed() { swapPeak = max(swapPeak, swap) }
        if let g = SystemStats.gpuUtilization() { gpu.append(g) }
        if let loaded = try? await Ollama.ps() {
            peakModel = max(peakModel, loaded.reduce(0) { $0 + $1.sizeInMemory })
        }
    }

    func stop() async -> CheckMetrics? {
        task?.cancel()
        task = nil
        await sample()
        guard samples > 0 else { return nil }
        return CheckMetrics(
            samples: samples, peakPressure: worst.word,
            peakModelBytes: peakModel > 0 ? peakModel : nil,
            swapGrowthBytes: swapStart.map { max(0, swapPeak - $0) },
            gpuAverage: gpu.isEmpty ? nil : gpu.reduce(0, +) / Double(gpu.count),
            gpuPeak: gpu.max(),
            ramBytes: SystemStats.physicalMemory)
    }
}
