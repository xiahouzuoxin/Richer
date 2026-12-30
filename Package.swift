// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RicherMarkdown",
    platforms: [.macOS(.v14)],
    products: [.library(name: "RicherMarkdown", targets: ["RicherMarkdown"])],
    dependencies: [.package(url:"https://github.com/mgriebling/SwiftMath.git", exact:"1.8.1")],
    targets: [
        .target(name: "RicherMarkdown", dependencies: ["SwiftMath"], path: "Richer/MarkdownKit"),
        .testTarget(name: "MarkdownKitTests", dependencies: ["RicherMarkdown"], path: "MarkdownKitTests")
    ]
)
