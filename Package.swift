// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PDFFormHelper",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "PDFFormHelper",
            targets: ["PDFFormHelper"]
        ),
    ],
    targets: [
        .target(
            name: "PDFFormHelper",
            dependencies: [],
            path: "Sources/PDFFormHelper",
            resources: [.process("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "PDFFormHelperTests",
            dependencies: ["PDFFormHelper"],
            path: "Tests/PDFFormHelperTests"
        ),
    ]
)
