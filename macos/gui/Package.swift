// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "HuaweiVPN", platforms: [.macOS(.v14)], products: [.executable(name: "HuaweiVPN", targets: ["HuaweiVPN"])], targets: [.executableTarget(name: "HuaweiVPN")])
