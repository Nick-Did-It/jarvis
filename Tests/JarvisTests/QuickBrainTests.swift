import Foundation
import JarvisCore
import Testing

@testable import JarvisBrain

private final class QuickFake: QuickLanguageBrain, @unchecked Sendable {
  var isAvailable: Bool { true }
  var quick = RouterDecisionSnapshot("reply", "Paris.")
  var failure: Error?
  var quickCalls = 0, fullCalls = 0, resets = 0
  func quickDecision(_ text: String) async throws -> RouterDecisionSnapshot {
    quickCalls += 1
    if let failure { throw failure }
    return quick
  }
  func decide(_ transcript: String, context: BrainContext) -> AsyncThrowingStream<RouterDecisionSnapshot, Error> {
    fullCalls += 1
    return AsyncThrowingStream { stream in
      stream.yield(.init("reply", "Full answer."))
      stream.finish()
    }
  }
  func resetSession() { resets += 1 }
  func summarizeTool(question: String, output: String) async throws -> String { throw ErrorCode.invalid }
}

struct QuickBrainTests {
  @Test func quickPrewarmSettings() {
    func allowed(_ choice: BrainChoice, localFirst: Bool = false, state: AudioState = .listening,
      history: Bool = false, partial: String = "") -> Bool {
      BrainRouter.canPrewarm(choice: choice, localFirst: localFirst, state: state,
        hasHistory: history, partial: partial)
    }
    #expect(allowed(.appleOnDevice))
    #expect(allowed(.claudeHaiku, localFirst: true))
    #expect(!allowed(.geminiFlash))
    #expect(!allowed(.ollamaQwen, localFirst: true))
    #expect(!allowed(.appleOnDevice, history: true))
    #expect(!allowed(.appleOnDevice, state: .muted(.studioManual)))
    #expect(!allowed(.appleOnDevice, state: .muted(.manual)))
    #expect(!allowed(.appleOnDevice, partial: "ask Qwen to help"))
    #expect(!allowed(.appleOnDevice, partial: "use Ollama"))
    #expect(!allowed(.appleOnDevice, partial: "six times two"))
    #expect(!allowed(.appleOnDevice, partial: "compare my builds"))
  }

  @Test func quickSessionDropsBeforeRunningQwen() async throws {
    let apple = QuickFake()
    let router = BrainRouter(apple, FakeServer()) { resources() }
    _ = try await router.route("ask Qwen to help", context: .init(), choice: .claudeHaiku, localFirst: true)
    _ = try await router.route("hello", context: .init(), choice: .ollamaQwen)
    #expect(apple.resets == 2 && apple.quickCalls == 0 && apple.fullCalls == 0)
  }

  @Test func quickSessionIsSingleUse() {
    let slot = QuickSessionSlot<Int>()
    slot.replace(1)
    slot.replace(2)
    #expect(slot.take() == 2)
    #expect(slot.take() == nil)
    slot.replace(3)
    slot.replace(nil)
    #expect(slot.take() == nil)
  }

  @Test @MainActor func quickLocalAnswerAndLaunch() async throws {
    let apple = QuickFake()
    let client = CloudBrainClient(spend: SpendTracker(), stub: CloudStub.self) { _ in
      Issue.record("Unexpected provider request")
      return nil
    }
    let router = BrainRouter(apple, FakeServer(), cloud: client)
    for (choice, strict) in [(BrainChoice.appleOnDevice, false), (.claudeHaiku, true), (.geminiFlash, false)] {
      var badges = [RouteBadge](), spoken = [String]()
      let result = try await router.route("What is the capital of France?", context: .init(),
        choice: choice, localFirst: true, strictLocalOnly: strict, badge: { badges.append($0) },
        chunk: { spoken.append($0) })
      #expect(result == .reply("Paris."))
      #expect(badges == [.local])
      #expect(spoken == (strict || choice == .appleOnDevice ? ["Paris."] : []))
    }
    apple.quick = .init("openApp", nil, nil, nil, nil, nil, "Mail")
    #expect(try await router.route("Switch to Mail", context: .init()) == .open("Mail"))
    #expect(apple.quickCalls == 4 && apple.fullCalls == 0)
  }

  @Test @MainActor func quickMissUsesFullAppleOrSelectedProviderWithoutLeakingSpeech() async throws {
    let apple = QuickFake()
    let client = CloudBrainClient(spend: SpendTracker(), stub: CloudStub.self) { _ in "quick-miss-test" }
    let router = BrainRouter(apple, FakeServer(), cloud: client)
    var heard = [String]()
    for bad in [RouterDecisionSnapshot("unsure", "discard"), .init("reply", "I don't know."),
      .init("reply", "..."), .init("reply", "I won't answer that."),
      .init("reply", "   "), .init("openApp", nil, nil, nil, nil, nil, "  "), .init("t3Status")] {
      apple.quick = bad
      let result = try await router.route("Who are you?", context: .init(), choice: .geminiFlash,
        strictLocalOnly: true, chunk: { heard.append($0) })
      #expect(result == .reply("Full answer."))
    }
    apple.failure = ErrorCode.guardrail
    #expect(try await router.route("Hello", context: .init()) == .reply("Full answer."))
    var badges = [RouteBadge]()
    let result = try await router.route("Who are you?", context: .init(), choice: .claudeHaiku,
      localFirst: true, badge: { badges.append($0) }, chunk: { heard.append($0) })
    #expect(result == .reply("Because the render is running."))
    #expect(badges == [.cloud] && apple.fullCalls == 8 && apple.quickCalls == 9)
    #expect(!heard.joined().contains("discard"))
    apple.failure = CancellationError()
    await #expect(throws: CancellationError.self) {
      try await router.route("Hello", context: .init(), choice: .claudeHaiku, localFirst: true)
    }
    #expect(CloudStub.requests.withLock { $0["quick-miss-test"]?.count } == 1)
  }

  @Test func quickSubjectRejectsNumbersArithmeticAndCalendarQuestions() {
    for text in ["How much is ３×７?", "one hundred and eleven", "nine squared", "thirty-first",
      "pi divided by pi", "what is half a dozen", "solve x + y", "square root of pi", "June",
      "which weekday", "day after tomorrow", "days until Christmas", "how long until midnight",
      "is it morning", "next Wednesday", "when is Easter", "what year is it", "quarter past noon",
      "what is the quotient", "compute the average", "sixtieth anniversary", "how long ago was that",
      "how old is the moon", "is it tonight", "tomorrow at dawn"] {
      #expect(!BrainRouter.quickSubject(text))
    }
    #expect(BrainRouter.quickSubject("What is the capital of France?"))
    #expect(BrainRouter.quickSubject("Switch to Mail"))
    #expect(BrainRouter.quickSubject("What does photosynthesis mean?"))
    #expect(!BrainRouter.quickSubject("What's the mean of these values?"))
  }

  @Test func quickExclusionsAndHistory() async throws {
    let apple = QuickFake()
    let router = BrainRouter(apple, FakeServer())
    for text in ["What is 17 times 23?", "What is two plus two", "multiply seven by nine",
      "what is twenty-three squared", "square root of pi", "What day is Christmas?",
      "Is it Friday?", "next weekend", "in September", "what month is it", "tomorrow at noon",
      "what is the time", "what is the date", "remind me at midnight", "compare builds",
      "start a task", "tell it hello", "ask Qwen a question"] {
      #expect(try await router.route(text, context: .init(), strictLocalOnly: true) == .reply("Full answer."))
    }
    var context = BrainContext()
    context.references.append("Hi", "Hello")
    context.exchanges = context.references.history()
    #expect(try await router.route("What about it?", context: context) == .reply("Full answer."))
    #expect(apple.quickCalls == 0)
  }
}
