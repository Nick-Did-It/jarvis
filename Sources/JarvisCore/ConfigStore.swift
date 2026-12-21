import Foundation

public enum BrainChoice: String, Codable, CaseIterable, Sendable {
  case appleOnDevice, ollamaQwen, claudeHaiku, geminiFlash

  public var name: String {
    switch self {
    case .appleOnDevice: "Apple On-Device"
    case .ollamaQwen: "Ollama Local Model"
    case .claudeHaiku: "Claude Haiku 5.5"
    case .geminiFlash: "Gemini 3.5 Flash-Lite"
    }
  }
  public var provider: String? {
    switch self {
    case .claudeHaiku: "Anthropic"
    case .geminiFlash: "Gemini"
    default: nil
    }
  }
  public var label: String { name + (provider.map { " (" + $0 + " API)" } ?? " (Local, Free)") }
}

public enum VoiceEngine: String, Codable, CaseIterable, Sendable {
  case system, gemini
  public static let voices = ["Charon", "Fenrir", "Puck", "Kore", "Aoede", "Zephyr"]
}

public struct SpeechLocaleOption: Identifiable, Equatable, Sendable {
  public let id, name: String
  public init(_ id: String, _ name: String) {
    self.id = id
    self.name = name
  }
}

public enum SpeechLocale {
  public static let defaultID = "en-US"
  private static let knownEnglish: Set<String> = Set(
    Locale.availableIdentifiers
      .map { $0.replacingOccurrences(of: "_", with: "-") }
      .filter { $0.hasPrefix("en-") })

  private static func parse(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "_", with: "-")
      .split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].lowercased() == "en",
      parts[1].count == 2, parts[1].allSatisfy(\.isASCII), parts[1].allSatisfy(\.isLetter)
    else { return nil }
    let canonical = "en-" + parts[1].uppercased()
    return knownEnglish.contains(canonical) ? canonical : nil
  }

  public static func sanitize(_ raw: String?) -> String { parse(raw) ?? defaultID }

  public static func displayName(_ id: String) -> String {
    Locale(identifier: defaultID).localizedString(forIdentifier: id) ?? id
  }

  public static func options(
    from candidates: [String], onDevice: (String) -> Bool
  ) -> [SpeechLocaleOption] {
    var byID = [String: SpeechLocaleOption]()
    for raw in candidates {
      guard let id = parse(raw), onDevice(raw) else { continue }
      byID[id] = SpeechLocaleOption(id, displayName(id))
    }
    return byID.values.sorted {
      $0.id == defaultID ? true : ($1.id == defaultID ? false : $0.name < $1.name)
    }
  }

  public static func resolve(
    saved: String, available: [SpeechLocaleOption], isAvailable: ((String) -> Bool)? = nil
  ) -> (active: String, fellBack: Bool) {
    let clean = sanitize(saved)
    if available.isEmpty {
      if let isAvailable, !isAvailable(clean) { return (defaultID, clean != defaultID) }
      return (clean, false)
    }
    if available.contains(where: { $0.id == clean }) { return (clean, false) }
    return (defaultID, clean != defaultID)
  }

  public static func canRebuild(in state: AudioState) -> Bool {
    switch state {
    case .capturing, .confirming: false
    default: true
    }
  }
}

/// Curated local Ollama models and the tag check shared by Settings, saved config and the router.
public enum OllamaModels {
  public static let defaultTag = "qwen3.5:4b"
  public struct Preset: Equatable, Sendable {
    public let tag: String, title: String, detail: String
    public init(tag: String, title: String, detail: String) {
      self.tag = tag
      self.title = title
      self.detail = detail
    }
  }
  public static let presets = [
    Preset(
      tag: "qwen3.5:4b", title: "Qwen 3.5 4B (fast default)",
      detail: "Recommended for 16 GB Macs. 4.0 GB, vision + tools."),
    Preset(
      tag: "qwen3.5:9b", title: "Qwen 3.5 9B (higher quality)", detail: "7.6 GB, vision + tools."),
    Preset(
      tag: "gemma4:e4b", title: "Gemma 4 E4B", detail: "Multimodal. Non-Qwen alternative."),
    Preset(
      tag: "gemma4:12b", title: "Gemma 4 12B",
      detail: "Multimodal. Non-Qwen, for Macs with 24 GB or more."),
  ]
  /// HUD badge text for a local tag: the model family when known, otherwise "Ollama".
  public static func badgeName(for tag: String) -> String {
    let name = tag.lowercased()
    if name.hasPrefix("qwen") { return "Qwen" }
    if name.hasPrefix("gemma") { return "Gemma" }
    return "Ollama"
  }
  /// A lowercase local tag (`name` or `name:tag`), or nil when it is empty, malformed or one of
  /// Ollama's `-cloud` tags.
  public static func sanitize(_ raw: String?) -> String? {
    guard let tag = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      (1...80).contains(tag.utf8.count),
      tag.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || "0123456789._:-".unicodeScalars.contains($0)) }),
      let first = tag.unicodeScalars.first, first.properties.isAlphabetic || ("0"..."9").contains(first),
      !tag.hasSuffix("cloud"), !tag.contains(".."),
      // `name` or `name:tag`: one colon at most, and no empty segment around it.
      case let parts = tag.split(separator: ":", omittingEmptySubsequences: false), parts.count <= 2,
      !parts.contains(where: \.isEmpty)
    else { return nil }
    return tag
  }
}

public struct Config: Codable, Equatable, Sendable {
  public var localFirstRouting = false
  public var voiceConfirmOnWake = false
  public var announceAgents = false  // speak when any agent finishes or needs an answer
  public var setupVersion = 0
  public var controlChecked = false  // double-Esc was seen working during setup
  public var micChannel = 0  // 0 mixes the first two, otherwise one channel counted from 1
  public var strictLocalOnly = false
  public var checkUpdatesWeekly = false
  public var lastUpdateCheck: Date?
  public var effectiveBrain: BrainChoice { strictLocalOnly ? .appleOnDevice : brainChoice }
  public var effectiveVoice: VoiceEngine { strictLocalOnly ? .system : voiceEngine }
  public var effectiveTools: [LocalTool] { strictLocalOnly ? tools.map(\.localOnly) : tools }
  public var useLocalFirst: Bool { localFirstRouting && effectiveBrain.provider != nil }
  public var brainChoice = BrainChoice.appleOnDevice
  public var ollamaModel = OllamaModels.defaultTag {
    didSet { ollamaModel = OllamaModels.sanitize(ollamaModel) ?? OllamaModels.defaultTag }
  }
  public var dailyBudgetUSD = 1.0 {
    didSet { dailyBudgetUSD = Self.clamp(dailyBudgetUSD) }
  }
  private static func clamp(_ value: Double) -> Double {
    value.isFinite ? min(20, max(0.10, value)) : 1
  }
  public var bargeInEnabled = true
  public var cloudVisionEnabled = false
  public var useCloudVision: Bool { cloudVisionEnabled && effectiveBrain.provider != nil }
  public var speechRate = 1.0 {
    didSet { speechRate = Self.rate(speechRate) }
  }
  private static func rate(_ value: Double) -> Double {
    value.isFinite ? min(1.35, max(0.85, value)) : 1
  }
  public var voiceEngine = VoiceEngine.system
  public var geminiVoice = "Charon"
  public var speechLocale = SpeechLocale.defaultID {
    didSet { speechLocale = SpeechLocale.sanitize(speechLocale) }
  }
  public var voiceID = "", micUID = "", driveEnabled = false, mode: ComputerUseMode?,
    singleApp = true, timeout = 12, voiceProcessing = true, muteWhenOtherAppUsesMic = true
  public var hotkeys = HotkeyPolicy.defaults, t3Path = NSHomeDirectory() + "/.local/bin/t3"
  public var harnessKind = HarnessKind.t3
  public var harnessPath = ""
  public var customHarness: CustomHarnessConfig?
  public var tools: [LocalTool] = []
  public var projects: [Project] = []
  public var customFolders: [String: String] = [:]
  public var lockFiles: [String] = []
  enum CodingKeys: String, CodingKey {
    case checkUpdatesWeekly, lastUpdateCheck
    case harnessKind, harnessPath, customHarness
    case localFirstRouting, voiceConfirmOnWake, announceAgents, micChannel, setupVersion, controlChecked, strictLocalOnly, speechRate, bargeInEnabled, cloudVisionEnabled
    case brainChoice, ollamaModel, dailyBudgetUSD, voiceEngine, geminiVoice, speechLocale, voiceID, micUID, driveEnabled, mode,
      singleApp, timeout,
      voiceProcessing,
      muteWhenOtherAppUsesMic, hotkeys, t3Path, projects, customFolders, lockFiles, tools
  }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let def = Config()
    localFirstRouting = (try? c.decodeIfPresent(Bool.self, forKey: .localFirstRouting)) ?? false
    voiceConfirmOnWake = (try? c.decodeIfPresent(Bool.self, forKey: .voiceConfirmOnWake)) ?? false
    announceAgents = (try? c.decodeIfPresent(Bool.self, forKey: .announceAgents)) ?? false
    // A damaged value must not switch cloud access back on. Only a missing key means off.
    strictLocalOnly = c.contains(.strictLocalOnly)
      ? (try? c.decode(Bool.self, forKey: .strictLocalOnly)) ?? true : false
    checkUpdatesWeekly = (try? c.decodeIfPresent(Bool.self, forKey: .checkUpdatesWeekly)) ?? false
    lastUpdateCheck = try? c.decodeIfPresent(Date.self, forKey: .lastUpdateCheck)
    speechRate = Self.rate((try? c.decodeIfPresent(Double.self, forKey: .speechRate)) ?? 1)
    bargeInEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .bargeInEnabled)) ?? true
    cloudVisionEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .cloudVisionEnabled)) ?? false
    brainChoice = (try? c.decodeIfPresent(BrainChoice.self, forKey: .brainChoice)) ?? .appleOnDevice
    ollamaModel =
      OllamaModels.sanitize(try? c.decodeIfPresent(String.self, forKey: .ollamaModel))
      ?? OllamaModels.defaultTag
    dailyBudgetUSD = Self.clamp((try? c.decodeIfPresent(Double.self, forKey: .dailyBudgetUSD)) ?? 1)
    voiceEngine = (try? c.decodeIfPresent(VoiceEngine.self, forKey: .voiceEngine)) ?? .system
    if let voice = try? c.decodeIfPresent(String.self, forKey: .geminiVoice),
      VoiceEngine.voices.contains(voice)
    {
      geminiVoice = voice
    }
    speechLocale = SpeechLocale.sanitize(try? c.decodeIfPresent(String.self, forKey: .speechLocale))
    voiceID = (try? c.decodeIfPresent(String.self, forKey: .voiceID)) ?? def.voiceID
    setupVersion = (try? c.decodeIfPresent(Int.self, forKey: .setupVersion)) ?? 0
    controlChecked = (try? c.decodeIfPresent(Bool.self, forKey: .controlChecked)) ?? false
    let channel = (try? c.decodeIfPresent(Int.self, forKey: .micChannel)) ?? 0
    micChannel = (0...64).contains(channel) ? channel : 0
    micUID = (try? c.decodeIfPresent(String.self, forKey: .micUID)) ?? def.micUID
    driveEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .driveEnabled)) ?? def.driveEnabled
    mode = try? c.decodeIfPresent(ComputerUseMode.self, forKey: .mode)
    singleApp = (try? c.decodeIfPresent(Bool.self, forKey: .singleApp)) ?? def.singleApp
    timeout = (try? c.decodeIfPresent(Int.self, forKey: .timeout)) ?? def.timeout
    voiceProcessing =
      (try? c.decodeIfPresent(Bool.self, forKey: .voiceProcessing)) ?? def.voiceProcessing
    muteWhenOtherAppUsesMic =
      (try? c.decodeIfPresent(Bool.self, forKey: .muteWhenOtherAppUsesMic))
      ?? def.muteWhenOtherAppUsesMic
    hotkeys = (try? c.decodeIfPresent([Hotkey].self, forKey: .hotkeys)) ?? def.hotkeys
    t3Path = (try? c.decodeIfPresent(String.self, forKey: .t3Path)) ?? def.t3Path
    harnessKind = (try? c.decodeIfPresent(HarnessKind.self, forKey: .harnessKind)) ?? .t3
    harnessPath = (try? c.decodeIfPresent(String.self, forKey: .harnessPath)) ?? ""
    customHarness = try? c.decodeIfPresent(CustomHarnessConfig.self, forKey: .customHarness)
    let configured = (try? c.decodeIfPresent([LocalTool].self, forKey: .tools)) ?? []
    // Ambiguous names could select a different executable or cloud permission.
    tools = Set(configured.map(\.name)).count == configured.count ? configured : []
    projects = (try? c.decodeIfPresent([Project].self, forKey: .projects)) ?? def.projects
    customFolders = (try? c.decodeIfPresent([String: String].self, forKey: .customFolders)) ?? [:]
    lockFiles = (try? c.decodeIfPresent([String].self, forKey: .lockFiles)) ?? []
  }
  public init() {}
}
public enum ConfigStore {
  private static let file = URL(
    filePath: NSHomeDirectory() + "/Library/Application Support/Jarvis/config.json")
  public static let usageFile = file.deletingLastPathComponent().appending(path: "usage.json")
  private static let instructionsFile = file.deletingLastPathComponent().appending(path: "instructions.txt")
  static func instructions(from url: URL) -> PersonalInstructions {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return .init() }
    defer { try? handle.close() }
    return .init(String(decoding: (try? handle.read(upToCount: 65_536)) ?? Data(), as: UTF8.self))
  }
  /// Read for every request, so an edit counts right away.
  public static func instructions() -> PersonalInstructions { instructions(from: instructionsFile) }
  /// Writes the starter if there is no file. One that exists, even an empty one, is left alone.
  @discardableResult static func prepareInstructions(at url: URL) throws -> URL {
    try privateDirectory(url.deletingLastPathComponent())
    let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else {
      guard errno == EEXIST else { throw ErrorCode.unavailable }
      return url
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: Data(PersonalInstructions.starter.utf8))
    try handle.close()
    return url
  }
  @discardableResult public static func prepareInstructions() throws -> URL {
    try prepareInstructions(at: instructionsFile)
  }
  static func loadUsage(from url: URL) -> DailyUsage? {
    guard let data = try? Data(contentsOf: url),
      let usage = try? JSONDecoder().decode(DailyUsage.self, from: data),
      usage.localCount >= 0, usage.cloudCount >= 0, usage.usd >= 0
    else { return nil }
    return usage
  }
  static func privateDirectory(_ dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // Repair earlier Jarvis directories without changing arbitrary caller-supplied parents.
    if dir.lastPathComponent == "Jarvis" {
      let fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else { throw ErrorCode.unavailable }
      defer { close(fd) }
      guard fchmod(fd, 0o700) == 0 else { throw ErrorCode.unavailable }
    }
  }

  private static func writeJSON(_ value: some Encodable, to url: URL) throws {
    let dir = url.deletingLastPathComponent()
    try privateDirectory(dir)
    // Set permissions before writing any bytes, then replace the old file atomically.
    let temp = dir.appending(path: UUID().uuidString)
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw ErrorCode.unavailable }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
      try handle.write(contentsOf: JSONEncoder().encode(value))
      try handle.close()
      guard rename(temp.path, url.path) == 0 else { throw ErrorCode.unavailable }
    } catch {
      try? FileManager.default.removeItem(at: temp)
      throw error
    }
  }

  static func saveUsage(_ usage: DailyUsage, to url: URL) throws {
    try writeJSON(usage, to: url)
  }
  static func save(_ config: Config, to url: URL) throws {
    try writeJSON(config, to: url)
  }
  public static func load() -> Config {
    guard let data = try? Data(contentsOf: file),
      var c = try? JSONDecoder().decode(Config.self, from: data)
    else { return Config() }
    if c.hotkeys.count != 3 || !c.hotkeys.allSatisfy(HotkeyPolicy.valid)
      || Set(c.hotkeys).count != 3
    {
      c.hotkeys = HotkeyPolicy.defaults
    }
    c.timeout = min(PendingAction.longestTimeout, max(8, c.timeout))
    return c
  }
  public static func save(_ config: Config) throws {
    try save(config, to: file)
  }
}
