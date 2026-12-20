import Foundation

/// What someone wrote for Jarvis in `instructions.txt`. It shapes how he answers. Approvals,
/// permissions and privacy rules live in code, where nothing in this text can reach them.
public struct PersonalInstructions: Equatable, Sendable {
  /// Apple's on-device model has 8,192 tokens for everything, and this goes with every request.
  public static let limit = 2_000
  public let text: String
  public let isCut: Bool

  public init(_ raw: String = "") {
    let all = raw.split(whereSeparator: \.isNewline).map { TextCleaner.oneLine(String($0)) }
      .filter { !$0.isEmpty && !$0.hasPrefix("#") }.joined(separator: "\n")
    isCut = all.count > Self.limit
    // Stop at the last whole line that fits, so half a sentence never changes its meaning.
    let kept = all.prefix(Self.limit)
    text = !isCut ? all : kept.lastIndex(of: "\n").map { String(kept[..<$0]) } ?? String(kept)
  }

  public static let starter = """
    # Jarvis reads this before he answers you. Write plain sentences, one idea per line.
    # Lines that start with # are notes for you. He skips them.
    #
    # This can change how he talks and what he knows about you. It cannot change what needs
    # your approval, what he may open or control, or where your words go.
    # He uses the first 2,000 characters. If you pick a cloud brain, they go to that provider
    # with each request, so leave out passwords and anything private.

    Keep answers short, plain and friendly.
    Say what you don't know instead of guessing.

    # Ideas. Remove the # to use one, and change it to fit you.
    # Call me Sam.
    # My drummer is Ana and our band is called The Lanterns.
    # When I say "the site", I mean my Demo project.
    # Use metric units.

    """
}
