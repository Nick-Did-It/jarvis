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
      prompt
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

  private var task: SetupTask? { SetupPolicy.task(step, m.config, m.setupProgress) }

  /// Always on screen above Continue, so nobody has to work out why it is locked.
  private var prompt: some View {
    let tint: Color = task == nil ? .green : .accentColor
    return HStack(spacing: 12) {
      Image(systemName: task == nil ? "checkmark.circle.fill" : "hand.point.right.fill")
        .font(.title2).foregroundStyle(tint)
      VStack(alignment: .leading, spacing: 2) {
        Text(task == nil ? "NEXT" : "DO THIS NOW").font(.caption.bold()).foregroundStyle(tint)
        Text(promptText).font(.headline).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      if step == .voice && task != nil {
        Text("Optional").font(.caption).foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 20).padding(.vertical, 12)
    .background(tint.opacity(0.16))
    .overlay(alignment: .leading) { Rectangle().fill(tint).frame(width: 5) }
    .accessibilityElement(children: .combine)
  }
  private var promptText: String {
    switch task {
    case .allow(let permission):
      let name = permissionName(permission)
      return pagePermissions.contains(permission)
        ? "Click Allow next to \(name)." : "Click Back and allow \(name)."
    case .waitForSpeech: return "Turn on Dictation in System Settings → Keyboard, then wait for the download."
    case .sayWake: return "Say “Hey Jarvis” out loud."
    case .pushToTalk: return "Click Talk now and say hello."
    case .waitForMonitor: return "Starting the Esc monitor. If this does not change, quit and reopen Jarvis."
    case .pressEsc:
      return m.setup.sawEsc
        ? "Jarvis saw one press. Press Esc twice within a second."
        : "Press the Esc key on your keyboard twice, quickly."
    case nil:
      if step == .finish { return "You are set up. Click Finish." }
      if step == .agenda { return "Allow what you want to use, or neither. Then click Continue." }
      if step == .computerUse && m.config.mode == nil {
        return "Pick what Jarvis may do, or leave it off. Then click Continue."
      }
      return "Done. Click Continue."
    }
  }
  private var pagePermissions: [Permission] {
    switch step {
    case .permissions: [.microphone, .speechRecognition]
    case .agenda: [.reminders, .calendar]
    case .computerUse: [.screenRecording]
    case .control: [.accessibility, .inputMonitoring]
    default: []
    }
  }
  private func permissionName(_ permission: Permission) -> String {
    switch permission {
    case .microphone: "Microphone"
    case .speechRecognition: "Speech Recognition"
    case .screenRecording: "Screen & System Audio Recording"
    case .accessibility: "Accessibility"
    case .inputMonitoring: "Input Monitoring"
    case .calendar: "Calendar"
    case .reminders: "Reminders"
    }
  }

  private var title: String {
    switch step {
    case .permissions: "Set up Jarvis"
    case .voice: "Check your microphone"
    case .agenda: "Reminders and Calendar (optional)"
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
    case .agenda:
      "Say “remind me to call Sam tomorrow at 3 pm” or “what's on my calendar”. Skip this if you don't want it."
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
    case .agenda: agenda
    case .computerUse: computerUse
    case .control: control
    case .finish: summary
    }
  }

  @ViewBuilder private var permissions: some View {
    Section {
      grant(.microphone,
        "Hears the wake word and your requests. Audio stays in memory on this Mac. Jarvis never saves or uploads it.")
      grant(.speechRecognition,
        "Turns your words into text with Apple's on-device model.")
    } footer: {
      Text("If macOS does not ask, Jarvis opens System Settings. Turn Jarvis on there and come back.")
    }
    Section {
      SpeechLocalePicker(m: m)
    }
    if m.grants.contains(.speechRecognition) && !m.speechAvailable {
      Section {
        warning(
          "On-device speech is not ready for \(SpeechLocale.displayName(m.config.speechLocale)). Turn on Dictation in System Settings → Keyboard and wait for the download to finish."
        )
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
      point(check("Say “Hey Jarvis”", m.setup.heardWake), at: .sayWake)
      point(
        HStack {
          check("Use push-to-talk", m.setup.usedPushToTalk)
          Button("Talk now") { m.talk?() }.disabled(m.state.isMuted)
        }, at: .pushToTalk)
      caption(m.activePTT)
      if !m.typingKey.isEmpty { caption("Rather type? Press \(m.typingKey), or choose Type to Jarvis in the menu.") }
      if m.state.isMuted { warning(m.caption) }
    }
    Section("How you approve things") {
      Text(m.config.voiceConfirmOnWake
        ? "You let a spoken yes approve requests. A video or another person can say it too. You can turn that off in Settings → Speech. Payments and anything said on an open call always need the Confirm button."
        : "After “Hey Jarvis”, approving anything takes the Confirm button, because a video or another person can say yes too. After push-to-talk you can say “yes”. To approve by voice every time, turn on spoken approval in Settings → Speech. Payments always need the button.")
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var agenda: some View {
    Section {
      grant(.reminders, "Reads what is due when you ask, and adds a reminder after you approve it.")
      grant(.calendar, "Reads your events when you ask, and adds one after you approve it.")
    } footer: {
      Text("macOS only offers full access for reading. Jarvis never edits, deletes or sends invitations. Titles and times stay on this Mac and out of cloud requests. Jarvis says them aloud, so people nearby can hear.")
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
        grant(.screenRecording,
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
      grant(.accessibility, "Finds buttons and password fields, and presses the ones you approve.")
      grant(.inputMonitoring, "Notices your mouse, keys and Esc, so you can always stop Jarvis.")
    } footer: {
      if m.canEnableDrive && !m.inputMonitorActive {
        Text("Both are allowed, but the Esc monitor is not running yet. Quit and reopen Jarvis. Setup opens again on its own.")
      }
    }
    Section("Test the emergency stop") {
      if m.setup.sawDoubleEsc && m.inputMonitorActive {
        check("It works. Pressing Esc twice always stops Jarvis.", true)
      } else if m.canEnableDrive {
        point(HStack(spacing: 14) {
          Text("esc").font(.title3.weight(.semibold)).frame(width: 58, height: 44)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.tertiary))
          VStack(alignment: .leading, spacing: 3) {
            Text("Press the Esc key on your keyboard twice, quickly").font(.headline)
              .fixedSize(horizontal: false, vertical: true)
            caption(m.inputMonitorActive
              ? "Continue unlocks as soon as Jarvis sees it." : "Starting the Esc monitor…")
          }
        }, at: .pressEsc)
      } else {
        caption("Allow both permissions above first.")
      }
    }
    Section {
      caption("Not ready for \(m.config.mode?.label ?? "Drive")? Jarvis can show you what it would do without clicking or typing. You can turn it on later.")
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
      LabeledContent("Reminders", value: m.grants.contains(.reminders) ? "On" : "Off")
      LabeledContent("Calendar", value: m.grants.contains(.calendar) ? "On" : "Off")
      LabeledContent("Computer Use", value: m.config.mode?.label ?? "Off")
      if m.config.mode != nil {
        LabeledContent("Cloud Vision", value: m.config.useCloudVision ? "On" : "Off")
      }
      LabeledContent("Wake-word approvals",
        value: m.config.voiceConfirmOnWake ? "Spoken yes or button" : "Button only")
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
  /// Tints the row the prompt is talking about and puts a pointer in front of it.
  private func point(_ row: some View, at target: SetupTask) -> some View {
    let active = task == target
    return HStack(spacing: 10) {
      if active { Image(systemName: "arrow.right").bold().foregroundStyle(Color.accentColor) }
      row
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(8)
    .background(Color.accentColor.opacity(active ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 8))
    .padding(-8)
  }
  private func grant(_ permission: Permission, _ reason: String) -> some View {
    point(HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 3) {
        Text(permissionName(permission))
        caption(reason)
      }
      Spacer()
      if m.grants.contains(permission) {
        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
      } else {
        Button("Allow…") { m.grant?(permission) }
      }
    }, at: .allow(permission))
  }
}
