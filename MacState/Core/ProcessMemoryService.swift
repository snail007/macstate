import Foundation
import AppKit

struct ProcessMemoryUsage {
    let pid: Int32
    let name: String
    let icon: NSImage?
    let memoryBytes: UInt64
    let command: String

    var memoryFormatted: String {
        let mb = Double(memoryBytes) / 1_048_576
        if mb < 1 { return "\(memoryBytes / 1024) KB" }
        let gb = mb / 1024
        if gb < 1 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", gb)
    }
}

final class ProcessMemoryService {
    static let shared = ProcessMemoryService()

    private init() {}

    func topProcesses(limit: Int = 10) -> [ProcessMemoryUsage] {
        let pids = listAllPids()
        guard !pids.isEmpty else { return [] }

        var lightweight: [(pid: Int32, rss: UInt64)] = []
        lightweight.reserveCapacity(pids.count)
        let infoSize = Int32(MemoryLayout<proc_taskinfo>.size)

        for pid in pids {
            var taskInfo = proc_taskinfo()
            let ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, infoSize)
            guard ret == infoSize else { continue }
            let rss = taskInfo.pti_resident_size
            guard rss > 0 else { continue }
            lightweight.append((pid: pid, rss: rss))
        }

        lightweight.sort { $0.rss > $1.rss }
        let topEntries = lightweight.prefix(limit)

        var results: [ProcessMemoryUsage] = []
        for entry in topEntries {
            let resolved = resolveProcess(pid: entry.pid, fallback: processPath(pid: entry.pid))
            results.append(ProcessMemoryUsage(
                pid: entry.pid,
                name: resolved.name,
                icon: resolved.icon,
                memoryBytes: entry.rss,
                command: processPath(pid: entry.pid)
            ))
        }

        return results
    }

    private func listAllPids() -> [pid_t] {
        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return [] }
        let capacity = Int(estimated) * 2
        var pids = [pid_t](repeating: 0, count: capacity)
        let bufSize = Int32(capacity * MemoryLayout<pid_t>.size)
        let actual = proc_listallpids(&pids, bufSize)
        guard actual > 0 else { return [] }
        return Array(pids.prefix(Int(actual)))
    }

    private func processPath(pid: Int32) -> String {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let ret = proc_pidpath(pid, &pathBuffer, UInt32(MAXPATHLEN))
        if ret > 0 { return String(cString: pathBuffer) }
        return ""
    }

    private func resolveProcess(pid: Int32, fallback: String) -> (name: String, icon: NSImage?) {
        let app = NSRunningApplication(processIdentifier: pid)
        let icon = app?.icon

        if let localizedName = app?.localizedName, !localizedName.isEmpty {
            return (name: localizedName, icon: icon)
        }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let ret = proc_pidpath(pid, &pathBuffer, UInt32(MAXPATHLEN))
        if ret > 0 {
            let fullPath = String(cString: pathBuffer)
            let lastComponent = (fullPath as NSString).lastPathComponent
            if !lastComponent.isEmpty {
                return (name: lastComponent, icon: icon)
            }
        }

        return (name: fallback, icon: icon)
    }
}
