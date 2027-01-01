// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SkyPort",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "CallCore", targets: ["CallCore"]),
        .library(name: "PairKit", targets: ["PairKit"]),
        .executable(name: "SkyPort", targets: ["MacHost"]),
        .executable(name: "SkyPortKeeper", targets: ["Keeper"]),
    ],
    targets: [
        .target(name: "CallCore"),
        // Pinned, prefixed sources from apple/swift-crypto. Match its Darwin exclusions.
        .target(name: "CCryptoBoringSSL", path: "Vendor/swift-crypto/Sources/CCryptoBoringSSL",
                exclude: ["hash.txt", "CMakeLists.txt", "crypto/bio/connect.cc",
                          "crypto/bio/socket_helper.cc", "crypto/bio/socket.cc"],
                resources: [.copy("PrivacyInfo.xcprivacy")]),
        .target(name: "CodeProvider", dependencies: ["CCryptoBoringSSL"], publicHeadersPath: "include"),
        .target(name: "PairKit", dependencies: ["CallCore", "CodeProvider"]),
        .target(name: "HostPolicy", dependencies: ["CallCore"]),
        .target(name: "LeaseKit", publicHeadersPath: "include", linkerSettings: [.linkedFramework("Security"), .linkedFramework("CoreFoundation")]),
        .executableTarget(name: "Keeper", dependencies: ["LeaseKit"]),
        .executableTarget(name: "MacHost", dependencies: ["CallCore", "PairKit", "HostPolicy", "LeaseKit"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "PairKitTests", dependencies: ["PairKit", "CallCore"]),
        .testTarget(name: "CallCoreTests", dependencies: ["CallCore"]),
        .testTarget(name: "HostPolicyTests", dependencies: ["HostPolicy", "CallCore"]),
    ],
    cxxLanguageStandard: .cxx17
)
