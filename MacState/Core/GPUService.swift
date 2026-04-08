import Foundation
import IOKit

final class GPUService {
    static let shared = GPUService()

    // SMC fallback keys per vendor (source: github.com/exelban/stats Modules/GPU/reader.swift)
    private let smcFallbackAMD = "TGDD"
    private let smcFallbackIntel = "TCGC"

    // Cache: single IOKit enumeration serves both usage and temperature
    private struct GPUSnapshot {
        let usages: [(name: String, usage: Double)]
        let temps: [(label: String, temp: Double)]
        let tick: UInt64
    }
    private var cached: GPUSnapshot?
    private var tickCounter: UInt64 = 0
    private let cacheTicks: UInt64 = 5  // reuse for 5 ticks (~15s at 3s interval)

    private init() {}

    /// Returns a raw type key: "discrete" or "integrated".
    /// Localization happens in StatusBarController (MainActor).
    private func gpuTypeKey(ioClass: String) -> String {
        let cls = ioClass.lowercased()
        if cls.contains("amd") || cls.contains("nvidia") {
            return "discrete"
        }
        return "integrated"
    }

    /// Advance tick counter; call once per MonitorManager refresh cycle
    func advanceTick() {
        tickCounter &+= 1
    }

    /// Returns max GPU utilization across ALL GPUs as percentage (0-100), or -1 if unavailable
    func gpuUsage() -> Double {
        let all = allGPUUsages()
        if all.isEmpty { return -1 }
        return all.map { $0.usage }.max() ?? -1
    }

    func allGPUUsages() -> [(name: String, usage: Double)] {
        return ensureSnapshot().usages
    }

    func gpuTemperature() -> Double? {
        let temps = allGPUTemperatures()
        return temps.map { $0.temp }.max()
    }

    func allGPUTemperatures() -> [(label: String, temp: Double)] {
        return ensureSnapshot().temps
    }

    // MARK: - Internal

    private func ensureSnapshot() -> GPUSnapshot {
        if let c = cached, tickCounter < c.tick + cacheTicks {
            return c
        }
        let snap = fetchSnapshot()
        cached = snap
        return snap
    }

    private func fetchSnapshot() -> GPUSnapshot {
        var usages: [(name: String, usage: Double)] = []
        var temps: [(label: String, temp: Double)] = []

        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOAccelerator"),
            &iterator
        )
        guard kr == KERN_SUCCESS else {
            return GPUSnapshot(usages: [], temps: [], tick: tickCounter)
        }
        defer { IOObjectRelease(iterator) }

        var entry: io_object_t = IOIteratorNext(iterator)
        while entry != 0 {
            var properties: Unmanaged<CFMutableDictionary>?
            let propKr = IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0)
            if propKr == KERN_SUCCESS, let dict = properties?.takeRetainedValue() as? [String: Any] {
                let ioClass = dict["IOClass"] as? String ?? ""
                let typeKey = gpuTypeKey(ioClass: ioClass)

                if let stats = dict["PerformanceStatistics"] as? [String: Any] {
                    var usage: Double? = nil
                    if let val = stats["GPU Activity(%)"] as? Int {
                        usage = Double(val)
                    }
                    if let val = stats["Device Utilization %"] as? Int {
                        usage = Double(val)
                    }
                    if let u = usage {
                        usages.append((name: typeKey, usage: u))
                    }

                    if let t = stats["Temperature(C)"] as? Int, t > 0, t < 150 {
                        temps.append((label: typeKey, temp: Double(t)))
                    } else {
                        let cls = ioClass.lowercased()
                        if cls.contains("amd") {
                            if let v = SMCService.shared.readKey(smcFallbackAMD), v > 0, v < 150 {
                                temps.append((label: typeKey, temp: v))
                            }
                        } else if cls.contains("intel") {
                            if let v = SMCService.shared.readKey(smcFallbackIntel), v > 0, v < 150 {
                                temps.append((label: typeKey, temp: v))
                            }
                        }
                    }
                }
            } else {
                properties?.release()
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return GPUSnapshot(usages: usages, temps: temps, tick: tickCounter)
    }

    /// Whether this machine has a GPU we can monitor
    static var hasGPU: Bool {
        return GPUService.shared.gpuUsage() >= 0
    }
}
