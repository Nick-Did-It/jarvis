import Foundation

public struct TurnClock: Sendable {
  public let turn: UInt32
  public private(set) var marks = [LatencyMark: UInt64]()
  public init(_ t: UInt32) { turn = t }
  public mutating func mark(
    _ m: LatencyMark, at ns: UInt64 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
  ) { marks[m] = ns }
  public func ms(_ a: LatencyMark, _ b: LatencyMark) -> Double? {
    guard let x = marks[a], let y = marks[b], y >= x else { return nil }
    return Double(y - x) / 1e6
  }
  public mutating func record(_ mark: LatencyMark) {
    self.mark(mark)
    for (metric, a, b) in Self.pairs where mark == b {
      if let value = ms(a, b) { DiagnosticsLog.value(turn, metric, value) }
    }
  }
  static let pairs: [(Metric, LatencyMark, LatencyMark)] = [
    (.wakeToListen, .vadStart, .wakeMatched), (.speechEndToAsr, .vadEnd, .asrFinal),
    (.tier0, .asrFinal, .tier0Done), (.tier1TTFT, .tier1Start, .tier1FirstToken),
    (.endToFirstAudio, .vadEnd, .ttsFirstAudio), (.endToFirstAudio, .pttUp, .ttsFirstAudio),
    (.bargeInStop, .bargeInEvent, .speechStopped), (.kill, .killEvent, .killDone),
    (.t3Status, .asrFinal, .t3CacheRead), (.t3Cli, .t3CliStart, .t3CliEnd),
  ]
}
public enum DiagnosticsLog {
  private static let queue = DispatchQueue(label: "jarvis.metrics", qos: .utility)
  static func openLog(_ file: URL) throws -> FileHandle {
    try ConfigStore.privateDirectory(file.deletingLastPathComponent())
    let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw ErrorCode.unavailable }
    guard fchmod(fd, 0o600) == 0 else {
      close(fd)
      throw ErrorCode.unavailable
    }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  private final class Writer: @unchecked Sendable {
    let dir = URL(filePath: NSHomeDirectory() + "/Library/Logs/Jarvis")
    let fmt: DateFormatter = {
      let f = DateFormatter()
      f.locale = Locale(identifier: "en_US_POSIX")
      f.dateFormat = "yyyy-MM-dd"
      return f
    }()
    var day = ""
    var handle: FileHandle?
    func write(_ line: String) {
      let fm = FileManager.default
      let now = Date()
      let today = fmt.string(from: now)
      let file = dir.appending(path: "latency-" + today + ".csv")
      do {
        if day != today || handle == nil || !fm.fileExists(atPath: file.path) {
          try? handle?.close()
          handle = nil
          let newDay = !fm.fileExists(atPath: file.path)
          handle = try DiagnosticsLog.openLog(file)
          if newDay {
            let cutoff =
              "latency-"
              + fmt.string(
                from: Calendar.current.date(byAdding: .day, value: -6, to: now) ?? now)
            for f in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            where f.lastPathComponent.range(
              of: #"^latency-\d{4}-\d{2}-\d{2}\.csv$"#, options: .regularExpression) != nil
              && f.lastPathComponent < cutoff
            { try? fm.removeItem(at: f) }
          }
          day = today
        }
        try handle?.write(contentsOf: Data(line.utf8))
      } catch {
        try? handle?.close()
        handle = nil
        day = ""
      }
    }
  }
  private static let writer = Writer()
  static func row(_ t: UInt32, _ m: Metric?, _ e: ErrorCode?, _ v: Double) -> String {
    let name = m?.rawValue ?? "err_\(e?.rawValue ?? 0)"
    return "\(Int64(Date().timeIntervalSince1970*1000)),\(t),\(name),"
      + String(format: "%.3f", v.isFinite ? v : 0) + "\n"
  }
  public static func value(_ t: UInt32, _ m: Metric, _ v: Double) { append(row(t, m, nil, v)) }
  public static func error(_ t: UInt32, _ e: ErrorCode) { append(row(t, nil, e, 0)) }
  private static func append(_ line: String) {
    queue.async { writer.write(line) }
  }
}
