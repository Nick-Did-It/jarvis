import Foundation

// Shared across providers. Reserve before suspension so cancelled or overlapping
// turns can't reuse the same budget. Unknown usage keeps the conservative hold.
public actor SpendTracker {
  private var start: Date?
  private var total = 0.0
  private var holds = [UUID: Double]()
  public init() {}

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
  // USD per million text input / audio output tokens. No free-tier discount.
  public static func speechCost(input: Int, output: Int, legacy: Bool) -> Double {
    let rates = legacy ? (0.50, 10.0) : (1.0, 20.0)
    return (Double(input) * rates.0 + Double(output) * rates.1) / 1_000_000
  }
  public func today(at now: Date = Date()) -> Double {
    let day = Calendar.current.startOfDay(for: now)
    if start != day {
      start = day
      total = 0
      holds.removeAll()
    }
    return total
  }
  public func reserve(_ amount: Double, cap: Double, at now: Date = Date()) -> UUID? {
    guard amount > 0, today(at: now) + amount <= cap else { return nil }
    let id = UUID()
    holds[id] = amount
    total += amount
    return id
  }
  public func settle(_ id: UUID, cost: Double?, at now: Date = Date()) {
    _ = today(at: now)
    guard let estimate = holds.removeValue(forKey: id), let cost, cost >= 0 else { return }
    total = max(0, total - estimate) + cost
  }
}
