// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "OSTTDictation",
    platforms: [.macOS("15.0")],
    targets: [
        // What can be decided without macOS UI: parsing OSTT's output, the
        // hold-to-talk gesture, the processing action templates.
        .target(name: "DictateCore"),
        .executableTarget(name: "OSTTDictation", dependencies: ["DictateCore"]),
        .testTarget(name: "DictateCoreTests", dependencies: ["DictateCore"]),
    ]
)
