import Foundation

public enum BrainChoice: String, Codable, CaseIterable, Sendable {
  case appleOnDevice, ollamaQwen, claudeHaiku, geminiFlash

  public var name: String {
    switch self {
    case .appleOnDevice: "Apple On-Device"
    case .ollamaQwen: "Ollama Qwen 3.5 9B"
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

public struct Config: Codable, Equatable, Sendable {
  public var localFirstRouting = false
  public var strictLocalOnly = false
  public var effectiveBrain: BrainChoice { strictLocalOnly ? .appleOnDevice : brainChoice }
  public var effectiveVoice: VoiceEngine { strictLocalOnly ? .system : voiceEngine }
  public var effectiveTools: [LocalTool] { strictLocalOnly ? tools.map(\.localOnly) : tools }
  public var useLocalFirst: Bool { localFirstRouting && effectiveBrain.provider != nil }
  public var brainChoice = BrainChoice.appleOnDevice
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
    case harnessKind, harnessPath, customHarness
    case localFirstRouting, strictLocalOnly, speechRate, bargeInEnabled, cloudVisionEnabled
    case brainChoice, dailyBudgetUSD, voiceEngine, geminiVoice, voiceID, micUID, driveEnabled, mode,
      singleApp, timeout,
      voiceProcessing,
      muteWhenOtherAppUsesMic, hotkeys, t3Path, projects, customFolders, lockFiles, tools
  }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let def = Config()
    localFirstRouting = (try? c.decodeIfPresent(Bool.self, forKey: .localFirstRouting)) ?? false
    strictLocalOnly = (try? c.decodeIfPresent(Bool.self, forKey: .strictLocalOnly)) ?? false
    speechRate = Self.rate((try? c.decodeIfPresent(Double.self, forKey: .speechRate)) ?? 1)
    bargeInEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .bargeInEnabled)) ?? true
    cloudVisionEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .cloudVisionEnabled)) ?? false
    brainChoice = (try? c.decodeIfPresent(BrainChoice.self, forKey: .brainChoice)) ?? .appleOnDevice
    dailyBudgetUSD = Self.clamp((try? c.decodeIfPresent(Double.self, forKey: .dailyBudgetUSD)) ?? 1)
    voiceEngine = (try? c.decodeIfPresent(VoiceEngine.self, forKey: .voiceEngine)) ?? .system
    if let voice = try? c.decodeIfPresent(String.self, forKey: .geminiVoice),
      VoiceEngine.voices.contains(voice)
    {
      geminiVoice = voice
    }
    voiceID = try c.decodeIfPresent(String.self, forKey: .voiceID) ?? def.voiceID
    micUID = try c.decodeIfPresent(String.self, forKey: .micUID) ?? def.micUID
    driveEnabled = try c.decodeIfPresent(Bool.self, forKey: .driveEnabled) ?? def.driveEnabled
    mode = try c.decodeIfPresent(ComputerUseMode.self, forKey: .mode)
    singleApp = try c.decodeIfPresent(Bool.self, forKey: .singleApp) ?? def.singleApp
    timeout = try c.decodeIfPresent(Int.self, forKey: .timeout) ?? def.timeout
    voiceProcessing =
      try c.decodeIfPresent(Bool.self, forKey: .voiceProcessing) ?? def.voiceProcessing
    muteWhenOtherAppUsesMic =
      try c.decodeIfPresent(Bool.self, forKey: .muteWhenOtherAppUsesMic)
      ?? def.muteWhenOtherAppUsesMic
    hotkeys = try c.decodeIfPresent([Hotkey].self, forKey: .hotkeys) ?? def.hotkeys
    t3Path = try c.decodeIfPresent(String.self, forKey: .t3Path) ?? def.t3Path
    harnessKind = try c.decodeIfPresent(HarnessKind.self, forKey: .harnessKind) ?? .t3
    harnessPath = try c.decodeIfPresent(String.self, forKey: .harnessPath) ?? ""
    customHarness = try? c.decodeIfPresent(CustomHarnessConfig.self, forKey: .customHarness)
    let configured = (try? c.decodeIfPresent([LocalTool].self, forKey: .tools)) ?? []
    // Ambiguous names could select a different executable or cloud permission.
    tools = Set(configured.map(\.name)).count == configured.count ? configured : []
    projects = try c.decodeIfPresent([Project].self, forKey: .projects) ?? def.projects
    customFolders = (try? c.decodeIfPresent([String: String].self, forKey: .customFolders)) ?? [:]
    lockFiles = (try? c.decodeIfPresent([String].self, forKey: .lockFiles)) ?? []
  }
  public init() {}
}
public enum ConfigStore {
  private static let file = URL(
    filePath: NSHomeDirectory() + "/Library/Application Support/Jarvis/config.json")
  public static let usageFile = file.deletingLastPathComponent().appending(path: "usage.json")
  static func loadUsage(from url: URL) -> DailyUsage? {
    guard let data = try? Data(contentsOf: url),
      let usage = try? JSONDecoder().decode(DailyUsage.self, from: data),
      usage.localCount >= 0, usage.cloudCount >= 0, usage.usd >= 0
    else { return nil }
    return usage
  }
  static func saveUsage(_ usage: DailyUsage, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(usage).write(to: url, options: .atomic)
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
    c.timeout = min(20, max(8, c.timeout))
    return c
  }
  public static func save(_ config: Config) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(config).write(to: file, options: .atomic)
  }
}
