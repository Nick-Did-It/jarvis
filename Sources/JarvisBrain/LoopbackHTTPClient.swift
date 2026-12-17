import Foundation
import JarvisCore

final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
}
struct LoopbackHTTPClient: Sendable {
  private let session: URLSession
  init(stub: URLProtocol.Type? = nil) {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.urlCache = nil
    cfg.httpCookieStorage = nil
    cfg.urlCredentialStorage = nil
    cfg.connectionProxyDictionary = [:]
    cfg.timeoutIntervalForRequest = 30
    if let stub { cfg.protocolClasses = [stub] }
    session = URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
  }
  static func validate(_ raw: String) throws -> URL {
    guard
      raw.range(
        of: #"^http://(?:127\.0\.0\.1|\[::1\])(?::[0-9]+)?(?:/|$)"#, options: .regularExpression)
        != nil, let url = URL(string: raw), ["127.0.0.1", "[::1]", "::1"].contains(url.host ?? ""),
      url.user == nil
    else { throw ErrorCode.denied }
    return url
  }
  func bytes(_ route: String, body: Data? = nil) async throws -> URLSession.AsyncBytes {
    var request = URLRequest(url: try Self.validate("http://127.0.0.1:11434/api/" + route))
    if let body {
      request.httpMethod = "POST"
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    do {
      let (bytes, response) = try await session.bytes(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw ErrorCode.ollamaUnreachable
      }
      return bytes
    } catch { throw ErrorCode.ollamaUnreachable }
  }
  func data(_ route: String, body: Data? = nil) async throws -> Data {
    var result = Data()
    for try await byte in try await bytes(route, body: body) { result.append(byte) }
    return result
  }
}
