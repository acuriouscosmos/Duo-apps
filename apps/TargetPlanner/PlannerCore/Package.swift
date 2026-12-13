// swift-tools-version: 6.0
// All app logic lives here (no UIKit/SwiftUI) so the app, the widgets and the tests share it.
import PackageDescription

let package = Package(
    name: "PlannerCore",
    platforms: [.iOS("27.0"), .macOS(.v15)],
    products: [.library(name: "PlannerCore", targets: ["PlannerCore"])],
    targets: [
        .target(name: "PlannerCore"),
        .testTarget(name: "PlannerCoreTests", dependencies: ["PlannerCore"],
                    resources: [.copy("Fixtures")]),
    ]
)
