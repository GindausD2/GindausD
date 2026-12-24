// swift-tools-version: 5.9
import PackageDescription
import Foundation

// On Apple hosts the original app and extension products are the default.
#if os(Linux)
let coreOnly = true
#else
let coreOnly = ProcessInfo.processInfo.environment["MAX_BRAIN_ONLY"] == "1"
#endif

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let otherTests = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Tests").path))?
    .filter { $0 != "ConnectedMemoryTests.swift" } ?? []

let package = coreOnly ? Package(
    name: "MaxBrain",
    platforms: [.iOS("18.0"), .macOS(.v14), .watchOS("11.0")],
    targets: [
        .target(name: "MaxBrain", path: "Sources/MaxBrain"),
        .testTarget(name: "BrainTests", dependencies: ["MaxBrain"], path: "BrainTests"),
        .testTarget(name: "GraphTests", dependencies: ["MaxBrain"], path: "Tests", exclude: otherTests,
                    sources: ["ConnectedMemoryTests.swift"], swiftSettings: [.define("MAX_BRAIN_CORE")])
    ]
) : Package(
    name: "Max",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        .executable(
            name: "Max",
            targets: ["Max"]
        ),
        // The MaxLiveActivity widget extension is built as a library here
        // for source organization. The actual app extension target must be
        // created in Xcode (File → New → Target → Widget Extension) and
        // linked against the sources in Sources/MaxLiveActivity/.
        .library(
            name: "MaxLiveActivity",
            targets: ["MaxLiveActivity"]
        ),
        // The MaxWidget home-screen / lock-screen widget extension.
        // Xcode setup: File → New → Target → Widget Extension → "MaxWidget"
        //   1. Point source folder at Sources/MaxWidget/
        //   2. Add App Group "group.com.gindausd.max" to main app + this target
        //   3. Add URL scheme "maxapp" to main app target → Info → URL Types
        .library(
            name: "MaxWidget",
            targets: ["MaxWidget"]
        )
    ],
    dependencies: [.package(url: "https://github.com/supabase/supabase-swift.git", from: "2.0.0")],
    targets: [
        // ── Main app ─────────────────────────────────────────────────────────
        .executableTarget(
            name: "Max",
            dependencies: [.product(name: "Supabase", package: "supabase-swift")],
            path: "Sources",
            sources: ["Max", "MaxThoughts", "MaxBrain", "SharedBrand"],
            resources: [
                .process("Max/Resources")
            ],
            swiftSettings: [
                .enableUpcomingFeature("BareSlashRegexLiterals"),
                .enableUpcomingFeature("ConciseMagicFile"),
                .enableUpcomingFeature("ImplicitOpenExistentials"),
                .enableUpcomingFeature("ForwardTrailingClosures")
            ],
            linkerSettings: [
                .linkedFramework("AppIntents"),
                .linkedFramework("WidgetKit")
            ]
        ),

        // ── Dynamic Island / Live Activity widget extension ───────────────────
        // Sources: Sources/MaxLiveActivity/MaxLiveActivityWidget.swift
        //
        // Xcode setup:
        //   1. Add a Widget Extension target named "MaxLiveActivity"
        //   2. Point it at Sources/MaxLiveActivity/
        //   3. Add MaxActivityAttributes.swift (from Sources/Max/LiveActivity/)
        //      to the widget extension's target membership
        //   4. In main app Info.plist: NSSupportsLiveActivities = YES
        //   5. Enable "Push Notifications" capability on the main app target
        .target(
            name: "MaxLiveActivity",
            dependencies: [],
            path: "Sources/MaxLiveActivity",
            linkerSettings: [
                .linkedFramework("WidgetKit"),
                .linkedFramework("ActivityKit"),
                .linkedFramework("SwiftUI")
            ]
        ),

        // ── Home screen / lock screen widget extension ───────────────────────
        .target(
            name: "MaxWidget",
            dependencies: [],
            path: "Sources/MaxWidget",
            linkerSettings: [
                .linkedFramework("WidgetKit"),
                .linkedFramework("SwiftUI")
            ]
        )
    ]
)
