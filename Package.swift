// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LidAccordion",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AccordionCore", targets: ["AccordionCore"]),
        .executable(name: "LidAccordion", targets: ["LidAccordion"]),
        .executable(name: "accordion-probe", targets: ["AccordionProbe"]),
    ],
    targets: [
        .target(
            name: "AccordionCore",
            path: "Sources/AccordionCore"
        ),
        .executableTarget(
            name: "LidAccordion",
            dependencies: ["AccordionCore"],
            path: "Sources/LidAccordion"
        ),
        .executableTarget(
            name: "AccordionProbe",
            dependencies: ["AccordionCore"],
            path: "Sources/AccordionProbe"
        ),
        .testTarget(
            name: "AccordionCoreTests",
            dependencies: ["AccordionCore"],
            path: "Tests/AccordionCoreTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)
