import SwiftUI

@main
struct BootstrapApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @State private var tested = false
    private func info(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "Unknown"
    }
    var body: some View {
        VStack(spacing: 18) {
            Text("Native Bootstrap").font(.largeTitle.bold())
            Text("Version \(info("CFBundleShortVersionString")) · Build \(info("CFBundleVersion"))")
            Text("Native SwiftUI")
            Text("Uppdatering verifierad").font(.headline).foregroundStyle(.orange)
            Text("Commit: \(info("SourceCommit"))").font(.caption.monospaced()).textSelection(.enabled)
            Text("Xcode: \(info("BuildXcode"))").font(.caption.monospaced())
            Button("Testa") { tested = true }.buttonStyle(.borderedProminent)
            if tested { Text("Interaktion fungerar.").accessibilityIdentifier("test-result") }
        }
        .padding(24)
        .tint(.orange)
    }
}
