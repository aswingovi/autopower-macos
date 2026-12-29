import Darwin
import Foundation

public protocol CPUUsageMonitoring: AnyObject {
    var latestUsagePercent: Double? { get }
    var isMonitoring: Bool { get }
    var onSample: ((Double) -> Void)? { get set }
    func start(interval: TimeInterval)
    func stop()
}

/// Lightweight host CPU usage sampler using Mach `host_statistics(HOST_CPU_LOAD_INFO)`.
/// Runs only when explicitly started (on battery, enabled, awake) and uses timer leeway for energy efficiency.
public final class HostCPUUsageMonitor: CPUUsageMonitoring {
    public static let defaultSampleInterval: TimeInterval = 5.0

    public var onSample: ((Double) -> Void)?
    public private(set) var latestUsagePercent: Double?
    public private(set) var isMonitoring: Bool = false

    private var timer: DispatchSourceTimer?
    private var previousTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
    private let queue = DispatchQueue(label: "com.autopower.cpu-monitor", qos: .utility)
    private let logger: DiagnosticsLogger

    public init(logger: DiagnosticsLogger = .shared) {
        self.logger = logger
    }

    deinit {
        stop()
    }

    public func start(interval: TimeInterval = HostCPUUsageMonitor.defaultSampleInterval) {
        stop()
        let clampedInterval = min(max(interval, 5.0), 10.0)
        previousTicks = readHostCPUTicks()
        isMonitoring = true

        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(
            deadline: .now() + clampedInterval,
            repeating: clampedInterval,
            leeway: .seconds(1)
        )
        source.setEventHandler { [weak self] in
            self?.sampleOnce()
        }
        timer = source
        source.resume()
        logger.info("Started lightweight host CPU monitor (interval=\(Int(clampedInterval))s).")
    }

    public func stop() {
        if let timer {
            timer.setEventHandler {}
            timer.cancel()
            self.timer = nil
        }
        previousTicks = nil
        if isMonitoring {
            isMonitoring = false
            logger.info("Stopped host CPU monitor.")
        }
    }

    private func sampleOnce() {
        guard let current = readHostCPUTicks() else { return }
        defer { previousTicks = current }

        guard let prev = previousTicks else { return }
        let userDelta = current.user &- prev.user
        let systemDelta = current.system &- prev.system
        let idleDelta = current.idle &- prev.idle
        let niceDelta = current.nice &- prev.nice

        let active = userDelta &+ systemDelta &+ niceDelta
        let total = active &+ idleDelta
        guard total > 0 else { return }

        let usage = min(100.0, max(0.0, (Double(active) / Double(total)) * 100.0))
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isMonitoring else { return }
            self.latestUsagePercent = usage
            self.onSample?(usage)
        }
    }

    private func readHostCPUTicks() -> (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)? {
        Self.captureHostCPUTicks()
    }

    public static func captureHostCPUTicks() -> (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)? {
        var cpuLoad = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &cpuLoad) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return nil
        }
        return (
            user: UInt64(cpuLoad.cpu_ticks.0),
            system: UInt64(cpuLoad.cpu_ticks.1),
            idle: UInt64(cpuLoad.cpu_ticks.2),
            nice: UInt64(cpuLoad.cpu_ticks.3)
        )
    }

    public static func computeUsagePercent(
        from earlier: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64),
        to later: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)
    ) -> Double? {
        let userDelta = later.user &- earlier.user
        let systemDelta = later.system &- earlier.system
        let idleDelta = later.idle &- earlier.idle
        let niceDelta = later.nice &- earlier.nice

        let active = userDelta &+ systemDelta &+ niceDelta
        let total = active &+ idleDelta
        guard total > 0 else { return nil }
        return min(100.0, max(0.0, (Double(active) / Double(total)) * 100.0))
    }
}
