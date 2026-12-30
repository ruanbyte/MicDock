// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Pin Sparkle's official binary and checksum. A local build without a feed
// neither resolves a remote dependency nor starts a background updater.
let feed = ProcessInfo.processInfo.environment["MICDOCK_FEED_URL"] ?? ""
let publicKey = ProcessInfo.processInfo.environment["MICDOCK_PUBLIC_ED_KEY"] ?? ""
let updatesEnabled = !feed.isEmpty || !publicKey.isEmpty
if updatesEnabled && (feed.isEmpty || publicKey.isEmpty) {
    FileHandle.standardError.write(Data("Set MICDOCK_FEED_URL and MICDOCK_PUBLIC_ED_KEY together.\n".utf8))
    exit(1)
}
let updateTargets: [Target] = updatesEnabled ? [
    .binaryTarget(name: "Sparkle",
        url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.2/Sparkle-for-Swift-Package-Manager.zip",
        checksum: "0510ce38ba0f7404ea1898c90eb6126990f995fca74e6d0e6145651e5896fa68")
] : []

let package = Package(
    name: "MicDesk",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "micdesk-probe", targets: ["MicDeskProbe"]),
        .executable(name: "MicDock", targets: ["MicDeskApp"]),
        .executable(name: "MicDeskLab", targets: ["MicDeskLab"])
    ],
    targets: [
        .target(name: "MicDeskCore"),
        .executableTarget(name: "MicDeskProbe", dependencies: ["MicDeskCore"]),
        .target(name: "CLc3", path: "Vendor/liblc3", exclude: ["LICENSE", "UPSTREAM.md"],
                sources: ["src"], publicHeadersPath: "include",
                cSettings: [.define("LC3_PLUS", to: "1"), .define("LC3_PLUS_HR", to: "0")]),
        .target(name: "MicDeskAudio", dependencies: ["MicDeskCore", "CLc3"]),
        .target(name: "MicDeskRadio", dependencies: ["MicDeskAudio","MicDeskCore"],
                path: "Sources/MicDeskLab", exclude: ["LabView.swift","MicDeskLab.swift"]),
        .executableTarget(name: "MicDeskLab", dependencies: ["MicDeskAudio", "MicDeskCore", "MicDeskRadio"],
                          path: "Sources/MicDeskLab", exclude: ["LabController.swift", "RadioLink.swift"]),
        .target(name: "CMicDeskPipe", path: "Driver/Pipe", publicHeadersPath: "include",
                linkerSettings: [.linkedFramework("CoreAudio"),.linkedFramework("CoreFoundation")]),
        .target(name: "MicDeskRoute", dependencies: ["CMicDeskPipe"]),
        .target(name: "MicDeskRecorder"),
        .target(name: "MicDeskStudio", dependencies: ["MicDeskCore"]),
        .target(name: "MicDeskEngine", dependencies: ["MicDeskRecorder","MicDeskRoute","MicDeskCore","MicDeskAudio","CLc3"]),
        .executableTarget(name: "MicDeskApp",
            dependencies: ["MicDeskStudio", "MicDeskRecorder", "MicDeskRoute", "MicDeskCore", "MicDeskAudio", "MicDeskEngine", "MicDeskRadio"]
                + (updatesEnabled ? ["Sparkle"] : []),
            swiftSettings: updatesEnabled ? [.define("MICDOCK_SPARKLE")] : [],
            linkerSettings: updatesEnabled ? [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])] : []),
        .testTarget(name: "MicDeskAppTests", dependencies: ["MicDeskApp","MicDeskStudio","MicDeskCore","MicDeskEngine","MicDeskRecorder","MicDeskRoute","MicDeskRadio"]),
        .testTarget(name: "MicDeskRouteTests", dependencies: ["MicDeskRoute"]),
        .testTarget(name: "MicDeskRecorderTests", dependencies: ["MicDeskRecorder"]),
        .testTarget(name: "MicDeskStudioTests", dependencies: ["MicDeskStudio","MicDeskCore"]),
        .testTarget(name: "MicDeskEngineTests", dependencies: ["MicDeskEngine","MicDeskCore","MicDeskAudio","MicDeskRecorder","MicDeskRoute"]),
        .testTarget(name: "MicDeskCoreTests", dependencies: ["MicDeskCore"]),
        .testTarget(name: "MicDeskLabTests", dependencies: ["MicDeskLab", "MicDeskRadio", "MicDeskAudio", "MicDeskCore", "CLc3"]),
        .testTarget(name: "MicDeskAudioTests", dependencies: ["MicDeskAudio", "MicDeskCore", "CLc3"])
    ] + updateTargets
)
