// swift-tools-version: 6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
let package = Package(
  name: "Jarvis",
  platforms: [.macOS("26.0")],
  products: [.executable(name: "Jarvis", targets: ["JarvisApp"])],
  targets: [
    .target(name: "JarvisCore"),                                             // Swift 6 mode
    .target(name: "JarvisBrain", dependencies: ["JarvisCore"]),             // Swift 6 mode
    .target(name: "JarvisT3", dependencies: ["JarvisCore"]),                // Swift 6 mode
    .target(name: "JarvisAudio", dependencies: ["JarvisCore"], swiftSettings: v5),
    .target(name: "JarvisControl", dependencies: ["JarvisCore"], swiftSettings: v5),
    .executableTarget(name: "JarvisApp",
      dependencies: ["JarvisCore", "JarvisAudio", "JarvisBrain", "JarvisT3", "JarvisControl"],
      swiftSettings: v5),
    .testTarget(name: "JarvisTests",
      dependencies: ["JarvisCore", "JarvisBrain", "JarvisT3", "JarvisControl", "JarvisAudio"],
      resources: [.copy("Fixtures")]),
  ]
)
