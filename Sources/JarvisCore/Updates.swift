import Foundation

public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
  private let major: UInt
  private let minor: UInt
  private let patch: UInt

  public init?(_ tag: String) {
    let version = tag.hasPrefix("v") ? tag.dropFirst() : tag[...]
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, parts.allSatisfy({
      ($0.count == 1 || $0.first != "0") && $0.utf8.allSatisfy { (48...57).contains($0) }
    }), let major = UInt(parts[0]), let minor = UInt(parts[1]), let patch = UInt(parts[2])
    else { return nil }
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  public var description: String { "\(major).\(minor).\(patch)" }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
  }
}

public enum UpdateStatus: Equatable, Sendable {
  case upToDate
  case noRelease
  case available(AppVersion)
  case failed
}

public enum UpdateSchedule {
  public static func isDue(_ config: Config, lastAttempt: Date? = nil, now: Date = Date()) -> Bool {
    guard config.checkUpdatesWeekly, !config.strictLocalOnly else { return false }
    // Keep failed attempts in memory so an outage cannot trigger a request every minute.
    return [config.lastUpdateCheck, lastAttempt].compactMap { $0 }.allSatisfy {
      now.timeIntervalSince($0) >= 7 * 24 * 60 * 60
    }
  }
}
