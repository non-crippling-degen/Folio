// swift-tools-version:5.9
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
  name: "Folio",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "Folio", targets: ["Folio"]),
    // A fake Libretro core the host tests load with dlopen.
    .library(name: "StubCore", type: .dynamic, targets: ["StubCore"]),
  ],
  targets: [
    .target(
      name: "FolioCore", path: "Sources/FolioCore", exclude: ["vendor/LICENSE"],
      cxxSettings: [.headerSearchPath("vendor")]),
    .target(name: "FolioKit", dependencies: ["FolioCore"], path: "Sources/FolioKit"),
    .executableTarget(name: "Folio", dependencies: ["FolioKit"], path: "Sources/Folio"),
    .executableTarget(
      name: "folio-bench", dependencies: ["FolioCore"], path: "Tools/folio-bench",
      linkerSettings: [.linkedFramework("Metal")]),
    .target(
      name: "StubCore", path: "Tests/StubCore",
      cSettings: [.headerSearchPath("../../Sources/FolioCore/vendor")]),
    .testTarget(name: "FolioCoreTests", dependencies: ["FolioCore"], path: "Tests/FolioCoreTests"),
    .testTarget(name: "FolioKitTests", dependencies: ["FolioKit"], path: "Tests/FolioKitTests"),
  ],
  swiftLanguageVersions: [.v5],
  cxxLanguageStandard: .cxx17
)
