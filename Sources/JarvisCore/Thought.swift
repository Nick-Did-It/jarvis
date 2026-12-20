import Foundation

public enum AgentMessage {
  /// Characters in one message to a coding agent, about twelve minutes of talking.
  public static let limit = 10_000
  /// Above this many words a model would shorten or garble a copy, so the spoken words go as they are.
  public static let copyLimit = 100

  public static func check(_ text: String) throws {
    // Paid API reviews are never started by voice.
    guard !matches(text, ["api reviews"]) else { throw ErrorCode.dictationMismatch }
    guard text.count <= limit else { throw ErrorCode.messageTooLong }
  }
}

/// Saying "that's it", "that's all" or "goodbye" stops listening.
public enum SignOff {
  private static let phrases = [["thats", "it"], ["thats", "all"], ["goodbye"], ["good", "bye"]]
  private static let leads = [["ok"], ["okay"], ["alright"], ["all", "right"], ["i", "think"], ["i", "guess"]]
  private static let tails = [["jarvis"], ["thanks"], ["thank", "you"], ["for", "now"]]

  /// A whole request that only says goodbye.
  public static func matches(_ text: String) -> Bool {
    let words = TextCleaner.normalize(WakeMatcher.stripPrefix(text)).split(separator: " ").map(String.init)
    return words.count <= 8 && span(words)?.lowerBound == 0
  }

  /// The text without a closing phrase, or nil if it does not end with one. In the middle of a
  /// sentence the words run together, so "then we tell Sam goodbye" stays part of the text. The
  /// recognizer reports no gap there, and at least 0.03 s after a break.
  public static func strip(_ text: String, words: [HeardWord]) -> String? {
    // One recognized word can hold several, such as "the header".
    let parts = words.flatMap { word in
      TextCleaner.normalize(word.text).split(separator: " ").map { (String($0), word.start, word.end) }
    }
    guard let span = span(parts.map(\.0)) else { return nil }
    let first = span.lowerBound
    guard first == 0 || first < span.phrase || parts[first].1 - parts[first - 1].2 > 0.03 else { return nil }
    let keep = text.split(whereSeparator: \.isWhitespace).map(String.init)
    var drop = parts.count - first, index = keep.count
    while drop > 0, index > 0 {
      index -= 1
      drop -= TextCleaner.normalize(keep[index]).split(separator: " ").count
    }
    return keep[..<index].joined(separator: " ")
  }

  private static func span(_ words: [String]) -> (lowerBound: Int, phrase: Int)? {
    var end = words.count
    func take(_ options: [[String]]) -> Bool {
      guard let match = options.first(where: { words[..<end].suffix($0.count) == $0[...] }) else { return false }
      end -= match.count
      return true
    }
    while take(tails) {}
    guard take(phrases) else { return nil }
    let phrase = end
    while take(leads) {}
    return (end, phrase)
  }
}

/// "Let me think out loud" keeps listening through pauses until the person says they are done.
public enum ThoughtPhrase {
  private static let start = try? NSRegularExpression(
    pattern: #"^(?:(?:ok|okay|alright|all right|so|now|please|just)[\s,]+)*"#
      + #"(?:(?:let me|let['’]?s|i want to|i wanna|i need to|i['’]?d like to|i['’]?m going to|i['’]?m gonna|can i)\s+)?(?:just\s+)?"#
      + #"(?:think\s+(?:this\s+|it\s+)?(?:out\s+loud|aloud|out\s+aloud)|get\s+(?:a|this|my)\s+thoughts?\s+out)"#
      + #"(?:\s+(?:for|here\s+for)\s+a\s+(?:minute|second|moment|bit|while))?(?=$|[\s,.:;!?])[\s,.:;!?]*"#,
    options: .caseInsensitive)

  /// What was said after the opening phrase, or nil when the request does not begin with it.
  public static func rest(_ text: String) -> String? {
    let text = WakeMatcher().match(text) == nil ? text : WakeMatcher.stripPrefix(text)
    guard let match = start?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      let range = Range(match.range, in: text)
    else { return nil }
    return String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// What to do with a finished thought. Only the destination is parsed. The words stay as spoken.
public enum ThoughtAnswer: Equatable, Sendable {
  case resume, answer, later, discard
  case start(Preset?, project: String)
  case reply(String)  // an existing thread
  case name(String)  // a project or a thread

  private static let requestWords: Set<String> = [
    "what", "whats", "who", "whos", "when", "whens", "where", "wheres", "which", "why", "how", "hows",
    "is", "are", "do", "does", "did", "can", "could", "will", "should", "ask", "tell", "set", "add",
    "remind", "read", "play", "pause", "next", "previous", "turn", "go", "show", "check", "explain",
    "write", "find", "search", "look", "give", "call", "text", "email", "open", "pull", "switch",
    "close", "click", "scroll", "type", "stop", "help", "i", "im", "its", "thats",
  ]
  /// A short name, not a new request that happens to follow the question.
  private static func namesPlace(_ s: String) -> Bool {
    let words = s.split(separator: " ").map(String.init)
    return (1...8).contains(words.count) && !requestWords.contains(words[0])
      && Set(words).isDisjoint(with: ["to", "and", "then"])
  }

  /// `asked` means Jarvis just asked where it goes, so a bare name or "no" is an answer too.
  public static func parse(_ text: String, asked: Bool) -> ThoughtAnswer? {
    let s = TextCleaner.withoutCourtesy(WakeMatcher().match(text)?.remainder ?? TextCleaner.normalize(text))
    switch s {
    case "keep going", "let me keep going", "im not done", "not done", "im not done yet", "not done yet",
      "im not finished", "not finished", "let me add to that", "add to that", "add to it", "theres more":
      return .resume
    case "answer it", "answer that", "answer this", "you answer it", "you answer that", "just answer it",
      "just answer": return .answer
    case "discard it", "discard that", "throw it away", "throw that away", "delete it", "delete that",
      "scrap it", "scrap that": return .discard
    default: break
    }
    if asked {
      switch s {
      case "continue", "wait", "hold on", "one more thing": return .resume
      case "you", "you answer", "you can answer", "what do you think", "jarvis": return .answer
      case "no", "nope", "cancel", "never mind", "nevermind", "nobody", "no one", "nowhere", "nothing",
        "not yet", "later", "keep it", "dont send it": return .later
      default: break
      }
    }
    let thing = "(?:it|that|this)"
    if let name = capture(s, "^(?:send|give|pass) \(thing) (?:over )?to (.+)$")
      ?? capture(s, "^(?:reply|respond) to (.+) with \(thing)$").map({ $0 + " thread" })
      ?? capture(s, "^(?:put|use) \(thing) (?:in|into) (.+)$")
      ?? capture(s, "^((?:start|spin up|make|create) .+) with \(thing)$")
      ?? (asked && namesPlace(s) ? s : nil)
    { return destination(name) }
    return nil
  }

  private static func destination(_ raw: String) -> ThoughtAnswer? {
    var s = raw, starts = false
    for word in ["start ", "spin up ", "make ", "create "] where s.hasPrefix(word) {
      s.removeFirst(word.count)
      starts = true
      break
    }
    // "A new Codex thread in Demo", "a thread in Demo". "The header thread" already exists.
    let kind = "(?:thread|session|task|chat|agent)"
    if let match = groups(
      s, "^(a |an |the )?(?:brand )?(new |fresh )?(?:(\\w+)(?: code| cli)? )?\(kind)(?: (?:in|on|for) (.+))?$")
    {
      let preset = match[3].flatMap(Preset.init(spoken:)), place = match[4]
      if starts || match[2] != nil || match[1] == "a " || match[1] == "an "
        || (place != nil && (match[3] == nil || preset != nil))
      {
        return .start(preset, project: clean(place ?? (preset == nil ? match[3] ?? "" : "")))
      }
    }
    if let match = groups(s, "^(?:a )?(?:new )?(\\w+)(?: code| cli)? (?:in|on) (.+)$"),
      let preset = Preset(spoken: match[1] ?? "")
    {
      return .start(preset, project: clean(match[2] ?? ""))
    }
    if let name = capture(s, "^(?:the |my )?(.+) (?:project|repo)$") { return .start(nil, project: name) }
    let existing = [" thread", " session"].contains(where: s.hasSuffix)
    s = clean(s)
    return s.isEmpty ? nil : existing ? .reply(s) : .name(s)
  }
  private static func clean(_ raw: String) -> String {
    var s = raw
    for word in ["the ", "my "] where s.hasPrefix(word) { s.removeFirst(word.count) }
    for word in [" project", " repo", " thread", " session"] {
      while s.hasSuffix(word) { s.removeLast(word.count) }
    }
    return s
  }
  private static func groups(_ s: String, _ pattern: String) -> [String?]? {
    guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(
      in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: s).map { String(s[$0]) } }
  }
  private static func capture(_ s: String, _ pattern: String) -> String? { groups(s, pattern)?[1] }
}
