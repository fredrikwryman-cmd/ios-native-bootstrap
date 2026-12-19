// swift-tools-version: 6.0
// ETAPP 12b: ett lokalt paket runt den verifierade Tor-binären plus iCepas Objective-C-wrapper.
//
// Varför lokalt och inte iCepas eget paket: deras Package.swift deklarerar swift-tools-version 6.3,
// och macOS-runnern har Xcode upp till 26.6, som inte kan tolka den manifestversionen. Ett lokalt
// paket med tools 6.0 runt exakt samma binär och samma källkod kommer runt det utan att byta
// verktygskedja. Måluppdelningen är identisk med iCepas: TorCore klarar sig på systemheaders, medan
// CTor pratar med tor:s C-API och därför beror på binären.
//
// Binären ligger inte i git. scripts/fetch-tor-xcframework.sh hämtar den och kontrollerar
// SHA-256-summan mot den som är låst i iCepas eget manifest för tagg 409.18.1.
//
// Arkivet måste ligga inne i paketkatalogen: SwiftPM avvisar en binaryTarget-sökväg som pekar ut
// ur paketroten, så den kan inte ligga under Vendor/ bredvid.
//
// Sources/CTor och Sources/TorCore är kopierade ordagrant från
// https://github.com/iCepa/Tor.framework vid tagg 409.18.1. MIT, se LICENSE-Tor.framework.
import PackageDescription

let package = Package(
    name: "TorBinary",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "TorCore", targets: ["TorCore"]),
        .library(name: "CTor", targets: ["CTor"])
    ],
    targets: [
        // tor 0.4.9.18 med libevent 2.1.13, OpenSSL 4.1.1 och liblzma 5.8.4.
        // Slices: ios-arm64, ios-arm64_x86_64-simulator, macos-arm64_x86_64.
        .binaryTarget(name: "tor", path: "tor.xcframework"),
        // TORConfiguration, TORController, TORCircuit, TORNode, TORAuthKey, TOROnionAuth.
        // Rör inga tor-headers, bara systemsocketar, och beror därför inte på binären.
        .target(
            name: "TorCore",
            resources: [.process("PrivacyInfo.xcprivacy")],
            publicHeadersPath: "include"
        ),
        // TORThread, TORLogging, TORX25519KeyPair. Dessa pratar med tor:s C-API
        // (feature/api/tor_api.h, lib/log/log.h, event2/event.h) och behöver alltså binärens headers.
        // -lz behövs av tor och går inte att ange på en binaryTarget, därför här.
        .target(
            name: "CTor",
            dependencies: ["TorCore", "tor"],
            publicHeadersPath: "include",
            linkerSettings: [.linkedLibrary("z")]
        )
    ]
)
