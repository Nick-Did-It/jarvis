import Foundation
import JarvisCore
import Security

public enum KeychainStore {
  private static func query(_ choice: BrainChoice) -> [String: Any]? {
    guard let provider = choice.provider else { return nil }
    // The macOS file-based default is the user's login keychain. No iCloud sync.
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Bundle.main.bundleIdentifier ?? "net.nickdidit.jarvis",
      kSecAttrAccount as String: provider.lowercased() + "_api_key",
      kSecAttrSynchronizable as String: false,
    ]
  }
  private static func lookup(_ choice: BrainChoice) -> (key: String?, status: String) {
    guard var q = query(choice), let provider = choice.provider else { return (nil, "") }
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecSuccess, let data = result as? Data,
      let value = String(data: data, encoding: .utf8), !value.isEmpty
    {
      return (value, "Key saved in Keychain")
    }
    if status != errSecItemNotFound { return (nil, "Keychain unavailable") }
    if let value = ProcessInfo.processInfo.environment[provider.uppercased() + "_API_KEY"]?
      .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
    {
      return (value, "Using environment key")
    }
    return (nil, "No key set")
  }
  static func key(_ choice: BrainChoice) -> String? { lookup(choice).key }
  public static func status(_ choice: BrainChoice) -> String { lookup(choice).status }
  public static func save(_ key: String, for choice: BrainChoice) throws {
    let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var q = query(choice), !value.isEmpty, !value.contains(where: \.isWhitespace)
    else { throw ErrorCode.invalid }
    let change = [kSecValueData as String: Data(value.utf8)]
    var result = SecItemUpdate(q as CFDictionary, change as CFDictionary)
    if result == errSecItemNotFound {
      q.merge(change) { _, new in new }
      result = SecItemAdd(q as CFDictionary, nil)
    }
    guard result == errSecSuccess else { throw ErrorCode.permission }
  }
  public static func clear(_ choice: BrainChoice) throws {
    guard let q = query(choice) else { throw ErrorCode.invalid }
    let result = SecItemDelete(q as CFDictionary)
    guard result == errSecSuccess || result == errSecItemNotFound else {
      throw ErrorCode.permission
    }
  }
}
