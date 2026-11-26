// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "fan-run",
    targets: [
        .executableTarget(
            name: "fan-run",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "fan-runTests",
            dependencies: ["fan-run"],
            swiftSettings: [
                // The CLT ships the swift-testing macro plugin under a `testing/`
                // subdirectory that SPM does not search by default; add it so the
                // @Test / @Suite / #expect macros resolve without full Xcode.
                .unsafeFlags([
                    "-plugin-path",
                    "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
                ])
            ]
        )
    ]
)
