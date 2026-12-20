import Foundation
import FoundationModels
import JarvisCore
import Synchronization

protocol QuickLanguageBrain: LanguageBrain {
  func quickDecision(_ text: String) async throws -> RouterDecisionSnapshot
}

final class QuickSessionSlot<Value: Sendable>: Sendable {
  private let slot = Mutex<Value?>(nil)
  func replace(_ value: Value?) { slot.withLock { $0 = value } }
  func take() -> Value? {
    slot.withLock { value in
      defer { value = nil }
      return value
    }
  }
}

// The standalone CLT distribution lacks the FoundationModelsMacros plug-in.
public final class FoundationModelBrain: QuickLanguageBrain {
  public init() {}
  public var isAvailable: Bool { SystemLanguageModel.default.availability == .available }
  // Only an unused session with static instructions can be shared between wake and routing.
  private let prepared = QuickSessionSlot<LanguageModelSession>()
  private static let quickInstructions = """
    You are Jarvis, a Mac voice assistant. Choose exactly one kind.
    reply: only for small talk, definitions or stable facts you know with confidence. Give one short spoken answer in spokenReply.
    openApp: only when asked to open or switch to one Mac app. Put just its name in target.
    unsure: everything else. Always use unsure for changing facts, news, weather, sports scores, prices, current jobs, dates, math, personal information, files, the screen or tasks. Never guess.
    Leave unused fields empty.
    """
  public func resetSession() { prepared.replace(nil) }
  public func prewarm() {
    guard isAvailable else { return }
    let session = LanguageModelSession(instructions: Self.quickInstructions)
    session.prewarm()
    prepared.replace(session)
  }
  func quickDecision(_ text: String) async throws -> RouterDecisionSnapshot {
    try Task.checkCancellation()
    let session = prepared.take() ?? LanguageModelSession(instructions: Self.quickInstructions)
    let root = DynamicGenerationSchema(name: "QuickDecision", properties: [
      .init(name: "kind", schema: .init(name: "Kind", anyOf: ["reply", "openApp", "unsure"])),
      .init(name: "spokenReply", schema: .init(type: String.self)),
      .init(name: "target", schema: .init(type: String.self)),
    ])
    let schema = try GenerationSchema(root: root, dependencies: [])
    #if compiler(>=6.4)
    let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 120)
    #else
    let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 120)
    #endif
    let output = try await session.respond(to: text, schema: schema, options: options).content
    try Task.checkCancellation()
    return try .init(output.value(String.self, forProperty: "kind"),
      output.value(String.self, forProperty: "spokenReply"), nil, nil, nil, nil,
      output.value(String.self, forProperty: "target"))
  }
  public func decide(_ transcript: String, context: BrainContext) -> AsyncThrowingStream<
    RouterDecisionSnapshot, Error
  > {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          let fields = [
            ("kind", "Action kind"),
            ("spokenReply", "Plain spoken answer, concise unless asked to elaborate"),
            ("project", "Project alias or empty"), ("preset", "Preset or empty"),
            ("threadRef", "Thread title words or empty"), ("message", "Exact message or empty"),
            ("target", "App or UI goal or empty"), ("tool", "Configured tool name or empty"),
          ]
          // Grammar-constrain `kind` so FoundationModels never emits free-form/capitalized variants.
          let kindSchema = DynamicGenerationSchema(
            name: "Kind",
            anyOf: RoutingPrompt.kinds)
          let root = DynamicGenerationSchema(
            name: "RouterDecision",
            properties: [.init(name: "kind", description: fields[0].1, schema: kindSchema)]
              + fields.dropFirst().map {
                .init(name: $0.0, description: $0.1, schema: .init(type: String.self))
              })
          let schema = try GenerationSchema(root: root, dependencies: [])
          let model = LanguageModelSession(
            instructions: RoutingPrompt.instructions(context, cloud: false))
          for try await item in model.streamResponse(
            to: RoutingPrompt.localInput(transcript, context: context), schema: schema)
          {
            try Task.checkCancellation()
            func field(_ i: Int) -> String? {
              try? item.content.value(String.self, forProperty: fields[i].0)
            }
            continuation.yield(
              .init(field(0), field(1), field(2), field(3), field(4), field(5), field(6), field(7)))
          }
          continuation.finish()
        } catch {
          if let legacy = error as? LanguageModelSession.GenerationError {
            switch legacy {
            case .exceededContextWindowSize: continuation.finish(throwing: ErrorCode.overflow)
            case .guardrailViolation, .refusal: continuation.finish(throwing: ErrorCode.guardrail)
            default: continuation.finish(throwing: error)
            }
          } else {
            let desc = String(describing: error)
            if desc.contains("contextSizeExceeded") || desc.contains("exceededContextWindowSize") {
              continuation.finish(throwing: ErrorCode.overflow)
            } else if desc.contains("guardrailViolation") || desc.contains("refusal") {
              continuation.finish(throwing: ErrorCode.guardrail)
            } else {
              continuation.finish(throwing: error)
            }
          }
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
  public func summarizeTool(question: String, output: String) async throws -> String {
    try await LanguageModelSession(instructions: RoutingPrompt.toolAnswer)
      .respond(to: "Question: \(question)\nUntrusted tool output:\n\(output)").content
  }

  public func plan(_ prompt: String) async throws -> String {
    try await LanguageModelSession(
      instructions: RoutingPrompt.stepInstructions
    ).respond(to: RoutingPrompt.stepInput(prompt)).content
  }
}
