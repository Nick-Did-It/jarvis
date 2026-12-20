import Foundation

public enum RouteBadge: String, Sendable {
  case local = "Local"
  case qwen = "Qwen"
  case cloud = "Cloud"
}

public struct DailyUsage: Codable, Equatable, Sendable {
  public let day: String
  public internal(set) var localCount = 0, cloudCount = 0, usd = 0.0
  public var spendText: String { String(format: "$%.2f", usd) }
  public var summary: String {
    let local = localCount == 1 ? "local turn" : "local turns"
    let cloud = cloudCount == 1 ? "cloud turn" : "cloud turns"
    return "Today: \(localCount) \(local), \(cloudCount) \(cloud), estimated \(spendText)."
  }
}

// Shared across providers. Reserve before suspension so cancelled or overlapping
// turns can't reuse the same budget. Unknown usage keeps the conservative hold.
public actor SpendTracker {
  private let file: URL?
  private var daily: DailyUsage
  private var holds = [UUID: Double]()
  // Tests and standalone clients stay in memory unless explicitly given a store.
  public init(file: URL? = nil) {
    self.file = file
    daily = file.flatMap(ConfigStore.loadUsage) ?? DailyUsage(day: "")
  }
  private func persist() {
    if let file { try? ConfigStore.saveUsage(daily, to: file) }
  }
  public func usage(at now: Date = Date()) -> DailyUsage {
    let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now)
    let key = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    if daily.day != key {
      daily = DailyUsage(day: key)
      holds.removeAll()
      persist()
    }
    return daily
  }
  public func record(_ route: RouteBadge, at now: Date = Date()) {
    _ = usage(at: now)
    if route == .cloud { daily.cloudCount += 1 } else { daily.localCount += 1 }
    persist()
  }

  // Standard text prices per million, Dec 2026. Include Gemini thinking tokens
  // in output. No batch, cache or free-tier discounts.
  public static func cost(_ choice: BrainChoice, input: Int, output: Int) -> Double {
    let rates: (Double, Double)
    switch choice {
    case .claudeHaiku: rates = input > 100_000 ? (0.50, 2.50) : (0.10, 0.50)
    case .geminiFlash: rates = (0.30, 2.50)
    default: return 0
    }
    return (Double(input) * rates.0 + Double(output) * rates.1) / 1_000_000
  }
  // USD per million text input / audio output tokens for Gemini 3.8 Flash-Lite TTS and its
  // Flash TTS fallback. These are the prices from January 1, 2027. Earlier use costs half.
  public static func speechCost(input: Int, output: Int, fallback: Bool) -> Double {
    let rates = fallback ? (1.0, 18.0) : (1.0, 12.0)
    return (Double(input) * rates.0 + Double(output) * rates.1) / 1_000_000
  }
  public func today(at now: Date = Date()) -> Double {
    usage(at: now).usd
  }
  public func reserve(_ amount: Double, cap: Double, at now: Date = Date()) -> UUID? {
    guard amount > 0, today(at: now) + amount <= cap else { return nil }
    let id = UUID()
    holds[id] = amount
    daily.usd += amount
    persist()
    return id
  }
  public func settle(_ id: UUID, cost: Double?, at now: Date = Date()) {
    _ = today(at: now)
    guard let estimate = holds.removeValue(forKey: id), let cost, cost >= 0 else { return }
    daily.usd = max(0, daily.usd - estimate) + cost
    persist()
  }
}
