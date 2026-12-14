// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReflectorLink",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ReflectorLink", targets: ["ReflectorLink"]),
        .library(name: "DStarCore", targets: ["DStarCore"]),
    ],
    targets: [
        // MMDVMHost's YSF / P25 / NXDN control, network and FEC classes (G4KLX, GPL-2.0), vendored unchanged,
        // plus shims (Log, JSON, UDP socket bridge, lookups) and a C API (include/MMDVMCore.h).
        .target(
            name: "MMDVMCore",
            cxxSettings: [
                .headerSearchPath("."),
                .define("USE_YSF"), .define("USE_P25"), .define("USE_NXDN"), .define("USE_M17"), .define("USE_DMR"), .define("USE_DSTAR"),
                .unsafeFlags(["-w"]),
            ]
        ),
        // Protocol core: MMDVM serial framing, D-STAR, reflector clients, gateway engine. No UI, no IOBluetooth.
        .target(
            name: "DStarCore",
            dependencies: ["MMDVMCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // SwiftUI app + Bluetooth RFCOMM transport.
        .executableTarget(
            name: "ReflectorLink",
            dependencies: ["DStarCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("IOKit")]
        ),
        .testTarget(
            name: "DStarCoreTests",
            dependencies: ["DStarCore", "MMDVMCore"],
            exclude: ["Fixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
