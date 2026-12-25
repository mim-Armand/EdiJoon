// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EdiJoon",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.executable(name: "EdiJoon", targets: ["StudioApp"])],
    targets: [
        .target(name: "CutCore", publicHeadersPath: "include"),
        .executableTarget(name: "StudioApp", dependencies: ["CutCore"], path: "Sources/Studio",
                          resources: [.process("Art")]),
        .testTarget(name: "CutCoreTests", dependencies: ["CutCore", "StudioApp"])
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .cxx20
)
