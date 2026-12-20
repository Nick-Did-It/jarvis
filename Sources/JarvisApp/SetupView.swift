import JarvisControl
import JarvisCore
import SwiftUI

extension ComputerUseMode {
  var label: String {
    switch self {
    case .dryRun: "Dry-run"
    case .guide: "Guide"
    case .background: "Background"
    case .drive: "Drive"
    }
  }
}
extension AppModel {
  var setupProgress: SetupProgress {
    var progress = setup
    progress.grants = grants
    progress.onDeviceSpeech = speechAvailable
    progress.monitorActive = inputMonitorActive
    return progress
  }
  var controlPaused: Bool { config.mode != nil && config.activeMode == nil }
  func finishSetup() {
    config = SetupPolicy.finish(config, setupProgress)
    // Closing the window can drop the view's own change handler, so save here.
    save?()
    closeSettings?()
  }
}

/// Settings and setup share one window and one save path.
struct SettingsRoot: View {
  @ObservedObject var m: AppModel
  var body: some View {
    Group {
      if let step = m.setupStep { SetupView(m: m, step: step) } else { SettingsView(m: m) }
    }
    .frame(minWidth: 520, idealWidth: 580, minHeight: 420, idealHeight: 680)
    .onChange(of: m.config) { old, new in
      // A background timestamp save must not interrupt an active voice turn.
      var previous = old
      previous.lastUpdateCheck = new.lastUpdateCheck
      if previous != new { m.save?() }
    }
  }
}

struct SetupView: View {
  @ObservedObject var m: AppModel
  let step: SetupStep

  var body: some View {
    let steps = SetupPolicy.steps(m.config)
    VStack(spacing: 0) {
      Form {
        Section {
          Text(title).font(.title2.bold())
          Text(intro).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } header: {
          Text("Step \((steps.firstIndex(of: step) ?? 0) + 1) of \(steps.count)")
        }
        content
      }.formStyle(.grouped)
      Divider()
      HStack {
        Button("Finish later") { m.closeSettings?() }
        Spacer()
        if let previous = SetupPolicy.previous(before: step, m.config) {
          Button("Back") { m.setupStep = previous }
        }
        if let next = SetupPolicy.next(after: step, m.config) {
          Button("Continue") { m.setupStep = next }
            .buttonStyle(.borderedProminent)
            .disabled(!SetupPolicy.canContinue(step, m.config, m.setupProgress))
        } else {
          Button("Finish") { m.finishSetup() }.buttonStyle(.borderedProminent)
        }
      }.padding()
    }
  }

  private var title: String {
    switch step {
    case .permissions: "Set up Jarvis"
    case .voice: "Check your microphone"
    case .computerUse: "Computer Use (optional)"
    case .control: "Before Jarvis can click or type"
    case .finish: "Ready"
    }
  }
  private var intro: String {
    switch step {
    case .permissions:
      "Jarvis needs two permissions to listen. Everything else is optional and stays off until you turn it on."
    case .voice: "Speak normally. The bar should move as you talk."
    case .computerUse:
      "Jarvis can look at a window and point things out, or click and type for you. Leave this off if you only want voice."
    case .control:
      m.controlPaused
        ? "\(m.config.mode?.label ?? "Drive") is paused until this page is done. Your saved settings have not changed."
        : "You can always take over by moving the mouse, or stop everything by pressing Esc twice."
    case .finish: "Here is what is on. You can change any of it in Settings."
    }
  }

  @ViewBuilder private var content: some View {
    switch step {
    case .permissions: permissions
    case .voice: voice
    case .computerUse: computerUse
    case .control: control
    case .finish: summary
    }
  }

  @ViewBuilder private var permissions: some View {
    Section {
      grant(.microphone, "Microphone",
        "Hears the wake word and your requests. Audio stays in memory on this Mac. Jarvis never saves or uploads it.")
      grant(.speechRecognition, "Speech Recognition",
        "Turns your words into text with Apple's on-device model.")
    } footer: {
      Text("If macOS does not ask, Jarvis opens System Settings. Turn Jarvis on there and come back.")
    }
    if m.grants.contains(.speechRecognition) && !m.speechAvailable {
      Section {
        warning("On-device speech is not ready for US English. Turn on Dictation in System Settings → Keyboard and wait for the download to finish.")
      }
    }
  }

  @ViewBuilder private var voice: some View {
    Section {
      MicPicker(m: m)
      MicMeterBar(meter: m.micMeter)
      if m.micChannels > 1 {
        caption("This mic has \(m.micChannels) inputs. If the bar stays still, pick the channel your mic is plugged into.")
      }
    }
    Section("Try both ways to talk") {
      check("Say “Hey Jarvis”", m.setup.heardWake)
      HStack {
        check("Use push-to-talk", m.setup.usedPushToTalk)
        Button("Talk now") { m.talk?() }.disabled(m.state.isMuted)
      }
      caption(m.activePTT)
      if m.state.isMuted { warning(m.caption) }
    }
    Section("How you approve things") {
      Text(m.config.voiceConfirmOnWake
        ? "You let a spoken yes approve “Hey Jarvis” requests. A video or another person can say it too. You can turn that off in Settings → Speech. Payments always need a click."
        : "After “Hey Jarvis”, approving anything takes a click, because a video or another person can say it too. After push-to-talk you can say “confirm”. Payments always need a click.")
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var computerUse: some View {
    Section {
      Picker("Computer Use", selection: Binding(
        get: { m.config.mode },
        set: { mode in
          var config = m.config
          config.mode = mode
          config.driveEnabled = mode == .drive
          m.config = config
        })) {
        Text("Off").tag(ComputerUseMode?.none)
        ForEach([ComputerUseMode.dryRun, .guide, .background, .drive], id: \.self) {
          Text($0.label).tag(Optional($0))
        }
      }.pickerStyle(.radioGroup)
      caption(modeDescription)
    }
    if m.config.mode != nil {
      Section {
        grant(.screenRecording, "Screen & System Audio Recording",
          "Lets Jarvis see the window you ask about. macOS asks you to quit and reopen Jarvis after you allow it. Setup opens again on its own.")
      }
      if let provider = m.config.effectiveBrain.provider {
        Section {
          Toggle("Cloud Vision", isOn: $m.config.cloudVisionEnabled)
          caption("Sends a picture of the window to \(provider) for each step, with detected password fields blacked out. Anything else on screen can be included. Each step counts toward your daily cap.")
        }
      }
    }
  }
  private var modeDescription: String {
    switch m.config.mode {
    case nil: "Jarvis answers, opens apps and sites, and works with your coding agents."
    case .dryRun: "Shows what it would do and never clicks or types."
    case .guide: "Points at controls and explains them. You do the clicking."
    case .background: "Presses buttons and scrolls through Accessibility without moving your cursor."
    case .drive: "Uses your real mouse and keyboard. Risky actions ask first."
    }
  }

  @ViewBuilder private var control: some View {
    Section {
      grant(.accessibility, "Accessibility", "Finds buttons and password fields, and presses the ones you approve.")
      grant(.inputMonitoring, "Input Monitoring", "Notices your mouse, keys and Esc, so you can always stop Jarvis.")
    } footer: {
      if m.canEnableDrive && !m.inputMonitorActive {
        Text("Both are allowed, but the Esc monitor is not running yet. Quit and reopen Jarvis. Setup opens again on its own.")
      }
    }
    Section("Test the emergency stop") {
      if m.setup.sawDoubleEsc && m.inputMonitorActive {
        check("It works. Pressing Esc twice always stops Jarvis.", true)
      } else if m.canEnableDrive {
        HStack(spacing: 14) {
          Text("esc").font(.title3.weight(.semibold)).frame(width: 58, height: 44)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.tertiary))
          VStack(alignment: .leading, spacing: 3) {
            Text("Press the Esc key on your keyboard twice, quickly").font(.headline)
              .fixedSize(horizontal: false, vertical: true)
            caption(!m.inputMonitorActive ? "Starting the Esc monitor…"
              : m.setup.sawEsc ? "Jarvis saw one press. Try two within a second."
              : "Continue unlocks as soon as Jarvis sees it.")
          }
        }
      } else {
        caption("Allow both permissions above first.")
      }
    }
    Section {
      caption("Not ready for Drive? Jarvis can show you what it would do without clicking or typing. You can turn Drive on later.")
      Button("Skip this and use Dry-run") {
        var config = m.config
        config.mode = .dryRun
        config.driveEnabled = false
        m.config = config
        m.setupStep = .finish
      }
    }
  }

  @ViewBuilder private var summary: some View {
    Section {
      LabeledContent("Voice", value: m.state.isMuted ? "Paused" : "Listening for “Hey Jarvis”")
      LabeledContent("Computer Use", value: m.config.mode?.label ?? "Off")
      if m.config.mode != nil {
        LabeledContent("Cloud Vision", value: m.config.useCloudVision ? "On" : "Off")
      }
      LabeledContent("Wake-word approvals",
        value: m.config.voiceConfirmOnWake ? "Click or spoken yes" : "Click only")
    }
    Section("Try saying") {
      Text("“Hey Jarvis, what time is it?”")
      Text("“Hey Jarvis, open Notes.”")
    }
  }

  private func caption(_ text: String) -> some View {
    Text(text).font(.caption).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
  private func warning(_ text: String) -> some View {
    Text(text).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
  }
  private func check(_ label: String, _ done: Bool) -> some View {
    // A plain circle looks like something to click. These wait for the person to do it.
    Label(label, systemImage: done ? "checkmark.circle.fill" : "circle.dotted")
      .foregroundStyle(done ? Color.green : .primary)
      .accessibilityValue(done ? "Done" : "Not done")
      .frame(maxWidth: .infinity, alignment: .leading)
  }
  private func grant(_ permission: Permission, _ label: String, _ reason: String) -> some View {
    HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 3) {
        Text(label)
        caption(reason)
      }
      Spacer()
      if m.grants.contains(permission) {
        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
      } else {
        Button("Allow…") { m.grant?(permission) }
      }
    }
  }
}
