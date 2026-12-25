// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
  name: "Tessera",
  platforms: [
    .iOS(.v17),
    .macOS(.v14),
  ],
  products: [
    .library(
      name: "Tessera",
      targets: ["Tessera"],
    ),
  ],
  targets: [
    .target(
      name: "TesseraCore",
    ),
    .target(
      name: "TesseraPlacementEngines",
      dependencies: ["TesseraCore"],
      exclude: [
        "README.md",
      ],
    ),
    .target(
      name: "TesseraCollisionShapeEditor",
      dependencies: ["TesseraCore"],
    ),
    .target(
      name: "Tessera",
      dependencies: [
        "TesseraCore",
        "TesseraPlacementEngines",
        "TesseraCollisionShapeEditor",
      ],
    ),
    .testTarget(
      name: "TesseraTests",
      dependencies: [
        "Tessera",
        "TesseraCore",
        "TesseraPlacementEngines",
        "TesseraCollisionShapeEditor",
      ],
    ),
  ],
)
