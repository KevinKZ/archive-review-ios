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
    name: "Archive Review", targets: ["AppModule"],
    bundleIdentifier: "local.videoarchive.review",
    displayVersion: "1.1.1", bundleVersion: "4",
    appIcon: .asset("AppIcon"),
    accentColor: .presetColor(.green),
    supportedDeviceFamilies: [.phone, .pad],
    supportedInterfaceOrientations: [.portrait, .landscapeLeft, .landscapeRight],
    capabilities: [.photoLibrary(purposeString: "Compare exported videos with originals and move only the videos you confirm to Recently Deleted.")],
    additionalInfoPlistContentFilePath: "FileSharing.plist"
))
targets.append(.executableTarget(name: "AppModule", dependencies: ["ArchiveCore"], resources: [.process("Assets.xcassets")]))
#else
products.append(.library(name: "ArchiveCore", targets: ["ArchiveCore"]))
#endif
let package = Package(name: "Archive Review", platforms: [.iOS(.v16)], products: products, targets: targets)
