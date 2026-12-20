import Foundation

/// "20 minutes", "an hour and a half", "two and a half hours", "1 hour 20 minutes".
public enum SpokenDuration {
  private static let words: [String: Double] = [
    "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
    "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
    "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
    "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90,
  ]
  /// Case-insensitive. Matches a whole duration, without "in" or "for".
  static let pattern: String = {
    let word = "(?:" + words.keys.sorted { $0.count > $1.count }.joined(separator: "|") + ")"
    let number = #"(?:\d{1,3}|"# + word + "(?:[ -]" + word + ")?|an?)"
    let unit = "(?:seconds?|secs?|minutes?|mins?|hours?|hrs?)"
    return "(?:half an? hour|an? half hour|\(number) and a half \(unit)"
      + "|\(number) \(unit)(?: and a half\\b|(?: and)? \(number) \(unit))?)"
  }()

  public static func seconds(_ text: String) -> Double? {
    let tokens = TextCleaner.normalize(text).split(separator: " ").map(String.init)
    func size(_ token: String) -> Double? {
      token.hasPrefix("sec") ? 1 : token.hasPrefix("min") ? 60
        : token.hasPrefix("hour") || token.hasPrefix("hr") ? 3600 : nil
    }
    var total = 0.0, number = 0.0, unit = 0.0
    for (index, token) in tokens.enumerated() {
      let rest = tokens[(index + 1)...]
      if let value = Double(token) ?? words[token] {
        number += value
      } else if token == "a" || token == "an" {
        if rest.first != "half", index == 0 || tokens[index - 1] != "half" { number += 1 }
      } else if token == "half" {
        // "An hour and a half" counts half of the unit already heard.
        if unit > 0, rest.allSatisfy({ size($0) == nil }) { total += unit / 2 } else { number += 0.5 }
      } else if let next = size(token) {
        unit = next
        total += number * next
        number = 0
      } else if token != "and" { return nil }
    }
    return total > 0 && number == 0 ? total : nil
  }
}
