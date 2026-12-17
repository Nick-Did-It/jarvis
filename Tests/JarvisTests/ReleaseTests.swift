import Foundation
import JarvisCore
import Testing

@testable import JarvisBrain

private let endpoint = "https://api.github.com/repos/Nick-Did-It/jarvis/releases/latest"

private final class ReleaseStub: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    guard let url = request.url, url.absoluteString == endpoint, request.httpMethod == "GET",
      request.httpBody == nil, request.httpBodyStream == nil,
      request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json",
      request.value(forHTTPHeaderField: "Authorization") == nil,
      request.value(forHTTPHeaderField: "x-api-key") == nil,
      request.value(forHTTPHeaderField: "x-goog-api-key") == nil,
      request.timeoutInterval == 10
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }

    // Each installed version selects a fixture without shared mutable state.
    var status = 200
    var data = Data(#"{"tag_name":"v0.3.0","html_url":"https://example.org/untrusted"}"#.utf8)
    switch request.value(forHTTPHeaderField: "User-Agent") {
    case "Jarvis/0.2.0", "Jarvis/0.3.0", "Jarvis/0.4.0": break
    case "Jarvis/1.0.0": status = 404
    case "Jarvis/1.0.1": status = 403
    case "Jarvis/1.0.2": data = Data(#"{"tag_name":"v2.0.0-rc1"}"#.utf8)
    case "Jarvis/1.0.3": data = Data(#"{"name":"v2.0.0"}"#.utf8)
    case "Jarvis/1.0.4": data.append(Data(repeating: 32, count: 65536 - data.count))
    case "Jarvis/1.0.5": data.append(Data(repeating: 32, count: 65537 - data.count))
    case "Jarvis/1.0.6": status = 302
    default:
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }
}

struct ReleaseTests {
  private func check(_ installed: String) async throws -> UpdateStatus {
    let client = CloudBrainClient(spend: SpendTracker(), stub: ReleaseStub.self) { _ in
      Issue.record("An update check requested a provider credential")
      return nil
    }
    return try await client.checkForUpdate(currentVersion: #require(AppVersion(installed)))
  }

  @Test func fixedDestinations() throws {
    #expect(try CloudBrainClient.validate(endpoint).absoluteString == endpoint)
    let page = CloudBrainClient.releasesPageURL.absoluteString
    #expect(page == "https://github.com/Nick-Did-It/jarvis/releases/latest")
    for bad in [
      page, endpoint + "/", endpoint + "?", endpoint + "?token=a", endpoint + "#fragment",
      endpoint.replacingOccurrences(of: "https:", with: "http:"),
      endpoint.replacingOccurrences(of: "api.", with: "user@api."),
      endpoint.replacingOccurrences(of: ".com/", with: ".com:443/"),
      endpoint.replacingOccurrences(of: ".com/", with: ".com.example.org/"),
      endpoint.replacingOccurrences(of: "/jarvis/", with: "/other/"),
      endpoint.replacingOccurrences(of: "latest", with: "%6catest"),
    ] {
      #expect(throws: ErrorCode.denied) { try CloudBrainClient.validate(bad) }
    }
  }

  @Test func comparesOnlyReleaseTag() async throws {
    #expect(try await check("0.2.0") == .available(AppVersion("0.3.0")!))
    #expect(try await check("0.3.0") == .upToDate)
    #expect(try await check("0.4.0") == .upToDate)
  }

  @Test func releaseHTTPStatus() async throws {
    #expect(try await check("1.0.0") == .noRelease)
    await #expect(throws: CloudError.http(403)) { try await check("1.0.1") }
    await #expect(throws: CloudError.http(302)) { try await check("1.0.6") }
  }

  @Test func invalidReleaseTags() async {
    await #expect(throws: CloudError.unavailable) { try await check("1.0.2") }
    await #expect(throws: CloudError.unavailable) { try await check("1.0.3") }
  }

  @Test func byteLimitWithoutContentLength() async throws {
    #expect(try await check("1.0.4") == .upToDate)
    await #expect(throws: CloudError.unavailable) { try await check("1.0.5") }
  }
}
