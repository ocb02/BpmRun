// swift-tools-version: 6.0
import PackageDescription

// Spotify Web API 연동. 앱 전체에서 Spotify 전용 코드는 이 패키지 안에만 둔다.
// UI(로그인 웹 시트)·Keychain 외의 로직은 전부 여기서 `swift test`로 검증한다.
let package = Package(
    name: "BpmSpotify",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [
        .library(name: "BpmSpotify", targets: ["BpmSpotify"]),
    ],
    dependencies: [
        .package(path: "../BpmCore"),
    ],
    targets: [
        .target(name: "BpmSpotify", dependencies: ["BpmCore"]),
        .testTarget(name: "BpmSpotifyTests", dependencies: ["BpmSpotify"]),
    ],
    swiftLanguageModes: [.v6]
)
