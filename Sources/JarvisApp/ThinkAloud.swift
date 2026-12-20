import JarvisBrain
import JarvisCore

/// Thinking out loud. The words live in `m.thought` from the first one, so nothing that ends the
/// listening can lose them. Nothing is sent until the person names where it goes and confirms.
extension Orchestrator {
  /// Listens until the person is done. `keeping` puts earlier words in front.
  func beginThought(_ origin: TurnOrigin, keeping earlier: String = "") {
    if case .capturing = m.state {} else { turn() }
    // Words from the room stay room audio, whoever adds to them later.
    thoughtOrigin = earlier.isEmpty ? origin : max(thoughtOrigin, origin)
    answeredThought = ""
    // "Which project?" was about the shorter version.
    if !earlier.isEmpty { _ = conversation.takeDraft("cancel", projects: []) }
    thoughtPrefix = earlier
    thoughtAskedUntil = nil
    thoughtRestartedAt = nil
    thoughtDone = false
    m.thought = earlier
    m.bubble = Bubble()
    m.bubble.hear(earlier, turn: cfg.turn, exact: true)
    partialQuietDeadline = nil
    wordsAt = .now
    event(.thoughtBegan(origin))
  }

  /// Switches a running capture over when the request opens with the phrase.
  func opensThought(_ text: String, _ origin: TurnOrigin) -> Bool {
    guard ThoughtPhrase.rest(text) != nil else { return false }
    beginThought(origin, keeping: m.thought)
    hearThought(text, words: asr.closedWords)
    return true
  }

  /// `text` is everything heard since recognition last started.
  func hearThought(_ text: String, words closed: [HeardWord]) {
    let ended = SignOff.strip(text, words: closed)
    let words = ThoughtPhrase.rest(ended ?? text) ?? ended ?? text
    let whole = SegmentJoiner.join(thoughtPrefix, words)
    if whole != m.thought {
      m.thought = whole
      m.bubble.hear(whole, turn: cfg.turn, exact: true)
    }
    if ended != nil { finishThought() }
  }

  /// Done was clicked or the key was pressed. The last words may still be on their way.
  func doneThinking() {
    guard m.state.isThinkingAloud else { return }
    thoughtDone = true
    if started != nil { endRecognition() } else if finalDeadline == nil { finishThought() }
  }

  /// Stops listening without a word and keeps the text on screen.
  func parkThought() {
    guard m.state.isThinkingAloud else { return }
    cancelRecognition()
    event(.escape)
  }

  /// Adding a project to send it to, or a key, must not lose the thought.
  func restartKeepingThought() {
    let thought = m.thought
    event(.doubleEscape)
    m.thought = thought
    windows.refresh()
  }

  func finishThought(quiet: Bool = false) {
    guard m.state.isThinkingAloud else { return }
    guard !m.thought.isEmpty else {
      parkThought()
      showProblem("I didn’t hear anything, so I stopped listening.")
      return
    }
    cancelRecognition()
    event(.thoughtEnded)
    sessionStart = .now
    conversation.touch()
    routeUsed = .local
    let sendable = !m.config.strictLocalOnly && !m.config.projects.isEmpty
    askAboutThought(
      (quiet ? "I kept your words. " : "Got it. ")
        + (sendable ? "Which project or thread gets it? Or say answer it, or keep going."
          : "Say answer it, or keep going."))
  }

  /// The recognizer stopped on its own. Keep what it heard and start it again.
  func recognitionEndedWhileThinking(_ text: String, words: [HeardWord]) {
    // A recognition that was already ending belonged to the request before this one.
    let done = thoughtDone
    if !text.isEmpty { hearThought(text, words: words) }
    guard m.state.isThinkingAloud else { return }
    // Failing again right away means it will not recover.
    if done || thoughtRestartedAt.map({ $0.duration(to: .now) < .seconds(2) }) == true {
      finishThought(quiet: !done)
    } else {
      thoughtPrefix = m.thought
      thoughtRestartedAt = .now
      begin(0, .now)
    }
  }

  /// An answered thought is an ordinary request from here on. It is set aside instead of dropped,
  /// because "the cloud is unreachable" is an answer too.
  func setAnsweredThoughtAside() {
    guard m.pending == nil, !conversation.hasDraft else { return }
    answeredThought = m.thought
    m.thought = ""
    windows.refresh()
  }

  private func askAboutThought(_ question: String) {
    thoughtAskedUntil = .now + .seconds(60)
    say(question, localOnly: true)
  }

  /// True when the request only said what to do with the thought.
  func handleThought(_ answer: ThoughtAnswer) async throws -> Bool {
    func offer(_ kind: PendingAction.Kind) throws -> Bool {
      try AgentMessage.check(m.thought)
      ask(kind)
      return true
    }
    // A newer answer replaces an unanswered "Which project?"
    _ = conversation.takeDraft("cancel", projects: [])
    var context = await cache.context()
    try Task.checkCancellation()
    context.projects = checkedProjects
    context.harnessKind = m.config.harnessKind
    context.references = conversation
    switch answer {
    case .answer: return false
    case .resume: beginThought(turnOrigin, keeping: m.thought)
    case .later: say("Okay. I'll keep it on screen.", localOnly: true)
    case .discard:
      m.thought = ""
      say("Okay, it's gone.", localOnly: true)
    case .start(let preset, let name):
      let preset = preset ?? .neon
      if let project = name.isEmpty ? context.defaultProject : context.project(name) {
        return try offer(.t3Start(.init(project, preset, m.thought)))
      }
      guard name.isEmpty, !m.config.strictLocalOnly else { return false }
      try AgentMessage.check(m.thought)
      let question = conversation.requestProject(
        preset, message: m.thought, origin: max(thoughtOrigin, turnOrigin))
      say(question, localOnly: true)
    case .reply(let name):
      guard let thread = context.sendTarget(name) else { return false }
      return try offer(.t3Send(.init(thread, m.thought)))
    case .name(let name):
      if let project = context.project(exactly: name) {
        return try offer(.t3Start(.init(project, .neon, m.thought)))
      }
      if let thread = context.sendTarget(name) { return try offer(.t3Send(.init(thread, m.thought))) }
      guard let project = context.project(name) else { return false }
      return try offer(.t3Start(.init(project, .neon, m.thought)))
    }
    return true
  }
}
