import Foundation

public enum TextCleaner {
  public static func normalize(_ s: String) -> String {
    s.lowercased().filter { $0 != "'" && $0 != "’" }.split { !$0.isLetter && !$0.isNumber }.joined(
      separator: " ")
  }
  public static func clean(_ s: String) -> String {
    var x = s
    for (pattern, replacement) in [
      (#"\x60{3}[\s\S]*?(?:\x60{3}|$)"#, " code omitted "), (#"\bhttps?://[^\s)]+"#, "link"),
      (#"[*_#\x60~>\[\]()]"#, " "),
    ] {
      x = x.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }
    return x.filter {
      !$0.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xfe0f }
    }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
extension TextCleaner {
  private static let courtesies = [
    "please", "can you", "could you", "would you", "all right", "alright", "ok", "okay", "now", "so",
  ]
  static func withoutCourtesy(_ text: String) -> String {
    var rest = text
    while let polite = courtesies.first(where: {
      let lower = rest.lowercased()
      return lower.hasPrefix($0 + " ") || lower.hasPrefix($0 + ", ")
    }) {
      rest = String(rest.dropFirst(polite.count).drop { $0 == "," || $0 == " " })
    }
    return rest
  }
  /// Control characters, line breaks and bidirectional marks become spaces.
  public static func oneLine(_ text: String) -> String {
    let hidden = CharacterSet.controlCharacters.union(.illegalCharacters)
    return String(String.UnicodeScalarView(text.unicodeScalars.map { hidden.contains($0) ? " " : $0 }))
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
  /// A title written by someone else, made safe and short enough to say aloud.
  public static func spokenTitle(_ raw: String, empty: String) -> String {
    let title = clean(oneLine(raw))
    guard title.count > 60 else { return title.isEmpty ? empty : title }
    let short = title.prefix(60)
    return String(short[..<(short.lastIndex(of: " ") ?? short.endIndex)])
  }
}
public struct WakeMatcher: KeywordSpotter {
  public init() {}
  public func match(_ partial: String) -> WakeMatch? {
    let w = TextCleaner.normalize(partial).split(separator: " ")
    guard let first = w.first else { return nil }
    let names: Set<Substring> = ["jarvis", "jervis", "jarvus"]
    let greetings: Set<Substring> = ["hey", "hi", "ok", "okay", "yo", "alright"]
    var n = 0
    if names.contains(first) {
      n = 1
    } else if greetings.contains(first), let second = w.dropFirst().first, names.contains(second) {
      n = 2
    } else if w.count >= 3, first == "wake", w[1] == "up", names.contains(w[2]) {
      n = 3
    } else {
      return nil
    }
    var rest = w.dropFirst(n)
    if rest.count == 2, rest.first == "wake", rest.dropFirst().first == "up" {
      rest = rest.dropFirst(2)
    } else if rest.count == 1, rest.first == "listen" {
      rest = rest.dropFirst(1)
    }
    return WakeMatch(remainder: rest.isEmpty ? nil : rest.joined(separator: " "))
  }

  // Preserves original casing and punctuation (such as URLs and paths) after the wake phrase.
  public static func stripPrefix(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let patterns = [
      #"^(?:(?:hey|hi|ok|okay|yo|alright)[\s,.:;!?]+)?(?:jarvis|jervis|jarvus)(?:[\s,.:;!?]+wake\s+up|[\s,.:;!?]+listen)?[\s,.:;!?]+"#,
      #"^wake\s+up[\s,.:;!?]+(?:jarvis|jervis|jarvus)[\s,.:;!?]+"#,
    ]
    for pattern in patterns {
      if let range = trimmed.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
        return String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
    return trimmed
  }
}
public let folders = [
  "downloads": "Downloads", "documents": "Documents", "desktop": "Desktop", "repos": "Repos",
]

private func folderPath(_ name: String, _ custom: [String: String]) -> String? {
  if let path = folders[name] { return path }
  let matches = custom.filter { TextCleaner.normalize($0.key) == name }
  return matches.count == 1 ? matches.first?.value : nil
}

public func resolveFolder(
  _ name: String, customFolders: [String: String], home: String = NSHomeDirectory()
) -> String? {
  guard let path = folderPath(name, customFolders), !path.isEmpty, !path.utf8.contains(0)
  else { return nil }
  let relative = path.hasPrefix("~/") ? String(path.dropFirst(2)) : path
  let candidate = path.hasPrefix("/") ? path : home + "/" + relative
  guard let base = realpath(home, nil) else { return nil }
  defer { free(base) }
  guard let real = realpath(candidate, nil) else { return nil }
  defer { free(real) }
  let resolved = String(cString: real)
  var directory: ObjCBool = false
  guard resolved.hasPrefix(String(cString: base) + "/"),
    FileManager.default.fileExists(atPath: resolved, isDirectory: &directory), directory.boolValue
  else { return nil }
  return resolved
}

public enum AppResolver {
  private static let editionTokens: Set<Substring> = [
    "suite", "standard", "intro", "lite", "pro", "studio", "ultimate", "artist", "elements",
    "express", "free", "beta", "desktop", "app", "application", "edition", "x",
  ]
  private static let ignoredWords: Set<String> = ["up", "it", "this", "that"]
  // Known on-device ASR phonetic mishearings of app names (never applied under controlled: true).
  private static let speechMishearings: [String: String] = [
    "mableton": "ableton",
    "appleton": "ableton",
    "abelton": "ableton",
    "abletonlive": "ableton live",
  ]

  /// Whether the user's own words name this app, using the same matching as a spoken launch.
  public static func mentions(_ app: URL, in request: String, apps: [String: URL]) -> Bool {
    let words = TextCleaner.normalize(request).split(separator: " ").prefix(40).map(String.init)
    return words.indices.contains { start in
      (1...4).contains { count in
        guard start + count <= words.count else { return false }
        return resolve(words[start..<(start + count)].joined(separator: " "), in: apps) == app
      }
    }
  }

  // AppIndex normalizes installed names and aliases once when it scans Applications.
  public static func resolve(_ name: String, in apps: [String: URL], controlled: Bool = false) -> URL? {
    let key = TextCleaner.normalize(name)
    guard !key.isEmpty, !ignoredWords.contains(key) else { return nil }
    enum Lookup { case found(URL), ambiguous, missing }
    func exactOrJoined(_ candidate: String) -> Lookup {
      if let exact = apps[candidate] { return .found(exact) }
      let compact = candidate.replacingOccurrences(of: " ", with: "")
      let joined = Set(apps.filter { $0.key.replacingOccurrences(of: " ", with: "") == compact }.values)
      if joined.count == 1, let first = joined.first { return .found(first) }
      return joined.isEmpty ? .missing : .ambiguous
    }
    func matchPartial(_ candidate: String) -> Lookup {
      if candidate.count == 3 {
        let padded = " " + candidate + " "
        let boundary = Set(apps.filter { (" " + $0.key + " ").contains(padded) }.values)
        if boundary.count == 1, let first = boundary.first { return .found(first) }
        return boundary.isEmpty ? .missing : .ambiguous
      }
      if candidate.count >= 4 {
        let partial = Set(apps.filter { $0.key.contains(candidate) }.values)
        if partial.count == 1, let first = partial.first { return .found(first) }
        return partial.isEmpty ? .missing : .ambiguous
      }
      return .missing
    }
    func resolveUncontrolled(_ candidateKey: String) -> Lookup {
      switch exactOrJoined(candidateKey) {
      case .found(let url): return .found(url)
      case .ambiguous: return .ambiguous
      case .missing: break
      }
      switch matchPartial(candidateKey) {
      case .found(let url): return .found(url)
      case .ambiguous: return .ambiguous
      case .missing: break
      }
      // Peel trailing edition or version words (e.g. "Ableton Live 11 Suite" -> "ableton live 11" -> "ableton live").
      var words = candidateKey.split(separator: " ")
      while words.count > 1, let last = words.last,
        editionTokens.contains(last) || last.allSatisfy(\.isNumber)
      {
        words.removeLast()
        let trimmed = words.joined(separator: " ")
        switch exactOrJoined(trimmed) {
        case .found(let url): return .found(url)
        case .ambiguous: return .ambiguous
        case .missing: break
        }
        switch matchPartial(trimmed) {
        case .found(let url): return .found(url)
        case .ambiguous: return .ambiguous
        case .missing: break
        }
      }
      return .missing
    }
    switch exactOrJoined(key) {
    case .found(let url): return url
    case .ambiguous: return nil
    case .missing: break
    }
    guard !controlled else { return nil }
    switch resolveUncontrolled(key) {
    case .found(let url): return url
    case .ambiguous: return nil
    case .missing: break
    }
    // Retry once if the leading word is a known speech-recognizer mishearing (e.g. "Mableton live 11").
    let parts = key.split(separator: " ").map(String.init)
    if let first = parts.first, let replacement = speechMishearings[first] {
      let corrected = ([replacement] + parts.dropFirst()).joined(separator: " ")
      if case .found(let url) = resolveUncontrolled(corrected) { return url }
    }
    return nil
  }
}

public enum URLResolver {
  private static let sites: [String: String] = [
    "gmail": "mail.google.com",
    "google drive": "drive.google.com",
    "google calendar": "calendar.google.com",
    "google docs": "docs.google.com",
    "youtube": "youtube.com",
    "github": "github.com",
  ]
  private static let browsers: Set<String> = [
    "chrome", "google chrome", "safari", "firefox", "arc", "brave", "edge",
  ]
  private static let blockedTLDs: Set<String> = [
    "local", "localhost", "internal", "lan", "home", "arpa", "corp",
  ]

  public static func validate(_ raw: String) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 256,
      trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
      trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    else { return nil }
    let host: String
    let path: String
    if trimmed.contains("://") {
      guard let parsed = URLComponents(string: trimmed),
        parsed.scheme?.lowercased() == "https",
        parsed.user == nil, parsed.password == nil, parsed.port == nil,
        parsed.percentEncodedQuery == nil, parsed.fragment == nil,
        let parsedHost = parsed.host
      else { return nil }
      host = parsedHost.lowercased()
      path = parsed.percentEncodedPath
    } else {
      guard !trimmed.contains(":"), !trimmed.contains("@"), !trimmed.contains("#"),
        !trimmed.contains("?"), !trimmed.contains("\\"), !trimmed.contains("..")
      else { return nil }
      let slash = trimmed.firstIndex(of: "/")
      host = String(slash.map { trimmed[..<$0] } ?? Substring(trimmed)).lowercased()
      path = slash.map { String(trimmed[$0...]) } ?? ""
    }
    guard !path.contains(".."), !path.contains("\\") else { return nil }
    guard !host.isEmpty, host.count <= 253, host != "localhost" else { return nil }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2,
      labels.allSatisfy({ label in
        !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
          && label.unicodeScalars.allSatisfy {
            ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57) || $0 == "-"
          }
      }),
      let tld = labels.last, (2...24).contains(tld.count),
      tld.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 }),
      !blockedTLDs.contains(String(tld))
    else { return nil }
    if !path.isEmpty {
      let allowedPath = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~/-")
      guard path.unicodeScalars.allSatisfy({ allowedPath.contains($0) }) else { return nil }
    }
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    if !path.isEmpty { components.percentEncodedPath = path }
    return components.url
  }

  public static func parseCommand(_ text: String) -> (url: URL, browser: String?)? {
    var s = WakeMatcher.stripPrefix(text)
    while let last = s.last, ".!?,;:".contains(last) { s.removeLast() }
    s = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    s = TextCleaner.withoutCourtesy(s)
    let lower = s.lowercased()
    var browser: String?
    var target: String
    var allowAliases = false
    let browserPattern =
      #"^(?:open up|open|launch) (.+?) and (?:go to|open up|open|pull up|visit) (.+)$"#
    if let regex = try? NSRegularExpression(pattern: browserPattern, options: .caseInsensitive),
      let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
      let bRange = Range(match.range(at: 1), in: s),
      let tRange = Range(match.range(at: 2), in: s)
    {
      let bName = TextCleaner.normalize(String(s[bRange]))
      guard browsers.contains(bName) else { return nil }
      browser = bName
      target = String(s[tRange])
      allowAliases = true
    } else if let verb = ["go to ", "visit ", "open up ", "open ", "pull up "].first(where: {
      lower.hasPrefix($0)
    }) {
      guard ![" and ", " then ", " click "].contains(where: lower.contains) else { return nil }
      target = String(s.dropFirst(verb.count))
      allowAliases = (verb == "go to " || verb == "visit ")
    } else {
      return nil
    }
    if target.lowercased().hasPrefix("my ") { target.removeFirst(3) }
    if target.lowercased().hasPrefix("the ") { target.removeFirst(4) }
    target = target.trimmingCharacters(in: .whitespacesAndNewlines)
    if allowAliases, let host = sites[TextCleaner.normalize(target)], let url = validate(host) {
      return (url, browser)
    }
    let dotted = target.replacingOccurrences(
      of: " dot ", with: ".", options: .caseInsensitive)
    guard dotted.contains("."), !dotted.contains(" "), let url = validate(dotted) else {
      return nil
    }
    return (url, browser)
  }
}

public func parseTier0(
  _ text: String, context: Tier0Context = .init(), customFolders: [String: String] = [:],
  tools: [LocalTool] = []
) -> Tier0Result {
  var s = WakeMatcher().match(text)?.remainder ?? TextCleaner.normalize(text)
  s = TextCleaner.withoutCourtesy(s)
  if let request = Agenda.parse(text) { return .command(.agenda(request)) }
  if let timer = TimerRequest.parse(s) { return .command(.timer(timer)) }
  if let sound = soundCommand(s) { return .command(sound) }
  if !tools.isEmpty {
    let name: String? = switch s {
    case "what do i need to do", "whats on my plate", "morning brief", "my to dos", "my todos":
      "todos"
    case "recent handoffs", "what did the agents hand off", "whats been handed off", "agent handoffs":
      "handoffs"
    case "git status", "whats uncommitted", "recent commits", "what got committed":
      "git"
    default: nil
    }
    if let name, tools.contains(where: { $0.name == name }) {
      return .command(.runTool(name: name, query: ""))
    }
  }
  // Speech may split "T3" into two words. Strip the qualifier only on status questions.
  if s.hasPrefix("whats ") || s.hasPrefix("what is ") || s.hasPrefix("anything ")
    || s.hasPrefix("which ") || s.hasPrefix("what are ")
  {
    for suffix in [" in t3", " in t 3", " in t three", " on t3", " on t 3", " on t three"]
    where s.hasSuffix(suffix) {
      s.removeLast(suffix.count)
      break
    }
    if s.hasPrefix("what is ") { s = "whats " + s.dropFirst(8) }
  }
  switch s {
  case "how much have we spent today", "whats my spend", "usage", "jarvis usage",
    "how much did we spend", "how much did we spend today", "token usage":
    return .command(.usageSummary)
  case "stop", "stop talking", "shut up", "thats enough": return .command(.stop)
  case "hang up", "bye", "bye bye", "bye jarvis", "end call", "end the call", "call mode off",
    "turn off call mode": return .command(.hangUp)
  case "go quiet", "be quiet": return .command(.goQuiet)
  case "mute", "stop listening": return .command(.mute)
  case "repeat", "say that again", "what did you say": return .command(.repeatLast)
  case "studio mode on", "recording mode on", "studio mode off", "recording mode off":
    return .command(.studio(on: s.hasSuffix("on")))
  case "scroll up", "scroll down", "scroll up a lot", "scroll down a lot", "page up", "page down":
    return .command(
      .scroll(
        s.contains("up") ? .up : .down, amount: s.hasSuffix("lot") || s.hasPrefix("page") ? 15 : 4))
  case "zoom in", "zoom out": return .command(.zoom(in: s.hasSuffix("in")))
  case "new tab": return .command(.tab(.new))
  case "next tab": return .command(.tab(.next))
  case "previous tab": return .command(.tab(.previous))
  case "close tab", "close window", "close this window": return .command(.tab(.close))
  case "t3 status", "t 3 status", "t three status", "agent status", "coding agent status",
    "harness status": return .command(.t3Status(.all))
  case "read the latest reply", "read the reply", "what did the agent say":
    return .command(.t3Read("latest reply"))
  case "whats working", "whats running", "what is working", "which ones are working",
    "what are the ones working", "whats the two that are working", "what are the two working",
    "whats the most recent one thats working", "which threads are working":
    return .command(.t3Status(.working))
  case "whats waiting", "whats waiting on me", "which ones are waiting":
    return .command(.t3Status(.waiting))
  case "anything finished", "what finished", "whats the latest finished",
    "whats the most recent finished":
    return .command(.t3Status(.finished))
  case "read question", "read the question": return .command(.readWaitingQuestion(index: nil))
  case "read the first one", "the first one": return .command(.readWaitingQuestion(index: 0))
  case "read the second one", "the second one": return .command(.readWaitingQuestion(index: 1))
  case "read the third one", "the third one": return .command(.readWaitingQuestion(index: 2))
  case "read it", "read that one", "read that thread", "read that session":
    return .command(.t3Read("that thread"))
  case "computer use off", "stop computer use": return .command(.computerUse(nil))
  case "yes", "send it", "yes send it", "confirm": if context.pending { return .command(.confirm) }
  case "no", "cancel", "dont", "nope": if context.pending { return .command(.cancel) }
  case "stop telling me", "stop agent alerts", "cancel agent alerts":
    return .command(.unfollowAgents)
  default:
    if SignOff.matches(s) { return .command(.hangUp) }
    if staysOnCall(s) { return .command(.stayOnCall) }
    if let follow = followCommand(s) { return .command(follow) }
    // Keep explicit thread/session navigation local even when a cloud brain is selected.
    if let verb = ["open up ", "open ", "pull up ", "go to ", "switch to ", "focus "].first(where: s.hasPrefix),
      ![" and ", " then ", " click "].contains(where: s.contains)
    {
      let ref = String(s.dropFirst(verb.count))
      if Conversation.recentReferences.contains(ref)
        || ["that thread", "this thread", "that session", "this session"].contains(ref)
      {
        return .command(.t3Open(ref))
      }
      for suffix in [" thread", " session"] where ref.hasSuffix(suffix) {
        guard !ref.hasPrefix("a new "), ref != "a" + suffix,
          ![" in ", " from ", " inside "].contains(where: ref.contains)
        else { continue }
        var title = String(ref.dropLast(suffix.count))
        if title.hasPrefix("the ") { title.removeFirst(4) }
        if !["", "a", "the", "t3", "new", "new t3"].contains(title) {
          return .command(.t3Open(title))
        }
      }
    }
    if let web = URLResolver.parseCommand(text) {
      return .command(.openURL(web.url.absoluteString, browser: web.browser))
    }
    if s.hasPrefix("read ") {
      let ref = String(s.dropFirst(5))
      if Conversation.recentReferences.contains(ref) { return .command(.t3Read(ref)) }
    }
    let reads = [
      #"^what did (?:codex|claude|gemini|neo|astra|opus|sonnet|antigravity|cursor|hermes|opencode|the agent) say (?:in|on) (?:the )?(.+?)(?: (?:thread|session))?$"#,
      #"^read (?:me )?(?:the )?(?:latest|last)(?: message| reply| update)? (?:from|in|on) (?:the )?(.+?)(?: (?:thread|session))?$"#,
      #"^read (?:the )?(.+?) (?:thread|session)$"#,
    ]
    for pattern in reads {
      if let match = try? NSRegularExpression(pattern: pattern).firstMatch(
        in: s, range: NSRange(s.startIndex..., in: s)),
        let range = Range(match.range(at: 1), in: s)
      {
        return .command(.t3Read(String(s[range])))
      }
    }
    if let p = ["open up ", "open ", "launch ", "pull up ", "show "].first(where: { s.hasPrefix($0) }) {
      var name = String(s.dropFirst(p.count))
      if [" and ", " then ", " click "].contains(where: name.contains) {
        return .passThrough(text)
      }
      let words = name.split(separator: " ")
      if name.hasPrefix("my ") { name.removeFirst(3) }
      if name.hasPrefix("the ") { name.removeFirst(4) }
      if p != "show ", ["t3 code", "t 3 code", "t three code"].contains(name) {
        return .command(.openApp("t3 code"))
      }
      let agentWords: Set<Substring> = [
        "thread", "threads", "agent", "agents", "handoff", "handoffs", "session", "sessions",
        "task", "tasks", "t3", "recent", "latest", "started", "new",
      ]
      let padded = " " + name + " "
      if !agentWords.isDisjoint(with: words) || padded.contains(" t 3 ") || padded.contains(" t three ") {
        return .passThrough(text)
      }
      if p == "show " || name.hasSuffix(" folder") {
        if name.hasSuffix(" folder") { name.removeLast(7) }
        if !name.isEmpty, folderPath(name, customFolders) != nil {
          return .command(.openFolder(name))
        }
      } else if !name.isEmpty, !["up", "it", "this", "that"].contains(name), words.count <= 4 {
        return .command(.openApp(name))
      }
    }
  }
  return .passThrough(text)
}
/// "Stay on the call" and its variants, as a whole request.
private func staysOnCall(_ s: String) -> Bool {
  guard s.hasPrefix("stay") || s.hasPrefix("just stay") || s.hasPrefix("keep") || s.hasSuffix("call mode")
    || s.hasSuffix("call mode on") else { return false }
  let call = "(?:the )?(?:call|line|phone)"
  return s.range(
    of: "^(?:(?:just )?stay (?:on \(call)(?: with me)?|with me)|keep \(call) open|keep listening"
      + "|(?:turn on |start )?call mode(?: on)?)"
      + "(?: (?:while i work|while im working|for now|for a while|for a bit))?$",
    options: .regularExpression) != nil
}
/// "Tell me when it's done" and its variants. A request with a second part goes to the brain.
private func followCommand(_ s: String) -> Command? {
  let ask = #"^(?:tell me|let me know|notify me|alert me) (?:when|once|as soon as) "#
  let end = "(?:all )?(?:done|finished|complete|completed|ready)"
  for pattern in [
    #"(it|that|they)(?:s|re) "# + end + "$", "(.+?) (?:is|are|has|have) " + end + "$",
    "(.+?) (?:finish|finishes|completes)$",
  ] {
    guard let match = try? NSRegularExpression(pattern: ask + pattern).firstMatch(
      in: s, range: NSRange(s.startIndex..., in: s)), let range = Range(match.range(at: 1), in: s)
    else { continue }
    var ref = String(s[range])
    if ref.hasPrefix("the ") { ref.removeFirst(4) }
    guard !["you", "i", "we"].contains(ref), !(" " + ref + " ").contains(" and "),
      !ref.hasSuffix("timer") else { return nil }
    if [
      "they", "all", "all of them", "any of them", "anything", "everything", "any agent",
      "every agent", "all agents", "agents", "all the agents",
    ].contains(ref) { return .followAgent(nil) }
    if !["that thread", "that session", "this thread", "this session"].contains(ref),
      let suffix = [" thread", " session"].first(where: ref.hasSuffix) { ref.removeLast(suffix.count) }
    return .followAgent(ref)
  }
  return nil
}
public struct SentenceChunker {
  private var offset = 0, pending = "", fenced = false, first = true
  public init() {}
  public mutating func snapshot(_ s: String) -> [String] {
    guard s.count > offset else { return [] }
    defer { offset = s.count }
    return delta(String(s.dropFirst(offset)))
  }
  public mutating func delta(_ s: String) -> [String] {
    var chunks = [String]()
    for ch in s {
      pending.append(ch)
      if pending.hasSuffix("\u{60}\u{60}\u{60}") {
        if fenced {
          pending = ""
          fenced = false
        } else {
          pending.removeLast(3)
          pending += " code omitted "
          chunks += finish()
          fenced = true
        }
        continue
      }
      if fenced {
        pending = String(pending.suffix(2))
        continue
      }
      let n = pending.count
      if n >= 140 {
        let i = pending.lastIndex(of: " ") ?? pending.endIndex
        let cut = String(pending[..<i])
        pending = String(pending[i...]).trimmingCharacters(in: .whitespaces)
        let x = TextCleaner.clean(cut)
        if !x.isEmpty {
          chunks.append(x)
          first = false
        }
      } else if (first && ",;:".contains(ch) && n >= 36) || (";:".contains(ch) && n >= 60) {
        chunks += finish()
      } else if ch.isWhitespace && boundary {
        chunks += finish()
      }
    }
    if boundary { chunks += finish() }
    return chunks
  }
  private var boundary: Bool {
    let x = pending.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let last = x.last, ".!?".contains(last) else { return false }
    let word = String(x.split(whereSeparator: \.isWhitespace).last ?? "").lowercased()
    return last != "."
      || (!["e.g.", "i.e.", "mr.", "mrs.", "dr.", "vs.", "etc.", "approx."].contains(word)
        && !(word.count == 2 && word.first?.isLetter == true))
  }
  public mutating func finish() -> [String] {
    guard !fenced else { return [] }
    let x = TextCleaner.clean(pending)
    pending = ""
    if !x.isEmpty { first = false }
    return x.isEmpty ? [] : [x]
  }
}
