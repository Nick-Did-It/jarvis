import Foundation

public enum SetupStep: Int, CaseIterable, Sendable {
  case permissions, voice, agenda, computerUse, control, finish
}

/// What the setup window has seen working on this Mac. Nothing here is saved.
public struct SetupProgress: Equatable, Sendable {
  public var grants = Set<Permission>()
  public var onDeviceSpeech = true
  public var heardWake = false, usedPushToTalk = false
  public var monitorActive = false, sawEsc = false, sawDoubleEsc = false
  public init() {}
}

/// The one thing a person should do next on a setup page.
public enum SetupTask: Equatable, Sendable {
  case allow(Permission)
  case waitForSpeech, sayWake, pushToTalk, waitForMonitor, pressEsc
}

public enum SetupPolicy {
  /// Raise this only when people must review a new permission or approval rule.
  public static let version = 1

  public static func steps(_ config: Config) -> [SetupStep] {
    SetupStep.allCases.filter { $0 != .control || config.mode?.postsInput == true }
  }
  public static func next(after step: SetupStep, _ config: Config) -> SetupStep? {
    steps(config).first { $0.rawValue > step.rawValue }
  }
  public static func previous(before step: SetupStep, _ config: Config) -> SetupStep? {
    steps(config).last { $0.rawValue < step.rawValue }
  }
  public static func canContinue(_ step: SetupStep, _ config: Config, _ progress: SetupProgress)
    -> Bool
  {
    switch step {
    case .permissions:
      return progress.onDeviceSpeech && requiredPermissions(nil).isSubset(of: progress.grants)
    case .voice, .agenda, .finish: return true
    case .computerUse:
      // Background and Drive ask for the rest on their own step.
      return config.mode == nil || progress.grants.contains(.screenRecording)
    case .control: return controlReady(config, progress)
    }
  }
  /// Nil means the page is done. Every page except the optional sound check stays locked until then.
  public static func task(_ step: SetupStep, _ config: Config, _ progress: SetupProgress)
    -> SetupTask?
  {
    func missing(_ permissions: [Permission]) -> SetupTask? {
      permissions.first { !progress.grants.contains($0) }.map(SetupTask.allow)
    }
    switch step {
    case .permissions:
      return missing([.microphone, .speechRecognition])
        ?? (progress.onDeviceSpeech ? nil : .waitForSpeech)
    case .voice:
      return !progress.heardWake ? .sayWake : !progress.usedPushToTalk ? .pushToTalk : nil
    case .computerUse: return config.mode == nil ? nil : missing([.screenRecording])
    case .control:
      return missing([
        .accessibility, .inputMonitoring, .screenRecording, .microphone, .speechRecognition,
      ]) ?? (!progress.monitorActive ? .waitForMonitor : !progress.sawDoubleEsc ? .pressEsc : nil)
    case .agenda, .finish: return nil
    }
  }
  /// Jarvis may click or type only after the person has seen double-Esc stop it.
  public static func controlReady(_ config: Config, _ progress: SetupProgress) -> Bool {
    requiredPermissions(config.mode).isSubset(of: progress.grants)
      && progress.monitorActive && progress.sawDoubleEsc
  }
  public static func finish(_ config: Config, _ progress: SetupProgress) -> Config {
    var done = config
    done.setupVersion = version
    if config.mode?.postsInput == true {
      done.controlChecked = controlReady(config, progress)
      if !done.controlChecked {
        done.mode = .dryRun
        done.driveEnabled = false
      }
    }
    return done
  }
}
extension ComputerUseMode {
  public var postsInput: Bool { self == .background || self == .drive }
}
extension Config {
  /// Turning on Background or Drive later brings setup back until the stop has been tested.
  public var needsSetup: Bool {
    setupVersion < SetupPolicy.version || (mode?.postsInput == true && !controlChecked)
  }
  /// The mode Jarvis may use right now. Background and Drive wait for setup.
  public var activeMode: ComputerUseMode? {
    needsSetup && mode?.postsInput == true ? nil : mode
  }
}
