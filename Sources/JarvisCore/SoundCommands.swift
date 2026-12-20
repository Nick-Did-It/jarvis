import Foundation

public enum VolumeRequest: Equatable, Sendable {
  case up, down, set(Int), mute(Bool), query
}

public enum MediaKey: Sendable {
  case play, pause, next, previous

  /// Core Audio reports output activity, not the state of the media key's target.
  public func skipReason(playing: [String]?) -> String? {
    let music = ["com.apple.music", "com.spotify.client"]
    let others = ["com.apple.podcasts", "com.apple.tv", "com.tidal", "org.videolan.vlc",
      "com.google.chrome", "com.apple.safari", "com.apple.webkit", "org.mozilla.firefox",
      "company.thebrowser.browser", "com.brave.browser", "com.microsoft.edgemac"]
    func active(_ players: [String]) -> Bool {
      (playing ?? []).contains { bundle in
        let id = bundle.lowercased()
        return players.contains { id == $0 || id.hasPrefix($0 + ".") }
      }
    }
    switch self {
    case .pause where !active(music + others): return "I don't see music playing."
    case .play where active(music): return "Music is already playing."
    default: return nil
    }
  }
}

private let spokenLevels: [String: Int] = {
  let words = NumberFormatter()
  words.locale = Locale(identifier: "en_US")
  words.numberStyle = .spellOut
  var levels = [String: Int]()
  for n in 0...100 {
    if let name = words.string(from: NSNumber(value: n)) { levels[TextCleaner.normalize(name)] = n }
  }
  return levels
}()

func soundCommand(_ s: String) -> Command? {
  switch s {
  case "turn it up", "volume up", "turn the volume up", "turn up the volume", "louder": return .volume(.up)
  case "turn it down", "volume down", "turn the volume down", "turn down the volume", "quieter": return .volume(.down)
  case "mute the sound": return .volume(.mute(true))
  case "unmute the sound": return .volume(.mute(false))
  case "whats the volume", "what is the volume": return .volume(.query)
  case "pause the music", "pause music", "pause the song": return .music(.pause)
  case "play music", "resume the music": return .music(.play)
  case "next song", "skip this song", "next track", "skip song": return .music(.next)
  case "previous song", "previous track": return .music(.previous)
  default:
    guard s.contains("volume ") else { return nil }
    for prefix in ["volume ", "set the volume to ", "set volume to ", "turn the volume to "] where s.hasPrefix(prefix) {
      var number = String(s.dropFirst(prefix.count))
      if number.hasSuffix(" percent") { number.removeLast(8) }
      if let level = Int(number) ?? spokenLevels[number] { return .volume(.set(level)) }
    }
    return nil
  }
}
