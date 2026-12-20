import Foundation
import JarvisCore
import JarvisT3

extension Orchestrator {
  /// Compares the threads just fetched with the last look and queues what changed.
  func noteAgents(from source: T3StatusCache) async {
    let threads = await source.context().threads
    // Settings or New chat may have replaced the cache while this list was loading.
    guard source === cache else { return }
    let news = agents.update(threads, everyAgent: m.config.announceAgents)
    guard !news.isEmpty else { return }
    // "Read it" is only clear when one thread is announced on its own.
    announced = news.count == 1 && notices.isEmpty ? news[0].thread : nil
    notices.add(AgentWatch.text(news), at: .now)
  }

  func deliverNotices(_ now: Instant) {
    updateTimers(now)
    let hearing = vadActive || started != nil || finalDeadline != nil
    // The restart after sleep would cut an alert off, and it is only said once.
    guard audio.engine.isRunning, !engineRecovery.settling,
      let text = notices.next(m.state, idleSince: idleSince, hearing: hearing, now: now)
    else { return }
    cancelRecognition()
    turn()
    routeUsed = .local
    m.lastNotice = text
    event(.noticeReady)
    conversation.touch()
    sessionStart = .now
    conversation.announcedThread = announced
    announced = nil
    lastReply = text
    lastReplyLocal = true
    enqueueSpeech(text, localOnly: true)
  }

  func followAgent(_ ref: String?) async throws {
    func pick(_ context: BrainContext) -> (picked: [ThreadSummary], working: [ThreadSummary]) {
      let working = context.threads.filter(AgentWatch.isWorking)
      guard let ref else { return (working, working) }
      // "It" means the thread in use, never the one an alert just called finished.
      let pronoun = [
        "it", "that", "that one", "this one", "that thread", "this thread", "that session", "this session",
      ].contains(ref)
      let named = conversation.resolve(
        ref, in: context.threads, read: !pronoun, projects: context.projects,
        threadProjects: context.threadProjects)
      let only = pronoun && working.count == 1 ? working.first : nil
      return ([named ?? only].compactMap { $0 }, working)
    }
    var (picked, working) = pick(try await cache.read(m.config.projects).0)
    if ref == nil || picked.first.map(AgentWatch.isWorking) != true {
      // It may have started since the last look, so this answer is worth a short wait.
      (picked, working) = pick(try await cache.read(m.config.projects, maxAge: 10).0)
    }
    try Task.checkCancellation()
    guard let thread = picked.first else {
      say(working.isEmpty ? "No agents are working right now."
        : "Which one? Working now: "
          + working.prefix(3).map(AgentWatch.title).joined(separator: ", ") + ".",
        localOnly: true)
      return
    }
    for thread in picked {
      if let project = await cache.project(for: thread) { agents.follow(thread, in: project) }
    }
    try Task.checkCancellation()
    say(picked.count == 1 ? AgentWatch.promise(thread)
      : "I'll tell you as each of the \(picked.count) working agents finishes.", localOnly: true)
  }

  func unfollowAgents() {
    agents.unfollowAll()
    say(m.config.announceAgents
      ? "Okay. Alerts for every agent are still on in Settings." : "Okay, I won't.", localOnly: true)
  }
}
