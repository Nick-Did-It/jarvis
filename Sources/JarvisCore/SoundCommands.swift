import Foundation

public enum VolumeRequest: Equatable, Sendable {
  case up, down, set(Int), mute(Bool), query
}

public enum MediaKey: Int, Sendable {
  // NX_KEYTYPE_PLAY, NX_KEYTYPE_NEXT and NX_KEYTYPE_PREVIOUS
  case playPause = 16, next, previous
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
  case "turn it up", "volume up", "turn the volume up": return .volume(.up)
  case "turn it down", "volume down", "turn the volume down": return .volume(.down)
  case "mute the sound": return .volume(.mute(true))
  case "unmute the sound": return .volume(.mute(false))
  case "whats the volume", "what is the volume": return .volume(.query)
  case "pause the music", "play music", "resume the music": return .music(.playPause)
  case "next song", "skip this song": return .music(.next)
  case "previous song": return .music(.previous)
  default:
    guard s.contains("volume ") else { return nil }
    for prefix in ["volume ", "set the volume to ", "set volume to "] where s.hasPrefix(prefix) {
      var number = String(s.dropFirst(prefix.count))
      if number.hasSuffix(" percent") { number.removeLast(8) }
      if let level = Int(number) ?? spokenLevels[number] { return .volume(.set(level)) }
    }
    return nil
  }
}
