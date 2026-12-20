import Foundation

public enum ErrorCode: Int, Error, Sendable {
  case asrOnDeviceUnavailable = 1
  case ollamaUnreachable, t3ProjectUnknown, t3ServerDown, timeout, invalid, guardrail, overflow,
    unavailable, denied, audio, permission, ambiguous
  case emptyReply, unknownKind, appNotFound, unknownTool, missingThreadRef, dictationMismatch,
    messageTooLong
}
public enum Earcon: Sendable { case listen, done, cancel, error }
public struct VoiceInfo: Sendable, Identifiable {
  public let id, name: String
  public let quality: Int
  public init(_ id: String, _ name: String, _ quality: Int) {
    self.id = id
    self.name = name
    self.quality = quality
  }
}
public enum Direction: Sendable { case up, down }
public enum TabOp: Sendable { case next, previous, new, close }
public enum T3StatusQuery: Sendable { case all, working, waiting, finished }
public struct Tier0Context: Sendable {
  public var pending: Bool
  public init(pending: Bool = false) { self.pending = pending }
}
public struct Project: Codable, Equatable, Sendable {
  public var name: String
  public var aliases: [String]
  public var path: String
  public init(_ name: String, _ path: String, aliases: [String] = []) {
    self.name = name
    self.path = path
    self.aliases = aliases
  }
}
public struct T3StartPlan: Equatable, Sendable {
  public let project: Project, preset: Preset, message: String
  public init(_ project: Project, _ preset: Preset, _ message: String) {
    self.project = project
    self.preset = preset
    self.message = message
  }
}
public struct T3SendPlan: Equatable, Sendable {
  public let thread: ThreadSummary, message: String
  public init(_ thread: ThreadSummary, _ message: String) {
    self.thread = thread
    self.message = message
  }
}
public struct ProcessResult: Sendable {
  public let code: Int32, stdout: Data, stderr: Data
  public init(_ code: Int32, _ stdout: Data, _ stderr: Data = Data()) {
    self.code = code
    self.stdout = stdout
    self.stderr = stderr
  }
}
public struct LoadedModel: Decodable, Sendable {
  public let name: String
  public let size: UInt64
}
public struct Msg: Encodable, Sendable {
  public let role, content: String
  public let images: [String]?
  public init(_ text: String, image: String? = nil, role: String = "user") {
    self.role = role
    content = text
    images = image.map { [$0] }
  }
}
public struct BrainContext: Sendable {
  public var harnessKind = HarnessKind.t3
  /// What the person wrote in their instructions file.
  public var personal = ""
  /// The exact words for an agent, already spoken. They replace the model's copy and never enter a prompt.
  public var heldMessage: String?
  /// This request only says where the held message goes.
  public var placesHeldMessage = false
  public var references = Conversation()
  public var tools: [LocalTool] = []
  public var apps = [String]()
  public var threadLines = [String]()
  public var exchanges = [Conversation.Exchange]()
  public var projects: [Project]
  public var threads: [ThreadSummary]
  public var threadProjects: [String: String]
  public init(
    _ projects: [Project] = [], _ threads: [ThreadSummary] = [],
    threadProjects: [String: String] = [:]
  ) {
    self.projects = projects
    self.threads = threads
    self.threadProjects = threadProjects
  }
}
public struct RouterDecisionSnapshot: Codable, Sendable {
  public var kind, spokenReply, project, preset, threadRef, message, target, tool: String?
  public init(
    _ kind: String?, _ spokenReply: String? = nil, _ project: String? = nil,
    _ preset: String? = nil, _ threadRef: String? = nil, _ message: String? = nil,
    _ target: String? = nil, _ tool: String? = nil
  ) {
    self.kind = kind
    self.spokenReply = spokenReply
    self.project = project
    self.preset = preset
    self.threadRef = threadRef
    self.message = message
    self.target = target
    self.tool = tool
  }
}
public struct CGPointCodable: Codable, Equatable, Sendable {
  public let x, y: Double
  public init(_ x: Double, _ y: Double) {
    self.x = x
    self.y = y
  }
}
public enum HighlightStyle: String, Codable, CaseIterable, Sendable { case circle, pointer, box }
public enum MouseButton: String, Codable, CaseIterable, Sendable { case left, right }
public enum KeyName: String, Codable, CaseIterable, Sendable {
  case a, c, f, l, n, q, r, t, v, w, z, delete, escape, `return`, tab, plus, minus, left, right,
    up, down, space
  /// The virtual key code, the same for posted keys and registered shortcuts.
  public var code: UInt16 {
    switch self {
    case .a: 0
    case .c: 8
    case .f: 3
    case .l: 37
    case .n: 45
    case .q: 12
    case .r: 15
    case .t: 17
    case .v: 9
    case .w: 13
    case .z: 6
    case .delete: 51
    case .escape: 53
    case .return: 36
    case .tab: 48
    case .plus: 24
    case .minus: 27
    case .left: 123
    case .right: 124
    case .up: 126
    case .down: 125
    case .space: 49
    }
  }
}
public enum Modifier: String, Codable, CaseIterable, Sendable { case command, shift, option, control }
public enum HeldInput: Hashable, Sendable {
  case key(UInt16)
  case button(MouseButton)
}
public enum SyntheticEvent: Sendable {
  case key(UInt16, Set<Modifier>)
  case click(CGPointCodable, MouseButton, Int)
  case text(String)
  case scroll(Int, Int)
}
public enum RiskReason: String, Sendable {
  case sensitive = "sensitive action"
  case unknown = "unidentified control"
  case shortcut = "keyboard shortcut"
  case terminal = "terminal or editor input"
  case launch = "app outside the request"
  case specialClick = "right or double click"
}
public enum DenyReason: Sendable { case killed, mode, blocked, secure, rate, invalid }
public struct TargetFacts: Equatable, Sendable {
  public var role, subrole, title, identifier, label: String?
  public var isSecure: Bool
  public init(
    role: String? = nil, subrole: String? = nil, title: String? = nil, identifier: String? = nil,
    label: String? = nil, isSecure: Bool = false
  ) {
    self.role = role
    self.subrole = subrole
    self.title = title
    self.identifier = identifier
    self.label = label
    self.isSecure = isSecure
  }
}
public typealias Instant = ContinuousClock.Instant
public struct AudioConfig: Sendable {
  public var turn: UInt32 = 1, pttStart: Instant?, readbackEnd: Instant?, timeout = 12,
    reprompted = false, voiceProcessing = true
  /// Back and forth with no wake word until someone ends it. Waiting is still `.listening`.
  public var onCall = false
  public init() {}
}
