// swift-tools-version:5.9
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
  name: "Folio",
  platforms: [.macOS(.v14)],
  targets: [
    .target(
      name: "FolioCore", path: "Sources/FolioCore", exclude: ["vendor/LICENSE"],
      cxxSettings: [.headerSearchPath("vendor")]),
    .target(name: "FolioKit", dependencies: ["FolioCore"], path: "Sources/FolioKit"),
    .executableTarget(name: "Folio", dependencies: ["FolioKit"], path: "Sources/Folio"),
  ],
  swiftLanguageVersions: [.v5],
  cxxLanguageStandard: .cxx17
)
