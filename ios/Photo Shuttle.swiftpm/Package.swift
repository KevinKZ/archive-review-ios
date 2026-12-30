// swift-tools-version: 5.9
import PackageDescription
#if canImport(AppleProductTypes)
import AppleProductTypes
#endif

var products: [Product] = []
var targets: [Target] = [
    .target(name: "ArchiveCore"),
    .testTarget(name: "ArchiveCoreTests", dependencies: ["ArchiveCore"], resources: [.copy("Fixtures")])
]
#if canImport(AppleProductTypes)
products.append(.iOSApplication(
    name: "Photo Shuttle", targets: ["AppModule"],
    bundleIdentifier: "local.videoarchive.review",
    displayVersion: "1.15", bundleVersion: "20",
    appIcon: .asset("AppIcon"),
    accentColor: .presetColor(.green),
    supportedDeviceFamilies: [.phone, .pad],
    supportedInterfaceOrientations: [.portrait, .landscapeLeft, .landscapeRight],
    capabilities: [.photoLibrary(purposeString: "Photo Shuttle prepares videos for PC backup, imports restored videos and moves only items you confirm to Recently Deleted.")],
    additionalInfoPlistContentFilePath: "FileSharing.plist"
))
targets.append(.executableTarget(name: "AppModule", dependencies: ["ArchiveCore"], resources: [.process("Assets.xcassets")]))
#else
products.append(.library(name: "ArchiveCore", targets: ["ArchiveCore"]))
#endif
let package = Package(name: "Photo Shuttle", platforms: [.iOS(.v16)], products: products, targets: targets)
