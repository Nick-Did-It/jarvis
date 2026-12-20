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
    announced = news.count == 1 ? news[0].thread : nil
    notices.add(AgentWatch.text(news), at: .now)
  }

  func deliverNotices(_ now: Instant) {
    let hearing = vadActive || started != nil || finalDeadline != nil
    guard audio.engine.isRunning,
      let text = notices.next(m.state, idleSince: idleSince, hearing: hearing, now: now)
    else { return }
    cancelRecognition()
    turn()
    event(.noticeReady)
    m.lastNotice = text
    conversation.touch()
    sessionStart = .now
    conversation.announcedThread = announced
    announced = nil
    lastReply = text
    lastReplyLocal = true
    enqueueSpeech(text, localOnly: true)
  }

  func followAgent(_ ref: String?) async throws {
    let (context, _) = try await cache.read(m.config.projects)
    try Task.checkCancellation()
    let working = context.threads.filter { bucket($0, now: Date()) == .working }
    var picked = working
    if let ref {
      let named = conversation.resolve(
        ref, in: context.threads, read: true, projects: context.projects,
        threadProjects: context.threadProjects)
      // "It" with nothing in mind can only mean the one agent that is working.
      let only = ["it", "that"].contains(ref) && working.count == 1 ? working.first : nil
      picked = [named ?? only].compactMap { $0 }
    }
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
