import JarvisAudio
import JarvisBrain
import JarvisControl
import JarvisCore
import SwiftUI

@MainActor final class MicMeterModel: ObservableObject {
  @Published var level: Float = 0
}
@MainActor final class AppModel: ObservableObject {
  @Published var state = AudioState.muted(.permissionMissing)
  @Published var caption = "Starting"
  @Published var bubble = Bubble()
  /// Words from thinking out loud that have not gone anywhere yet. Memory only.
  @Published var thought = ""
  @Published var onCall = false
  /// The typing box. Its words stay in memory until they are sent or the session is cleared.
  @Published var typing = false
  @Published var draft = ""
  @Published var typedBusy = false  // a typed request is being answered
  @Published var typingKey = ""
  var typedText: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
  var startTyping: (() -> Void)?, stopTyping: (() -> Void)?, submitTyped: (() -> Void)?
  /// Esc in the panel. False when the event tap has already counted the same press.
  var escape: (() -> Bool)?
  @Published var problem = ""
  @Published var lastNotice = ""
  @Published var timerNotice = ""
  @Published var activePTT = ""
  @Published var activeMic = ""
  @Published var activeChannels = 1
  var micChannels: Int { mics.first { $0.id == config.micUID }?.channels ?? activeChannels }
  let micMeter = MicMeterModel()
  @Published var warning = ""
  @Published var voiceWarning = ""
  @Published var countdown = 0
  @Published var confirmingQuit = false
  @Published var pending: PendingAction?
  @Published var approvalHint = ""
  @Published var loginItemState = LoginItemState.notFound
  @Published var loginItemError: String?
  @Published var config = ConfigStore.load()
  let installedVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
    as? String).flatMap(AppVersion.init) ?? AppVersion("0.3.0")!
  @Published var checkingUpdates = false
  @Published var updateStatus: UpdateStatus?
  var checkUpdates: (() -> Void)?

  @Published var instructionsStatus = ""
  func refreshInstructions() {
    let written = ConfigStore.instructions()
    let used = "\(written.text.count.formatted()) of \(PersonalInstructions.limit.formatted()) characters"
    instructionsStatus = written.isCut ? "Too long. Jarvis uses only the first \(used)."
      : written.text.isEmpty ? "Nothing in use." : used + " in use."
  }
  func editInstructions() {
    guard let file = try? ConfigStore.prepareInstructions() else {
      instructionsStatus = "Couldn’t create the file."
      return
    }
    NSWorkspace.shared.open([file], withApplicationAt: URL(filePath: "/System/Applications/TextEdit.app"),
      configuration: NSWorkspace.OpenConfiguration())
  }

  func openReleases() {
    guard !config.strictLocalOnly, case .available = updateStatus else { return }
    NSWorkspace.shared.open(CloudBrainClient.releasesPageURL)
  }

  @Published var anthropicKeyDraft = ""
  @Published var geminiKeyDraft = ""
  @Published var keyStatus = [BrainChoice: String]()
  @Published var testStatus = [BrainChoice: String]()
  private var tests = [BrainChoice: Task<Void, Never>]()
  lazy var cloud = CloudBrainClient(spend: spend)
  @Published var spent = 0.0
  @Published var routeBadge = "Local"
  @Published var todaySpendText = "$0.00"
  let spend = SpendTracker(file: ConfigStore.usageFile)
  var dismissTimers: (() -> Void)?
  var stop: (() -> Void)?
  var endCall: (() -> Void)?
  var closeBubble: (() -> Void)?
  var stayOnCall: (() -> Void)?, thinkAloud: (() -> Void)?, doneThinking: (() -> Void)?
  var canEnd: Bool { state.hasActiveTurn || onCall || typedBusy }
  var canStop: Bool {
    switch state {
    case .thinking, .speaking, .acting: true
    default: typedBusy
    }
  }
  var newChat: (() -> Void)?, restart: (() -> Void)?
  var brainStatus: String {
    let label = "Brain: " + config.effectiveBrain.name
    guard config.effectiveBrain.provider != nil || config.effectiveVoice == .gemini else {
      return label + " · Local ($0)"
    }
    return label + String(format: " · Today: $%.4f / $%.2f", spent, config.dailyBudgetUSD)
  }
  func updateSpend() {
    Task {
      let usage = await spend.usage()
      if spent != usage.usd { spent = usage.usd }
      if todaySpendText != usage.spendText { todaySpendText = usage.spendText }
    }
  }
  func resetKeys() {
    anthropicKeyDraft = ""
    geminiKeyDraft = ""
    for test in tests.values { test.cancel() }
    tests.removeAll()
    testStatus.removeAll()
  }
  func refreshKeys() {
    Task.detached(priority: .userInitiated) {
      let statuses: [(BrainChoice, String)] = [
        (.claudeHaiku, KeychainStore.status(.claudeHaiku)),
        (.geminiFlash, KeychainStore.status(.geminiFlash)),
      ]
      await MainActor.run { [weak self] in
        guard let self else { return }
        for (choice, status) in statuses { self.keyStatus[choice] = status }
      }
    }
  }
  func changeKey(_ choice: BrainChoice, value: String?) {
    tests.removeValue(forKey: choice)?.cancel()
    testStatus[choice] = nil
    do {
      if let value {
        try KeychainStore.save(value, for: choice)
      } else {
        try KeychainStore.clear(choice)
      }
      if choice == .geminiFlash { voiceWarning = "" }
      restart?()
      keyStatus[choice] = KeychainStore.status(choice)
    } catch { testStatus[choice] = "Couldn't update Keychain. Check the key and Keychain access." }
  }
  func testKey(_ choice: BrainChoice) {
    guard !config.strictLocalOnly else { return }
    testStatus[choice] = "Testing…"
    tests[choice] = Task {
      guard !Task.isCancelled, !config.strictLocalOnly else { return }
      let result = await cloud.testKey(choice)
      guard !Task.isCancelled else { return }
      testStatus[choice] = result
      tests[choice] = nil
    }
  }
  @Published var grants = Set<Permission>()
  @Published var inputMonitorActive = false
  @Published var setupStep: SetupStep?
  @Published var setup = SetupProgress()
  @Published var speechAvailable = true
  var openSetup: (() -> Void)?, closeSettings: (() -> Void)?
  var canEnableDrive: Bool { grants.isSuperset(of: [.accessibility, .inputMonitoring]) }
  let voices = EnglishVoices().voices()
  @Published private(set) var mics = [MicDevice]()
  @Published var speechLocales = [SpeechLocaleOption]()
  @Published var speechLocaleFallback = false
  var onLocalesRefreshed: (() -> Void)?
  var refreshApps: (() -> Void)?
  func refreshDevices() {
    Task {
      let devices = await Task.detached(priority: .userInitiated) {
        MicCatalog.devices()
      }.value
      if mics != devices { mics = devices }
    }
  }
  func refreshSpeechLocales() {
    Task {
      let locales = await Task.detached(priority: .userInitiated) {
        SpeechRecognizerLoop.onDeviceEnglishLocales()
      }.value
      if speechLocales != locales { speechLocales = locales }
      onLocalesRefreshed?()
    }
  }
  var toggleStudio: (() -> Void)?, mute: (() -> Void)?, talk: (() -> Void)?,
    testVoice: (() -> Void)?, settings: (() -> Void)?, save: (() -> Void)?,
    grant: ((Permission) -> Void)?, confirm: ((PendingAction.ID, ConfirmInput) -> Void)?
  var symbol: String {
    switch state {
    case .muted: return "mic.slash"
    case .speaking: return "speaker.wave.2.fill"
    case .listening where onCall: return "phone.fill"
    case .listening, .followUp: return "mic"
    default: return "waveform.circle.fill"
    }
  }
  var label: String {
    if !problem.isEmpty && state == .listening { return "Jarvis" }
    switch state {
    case .muted(.studioManual), .muted(.studioAuto): return "Studio"
    case .muted: return "Muted"
    case .capturing: return "Listening"
    case .listening: return onCall ? "On the call" : "Ready"
    case .followUp: return "Listening · \(countdown)s"
    case .thinking: return "Thinking"
    case .acting: return "Computer Use"
    case .speaking: return "Speaking"
    case .confirming: return countdown > 0 ? "Confirm · \(countdown)s" : "Confirm"
    }
  }
}
struct MicMeterBar: View {
  @ObservedObject var meter: MicMeterModel
  var body: some View {
    ProgressView(value: Double(meter.level), total: 1).tint(meter.level > 0.25 ? .green : .gray)
  }
}
private struct TimerBanner: View {
  @ObservedObject var m: AppModel
  var body: some View {
    if !m.timerNotice.isEmpty {
      HStack {
        Text(m.state.timerBanner(m.timerNotice)).bold()
        Button("Dismiss") { m.dismissTimers?() }.controlSize(.small)
      }
    }
  }
}
struct StatusView: View {
  @ObservedObject var m: AppModel
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Label("Jarvis · " + m.label, systemImage: m.symbol).font(.headline)
      if !m.config.strictLocalOnly, case .available(let version) = m.updateStatus {
        HStack {
          Text("Jarvis v\(version.description) available").font(.caption)
          Button("Open Releases…") { m.openReleases() }.controlSize(.small)
        }
      }
      Text(m.brainStatus).font(.caption).fixedSize(horizontal: false, vertical: true)
      Text(m.caption).font(.callout).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if !m.state.isMuted && !m.activeMic.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text("Mic: " + m.activeMic).font(.caption).foregroundStyle(.secondary)
          MicMeterBar(meter: m.micMeter)
        }
      }
      TimerBanner(m: m)
      if !m.state.isMuted && !m.lastNotice.isEmpty {
        Text("Last alert: " + m.lastNotice).font(.caption).foregroundStyle(.secondary)
          .lineLimit(3).fixedSize(horizontal: false, vertical: true)
      }
      if !m.warning.isEmpty {
        Text(m.warning).font(.caption).foregroundStyle(.orange)
      }
      if !m.voiceWarning.isEmpty {
        Text(m.voiceWarning).font(.caption).foregroundStyle(.orange)
      }
      if m.config.needsSetup {
        if m.controlPaused {
          Text("\(m.config.mode?.label ?? "Drive") is paused until you finish setup.")
            .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
        Button("Finish setup…") { m.openSetup?() }
      }
      Divider()
      Button(m.state.listeningActionTitle) { m.mute?() }
        .buttonStyle(.borderedProminent)
        .disabled(m.state == .muted(.permissionMissing))
      Button("Talk now") { m.talk?() }.disabled(m.state.isMuted || m.pending != nil)
      Button("Type to Jarvis" + (m.typingKey.isEmpty ? "" : " (\(m.typingKey))")) { m.startTyping?() }
      Button(m.state.isThinkingAloud ? "Done thinking" : "Think out loud") {
        if m.state.isThinkingAloud { m.doneThinking?() } else { m.thinkAloud?() }
      }.disabled(m.state.isMuted || m.pending != nil)
      Button("Stay on the call") { m.stayOnCall?() }
        .disabled(m.state.isMuted || m.pending != nil || m.onCall)
      Button("End call") { m.endCall?() }.disabled(!m.canEnd)
      Button("New chat") { m.newChat?() }
      Button("Test voice") { m.testVoice?() }.disabled(m.state.isMuted || m.pending != nil)
      Button("Toggle Studio mode (⌥S)") { m.toggleStudio?() }
      Button("Settings…") { m.settings?() }
      Divider()
      if m.confirmingQuit {
        Text("Quit Jarvis (reopen from Applications or Spotlight)")
          .font(.callout).fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("Cancel") { m.confirmingQuit = false }
          Spacer()
          Button("Quit Jarvis", role: .destructive) { NSApp.terminate(nil) }
        }
      } else {
        Button("Quit Jarvis…") { m.confirmingQuit = true }
      }
    }.padding().frame(width: 290)
  }
}
struct TypingBox: View {
  @ObservedObject var m: AppModel
  @FocusState private var focused: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .bottom) {
        TextField("Type to Jarvis", text: $m.draft, axis: .vertical)
          .lineLimit(1...6).textFieldStyle(.roundedBorder).focused($focused)
          .onSubmit { m.submitTyped?() }
          .onExitCommand { if m.escape?() != true { m.stopTyping?() } }
        Button("Send") { m.submitTyped?() }
          .disabled(m.typedText.isEmpty || m.typedText.count > AgentMessage.limit)
        Button("Close") { m.stopTyping?() }
      }.controlSize(.small)
      if m.typedText.count > AgentMessage.limit {
        Text("Over the \(AgentMessage.limit.formatted()) character limit.").foregroundStyle(.orange)
      } else {
        Text("Return sends, Esc closes. Answers stay on screen without a sound.").foregroundStyle(.secondary)
      }
    }.font(.caption).onAppear { focused = true }
  }
}
struct HUD: View {
  @ObservedObject var m: AppModel
  /// Muting clears what was said, so words on screen while muted were typed and need their answer.
  private var showsWords: Bool {
    m.pending == nil && (!m.state.isMuted || m.typing || m.typedBusy || !m.bubble.isEmpty)
  }
  private var callHint: String {
    if m.state.isThinkingAloud { return "Still on the call." }  // "Goodbye" ends the thought first.
    let reach = m.config.effectiveBrain.provider.map { " What Jarvis hears can go to \($0)." } ?? ""
    return "On the call, no wake word needed. Say “goodbye” to end." + reach
  }
  /// Asks the question as it is now. The button can hold a copy from before it took the keyboard.
  private func press(_ id: PendingAction.ID) {
    guard let asked = m.pending, asked.id == id else { return }
    if let input = ApprovalPress.input(NSApp.currentEvent, keys: asked.takesKeys) {
      m.confirm?(id, input)
    } else {
      m.approvalHint = "Click Confirm"
        + (m.typingKey.isEmpty ? "." : ", or press \(m.typingKey) and then ⌘Return.")
    }
  }
  private var thoughtHint: some View {
    if m.thought.count > AgentMessage.limit {
      Text("Over the \(AgentMessage.limit.formatted()) character limit for an agent message.").foregroundStyle(.orange)
    } else if m.state.isThinkingAloud {
      Text("Pause as long as you like. Say “that’s it” or click Done.").foregroundStyle(.secondary)
    } else {
      Text(m.config.strictLocalOnly || m.config.projects.isEmpty ? "Not sent. Say “Jarvis, answer it”."
        : "Not sent. Say “Jarvis, send it to” a project or thread.").foregroundStyle(.secondary)
    }
  }
  /// Every word of the latest request, with the answer under it.
  private var conversation: some View {
    var bubble = m.bubble, waiting = false
    switch m.state {
    case .listening where !m.thought.isEmpty && bubble.heard != m.thought
      && !(m.typing && !bubble.reply.isEmpty):
      bubble = Bubble()
      bubble.hear(m.thought, turn: 0, exact: true)
    case .capturing(_, let turn): if !bubble.belongs(to: turn) { bubble = Bubble() }
    case .speaking(_, followUpAfter: false):
      bubble = Bubble()
      bubble.say(m.lastNotice, turn: 0)
    case .speaking: waiting = bubble.reply.isEmpty
    default: break
    }
    return VStack(alignment: .leading, spacing: 8) {
      if !bubble.heard.isEmpty { Text(bubble.heard).foregroundStyle(.secondary) }
      if waiting { Text("Preparing voice…") }
      if !bubble.reply.isEmpty { Text(bubble.reply) }
    }
    .font(.callout).fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
  var body: some View {
    VStack(spacing: 10) {
      HStack(spacing: 8) {
        Label("Jarvis · " + m.label, systemImage: m.symbol).font(.headline)
        let color: Color = m.routeBadge == "Cloud" ? .blue : m.routeBadge == "Local" ? .green : .purple
        Text(m.routeBadge + " · " + m.todaySpendText)
          .font(.caption.monospacedDigit()).foregroundStyle(color)
          .padding(.horizontal, 7).padding(.vertical, 3)
          .background(color.opacity(0.12), in: Capsule()).fixedSize()
        Spacer(minLength: 4)
        if m.pending == nil && !m.state.isMuted && (m.state.isThinkingAloud || !m.thought.isEmpty) {
          if m.state.isThinkingAloud {
            Button("Done") { m.doneThinking?() }
              .buttonStyle(.borderedProminent)
              .controlSize(.small)
          } else if m.canStop {
            Button("Stop") { m.stop?() }
              .buttonStyle(.borderedProminent)
              .tint(.red)
              .controlSize(.small)
          } else {
            Button("Keep going") { m.thinkAloud?() }
              .buttonStyle(.bordered)
              .controlSize(.small)
          }
          Button("Discard") { m.closeBubble?() }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else if m.pending == nil && (m.state.hasActiveTurn || m.typedBusy) {
          if m.canStop {
            Button("Stop") { m.stop?() }
              .buttonStyle(.borderedProminent)
              .tint(.red)
              .controlSize(.small)
          }
          // On a call this button is in the row below, where it stays put. End also discards a
          // waiting thought, which is out of sight while muted.
          if !m.onCall && !m.state.isMuted {
            Button("End") { m.endCall?() }
              .buttonStyle(.bordered)
              .controlSize(.small)
          }
        } else if m.pending == nil && !m.bubble.isEmpty && !m.typing {
          Button("Close") { m.closeBubble?() }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
      }
      TimerBanner(m: m)
      if showsWords {
        if m.state == .listening && !m.problem.isEmpty {
          Text(m.problem).font(.callout).lineLimit(3).frame(minHeight: 54)
        } else if m.state.hasActiveTurn || !m.bubble.isEmpty || (!m.state.isMuted && !m.thought.isEmpty) {
          ViewThatFits(in: .vertical) {
            conversation
            ScrollView { conversation }.defaultScrollAnchor(.bottom)
          }.frame(minHeight: m.state.hasActiveTurn ? 54 : nil, maxHeight: 210)
        }
        if m.typedBusy && m.state.isMuted {
          Text("Thinking…").font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if m.state.isThinkingAloud || (m.state == .listening && !m.thought.isEmpty) {
          thoughtHint.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
        }
        if m.onCall {
          HStack {
            Text(callHint).font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("End call") { m.endCall?() }.buttonStyle(.bordered).controlSize(.small)
          }
        }
        if m.typing { TypingBox(m: m) }
      }
      if let pending = m.pending {
        ViewThatFits(in: .vertical) {
          Text(pending.confirmationText).fixedSize(horizontal: false, vertical: true)
          ScrollView { Text(pending.confirmationText).fixedSize(horizontal: false, vertical: true) }
        }.frame(maxHeight: 420)
        if pending.showsButtons(in: m.config.activeMode) {
          HStack {
            Button("Cancel") { m.confirm?(pending.id, .escape) }.keyboardShortcut(.defaultAction)
            Button("Confirm") { press(pending.id) }
              .keyboardShortcut(.return, modifiers: .command)
              // VoiceOver, Switch Control and Voice Control press through Accessibility, with no
              // event to check. Computer Use is refused on Jarvis's own windows, so it cannot.
              .accessibilityAction { m.confirm?(pending.id, .click(isSynthetic: false)) }
          }
          if !m.approvalHint.isEmpty {
            Text(m.approvalHint).font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }.padding().frame(width: m.pending == nil ? 430 : 440).background(
      .regularMaterial, in: RoundedRectangle(cornerRadius: 20))
  }
}
struct SpeechLocalePicker: View {
  @ObservedObject var m: AppModel
  var body: some View {
    let saved = m.config.speechLocale
    let options = m.speechLocales
    Picker("Speech language", selection: $m.config.speechLocale) {
      if !options.contains(where: { $0.id == saved }) {
        let label = SpeechLocale.displayName(saved)
        Text(m.speechLocaleFallback || !options.isEmpty ? "\(label) (unavailable)" : label).tag(saved)
      }
      if options.isEmpty {
        if saved != SpeechLocale.defaultID {
          Text(SpeechLocale.displayName(SpeechLocale.defaultID)).tag(SpeechLocale.defaultID)
        }
      } else {
        ForEach(options) { option in Text(option.name).tag(option.id) }
      }
    }
    if m.speechLocaleFallback {
      Text(
        "\(SpeechLocale.displayName(saved)) is not available on-device right now. Using \(SpeechLocale.displayName(SpeechLocale.defaultID))."
      )
      .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    } else {
      Text("On-device English only. Add more English accents in System Settings → Keyboard → Dictation.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
}
struct MicPicker: View {
  @ObservedObject var m: AppModel
  var body: some View {
    Picker("Microphone", selection: Binding(
      get: { m.config.micUID },
      set: { id in
        var config = m.config
        config.micUID = id
        config.micChannel = 0
        m.config = config
      })) {
      Text("System default").tag("")
      ForEach(m.mics) { mic in Text(mic.name).tag(mic.id) }
    }
    if m.micChannels > 1 {
      Picker("Input channel", selection: $m.config.micChannel) {
        Text("1 and 2 together").tag(0)
        ForEach(1...min(64, m.micChannels), id: \.self) { Text("Channel \($0) only").tag($0) }
        if m.config.micChannel > m.micChannels {
          Text("Channel \(m.config.micChannel) (not on this mic)").tag(m.config.micChannel)
        }
      }
    }
  }
}
struct SettingsView: View {
  @ObservedObject var m: AppModel
  var body: some View {
    Form {
      Section("General") {
        Toggle("Open at login", isOn: Binding(
          get: { m.loginItemState == .enabled }, set: m.setLoginItem))
          .disabled(m.loginItemState == .notFound)
        if let caption = m.loginItemState.caption {
          Text(caption).font(.caption)
        }
        if m.loginItemState == .requiresApproval {
          Button("Open Login Items…") { m.openLoginItems() }
        }
        if let error = m.loginItemError {
          Text(error).font(.caption).foregroundStyle(.orange)
        }
        Text("Version \(m.installedVersion.description)")
        Button(m.config.needsSetup ? "Finish setup…" : "Run setup again…") { m.openSetup?() }
        Toggle("Check for updates weekly", isOn: $m.config.checkUpdatesWeekly)
          .disabled(m.config.strictLocalOnly)
        Button("Check for updates") { m.checkUpdates?() }
          .disabled(m.config.strictLocalOnly || m.checkingUpdates)
        updateDetails
      }
      Section("Brain") {
        Toggle("Local-only mode (Apple on-device + Mac voice, $0)", isOn: $m.config.strictLocalOnly)
          .font(.headline)
        Text("Uses Apple on-device model and Mac voice only. Never sends data to cloud APIs and never auto-starts Ollama.")
          .font(.caption).fixedSize(horizontal: false, vertical: true)
        Toggle("Local-first routing (Apple on-device for simple turns, cloud when needed)",
          isOn: $m.config.localFirstRouting)
          .disabled(m.config.effectiveBrain.provider == nil)
        Picker("Brain", selection: $m.config.brainChoice) {
          ForEach(BrainChoice.allCases, id: \.self) { choice in Text(choice.label).tag(choice) }
        }.disabled(m.config.strictLocalOnly)
        Picker("Local model (Ollama)", selection: $m.config.ollamaModel) {
          ForEach(localModelChoices, id: \.tag) { preset in Text(preset.title).tag(preset.tag) }
        }.disabled(m.config.strictLocalOnly)
        Text(
          "\(localModelChoices.first { $0.tag == m.config.ollamaModel }?.detail ?? "Custom local tag.") Run ollama pull \(m.config.ollamaModel) once. Stays loaded for 2 minutes after a reply, and unloads sooner when memory tightens or a DAW opens."
        )
        .font(.caption).fixedSize(horizontal: false, vertical: true)
        Text(
          "Cloud brains receive conversation text and coding session titles, status and age. Mic audio stays local. Screenshots require a separate Cloud Vision opt-in."
        )
        .font(.caption).fixedSize(horizontal: false, vertical: true)
        keyCard(.claudeHaiku, draft: $m.anthropicKeyDraft)
        keyCard(.geminiFlash, draft: $m.geminiKeyDraft)
        Stepper(
          String(format: "Daily cloud cap · $%.2f", m.config.dailyBudgetUSD),
          value: $m.config.dailyBudgetUSD, in: 0.10...20, step: 0.10)
        Text(
          "Estimated across both brains and Gemini speech. Resets at local midnight."
        )
        .font(.caption).fixedSize(horizontal: false, vertical: true)
      }
      Section("Your instructions") {
        Text("Tell Jarvis how to talk and what to know about you, in plain sentences. It works with every brain, and changes count from your next request.")
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("Edit instructions…") { m.editInstructions() }
          Text(m.instructionsStatus).font(.caption).foregroundStyle(.secondary)
        }
        Text("They can’t change what needs your approval, what Jarvis may control, or where your words go. With a cloud brain, they go to that provider with each request.")
          .font(.caption).fixedSize(horizontal: false, vertical: true)
      }
      Section("Speech") {
        MicPicker(m: m)
        SpeechLocalePicker(m: m)
        Picker("Voice engine", selection: $m.config.voiceEngine) {
          Text("macOS System Voice (Local, Free)").tag(VoiceEngine.system)
          Text("Gemini Natural Voice (uses Gemini key)").tag(VoiceEngine.gemini)
        }.disabled(m.config.strictLocalOnly)
        if m.config.effectiveVoice == .gemini {
          Picker("Gemini voice", selection: $m.config.geminiVoice) {
            ForEach(VoiceEngine.voices, id: \.self) { Text($0).tag($0) }
          }
          Text("Works with any brain, including Claude Haiku 5.5.")
          if !m.voiceWarning.isEmpty { Text(m.voiceWarning).foregroundStyle(.orange) }
          Text(
            "Sends reply text to Google for speech. Private readbacks and confirmations use the Mac voice, as do replies when Gemini is unavailable."
          )
          .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
        Picker(
          m.config.effectiveVoice == .gemini ? "Fallback voice" : "Voice", selection: $m.config.voiceID
        ) {
          Text("Best available").tag("")
          ForEach(m.voices) { v in Text(v.name).tag(v.id) }
        }
        Picker("Speech speed", selection: $m.config.speechRate) {
          Text("1.0x Normal").tag(1.0)
          Text("1.1x Brisk").tag(1.1)
          Text("1.2x Fast").tag(1.2)
          Text("1.3x Faster").tag(1.3)
        }
        Toggle("Interrupt Jarvis by speaking", isOn: $m.config.bargeInEnabled)
        Toggle("Echo cancellation", isOn: $m.config.voiceProcessing)
        Toggle("Mute while another app uses the mic", isOn: $m.config.muteWhenOtherAppUsesMic)
        Stepper("Time to answer after the question · \(m.config.timeout)s", value: $m.config.timeout,
          in: 8...PendingAction.longestTimeout)
        Toggle("Let a spoken yes approve requests", isOn: $m.config.voiceConfirmOnWake)
        Text(
          "Off is safer. Anyone in the room, or a video, can say the wake word and then yes. When this is on, “yes”, “yeah”, “go ahead” or “do it” approves wake-word requests and long messages, and Drive mode shows the question without buttons. When it is off, they need the Confirm button, and push-to-talk still accepts a spoken yes for short messages. Payments and anything said on an open call always need the button."
        )
        .font(.caption).fixedSize(horizontal: false, vertical: true)
        Picker("Push to talk", selection: $m.config.hotkeys[0]) {
          Text("⌃Space (Control+Space)").tag(Hotkey(49, 4096))
          Text("⌃J (Control+J)").tag(Hotkey(38, 4096))
          Text("⌥J (Option/Alt+J)").tag(Hotkey(38, 2048))
        }
        Text(m.activePTT).font(.callout)
        if !m.typingKey.isEmpty { Text("Type instead \(m.typingKey)").font(.callout) }
        Text("Mute ⌥M     Studio ⌥S     Stop Esc     Kill Esc Esc")
        if !m.warning.isEmpty { Text(m.warning).foregroundStyle(.orange) }
      }
      Section("Computer Use") {
        Toggle(
          "Enable Computer Use",
          isOn: Binding(
            get: { m.config.mode != nil },
            set: {
              m.config.mode = $0 ? .dryRun : nil
              if !$0 { m.config.driveEnabled = false }
            }))
        if m.config.mode != nil {
          if m.controlPaused {
            Text("\(m.config.mode?.label ?? "Drive") is paused until you finish setup.")
              .foregroundStyle(.orange)
            Button("Finish setup…") { m.openSetup?() }
          }
          LabeledContent("Wake-word approvals",
            value: m.config.voiceConfirmOnWake ? "Spoken yes or button" : "Button only")
          LabeledContent("Esc and takeover monitor",
            value: m.inputMonitorActive ? "Active" : "Not running")
          Toggle("Allow Drive to use the keyboard and mouse", isOn: $m.config.driveEnabled)
            .disabled(!m.config.driveEnabled && !m.canEnableDrive)
          if !m.canEnableDrive {
            Text("Drive needs Accessibility and Input Monitoring. Grant both under Permissions below. macOS may ask you to quit and reopen Jarvis.")
              .font(.caption).fixedSize(horizontal: false, vertical: true)
          }
          Picker("Mode", selection: $m.config.mode) {
            ForEach([ComputerUseMode.dryRun, .guide, .background, .drive], id: \.self) { mode in
              Text(mode.rawValue).tag(Optional(mode)).disabled(
                mode == .drive && !m.config.driveEnabled)
            }
          }
          Toggle(
            "Allow cloud vision (sends masked screenshots to selected cloud brain)",
            isOn: $m.config.cloudVisionEnabled).disabled(m.config.strictLocalOnly)
          Text(
            "Jarvis masks detected password fields in black. Other visible content and control labels go to the provider. Each step counts toward the daily cap."
          )
          .font(.caption).fixedSize(horizontal: false, vertical: true)
          Toggle("Capture only the focused window", isOn: $m.config.singleApp)
        }
      }
      Section("Permissions") {
        permission(.microphone, "Microphone")
        permission(.speechRecognition, "Speech Recognition")
        permission(.reminders, "Reminders (optional)")
        permission(.calendar, "Calendar (optional)")
        Text("Jarvis reads these only when you ask and adds only what you approve. Nothing from them goes to a cloud brain.")
          .font(.caption).fixedSize(horizontal: false, vertical: true)
        if m.config.mode != nil {
          permission(.screenRecording, "Screen & System Audio Recording")
          Text("macOS asks you to Quit & Reopen Jarvis after granting this.").font(.caption)
          permission(.accessibility, "Accessibility (System & App Protection Override)")
          permission(.inputMonitoring, "Input Monitoring")
          Text("Background and Drive need Input Monitoring. macOS may ask you to Quit & Reopen Jarvis.")
            .font(.caption)
        }
      }
      Section("Coding agents") {
        Picker("Harness", selection: Binding(
          get: { m.config.harnessKind },
          set: { kind in
            if kind != m.config.harnessKind {
              m.config.harnessPath = ""
              m.config.harnessKind = kind
            }
          })) {
          ForEach(HarnessKind.allCases, id: \.self) { kind in
            Text(kind.label).tag(kind)
          }
        }
        switch m.config.harnessKind {
        case .t3:
          TextField("CLI path", text: $m.config.t3Path)
        case .custom:
          LabeledContent("CLI path", value: m.config.customHarness?.executable ?? "Not configured")
          Text("See Custom JSON Harness in README.md to connect Hermes, Cursor, OpenCode or another CLI.")
            .font(.caption).fixedSize(horizontal: false, vertical: true)
        default:
          TextField("CLI path", text: $m.config.harnessPath, prompt: Text("Automatic"))
          Text("Leave blank to find the CLI automatically. Switching harnesses clears this override.")
            .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
        Toggle("Tell me when any agent finishes or needs an answer", isOn: $m.config.announceAgents)
        Text(
          "Says the thread title aloud in the Mac voice, so people nearby can hear it. Stays quiet while muted, in Studio mode or while another call uses your mic. For one thread, say \"tell me when it's done\" instead."
        )
        .font(.caption).fixedSize(horizontal: false, vertical: true)
        Text("Projects").font(.headline)
        ForEach(m.config.projects.indices, id: \.self) { i in
          HStack {
            TextField("Alias", text: $m.config.projects[i].name)
            TextField("Path", text: $m.config.projects[i].path)
          }
        }
        Button("Add project") { m.config.projects.append(.init("", "")) }
      }
    }.formStyle(.grouped)
  }

  @ViewBuilder private var updateDetails: some View {
    if m.config.strictLocalOnly {
      Text("Disabled in Local-only mode.").font(.caption)
    } else if m.checkingUpdates {
      Text("Checking for updates…").font(.caption)
    } else {
      switch m.updateStatus {
      case .upToDate:
        Text("Up to date (v\(m.installedVersion.description))").font(.caption)
      case .noRelease:
        Text("No published release found.").font(.caption)
      case .available(let version):
        Text("Update available: v\(version.description) — run make update or open Releases.")
          .font(.caption).fixedSize(horizontal: false, vertical: true)
        Button("Open Releases…") { m.openReleases() }
      case .failed:
        Text("Could not check for updates. Try again later.").font(.caption)
      case nil:
        EmptyView()
      }
    }
  }
  /// Curated presets, plus a saved custom tag so the picker never shows a blank selection.
  var localModelChoices: [OllamaModels.Preset] {
    let saved = m.config.ollamaModel
    return OllamaModels.presets.contains { $0.tag == saved }
      ? OllamaModels.presets
      : OllamaModels.presets + [.init(tag: saved, title: saved, detail: "Custom local tag.")]
  }
  func keyCard(_ choice: BrainChoice, draft: Binding<String>) -> some View {
    let label = (choice.provider ?? "") + " API key"
    let saved = m.keyStatus[choice] == "Key saved in Keychain"
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(label).font(.headline)
        Spacer()
        Text(m.keyStatus[choice] ?? "").foregroundStyle(.secondary)
      }
      SecureField(label, text: draft, prompt: Text("Paste key here"))
        .labelsHidden().textFieldStyle(.roundedBorder)
      HStack {
        Button("Save") {
          m.changeKey(choice, value: draft.wrappedValue)
          draft.wrappedValue = ""
        }.disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button("Clear") {
          m.changeKey(choice, value: nil)
          draft.wrappedValue = ""
        }.disabled(!saved)
        Button("Test") { m.testKey(choice) }
          .disabled(
            m.config.strictLocalOnly || !draft.wrappedValue.isEmpty || m.testStatus[choice] == "Testing…"
              || (!saved && m.keyStatus[choice] != "Using environment key")
          )
          .help("Check the saved key without generating a reply.")
        if draft.wrappedValue.isEmpty, let result = m.testStatus[choice] {
          Text(result).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
      }.buttonStyle(.bordered)
    }.padding(.vertical, 4)
  }
  func permission(_ p: Permission, _ label: String) -> some View {
    HStack {
      Text(label)
      Spacer()
      if m.grants.contains(p) {
        Text("Granted").foregroundStyle(.secondary)
      } else {
        Button("Grant…") { m.grant?(p) }
      }
    }
  }
}
final class SettingsWindow: NSWindow {
  override func close() {
    onClose?()
    super.close()
  }
  var onClose: (() -> Void)?
}
final class ConfirmationPanel: NSPanel {
  /// Only a question or the typing box may hold the keyboard.
  var takesKeys = false
  override var canBecomeKey: Bool { takesKeys }
  /// What Computer Use types and clicks is meant for another app, wherever the keyboard is.
  override func sendEvent(_ event: NSEvent) {
    if !event.isFromJarvis { super.sendEvent(event) }
  }
  /// ⌘ keys come through here first.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    event.isFromJarvis || super.performKeyEquivalent(with: event)
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 {
      if !event.isARepeat { cancel?(event.keyCode == 53) }
      return
    }
    super.keyDown(with: event)
  }
  var cancel: ((_ escape: Bool) -> Void)?
}
@MainActor final class Windows: NSObject, NSPopoverDelegate {
  let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength),
    popover = NSPopover()
  private let panel = ConfirmationPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  let settings = SettingsWindow(
    contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered,
    defer: false)
  let model: AppModel
  init(_ m: AppModel) {
    model = m
    super.init()
    item.isVisible = true
    item.button?.target = self
    item.button?.action = #selector(show)
    let controller = NSHostingController(rootView: StatusView(m: m))
    controller.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
    popover.delegate = self
    popover.contentViewController = controller
    popover.behavior = .transient
    settings.onClose = { [weak self] in
      self?.model.resetKeys()
      self?.model.setupStep = nil
      self?.settings.contentViewController = nil
    }
    settings.title = "Jarvis"
    settings.isReleasedWhenClosed = false
    let showWindow = { [weak self] in
      guard let self else { return }
      self.popover.performClose(nil)
      self.model.refreshLoginItem()
      if self.settings.contentViewController == nil {
        self.settings.contentViewController = NSHostingController(
          rootView: SettingsRoot(m: self.model))
        self.settings.setContentSize(NSSize(width: 580, height: 680))
        self.settings.center()
      }
      NSApp.activate(ignoringOtherApps: true)
      self.model.refreshDevices()
      self.model.refreshSpeechLocales()
      self.model.refreshApps?()
      self.model.refreshKeys()
      self.model.refreshInstructions()
      self.settings.makeKeyAndOrderFront(nil)
    }
    m.settings = { [weak m] in
      m?.setupStep = nil
      showWindow()
    }
    m.openSetup = { [weak m] in
      guard let m else { return }
      m.setupStep = m.setupStep ?? .permissions
      showWindow()
    }
    m.closeSettings = { [weak self] in self?.settings.close() }
    panel.cancel = { [weak m] escape in
      guard let m else { return }
      if escape, m.escape?() == true { return }
      if let id = m.pending?.id { m.confirm?(id, .escape) } else if m.typing { m.stopTyping?() }
    }
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.contentView = NSHostingView(rootView: HUD(m: m))
    refresh()
  }
  func popoverDidClose(_ notification: Notification) {
    model.confirmingQuit = false
  }
  @objc func show() {
    model.confirmingQuit = false
    model.updateSpend()
    if let b = item.button { popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY) }
  }
  private var fitted = Bubble()
  /// The bubble grows with the text, checked on the 4 Hz tick instead of on every word.
  func fit() {
    guard panel.isVisible else { return }
    if fitted != model.bubble || (panel.takesKeys && panel.contentView?.fittingSize != panel.frame.size) {
      refresh()
    }
  }
  var hasKeyboard: Bool { panel.isKeyWindow }
  func takeKeyboard() {
    let fromMenu = popover.isShown
    if !fromMenu { panel.makeKey() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
      guard let self, panel.takesKeys else { return }
      // A closing menu hands the keyboard back to the app in front.
      if fromMenu { panel.makeKey() }
      // Words kept from last time arrive selected, where the next key would replace them.
      if let text = panel.firstResponder as? NSTextView, text.selectedRange().length == text.string.utf16.count {
        text.moveToEndOfDocument(nil)
      }
    }
  }
  func refresh() {
    fitted = model.bubble
    panel.takesKeys = model.pending != nil || model.typing
    item.button?.image = NSImage(
      systemSymbolName: model.symbol, accessibilityDescription: model.label)
    switch model.state {
    case .listening where !panel.takesKeys && model.problem.isEmpty && model.timerNotice.isEmpty
      && model.bubble.isEmpty && model.thought.isEmpty && !model.onCall,
      .muted where !panel.takesKeys && !model.typedBusy && model.bubble.isEmpty && model.timerNotice.isEmpty:
      panel.orderOut(nil)
    default:
      guard let screen = NSScreen.main else { return }
      // Hiding for a moment gives the keyboard back to the app in front.
      if panel.isKeyWindow, !panel.takesKeys { panel.orderOut(nil) }
      let size = panel.contentView?.fittingSize ?? .zero
      // Keep the HUD out of bottom chat composers and top-center browser bars during Computer Use.
      let frame: CGRect
      if case .acting = model.state {
        frame = CGRect(
          x: screen.visibleFrame.maxX - size.width - 16,
          y: screen.visibleFrame.maxY - size.height - 16,
          width: size.width, height: size.height)
      } else {
        frame = CGRect(
          x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.minY + 48,
          width: size.width, height: size.height)
      }
      panel.setFrame(frame, display: true)
      panel.orderFrontRegardless()
    }
  }
}
