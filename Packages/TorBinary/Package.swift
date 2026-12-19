// swift-tools-version: 6.0
// ETAPP 12b: ett lokalt paket runt den verifierade Tor-binären.
//
// Varför lokalt och inte iCepas eget paket: deras Package.swift deklarerar swift-tools-version 6.3,
// och macOS-runnern har Xcode upp till 26.6, som inte kan tolka den manifestversionen. Ett lokalt
// paket med tools 6.0 runt exakt samma xcframework kommer runt det utan att byta verktygskedja.
//
// Binären ligger inte i git. scripts/fetch-tor-xcframework.sh hämtar den och kontrollerar
// SHA-256-summan mot den som är låst i iCepas eget manifest för tagg 409.18.1.
//
// Arkivet måste ligga inne i paketkatalogen: SwiftPM avvisar en binaryTarget-sökväg som pekar ut
// ur paketroten, så den kan inte ligga under Vendor/ bredvid.
import PackageDescription

let package = Package(
    name: "TorBinary",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "Tor", targets: ["tor"]),
    ],
    targets: [
        // tor 0.4.9.18 med libevent 2.1.13, OpenSSL 4.1.1 och liblzma 5.8.4.
        // Slices: ios-arm64, ios-arm64_x86_64-simulator, macos-arm64_x86_64.
        .binaryTarget(name: "tor", path: "tor.xcframework"),
    ]
)
