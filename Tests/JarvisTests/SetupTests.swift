import Foundation
import Testing

@testable import JarvisCore

struct SetupPolicyTests {
  private let voice: Set<Permission> = [.microphone, .speechRecognition]
  private let everything: Set<Permission> = [
    .microphone, .speechRecognition, .screenRecording, .accessibility, .inputMonitoring,
  ]
  private func config(_ mode: ComputerUseMode?, setup: Int = 0) -> Config {
    var c = Config()
    c.mode = mode
    c.driveEnabled = mode == .drive
    c.setupVersion = setup
    c.controlChecked = setup > 0
    return c
  }

  @Test func aNewInstallStartsWithOptionalFeaturesOff() {
    let fresh = Config()
    #expect(fresh.needsSetup && fresh.mode == nil && fresh.activeMode == nil)
    #expect(!fresh.driveEnabled && !fresh.cloudVisionEnabled && !fresh.voiceConfirmOnWake)
    #expect(SetupPolicy.steps(fresh) == [.permissions, .voice, .agenda, .computerUse, .finish])
  }

  @Test func savedDriveWaitsForTheReviewAndKeepsItsSettings() throws {
    let old = #"{"mode":"drive","driveEnabled":true,"cloudVisionEnabled":true,"brainChoice":"claudeHaiku"}"#
    let saved = try JSONDecoder().decode(Config.self, from: Data(old.utf8))
    #expect(saved.needsSetup && saved.mode == .drive && saved.driveEnabled && saved.cloudVisionEnabled)
    #expect(saved.activeMode == nil)
    #expect(config(.background).activeMode == nil)
    // Modes that never click or type keep working.
    for mode: ComputerUseMode in [.dryRun, .guide] { #expect(config(mode).activeMode == mode) }
    for mode: ComputerUseMode in [.dryRun, .guide, .background, .drive] {
      #expect(config(mode, setup: SetupPolicy.version).activeMode == mode)
    }
  }

  @Test func eachStepWaitsForWhatItNeeds() {
    var progress = SetupProgress()
    var c = config(nil)
    #expect(!SetupPolicy.canContinue(.permissions, c, progress))
    progress.grants = [.microphone]
    #expect(!SetupPolicy.canContinue(.permissions, c, progress))
    progress.grants = voice
    #expect(SetupPolicy.canContinue(.permissions, c, progress))
    progress.onDeviceSpeech = false
    #expect(!SetupPolicy.canContinue(.permissions, c, progress))
    progress.onDeviceSpeech = true
    // Sound checks help but never trap anyone.
    #expect(SetupPolicy.canContinue(.voice, c, progress))
    #expect(SetupPolicy.canContinue(.computerUse, c, progress))
    c = config(.guide)
    #expect(!SetupPolicy.canContinue(.computerUse, c, progress))
    progress.grants = voice.union([.screenRecording])
    #expect(SetupPolicy.canContinue(.computerUse, c, progress))
    #expect(!SetupPolicy.steps(c).contains(.control))
  }

  @Test func controlNeedsAWorkingStop() {
    for mode: ComputerUseMode in [.background, .drive] {
      let c = config(mode)
      #expect(SetupPolicy.steps(c)
        == [.permissions, .voice, .agenda, .computerUse, .control, .finish])
      var progress = SetupProgress()
      progress.grants = everything
      #expect(!SetupPolicy.canContinue(.control, c, progress))
      progress.monitorActive = true
      #expect(!SetupPolicy.canContinue(.control, c, progress))
      progress.sawDoubleEsc = true
      #expect(SetupPolicy.canContinue(.control, c, progress))
      for missing in everything {
        var partial = progress
        partial.grants.remove(missing)
        #expect(!SetupPolicy.controlReady(c, partial))
      }
    }
  }

  @Test func finishingSavesTheReviewAndOnlyKeepsAReadyDrive() {
    var progress = SetupProgress()
    progress.grants = everything
    progress.monitorActive = true
    progress.sawDoubleEsc = true
    let done = SetupPolicy.finish(config(.drive), progress)
    #expect(!done.needsSetup && done.activeMode == .drive && done.driveEnabled)
    progress.sawDoubleEsc = false
    for mode: ComputerUseMode in [.drive, .background] {
      let held = SetupPolicy.finish(config(mode), progress)
      #expect(!held.needsSetup && held.mode == .dryRun && !held.driveEnabled)
    }
    #expect(SetupPolicy.finish(config(nil), SetupProgress()).mode == nil)
    #expect(SetupPolicy.finish(config(.guide), SetupProgress()).mode == .guide)
  }

  // Someone can finish a voice-only setup and turn Drive on in Settings weeks later.
  @Test func turningOnControlLaterStillNeedsTheStopTest() {
    var c = SetupPolicy.finish(config(nil), SetupProgress())
    #expect(!c.needsSetup && !c.controlChecked)
    for mode: ComputerUseMode in [.background, .drive] {
      c.mode = mode
      c.driveEnabled = mode == .drive
      #expect(c.needsSetup && c.activeMode == nil)
    }
    for mode: ComputerUseMode in [.dryRun, .guide] {
      c.mode = mode
      #expect(!c.needsSetup && c.activeMode == mode)
    }
    // Once checked, switching modes does not ask again.
    var progress = SetupProgress()
    progress.grants = everything
    progress.monitorActive = true
    progress.sawDoubleEsc = true
    var done = SetupPolicy.finish(config(.background), progress)
    done.mode = .dryRun
    done = SetupPolicy.finish(done, SetupProgress())
    done.mode = .drive
    #expect(!done.needsSetup && done.activeMode == .drive)
  }

  @Test func movingThroughStepsFollowsTheChosenMode() {
    let c = config(.drive), off = config(nil)
    #expect(SetupPolicy.next(after: .computerUse, c) == .control)
    #expect(SetupPolicy.next(after: .computerUse, off) == .finish)
    #expect(SetupPolicy.next(after: .finish, c) == nil)
    #expect(SetupPolicy.previous(before: .finish, off) == .computerUse)
    #expect(SetupPolicy.previous(before: .permissions, c) == nil)
    // The mode can change while its own step is on screen.
    #expect(SetupPolicy.next(after: .control, off) == .finish)
    #expect(SetupPolicy.previous(before: .control, off) == .computerUse)
  }

  @Test func everyStepNamesOneThingToDoNext() {
    var progress = SetupProgress()
    func next(_ step: SetupStep, _ c: Config) -> SetupTask? { SetupPolicy.task(step, c, progress) }
    let off = config(nil), drive = config(.drive)
    #expect(next(.permissions, off) == .allow(.microphone))
    progress.grants = [.microphone]
    #expect(next(.permissions, off) == .allow(.speechRecognition))
    progress.grants = voice
    progress.onDeviceSpeech = false
    #expect(next(.permissions, off) == .waitForSpeech)
    progress.onDeviceSpeech = true
    #expect(next(.permissions, off) == nil)
    #expect(next(.voice, off) == .sayWake)
    progress.heardWake = true
    #expect(next(.voice, off) == .pushToTalk)
    progress.usedPushToTalk = true
    #expect(next(.voice, off) == nil)
    #expect(next(.computerUse, off) == nil)
    #expect(next(.computerUse, drive) == .allow(.screenRecording))
    progress.grants.insert(.screenRecording)
    #expect(next(.computerUse, drive) == nil)
    #expect(next(.control, drive) == .allow(.accessibility))
    progress.grants.insert(.accessibility)
    #expect(next(.control, drive) == .allow(.inputMonitoring))
    progress.grants.insert(.inputMonitoring)
    #expect(next(.control, drive) == .waitForMonitor)
    progress.monitorActive = true
    #expect(next(.control, drive) == .pressEsc)
    progress.sawDoubleEsc = true
    #expect(next(.control, drive) == nil)
    #expect(next(.finish, drive) == nil)
  }

  // Continue and the prompt must never disagree, or someone gets stuck without knowing why.
  @Test func aLockedContinueAlwaysSaysWhatIsMissing() {
    let permissions: [Permission] = [.microphone, .speechRecognition, .screenRecording,
      .accessibility, .inputMonitoring]
    for mode: ComputerUseMode? in [nil, .dryRun, .guide, .background, .drive] {
      let c = config(mode)
      for bits in 0..<(1 << 8) {
        var progress = SetupProgress()
        progress.grants = Set(permissions.indices.filter { bits & (1 << $0) != 0 }.map { permissions[$0] })
        progress.onDeviceSpeech = bits & 32 != 0
        progress.monitorActive = bits & 64 != 0
        progress.sawDoubleEsc = bits & 128 != 0
        for step in SetupPolicy.steps(c) where step != .voice {
          let locked = !SetupPolicy.canContinue(step, c, progress)
          #expect(locked == (SetupPolicy.task(step, c, progress) != nil))
        }
      }
    }
  }

  @Test func theReviewIsRememberedAndADamagedValueAsksAgain() throws {
    func decode(_ json: String) throws -> Config {
      try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }
    let done = config(.drive, setup: SetupPolicy.version)
    #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(done)) == done)
    for bad in ["\"1\"", "null", "true", "-4"] {
      #expect(try decode(#"{"mode":"drive","driveEnabled":true,"setupVersion":"# + bad + "}").needsSetup)
    }
  }
}
