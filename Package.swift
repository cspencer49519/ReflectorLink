// swift-tools-version: 6.0
import PackageDescription

// One protocol core (MMDVMCore, DStarCore, AppCore) and a native front end per OS:
// SwiftUI on macOS, GTK 4 on Linux, Win32 on Windows.

var products: [Product] = [
    .library(name: "DStarCore", targets: ["DStarCore"]),
]

var targets: [Target] = [
    // MMDVMHost's YSF / P25 / NXDN / M17 control, network and FEC classes (G4KLX, GPL-2.0), vendored unchanged,
    // plus shims (Log, JSON, UDP socket bridge, lookups) and a C API (include/MMDVMCore.h).
    .target(
        name: "MMDVMCore",
        cxxSettings: [
            .headerSearchPath("."),
            .define("USE_YSF"), .define("USE_P25"), .define("USE_NXDN"), .define("USE_M17"), .define("USE_DMR"), .define("USE_DSTAR"),
            .define("_CRT_SECURE_NO_WARNINGS", .when(platforms: [.windows])),
            .define("NOMINMAX", .when(platforms: [.windows])),
            .define("WIN32_LEAN_AND_MEAN", .when(platforms: [.windows])),
            // The runner's MSVC STL asks for a newer Clang than the Swift toolchain bundles; the vendored code needs
            // nothing from it that the mismatch affects.
            .define("_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH", .when(platforms: [.windows])),
            .unsafeFlags(["-w"]),
        ]
    ),
    // OS glue in C: serial-port discovery (sysfs, SetupAPI), Win32 serial I/O, and Bluetooth SPP sockets
    // (BlueZ RFCOMM after an SDP lookup on Linux, AF_BTH on Windows). Empty on macOS, which uses IOKit and IOBluetooth.
    .target(
        name: "PlatformIO",
        cSettings: [.define("_CRT_SECURE_NO_WARNINGS", .when(platforms: [.windows]))],
        linkerSettings: [
            .linkedLibrary("setupapi", .when(platforms: [.windows])),
            .linkedLibrary("advapi32", .when(platforms: [.windows])),
            .linkedLibrary("ws2_32", .when(platforms: [.windows])),
            .linkedLibrary("bthprops", .when(platforms: [.windows])),
        ]
    ),
    // Protocol core: MMDVM serial framing, D-STAR, reflector clients, gateway engine. No UI.
    .target(
        name: "DStarCore",
        dependencies: ["MMDVMCore", "PlatformIO"],
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // The app model every front end shares: settings, device lists, link actions, last heard, log.
    .target(
        name: "AppCore",
        dependencies: ["DStarCore", "PlatformIO"],
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
        name: "DStarCoreTests",
        dependencies: ["DStarCore", "MMDVMCore", "AppCore"],
        exclude: ["Fixtures"],
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
]

#if os(macOS)
products.append(.executable(name: "ReflectorLink", targets: ["ReflectorLink"]))
targets.append(
    // SwiftUI app + IOBluetooth RFCOMM transport.
    .executableTarget(
        name: "ReflectorLink",
        dependencies: ["AppCore"],
        swiftSettings: [.swiftLanguageMode(.v5)],
        linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("IOKit")]
    )
)
#elseif os(Linux)
products.append(.executable(name: "reflectorlink", targets: ["ReflectorLinkGTK"]))
targets.append(contentsOf: [
    .systemLibrary(
        name: "CGtk",
        pkgConfig: "gtk4",
        providers: [.apt(["libgtk-4-dev"]), .yum(["gtk4-devel"])]
    ),
    // GTK 4 front end.
    .executableTarget(
        name: "ReflectorLinkGTK",
        dependencies: ["AppCore", "CGtk"],
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
])
#elseif os(Windows)
products.append(.executable(name: "ReflectorLink", targets: ["ReflectorLinkWin"]))
targets.append(contentsOf: [
    // Win32 + common controls v6 behind plain C calls.
    .target(
        name: "CWin32",
        cSettings: [.define("_CRT_SECURE_NO_WARNINGS")],
        linkerSettings: [.linkedLibrary("user32"), .linkedLibrary("gdi32"), .linkedLibrary("kernel32"), .linkedLibrary("shell32")]
    ),
    // Win32 front end.
    .executableTarget(
        name: "ReflectorLinkWin",
        dependencies: ["AppCore", "CWin32"],
        swiftSettings: [.swiftLanguageMode(.v5)],
        linkerSettings: [.unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"])]
    ),
])
#endif

let package = Package(
    name: "ReflectorLink",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets,
    cxxLanguageStandard: .cxx17
)
