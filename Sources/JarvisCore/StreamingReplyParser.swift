import Foundation

/// The router schema is a flat object of strings. Stop previewing on any other
/// shape. The full response still goes through JSONDecoder and route validation.
public struct StreamingReplyParser: Sendable {
  private enum Phase { case start, key, colon, value, comma, done }
  private var phase = Phase.start
  private var inString = false, escaped = false, isReply = false
  private var key = "", token = "", pending = ""
  private var seen = Set<String>()

  public init() {}

  public mutating func feed(_ fragment: String) -> String {
    var result = ""
    for scalar in fragment.unicodeScalars {
      if phase == .done { break }
      if inString {
        if scalar == "\"" && !escaped {
          inString = false
          guard let text = decode() else {
            phase = .done
            break
          }
          if phase == .key {
            guard seen.insert(text).inserted else {
              phase = .done
              break
            }
            key = text
            phase = .colon
          } else {
            if key == "kind" {
              guard text == "reply" else {
                phase = .done
                break
              }
              isReply = true
              result += pending
              pending = ""
            } else if key == "spokenReply" {
              if isReply { result += text } else { pending = text }
            }
            phase = .comma
          }
          token = ""
        } else {
          token.unicodeScalars.append(scalar)
          escaped = !escaped && scalar == "\\"
        }
        continue
      }
      if scalar.properties.isWhitespace { continue }
      switch (phase, scalar) {
      case (.start, "{"): phase = .key
      case (.key, "\""), (.value, "\""): inString = true
      case (.colon, ":"): phase = .value
      case (.comma, ","): phase = .key
      default: phase = .done
      }
    }
    // Retain incomplete escapes (including high surrogates) until decodable.
    if isReply, inString, phase == .value, key == "spokenReply" {
      if !escaped, let text = decode() {
        result += text
        token = ""
      } else if let slash = token.firstIndex(of: "\\") {
        result += token[..<slash]
        token.removeSubrange(..<slash)
      }
    }
    return result
  }

  private func decode() -> String? {
    try? JSONDecoder().decode(String.self, from: Data(("\"" + token + "\"").utf8))
  }
}
