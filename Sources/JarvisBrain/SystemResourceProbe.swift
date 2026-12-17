import AppKit
import JarvisCore

public enum SystemResourceProbe {
  public static func snapshot(lockFiles: [String] = []) async -> ResourceSnapshot {
    var pressure: Int32 = 0
    var len = MemoryLayout<Int32>.size
    sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &len, nil, 0)
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(
      MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size)
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    let capacity = Int(count)
    let code = withUnsafeMutablePointer(to: &stats) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: capacity) {
        host_statistics64(host, HOST_VM_INFO64, $0, &count)
      }
    }
    let pages =
      UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count)
    let ids = await MainActor.run {
      Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }
    return .init(
      pressureLevel: Int(pressure),
      availableBytes: code == KERN_SUCCESS ? pages * UInt64(getpagesize()) : 0,
      heavyLockHeld: HeavyLockReader.held(paths: lockFiles), heavyAppsRunning: ids,
      loadedModels: [], modelBytes: 0)
  }
}
