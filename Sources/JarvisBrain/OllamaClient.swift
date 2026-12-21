import Foundation
import JarvisCore

public actor OllamaClient: LocalModelServer {
  private let http: LoopbackHTTPClient
  public init() { http = LoopbackHTTPClient() }
  init(_ client: LoopbackHTTPClient) { http = client }
  private struct Models: Decodable { let models: [LoadedModel] }
  public func loadedModels() async throws -> [LoadedModel] {
    try JSONDecoder().decode(Models.self, from: await http.data("ps")).models
  }
  /// One `/api/tags` entry. A model that Ollama proxies to a cloud host carries `remote_host` or
  /// `remote_model`, whatever its tag is called.
  private struct Tag: Decodable {
    let name: String, size: UInt64
    let remote_host: String?, remote_model: String?
    var isRemote: Bool {
      [remote_host, remote_model].contains {
        !($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
      }
    }
  }
  private struct Tags: Decodable { let models: [Tag] }
  public func modelSize(_ name: String) async throws -> UInt64 {
    let tags = try JSONDecoder().decode(Tags.self, from: await http.data("tags"))
    guard let tag = tags.models.first(where: { $0.name == name }) else {
      throw ErrorCode.unavailable
    }
    // Text and screenshots never go to a cloud-backed model, even one without a `-cloud` tag.
    guard !tag.isRemote else { throw ErrorCode.denied }
    return tag.size
  }
  public func unload(_ name: String) async throws {
    _ = try await http.data(
      "generate", body: JSONSerialization.data(withJSONObject: ["model": name, "keep_alive": 0]))
  }
  public nonisolated func chat(_ req: OllamaChatRequest) -> AsyncThrowingStream<String, Error> {
    AsyncThrowingStream { c in
      let task = Task {
        do {
          let bytes = try await http.bytes("chat", body: JSONEncoder().encode(req))
          defer { bytes.task.cancel() }
          for try await line in bytes.lines {
            try Task.checkCancellation()
            guard
              let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              json["error"] == nil
            else { throw ErrorCode.invalid }
            if let m = json["message"] as? [String: Any], let text = m["content"] as? String {
              c.yield(text)
            }
            if json["done"] as? Bool == true { break }
          }
          c.finish()
        } catch { c.finish(throwing: error) }
      }
      c.onTermination = { _ in task.cancel() }
    }
  }
}
