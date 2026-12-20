import AVFoundation
import AppKit
import JarvisCore
import ScreenCaptureKit
import Speech

@MainActor public final class PermissionsBroker {
  public private(set) var authorizedForControl = false
  public func disable() { authorizedForControl = false }
  public func restore(for mode: ComputerUseMode) {
    if requiredPermissions(mode).isSubset(of: status(mode)) {
      authorizedForControl = true
    }
  }
  func content() async throws -> SCShareableContent {
    guard authorizedForControl, CGPreflightScreenCaptureAccess() else { throw ErrorCode.permission }
    return try await SCShareableContent.current
  }
  public init() {}
  public func status(_ mode: ComputerUseMode?) -> Set<Permission> {
    var p = Set<Permission>()
    if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { p.insert(.microphone) }
    if SFSpeechRecognizer.authorizationStatus() == .authorized { p.insert(.speechRecognition) }
    if mode != nil {
      if CGPreflightScreenCaptureAccess() { p.insert(.screenRecording) }
      if CGPreflightListenEventAccess() { p.insert(.inputMonitoring) }
      if AXIsProcessTrusted() { p.insert(.accessibility) }
    }
    return p
  }
  public func launch() async {
    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
      _ = await AVCaptureDevice.requestAccess(for: .audio)
    }
    if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
      await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
        SFSpeechRecognizer.requestAuthorization { _ in c.resume() }
      }
    }
  }
  public func grant(_ p: Permission, mode: ComputerUseMode?) {
    let anchor: String
    switch p {
    case .microphone:
      if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
        Task { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        return
      }
      anchor = "Microphone"
    case .speechRecognition:
      if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
        SFSpeechRecognizer.requestAuthorization { _ in }
        return
      }
      anchor = "SpeechRecognition"
    case .screenRecording:
      guard mode != nil else { return }
      authorizedForControl = true
      if CGRequestScreenCaptureAccess() { return }
      anchor = "ScreenCapture"
    case .inputMonitoring:
      guard mode != nil else { return }
      authorizedForControl = true
      if CGRequestListenEventAccess() { return }
      anchor = "ListenEvent"
    case .accessibility:
      guard mode != nil else { return }
      authorizedForControl = true
      if AXIsProcessTrustedWithOptions(
        [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
      {
        return
      }
      anchor = "Accessibility"
    }
    let base = "x-apple.systempreferences:com.apple.preference.security"
    if !NSWorkspace.shared.open(URL(string: base + "?Privacy_" + anchor)!) {
      NSWorkspace.shared.open(URL(string: base)!)
    }
  }
}
