import Foundation
import AppKit
import Combine
import Darwin
import IOKit
import IOKit.ps
import Metal
import QuartzCore

// MARK: - System Monitor Preferences

struct SystemMonitorPreferences: Codable, Equatable {
    // Notch Tab visible metrics
    var showCPU: Bool = true
    var showGPU: Bool = true
    var showRAM: Bool = true
    var showFPS: Bool = true
    var showNetwork: Bool = true
    var showDisk: Bool = true
    var showBatteryThermal: Bool = true

    // Top-Right Mini HUD Popup Window options
    var hudEnabled: Bool = false
    var hudShowFPS: Bool = true
    var hudShowCPU: Bool = true
    var hudShowGPU: Bool = true
    var hudShowRAM: Bool = true
    var hudShowNetwork: Bool = false
    var hudShowThermal: Bool = false
    var hudCompactSingleLine: Bool = false
    var hudClickThrough: Bool = false
    var hudAlwaysOnTopFullScreen: Bool = true
    var hudOpacity: Double = 0.80
    var hudCustomX: Double? = nil
    var hudCustomY: Double? = nil

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showCPU = try c.decodeIfPresent(Bool.self, forKey: .showCPU) ?? true
        showGPU = try c.decodeIfPresent(Bool.self, forKey: .showGPU) ?? true
        showRAM = try c.decodeIfPresent(Bool.self, forKey: .showRAM) ?? true
        showFPS = try c.decodeIfPresent(Bool.self, forKey: .showFPS) ?? true
        showNetwork = try c.decodeIfPresent(Bool.self, forKey: .showNetwork) ?? true
        showDisk = try c.decodeIfPresent(Bool.self, forKey: .showDisk) ?? true
        showBatteryThermal = try c.decodeIfPresent(Bool.self, forKey: .showBatteryThermal) ?? true

        hudEnabled = try c.decodeIfPresent(Bool.self, forKey: .hudEnabled) ?? false
        hudShowFPS = try c.decodeIfPresent(Bool.self, forKey: .hudShowFPS) ?? true
        hudShowCPU = try c.decodeIfPresent(Bool.self, forKey: .hudShowCPU) ?? true
        hudShowGPU = try c.decodeIfPresent(Bool.self, forKey: .hudShowGPU) ?? true
        hudShowRAM = try c.decodeIfPresent(Bool.self, forKey: .hudShowRAM) ?? true
        hudShowNetwork = try c.decodeIfPresent(Bool.self, forKey: .hudShowNetwork) ?? false
        hudShowThermal = try c.decodeIfPresent(Bool.self, forKey: .hudShowThermal) ?? false
        hudCompactSingleLine = try c.decodeIfPresent(Bool.self, forKey: .hudCompactSingleLine) ?? false
        hudClickThrough = try c.decodeIfPresent(Bool.self, forKey: .hudClickThrough) ?? false
        hudAlwaysOnTopFullScreen = try c.decodeIfPresent(Bool.self, forKey: .hudAlwaysOnTopFullScreen) ?? true
        hudOpacity = try c.decodeIfPresent(Double.self, forKey: .hudOpacity) ?? 0.80
        hudCustomX = try c.decodeIfPresent(Double.self, forKey: .hudCustomX)
        hudCustomY = try c.decodeIfPresent(Double.self, forKey: .hudCustomY)
    }
}

// MARK: - System Monitor Service (CPU, GPU, RAM, FPS, Disk, Battery & Thermal)

final class SystemMonitorService: ObservableObject {
    @Published var prefs = SystemMonitorPreferences()

    // Live Metrics
    @Published var cpuUsagePercent: Double = 0
    @Published var cpuHistory: [Double] = Array(repeating: 0, count: 24)
    @Published var gpuUsagePercent: Double = 0
    @Published var gpuHistory: [Double] = Array(repeating: 0, count: 24)
    @Published var gpuName: String = "Apple GPU"

    @Published var ramUsagePercent: Double = 0
    @Published var ramUsedGB: Double = 0
    @Published var ramTotalGB: Double = 0

    @Published var currentFPS: Int = 60
    @Published var maxRefreshRate: Int = 60

    @Published var diskUsagePercent: Double = 0
    @Published var diskUsedGB: Double = 0
    @Published var diskTotalGB: Double = 0

    @Published var batteryPercent: Int? = nil
    @Published var isCharging: Bool = false
    @Published var thermalLabel: String = "Nominal"
    @Published var thermalLevel: Int = 0 // 0=Nominal, 1=Fair, 2=Serious, 3=Critical
    @Published var uptimeFormatted: String = "0h 0m"

    private var sampleTimer: Timer?
    private var prevCPUTicks: [UInt32] = []
    private var isNotchTabVisible: Bool = false
    private var slowTickCounter: Int = 0

    // FPS measurement via CVDisplayLink (runs ONLY when FPS is actively displayed)
    private var displayLink: CVDisplayLink?
    private let fpsLock = NSLock()
    private var frameCounter: Int = 0
    private var lastFPSTimestamp: CFTimeInterval = CACurrentMediaTime()

    private let prefsURL: URL = {
        let dir = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.config/overlay"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return URL(fileURLWithPath: "\(dir)/sysmonitor.json")
    }()

    init() {
        self.prefs = Self.loadPreferencesStatic(from: prefsURL)
        if let device = MTLCreateSystemDefaultDevice() {
            self.gpuName = device.name
        }
        self.ramTotalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        updateDisplayRefreshCeiling()
        syncActiveState()
    }

    deinit {
        sampleTimer?.invalidate()
        stopDisplayLink()
    }

    func setNotchTabVisible(_ visible: Bool) {
        guard isNotchTabVisible != visible else { return }
        isNotchTabVisible = visible
        syncActiveState()
    }

    func updatePreferences(_ mutate: (inout SystemMonitorPreferences) -> Void) {
        mutate(&prefs)
        savePreferences()
        syncActiveState()
    }

    /// Starts or stops timers and CVDisplayLink so zero CPU/GPU wakeups occur when neither the Monitor tab nor HUD is visible.
    private func syncActiveState() {
        let shouldMonitor = isNotchTabVisible || prefs.hudEnabled
        let needsFPS = (isNotchTabVisible && prefs.showFPS) || (prefs.hudEnabled && prefs.hudShowFPS)

        if needsFPS {
            startDisplayLink()
        } else {
            stopDisplayLink()
        }

        if shouldMonitor {
            if sampleTimer == nil {
                slowTickCounter = 0
                sampleAll(includeSlowMetrics: true)
                sampleTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.slowTickCounter = (self.slowTickCounter + 1) % 8
                    self.sampleAll(includeSlowMetrics: self.slowTickCounter == 0)
                }
            }
        } else {
            sampleTimer?.invalidate()
            sampleTimer = nil
        }
    }

    // MARK: - Periodic Sampling

    func sampleAll(includeSlowMetrics: Bool = false) {
        let fpsSnap = readMeasuredFPS()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let cpu = self.sampleCPUUsage()
            let gpu = Self.sampleGPUUsage()
            let ram = Self.sampleRAMUsage(totalBytes: ProcessInfo.processInfo.physicalMemory)
            let disk = includeSlowMetrics ? Self.sampleDiskUsage() : nil
            let batt = includeSlowMetrics ? Self.sampleBattery() : nil
            let (thermLabel, thermLvl) = Self.sampleThermalState()
            let uptime = Self.formatUptime(ProcessInfo.processInfo.systemUptime)

            DispatchQueue.main.async {
                if abs(self.cpuUsagePercent - cpu) >= 0.3 {
                    self.cpuUsagePercent = cpu
                }
                self.cpuHistory.append(cpu)
                if self.cpuHistory.count > 24 { self.cpuHistory.removeFirst() }

                if abs(self.gpuUsagePercent - gpu) >= 0.3 {
                    self.gpuUsagePercent = gpu
                }
                self.gpuHistory.append(gpu)
                if self.gpuHistory.count > 24 { self.gpuHistory.removeFirst() }

                if abs(self.ramUsedGB - ram.usedGB) >= 0.05 { self.ramUsedGB = ram.usedGB }
                if abs(self.ramUsagePercent - ram.percent) >= 0.3 { self.ramUsagePercent = ram.percent }

                if self.currentFPS != fpsSnap { self.currentFPS = fpsSnap }

                if let disk {
                    if abs(self.diskUsedGB - disk.usedGB) >= 0.2 { self.diskUsedGB = disk.usedGB }
                    if abs(self.diskTotalGB - disk.totalGB) >= 0.2 { self.diskTotalGB = disk.totalGB }
                    if abs(self.diskUsagePercent - disk.percent) >= 0.2 { self.diskUsagePercent = disk.percent }
                }

                if let batt {
                    if self.batteryPercent != batt.percent { self.batteryPercent = batt.percent }
                    if self.isCharging != batt.charging { self.isCharging = batt.charging }
                }
                if self.thermalLabel != thermLabel { self.thermalLabel = thermLabel }
                if self.thermalLevel != thermLvl { self.thermalLevel = thermLvl }
                if self.uptimeFormatted != uptime { self.uptimeFormatted = uptime }
            }
        }
    }

    // MARK: - DisplayLink FPS Counter

    private func updateDisplayRefreshCeiling() {
        if #available(macOS 12.0, *), let screen = NSScreen.main {
            let maxFPS = screen.maximumFramesPerSecond
            if maxFPS > 0 {
                maxRefreshRate = maxFPS
                currentFPS = maxFPS
            }
        }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        var link: CVDisplayLink?
        guard CVDisplayLinkCreateWithActiveCGDisplays(&link) == kCVReturnSuccess, let link else { return }
        self.displayLink = link
        fpsLock.lock()
        frameCounter = 0
        lastFPSTimestamp = CACurrentMediaTime()
        fpsLock.unlock()

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        CVDisplayLinkSetOutputCallback(link, { _, _, _, _, _, userInfo in
            guard let userInfo else { return kCVReturnSuccess }
            let svc = Unmanaged<SystemMonitorService>.fromOpaque(userInfo).takeUnretainedValue()
            svc.recordDisplayFrame()
            return kCVReturnSuccess
        }, selfPtr)

        CVDisplayLinkStart(link)
    }

    private func stopDisplayLink() {
        if let link = displayLink {
            CVDisplayLinkStop(link)
            displayLink = nil
        }
    }

    private func recordDisplayFrame() {
        fpsLock.lock()
        frameCounter += 1
        fpsLock.unlock()
    }

    private func readMeasuredFPS() -> Int {
        updateDisplayRefreshCeiling()
        fpsLock.lock()
        let count = frameCounter
        frameCounter = 0
        let now = CACurrentMediaTime()
        let elapsed = max(0.2, now - lastFPSTimestamp)
        lastFPSTimestamp = now
        fpsLock.unlock()

        let rawFPS = Int(round(Double(count) / elapsed))
        if rawFPS <= 0 {
            return maxRefreshRate
        }
        return min(maxRefreshRate, max(1, rawFPS))
    }

    // MARK: - CPU Usage (Mach PROCESSOR_CPU_LOAD_INFO)

    private func sampleCPUUsage() -> Double {
        var numCPUsU: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let res = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUsU,
            &cpuInfo,
            &numCPUInfo
        )
        guard res == KERN_SUCCESS, let info = cpuInfo else { return cpuUsagePercent }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        let count = Int(numCPUInfo)
        var currentTicks = [UInt32](repeating: 0, count: count)
        for i in 0..<count {
            currentTicks[i] = UInt32(bitPattern: info[i])
        }

        guard prevCPUTicks.count == count else {
            prevCPUTicks = currentTicks
            return cpuUsagePercent
        }

        var totalUserAndSys: UInt64 = 0
        var totalAll: UInt64 = 0
        let numCPUs = Int(numCPUsU)
        let stride = Int(CPU_STATE_MAX)

        for cpu in 0..<numCPUs {
            let base = cpu * stride
            let user = UInt64(currentTicks[base + Int(CPU_STATE_USER)] &- prevCPUTicks[base + Int(CPU_STATE_USER)])
            let system = UInt64(currentTicks[base + Int(CPU_STATE_SYSTEM)] &- prevCPUTicks[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt64(currentTicks[base + Int(CPU_STATE_NICE)] &- prevCPUTicks[base + Int(CPU_STATE_NICE)])
            let idle = UInt64(currentTicks[base + Int(CPU_STATE_IDLE)] &- prevCPUTicks[base + Int(CPU_STATE_IDLE)])

            let active = user + system + nice
            totalUserAndSys += active
            totalAll += active + idle
        }

        prevCPUTicks = currentTicks
        guard totalAll > 0 else { return 0 }
        return min(100.0, max(0.0, (Double(totalUserAndSys) / Double(totalAll)) * 100.0))
    }

    // MARK: - GPU Usage (IOKit IOAccelerator PerformanceStatistics)

    private static func sampleGPUUsage() -> Double {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return 0
        }
        defer { IOObjectRelease(iterator) }

        var maxUtil: Double = 0
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let props = propsRef?.takeRetainedValue() as? [String: Any],
               let perf = props["PerformanceStatistics"] as? [String: Any] {
                let keys = ["Device Utilization %", "Renderer Utilization %", "Tiler Utilization %", "GPU Activity(%)"]
                for k in keys {
                    if let val = perf[k] as? NSNumber {
                        maxUtil = max(maxUtil, val.doubleValue)
                    }
                }
            }
        }
        return min(100.0, max(0.0, maxUtil))
    }

    // MARK: - RAM Usage (host_statistics64 HOST_VM_INFO64)

    private static func sampleRAMUsage(totalBytes: UInt64) -> (usedGB: Double, percent: Double) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, totalBytes > 0 else { return (0, 0) }
        let pageSize = UInt64(vm_kernel_page_size)
        let usedPages = UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        let usedBytes = min(totalBytes, usedPages * pageSize)
        let usedGB = Double(usedBytes) / 1_073_741_824.0
        let pct = (Double(usedBytes) / Double(totalBytes)) * 100.0
        return (usedGB, min(100.0, max(0.0, pct)))
    }

    // MARK: - Disk Usage

    private static func sampleDiskUsage() -> (usedGB: Double, totalGB: Double, percent: Double) {
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: "/"),
              let total = (attrs[.systemSize] as? NSNumber)?.uint64Value,
              let free = (attrs[.systemFreeSize] as? NSNumber)?.uint64Value,
              total > 0 else {
            return (0, 0, 0)
        }
        let used = total >= free ? (total - free) : 0
        let usedGB = Double(used) / 1_000_000_000.0
        let totalGB = Double(total) / 1_000_000_000.0
        let pct = (Double(used) / Double(total)) * 100.0
        return (usedGB, totalGB, min(100.0, max(0.0, pct)))
    }

    // MARK: - Battery & Thermal

    private static func sampleBattery() -> (percent: Int?, charging: Bool) {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return (nil, false)
        }
        for ps in list {
            if let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any],
               let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
               let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
               maxCap > 0 {
                let pct = Int(round((Double(cur) / Double(maxCap)) * 100.0))
                let charging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
                return (pct, charging)
            }
        }
        return (nil, false)
    }

    private static func sampleThermalState() -> (String, Int) {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return ("Nominal", 0)
        case .fair: return ("Fair", 1)
        case .serious: return ("High", 2)
        case .critical: return ("Critical", 3)
        @unknown default: return ("Nominal", 0)
        }
    }

    private static func formatUptime(_ seconds: TimeInterval) -> String {
        let totalMins = Int(seconds) / 60
        let days = totalMins / (60 * 24)
        let hours = (totalMins % (60 * 24)) / 60
        let mins = totalMins % 60
        if days > 0 {
            return "\(days)d \(hours)h"
        }
        return "\(hours)h \(mins)m"
    }

    // MARK: - Persistence

    private static func loadPreferencesStatic(from url: URL) -> SystemMonitorPreferences {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(SystemMonitorPreferences.self, from: data) else {
            return SystemMonitorPreferences()
        }
        return decoded
    }

    private func savePreferences() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(prefs) {
            try? data.write(to: prefsURL, options: .atomic)
        }
    }
}
