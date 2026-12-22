// swift-tools-version:5.9
// MDPEngine: UI'dan bağımsız saf Swift çekirdek (protokol çözücü, görev kuralları,
// durum sınıflandırıcı). Linux'ta ve macOS'ta `swift test` ile test edilir.
import PackageDescription

let package = Package(
    name: "MDPEngine",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "MDPEngine", targets: ["MDPEngine"]),
    ],
    targets: [
        .target(name: "MDPEngine"),
        .testTarget(name: "MDPEngineTests", dependencies: ["MDPEngine"]),
    ]
)
