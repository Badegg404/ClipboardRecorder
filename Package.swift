// swift-tools-version:5.4
// Swift Package 版（有 Xcode 的机器可直接打开本目录构建）
// 本机无 Xcode 时请用 scripts/build.sh（直接 swiftc，已验证）
import PackageDescription

let package = Package(
    name: "ClipboardRecorder",
    targets: [
        .executableTarget(name: "ClipboardRecorder", path: "Sources")
    ]
)
