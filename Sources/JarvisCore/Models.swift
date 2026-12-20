import Foundation

public struct LocalTool: Codable, Equatable, Sendable {
  public let name: String
  public let description: String
  public let executable: String
  public let args: [String]
  public private(set) var allowCloud: Bool
  var localOnly: Self {
    var copy = self
    copy.allowCloud = false
    return copy
  }
  public let timeoutSeconds: Int

  public init(
    name: String, description: String, executable: String, args: [String] = [],
    allowCloud: Bool = false, timeoutSeconds: Int = 5
  ) throws {
    let id = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let hint = description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard id.range(of: #"^[a-z0-9][a-z0-9_-]{0,31}\z"#, options: .regularExpression) != nil,
      !hint.isEmpty, !hint.contains("/"), !hint.contains("\\"),
      hint.rangeOfCharacter(from: .controlCharacters) == nil,
      executable.hasPrefix("/"), !executable.contains(".."), !executable.utf8.contains(0),
      !args.contains(where: { $0.utf8.contains(0) })
    else { throw ErrorCode.invalid }
    self.name = id
    self.description = String(hint.prefix(160))
    self.executable = executable
    self.args = args
    self.allowCloud = allowCloud
    self.timeoutSeconds = min(15, max(1, timeoutSeconds))
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      name: c.decode(String.self, forKey: .name),
      description: c.decode(String.self, forKey: .description),
      executable: c.decode(String.self, forKey: .executable),
      args: c.decodeIfPresent([String].self, forKey: .args) ?? [],
      allowCloud: c.decodeIfPresent(Bool.self, forKey: .allowCloud) ?? false,
      timeoutSeconds: c.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? 5)
  }
}

public enum Command: Equatable, Sendable {
  case stop, mute, repeatLast, goQuiet, usageSummary
  case studio(on: Bool)
  case openApp(String)
  case openURL(String, browser: String?)
  case openFolder(String)
  case scroll(Direction, amount: Int)
  case zoom(in: Bool)
  case tab(TabOp)
  case shortcut(String)
  case runTool(name: String, query: String)
  case t3Read(String)
  case t3Open(String)
  case t3Status(T3StatusQuery)
  case readWaitingQuestion(index: Int?)
  case followAgent(String?)  // nil = every agent working now
  case unfollowAgents
  case agenda(AgendaRequest)
  case timer(TimerRequest), volume(VolumeRequest), music(MediaKey)
  case confirm, cancel
  case stayOnCall, hangUp
  case computerUse(ComputerUseMode?)  // nil = off
}
public enum Tier0Result: Equatable, Sendable {
  case command(Command)
  case passThrough(String)
}

public struct ResourceSnapshot: Equatable, Sendable {
  public var pressureLevel: Int  // sysctl kern.memorystatus_vm_pressure_level
  public var availableBytes: UInt64  // host_statistics64: (free + inactive + purgeable) × page size
  public var heavyLockHeld: Bool
  public var heavyAppsRunning: Set<String>  // bundle ids from NSWorkspace.runningApplications
  public var loadedModels: [String]  // /api/ps
  public var modelBytes: UInt64
  public init(
    pressureLevel: Int, availableBytes: UInt64, heavyLockHeld: Bool, heavyAppsRunning: Set<String>,
    loadedModels: [String], modelBytes: UInt64
  ) {
    self.pressureLevel = pressureLevel
    self.availableBytes = availableBytes
    self.heavyLockHeld = heavyLockHeld
    self.heavyAppsRunning = heavyAppsRunning
    self.loadedModels = loadedModels
    self.modelBytes = modelBytes
  }
}
public enum GateVerdict: Equatable, Sendable {
  case allow
  case deny(GateReason)
}

public enum ThreadBucket: Sendable { case working, waitingOnUser, recentlyFinished, other }
public struct ThreadSummary: Decodable, Equatable, Sendable {
  public let threadId, projectId, title, status: String
  public let providerInstanceId, model: String
  public let waitingForInput, settled, blockedOnThreadWait: Bool
  public let pendingBackgroundTaskCount: Int  // custom init(from:): count of `pendingBackgroundTasks`
  public let parentThreadId: String?
  public let updatedAt: Date

  public init(id: String, project: Project, title: String, harness: HarnessKind,
    source: ThreadSummary? = nil, now: Date = Date()) {
    threadId = id
    projectId = project.name
    self.title = title
    providerInstanceId = harness.rawValue
    model = source?.model ?? ""
    let state = source?.status ?? ""
    status = state.isEmpty ? "completed" : state
    updatedAt = source?.updatedAt == .distantPast ? now : source?.updatedAt ?? now
    waitingForInput = source?.waitingForInput ?? false
    settled = source?.settled ?? false
    blockedOnThreadWait = source?.blockedOnThreadWait ?? false
    pendingBackgroundTaskCount = source?.pendingBackgroundTaskCount ?? 0
    parentThreadId = source?.parentThreadId
  }
}

public enum Preset: String, CaseIterable, Sendable {
  case opus, sonnet, fable, haiku, astra, neon, hydrogen, helium, carbon
  public var provider: String {
    switch self {
    case .opus, .sonnet, .fable, .haiku: "claudeAgent"
    case .astra: "codex"
    case .neon, .hydrogen, .helium, .carbon: "antigravity"
    }
  }
  public var model: String {
    switch self {
    case .opus: "claude-opus-5-5"
    case .sonnet: "claude-sonnet-5-5"
    case .astra: "gpt-6.3-astra"
    case .neon: "gemini-4-neon"
    case .hydrogen: "gemini-4-hydrogen"
    case .helium: "gemini-helium"
    case .carbon: "gemini-4-carbon"
    case .fable: "claude-fable-5-2"
    case .haiku: "claude-haiku-5-5"
    }
  }
  public var option: String {
    switch self {
    case .opus, .fable: "effort=high"
    case .sonnet, .haiku: "effort=medium"
    case .astra: "reasoningEffort=high"
    case .neon, .carbon: "thought_level=high"
    case .hydrogen, .helium: "thought_level=medium"
    }
  }
  public var spokenAliases: [String] {
    switch self {
    case .astra: [rawValue, "codex"]
    case .neon: [rawValue, "gemini"]
    case .opus: [rawValue, "claude"]
    default: [rawValue]
    }
  }
  public init?(spoken: String) {
    let name = TextCleaner.normalize(spoken)
    guard let preset = Self.allCases.first(where: { $0.spokenAliases.contains(name) })
    else { return nil }
    self = preset
  }
}
public let allowedProviders: Set<String> = ["claudeAgent", "codex", "antigravity"]

public struct PendingAction: Identifiable, Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case t3Start(T3StartPlan)
    case t3Send(T3SendPlan)
    case ui(UIAction, RiskReason, app: String, target: TargetFacts?)
    case control(goal: String)  // start a planned Computer Use task
    case agenda(AgendaEntry)  // save a reminder or calendar event
  }
  public let id: UUID
  public let kind: Kind
  public let harnessKind: HarnessKind
  public let readback: String
  /// Needs Confirm itself, pressed by mouse, keyboard or assistive tool. A voice cannot stand in.
  public let requiresClick: Bool
  /// A payment, or something said on an open call. No setting lets a voice approve it.
  public let physicalOnly: Bool
  /// The person chose to approve by voice, and this is something a voice may approve.
  let handsFree: Bool
  let truncated: Bool
  /// Asked from the keyboard. Nothing is read aloud and no voice is listened for.
  let typed: Bool
  /// ⌘Return and Space may press Confirm. Otherwise they were meant for whatever had the keyboard
  /// before the question appeared.
  public internal(set) var takesKeys: Bool
  let askedAt: ContinuousClock.Instant
  public let timeout: Duration  // to answer once the question ends, 12 s unless changed in Settings
  public internal(set) var expiresAt: ContinuousClock.Instant
}
public enum ConfirmInput: Sendable {
  case transcript(String)
  case click(isSynthetic: Bool)  // Confirm was pressed, whatever pressed it
  case escape, timeout
}
public enum ConfirmOutcome: Equatable, Sendable { case confirmed, cancelled, reprompt }

public enum ComputerUseMode: String, Codable, Sendable { case dryRun, guide, background, drive }
public enum Permission: Sendable {
  case microphone, speechRecognition, screenRecording, accessibility, inputMonitoring
  case calendar, reminders  // optional, for reading and adding on request
}

public struct TargetSpec: Codable, Equatable, Sendable {
  public var bundleID: String
  public var role: String?
  public var title: String?
  public var identifier: String?
  public var axPath: [Int]?  // child indices from the focused window
  public var point: CGPointCodable?  // global top-left coordinates, from vision only
  public init(
    bundleID: String, role: String? = nil, title: String? = nil, identifier: String? = nil,
    axPath: [Int]? = nil, point: CGPointCodable? = nil
  ) {
    self.bundleID = bundleID
    self.role = role
    self.title = title
    self.identifier = identifier
    self.axPath = axPath
    self.point = point
  }
}
public enum UIAction: Codable, Equatable, Sendable {
  case openApp(String)
  case locate(TargetSpec, label: String)
  case highlight(TargetSpec, label: String, style: HighlightStyle)  // .circle .pointer .box
  case say(String)  // ≤ 200 chars
  case axPress(TargetSpec)
  case axFocus(TargetSpec)
  case axSetValue(TargetSpec, value: String)
  case click(TargetSpec, button: MouseButton, count: Int)  // count 1...2
  case typeText(String)  // ≤ 500 chars
  case keyCombo(key: KeyName, modifiers: Set<Modifier>)
  case scroll(dx: Int, dy: Int)  // |d| ≤ 20 lines
  case wait(ms: Int)  // ≤ 3000
  case done(summary: String)
}
public struct ActionStep: Encodable, Sendable {
  public var action: UIAction
  public var why: String
  public var final: Bool?
  public init(action: UIAction, why: String, final: Bool? = nil) {
    self.action = action
    self.why = why
    self.final = final
  }
}

public struct GateContext: Sendable {
  public var mode: ComputerUseMode
  public var killEngaged: Bool
  public var frontmostBundleID: String
  public var windowTitle: String?
  public var pageHosts: [String] = []  // web addresses the browser reported, if any
  public var target: TargetFacts?  // role, subrole, title, identifier, label, isSecure
  public var secureInputActive: Bool  // IsSecureEventInputEnabled()
  public var actionsInLastSecond: Int
  public var hotkeys = HotkeyPolicy.defaults  // Jarvis's own, which Computer Use may not press
  public init(
    mode: ComputerUseMode, killEngaged: Bool, frontmostBundleID: String, windowTitle: String? = nil,
    target: TargetFacts? = nil, secureInputActive: Bool, actionsInLastSecond: Int
  ) {
    self.mode = mode
    self.killEngaged = killEngaged
    self.frontmostBundleID = frontmostBundleID
    self.windowTitle = windowTitle
    self.target = target
    self.secureInputActive = secureInputActive
    self.actionsInLastSecond = actionsInLastSecond
  }
}
public enum GateDecision: Equatable, Sendable {
  case allow
  case confirm(RiskReason)
  case deny(DenyReason)
}

public enum LatencyMark: String, CaseIterable, Sendable {
  case vadStart, wakeMatched, pttDown, pttUp, vadEnd, asrFinal
  case tier0Done, tier1Start, tier1FirstToken, tier1Done, tier2Start, tier2FirstToken, tier2Done
  case ttsFirstChunkQueued, ttsFirstAudio, ttsDone
  case bargeInEvent, speechStopped
  case t3CacheRead, t3CliStart, t3CliEnd
  case stepPlanned, stepPosted, killEvent, killDone
}
public enum Metric: String, CaseIterable, Sendable {
  case wakeToListen  // vadStart → wakeMatched
  case speechEndToAsr  // vadEnd → asrFinal
  case tier0  // asrFinal → tier0Done
  case tier1TTFT  // tier1Start → tier1FirstToken
  case endToFirstAudio  // vadEnd (or pttUp) → ttsFirstAudio
  case bargeInStop  // bargeInEvent → speechStopped
  case kill  // killEvent → killDone
  case t3Status  // asrFinal → t3CacheRead
  case t3Cli  // t3CliStart → t3CliEnd
}
