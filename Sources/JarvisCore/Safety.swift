import Foundation
import Synchronization

public let jarvisTag: Int64 = 0x4A41_5256
public final class KillSwitch: Sendable {
  private let flag = Atomic(false), handlers = Mutex<[@Sendable () -> Void]>([])
  public init() {}
  public var isEngaged: Bool { flag.load(ordering: .acquiring) }
  public func engage() {
    if !flag.exchange(true, ordering: .acquiringAndReleasing) {
      for h in handlers.withLock({ $0 }) { h() }
    }
  }
  public func reset() { flag.store(false, ordering: .releasing) }
  public func register(_ h: @escaping @Sendable () -> Void) { handlers.withLock { $0.append(h) } }
}
public struct DoubleEscDetector: Sendable {
  private var last: Instant?
  public init() {}
  public mutating func press(at t: Instant) -> Bool {
    let second = awaitsSecond(at: t)
    last = second ? nil : t
    return second
  }
  public func awaitsSecond(at t: Instant) -> Bool {
    last.map { $0.duration(to: t) <= .seconds(1) } ?? false
  }
}
extension PendingAction {
  // The HUD shows every word, even when the spoken preview has to be brief.
  public var confirmationText: String {
    let full = Self.confirmationText(kind, harness: harnessKind) { $0 }
    if takesKeys && requiresClick { return full + " Press ⌘Return to confirm, or Esc to cancel." }
    return full + Self.prompt(click: requiresClick, long: truncated)
  }
  // Ends on "no" or "cancel", so an echo of the question can never approve it.
  static let question = "Go ahead, yes or no?"
  private static func prompt(click: Bool, long: Bool) -> String {
    if long && click { return " Review the full message and click Confirm, or say cancel." }
    return click ? " Click Confirm, or say cancel." : " " + question
  }
  /// In Drive, someone who approves by voice gets only the words. Everyone else keeps the buttons.
  public func showsButtons(in mode: ComputerUseMode?) -> Bool { !(handsFree && mode == .drive) }
  /// The person moved the keyboard to this question. In its first second they were more likely
  /// reaching for the typing box it replaced.
  public mutating func takeKeyboard(at now: Instant = .now) {
    if askedAt.duration(to: now) >= .seconds(1) { takesKeys = true }
  }
  /// The time to answer starts when the question ends, so a long one leaves as much as a short one.
  public mutating func questionEnded(at now: Instant) {
    if now < expiresAt { expiresAt = now.advanced(by: timeout) }
  }
  /// Asking once more takes a few seconds, which the time that is left may not cover.
  public mutating func questionRepeats(at now: Instant) {
    if now < expiresAt { expiresAt = max(expiresAt, now.advanced(by: .seconds(5))) }
  }
  private static func confirmationText(_ kind: Kind, harness: HarnessKind, format: (String) -> String) -> String {
    let s: String
    switch kind {
    case .t3Start(let p):
      let agent = harness == .t3 ? p.preset.rawValue.capitalized : harness.label
      s = "New \(agent) thread in \(p.project.name): '\(format(p.message))'."
    case .t3Send(let p):
      s =
        "Reply to '\(TextCleaner.oneLine(p.thread.title))'" + (p.thread.waitingForInput ? " (it's waiting on you)" : "")
        + ": '\(format(p.message))'."
    case .ui(.openApp(let name), _, _, _):
      s = "Open \(name)? It wasn't part of your request."
    case .ui(let action, let risk, let app, let target):
      // A planner's TargetSpec is a selector, never the identity shown to the user.
      let name = [target?.title, target?.label, target?.identifier].compactMap { $0 }
        .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      let control = [target?.role, name].compactMap { $0 }.joined(separator: " ")
      let operation: String
      switch action {
      case .click(_, let button, let count):
        operation = (count == 2 ? "double " : "") + button.rawValue + " click"
      case .axPress: operation = "press"
      case .axFocus: operation = "focus"
      case .scroll(let dx, let dy): operation = "scroll \(dx), \(dy)"
      case .keyCombo, .typeText, .axSetValue, .openApp: operation = action.description
      default: operation = "interact"
      }
      s = "In \(app), \(risk.rawValue). Allow \(operation) on \(control.isEmpty ? "unknown control" : control)?"
    case .control(let goal):
      s = goal == "continue" ? "Resume the paused Computer Use task."
        : "Start Computer Use: '\(format(goal))'."
    case .agenda(let entry): s = Agenda.describe(entry, format: format)
    }
    return s
  }

  /// A voice approves a short action that a physical key or click began. The setting adds the wake
  /// word and long messages. An open call and payments always need Confirm itself.
  public init(
    _ kind: Kind, now: Instant = .now, timeout: Int = 12, harnessKind: HarnessKind = .t3,
    origin: TurnOrigin = .roomAudio, voiceOnWake: Bool = false, typed: Bool = false, goal: String = ""
  ) {
    self.harnessKind = harnessKind
    self.kind = kind
    id = UUID()
    var truncated = false
    func brief(_ m: String) -> String {
      let w = m.split(whereSeparator: \.isWhitespace)
      truncated = w.count > 25
      return w.prefix(25).joined(separator: " ")
        + (w.count > 25 ? " …and \(w.count-25) more words" : "")
    }
    let payload = Self.confirmationText(kind, harness: harnessKind, format: brief)
    self.truncated = truncated
    let physical = Self.isPayment(kind, goal: goal) || origin == .openCall
    physicalOnly = physical
    self.typed = typed
    takesKeys = typed
    askedAt = now
    requiresClick = physical || typed || (!voiceOnWake && (truncated || origin == .roomAudio))
    handsFree = voiceOnWake && !requiresClick
    readback = payload.replacingOccurrences(
      of: #"\b(?:yes|yeah|yep|yup|confirm|go[\W_]+ahead|do[\W_]+it|send[\W_]+it)\b"#,
      with: "affirmative", options: [.caseInsensitive, .regularExpression])
      + (truncated && !requiresClick ? " The whole message is on screen." : "")
      + Self.prompt(click: requiresClick, long: truncated)
    let answer = min(Self.longestTimeout, max(8, truncated || typed ? max(30, timeout) : timeout))
    self.timeout = .seconds(answer)
    // Room to read the question aloud slowly. A voice that never finishes cannot hold it open.
    let reading = typed ? 0 : Double(readback.split(whereSeparator: \.isWhitespace).count) * 0.6
    expiresAt = now.advanced(by: .seconds(reading + Double(answer)))
  }
  public static let longestTimeout = 60
  private static func isPayment(_ kind: Kind, goal: String) -> Bool {
    switch kind {
    // Jarvis has no payment path through a coding agent or a reminder. Both are only text.
    case .t3Start, .t3Send, .agenda: return false
    case .control(let task): return JarvisCore.isPayment(task) || JarvisCore.isPayment(goal)
    case .ui(let action, _, _, let target):
      return JarvisCore.isPayment(goal)
        || [target?.title, target?.label, target?.identifier, action.target?.title,
          action.target?.identifier].contains { $0.map(JarvisCore.isPayment) ?? false }
    }
  }
}
/// Planned tasks can press controls that never prompt, so one started by room audio needs a
/// click first. So does one that asks to spend money.
public func needsStartApproval(_ goal: String, direct: Bool, origin: TurnOrigin) -> Bool {
  !direct && (origin != .pushToTalk || isPayment(goal))
}
public func confirmation(_ input: ConfirmInput, reprompted: Bool) -> ConfirmOutcome {
  switch input {
  case .escape, .timeout: return .cancelled
  case .click(let synthetic): return synthetic ? .cancelled : .confirmed
  case .transcript(let t):
    var said = WakeMatcher().match(t)?.remainder ?? TextCleaner.normalize(t)
    for extra in [" jarvis", " please", " jarvis"] where said.hasSuffix(extra) { said.removeLast(extra.count) }
    if approvals.contains(said) { return .confirmed }
    return refusals.contains(said) || reprompted ? .cancelled : .reprompt
  }
}
// The whole answer has to match. "Yes, but change the title" is not a yes.
private let approvals: Set<String> = {
  let yes = ["yes", "yeah", "yep", "yup"]
  let go = ["go ahead", "do it", "send it", "confirm", "go ahead and do it", "go ahead and send it"]
  return Set(yes + go + yes.flatMap { word in go.map { word + " " + $0 } })
}()
private let refusals: Set<String> = {
  let no = ["no", "nope", "nah"]
  let stop = ["cancel", "stop", "dont", "dont do it", "dont send it", "cancel it", "cancel that",
    "never mind", "nevermind", "not now"]
  return Set(no + stop + no.flatMap { word in (stop + ["thanks", "thank you"]).map { word + " " + $0 } })
}()
public func resolve(
  _ p: PendingAction, _ input: ConfirmInput, reprompted: Bool, now: Instant = .now
) -> ConfirmOutcome {
  guard now < p.expiresAt else { return .cancelled }
  if p.requiresClick, case .transcript = input { return .cancelled }
  return confirmation(input, reprompted: reprompted)
}
public let deniedApps: Set<String> = [
  "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
  "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts", "com.apple.installer",
  "com.apple.LocalAuthentication.UIAgent", "com.apple.CoreServices.UIAgent", "com.apple.AuthKitUI",
  "com.apple.Passwords", "com.apple.keychainaccess",
  "com.apple.systempreferences", "com.apple.SecurityAgent", "net.nickdidit.jarvis",
  Bundle.main.bundleIdentifier ?? "net.nickdidit.jarvis",
]
public let mailApps: Set<String> = [
  "com.apple.mail", "ch.protonmail.desktop",
]
public func isMailApp(_ id: String) -> Bool {
  let s = id.lowercased()
  return mailApps.contains { $0.lowercased() == s } || (s.contains("proton") && s.contains("mail"))
}
// Prefixes cover beta, developer and canary builds of the same browser.
private let browserFamilies = [
  "com.apple.safari", "com.google.chrome", "company.thebrowser.", "org.mozilla.firefox",
  "org.mozilla.nightly", "com.openai.atlas", "com.brave.browser", "com.microsoft.edgemac",
  "com.vivaldi.", "com.operasoftware.", "app.zen-browser.", "org.chromium.", "com.duckduckgo.",
  "com.kagi.", "ai.perplexity.comet", "org.torproject.", "io.gitlab.librewolf", "net.waterfox.",
]
public func isBrowser(_ id: String) -> Bool {
  let s = id.lowercased()
  return browserFamilies.contains(where: s.hasPrefix)
}
public let money = [
  "bank", "chase", "paypal", "venmo", "stripe", "coinbase", "robinhood", "schwab", "fidelity",
  "public.com", "checkout", "wallet", "upwork connects",
]
// Whole names only. Short ones would otherwise match inside ordinary words.
private let banks = [
  "wells fargo", "capital one", "citibank", "american express", "amex", "vanguard", "truist",
  "usaa", "navy federal", "credit union", "e trade", "etrade", "td ameritrade", "merrill lynch",
  "interactive brokers", "discover card", "pnc", "revolut", "zelle", "cash app",
]
/// Best effort. A page title can hide where the browser is.
public func isMoneyPage(_ text: String) -> Bool {
  matches(text, money) || containsPhrase(text, banks)
}
private let moneyHosts = [
  "chase.com", "wellsfargo.com", "bankofamerica.com", "citi.com", "citibankonline.com",
  "capitalone.com", "usbank.com", "pnc.com", "truist.com", "tdbank.com", "td.com", "ally.com",
  "huntington.com", "53.com", "key.com", "regions.com", "citizensbank.com", "mtb.com",
  "americanexpress.com", "discover.com", "navyfederal.org", "usaa.com", "chime.com", "sofi.com",
  "schwab.com", "fidelity.com", "vanguard.com", "etrade.com", "merrilledge.com", "ml.com",
  "robinhood.com", "webull.com", "public.com", "interactivebrokers.com", "ibkr.com",
  "coinbase.com", "kraken.com", "binance.com", "binance.us", "gemini.com", "crypto.com",
  "paypal.com", "venmo.com", "cash.app", "zellepay.com", "wise.com", "revolut.com",
  "mercury.com", "barclays.co.uk", "hsbc.com", "monzo.com", "pay.google.com",
  "dashboard.stripe.com", "checkout.stripe.com", "buy.stripe.com",
]
/// Exact domains and their subdomains, the .bank suffix, and common online banking hosts.
public func isMoneyHost(_ host: String) -> Bool {
  let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
  let labels = name.split(separator: ".")
  return moneyHosts.contains { name == $0 || name.hasSuffix("." + $0) }
    || (labels.count > 1 && labels.last == "bank")
    || labels.contains { ["onlinebanking", "ebanking", "netbanking"].contains($0) }
}
public let secrets = ["password", "passcode", "cvv", "card number", "ssn", "one-time code", "2fa"]
public let risks = [
  "run", "execute", "install", "approve", "authorize", "allow", "grant", "accept",
  "send", "post", "reply", "forward", "submit", "publish", "deploy", "merge", "push", "delete",
  "remove", "trash", "erase", "empty", "pay", "buy", "purchase", "order", "checkout", "subscribe",
  "transfer", "sign in", "log in", "quit", "close", "discard", "don't save", "dont save",
  "shut down", "restart", "sign out", "log out", "move to bin", "place bid",
  "enviar", "envoyer", "senden", "eliminar", "supprimer", "löschen",
]
// These ask only as the whole label. "Book" and "Continue reading" stay ordinary.
private let assents: Set<String> = [
  "ok", "okay", "yes", "continue", "confirm", "proceed", "agree", "i agree",
  "si", "sí", "oui", "ja", "weiter", "continuar", "continuer", "confirmar", "confirmer",
]
// Whole words and phrases, so "Recorder", "Border" and "Payload" stay ordinary labels.
private let payments = [
  "pay", "payment", "payments", "buy", "buying", "purchase", "purchases", "checkout", "check out",
  "subscribe", "donate", "donation", "bid", "transfer", "preorder", "pre order", "order now",
  "place order", "place your order", "place the order", "place my order", "place an order",
  "complete order", "complete your order", "submit order", "confirm order", "order a", "order an",
  "order me", "order us", "order some", "order another", "send money", "add funds", "top up",
  "paypal", "venmo", "zelle", "cash app", "comprar", "pagar", "acheter", "payer", "kaufen",
  "bezahlen", "bestellen",
]
public func isPayment(_ text: String) -> Bool {
  // Identifiers such as "placeOrderButton" carry words too.
  let spaced = text.replacingOccurrences(
    of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
  let words = TextCleaner.normalize(spaced)
  return words == "order" || containsPhrase(words, payments)
}
private func containsPhrase(_ text: String, _ phrases: [String]) -> Bool {
  let words = " " + TextCleaner.normalize(text) + " "
  return phrases.contains { words.contains(" " + $0 + " ") }
}
public func denied(_ id: String) -> Bool {
  let s = id.lowercased()
  return id.isEmpty || deniedApps.contains { $0.lowercased() == s }
    || ["1password", "onepassword", "bitwarden", "dashlane", "lastpass", "keepass"].contains(
      where: s.contains)
    || (s.contains("proton") && s.contains("pass"))
}
public func matches(_ text: String, _ words: [String]) -> Bool {
  let s = TextCleaner.normalize(text).replacingOccurrences(of: " ", with: "")
  return words.contains {
    s.contains(TextCleaner.normalize($0).replacingOccurrences(of: " ", with: ""))
  }
}
extension UIAction {
  public var target: TargetSpec? {
    switch self {
    case .locate(let t, _), .highlight(let t, _, _), .axPress(let t), .axFocus(let t),
      .axSetValue(let t, _), .click(let t, _, _):
      return t
    default: return nil
    }
  }
  // Background can press and scroll through Accessibility but cannot post keys.
  public func runsDirectly(in mode: ComputerUseMode) -> Bool {
    if mode == .background, case .scroll = self { return true }
    return mode == .drive
  }
  public var posts: Bool {
    switch self {
    case .say, .wait, .done, .locate, .highlight: return false
    default: return true
    }
  }
  public var description: String {
    switch self {
    case .openApp(let name): return "opening " + name
    case .typeText(let s), .axSetValue(_, let s): return "entering “\(s)”"
    case .keyCombo(let k, let mods):
      return (mods.map(\.rawValue).sorted() + [k.rawValue]).joined(separator: " ")
    default:
      return String(String(describing: self).prefix(while: { $0 != "(" })) + " "
        + (target?.title ?? target?.identifier ?? "this control")
    }
  }
  public func validate(bundle: String? = nil) throws {
    if let t = target {
      if t.point != nil && (t.title != nil || t.identifier != nil || t.role != nil) {
        throw ErrorCode.invalid
      }
      guard !t.bundleID.isEmpty, bundle == nil || t.bundleID == bundle,
        (t.axPath ?? []).allSatisfy({ $0 >= 0 }), t.point?.x.isFinite != false,
        t.point?.y.isFinite != false
      else { throw ErrorCode.invalid }
    }
    switch self {
    case .say(let s), .done(let s), .highlight(_, let s, _), .locate(_, let s):
      guard s.count <= 200 else { throw ErrorCode.invalid }
    case .typeText(let s), .axSetValue(_, let s):
      guard s.count <= 500,
        !s.unicodeScalars.contains(where: {
          CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
            || $0.properties.isBidiControl
        })
      else { throw ErrorCode.invalid }
    case .openApp(let name):
      guard !TextCleaner.normalize(name).isEmpty, name.count <= 100,
        name.rangeOfCharacter(from: .controlCharacters) == nil, !name.contains("/")
      else { throw ErrorCode.invalid }
    case .wait(let n): guard (0...3000).contains(n) else { throw ErrorCode.invalid }
    case .scroll(let x, let y):
      guard (-20...20).contains(x), (-20...20).contains(y) else { throw ErrorCode.invalid }
    case .click(_, _, let n): guard (1...2).contains(n) else { throw ErrorCode.invalid }
    default: break
    }
  }
}
extension ActionStep: Decodable {
  // Codable skips extra keys by default. Reject unknown model output before resolving a target.
  public static func decode(_ data: Data, bundle: String) throws -> ActionStep {
    guard data.count <= 32768 else { throw ErrorCode.invalid }
    let step = try JSONDecoder().decode(Self.self, from: data)
    try step.action.validate(bundle: bundle)
    let raw = try JSONSerialization.jsonObject(with: data)
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(step))
    func sameFields(_ lhs: Any, _ rhs: Any) -> Bool {
      if let a = lhs as? [String: Any], let b = rhs as? [String: Any] {
        return a.keys == b.keys
          && a.allSatisfy { key, value in b[key].map { sameFields(value, $0) } ?? false }
      }
      return true
    }
    guard sameFields(raw, encoded) else { throw ErrorCode.invalid }
    return step
  }
  enum Keys: String, CodingKey { case action, why, final }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    action = try c.decode(UIAction.self, forKey: .action)
    why = try c.decode(String.self, forKey: .why)
    final = try c.decodeIfPresent(Bool.self, forKey: .final)
    try action.validate()
  }
}
private let spacePresses: Set<String> = [
  "AXButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXWebArea",
]
public func evaluate(_ a: UIAction, _ c: GateContext, goal: String = "") -> GateDecision {
  if c.killEngaged { return .deny(.killed) }
  if a.posts && c.mode != .drive {
    guard c.mode == .background else { return .deny(.mode) }
    switch a {
    case .axPress, .axFocus, .axSetValue, .scroll: break
    default: return .deny(.mode)
    }
  }
  let id = c.frontmostBundleID
  guard (try? a.validate(bundle: id)) != nil else { return .deny(.invalid) }
  if denied(id)
    || (isBrowser(id)
      && ((c.windowTitle ?? "").isEmpty || isMoneyPage(c.windowTitle ?? "")
        || c.pageHosts.contains(where: isMoneyHost)))
  {
    return .deny(.blocked)
  }
  let t = c.target
  let info = [
    t?.title, t?.identifier, t?.label, t?.role, t?.subrole, a.target?.title, a.target?.identifier,
  ].compactMap { $0 }.joined(separator: " ")
  if c.secureInputActive || t?.isSecure == true || info.contains("AXSecureTextField")
    || matches(info, secrets)
  {
    return .deny(.secure)
  }
  if case .openApp(let name) = a {
    let blocked = [
      "script editor", "automator", "shortcuts", "installer", "localauthentication uiagent",
      "coreservices uiagent", "authkitui", "local authentication ui agent", "core services ui agent",
      "auth kit ui", "passwords", "1password", "bitwarden", "keychain access", "system settings",
      "system preferences", "securityagent", "jarvis", "proton pass",
    ]
    if blocked.contains(TextCleaner.normalize(name)) || denied(name) { return .deny(.blocked) }
    if c.actionsInLastSecond >= 4 { return .deny(.rate) }
    return " \(TextCleaner.normalize(goal)) ".contains(" \(TextCleaner.normalize(name)) ")
      ? .allow : .confirm(.launch)
  }
  let shell = [
    "terminal", "iterm", "ghostty", "warp", "t3", "xcode", "vscode", "cursor", "todesktop.230313mzl4w4u92",
    "dev.zed", "alacritty", "kitty", "wezterm", "antigravity", "openai.codex", "jetbrains",
    "zeit.hyper", "windsurf", "vscodium",
  ].contains {
    id.lowercased().contains($0)
  }
  switch a {
  case .typeText(let s), .axSetValue(_, let s):
    if t?.role?.isEmpty != false { return .confirm(.unknown) }
    if shell { return .confirm(.terminal) }
    if matches(s, risks) { return .confirm(.sensitive) }
  case .keyCombo(let k, let m):
    // Push-to-talk pressed by a web page would count as a person at the keyboard.
    if HotkeyPolicy.owns(k, m, in: c.hotkeys) { return .deny(.blocked) }
    if k == .delete || (m.contains(.command) && [.q, .w, .escape, .return, .c, .v, .z, .space, .tab].contains(k)) {
      return .confirm(.shortcut)
    }
    // Finder opens the selected item, which can launch any app or script.
    if k == .down, m.contains(.command), id.lowercased() == "com.apple.finder" {
      return .confirm(.shortcut)
    }
    if shell {
      if (m.contains(.command) && k == .r) || (m.contains(.control) && [.c, .z].contains(k)) {
        return .confirm(.terminal)
      }
      let printable: Set<KeyName> = [
        .a, .c, .f, .l, .n, .q, .r, .t, .v, .w, .z, .plus, .minus, .space,
      ]
      if m.isDisjoint(with: [.command, .control]) && printable.contains(k) {
        return .confirm(.terminal)
      }
    }
    if isMailApp(id), m.contains(.command) || k == .return {
      return .confirm(.sensitive)
    }
    if k == .return
      && (shell
        || ["ichat", "mobilesms", "messages", "slack", "discord", "whatsapp", "telegram", "signal"]
          .contains(
            where: { id.lowercased().contains($0) }))
    {
      return .confirm(.terminal)
    }
    if k == .return || (k == .space && spacePresses.contains(t?.role ?? "")) {
      return .confirm(.shortcut)
    }
  case .click, .axPress:
    if isBrowser(id), ["AXTab", "AXRadioButton"].contains(t?.role ?? ""),
      isMoneyPage(info)
    {
      return .deny(.blocked)
    }
    if matches(info, risks) || isPayment(info)
      || [t?.title, t?.label].contains(where: { assents.contains(TextCleaner.normalize($0 ?? "")) })
    {
      return .confirm(.sensitive)
    }
    if case .click(_, let button, let count) = a, button == .right || count == 2 {
      return .confirm(.specialClick)
    }
    if case .click(let target, _, _) = a, target.point != nil, c.mode == .drive,
      let role = t?.role,
      [
        "AXTab", "AXRadioButton", "AXSearchField", "AXTextField",
      ].contains(role)
    {
      return c.actionsInLastSecond >= 4 ? .deny(.rate) : .allow
    }
    // An identifier is for developers. It says nothing the user could check.
    if [t?.title, t?.label].compactMap({ $0 }).joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return .confirm(.unknown)
    }
  default: break
  }
  if a.posts && matches(info, risks) { return .confirm(.sensitive) }
  if c.actionsInLastSecond >= 4 { return .deny(.rate) }
  return .allow
}
