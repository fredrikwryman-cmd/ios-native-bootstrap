import Foundation
import Network

// ETAPP 12: proves the two rules the Tor transport exists to enforce — nothing leaves without a
// finished circuit, and nothing survives the circuit going down. The circuit itself is faked, because
// what is under test is the gate and the lifecycle, not Tor.
@main
struct TorTransportTests {

    /// A circuit we drive by hand. Reports exactly what a real engine reports, in the same order.
    final class FakeTorEngine: TorEngine {
        var onStateChange: ((TorConnectionState) -> Void)?
        var socksPort: UInt16?
        /// Matches a restartable engine by default; set false to stand in for the embedded one, which
        /// cannot be stopped and started again because tor's main loop never returns.
        var canRestartInProcess = true
        private(set) var startCount = 0
        private(set) var stopCount = 0
        private(set) var newCircuitCount = 0
        private(set) var lastDirectory: URL?
        /// Set to make start() fail the way a real engine would when it cannot reach the network.
        var failWith: String?

        func start(stateDirectory: URL) {
            startCount += 1
            lastDirectory = stateDirectory
            if let reason = failWith { onStateChange?(.error(reason)); return }
            onStateChange?(.bootstrapping(progress: 10))
        }
        func stop() { stopCount += 1; socksPort = nil; onStateChange?(.disconnected) }
        func requestNewCircuit() { newCircuitCount += 1 }

        /// Finish bootstrapping on a given port, as a real engine does once its listener is up.
        func finishBootstrap(port: UInt16) { socksPort = port; onStateChange?(.connected) }
        func report(_ state: TorConnectionState) { onStateChange?(state) }
    }

    static func expectBlocked(_ what: String, _ expectedMessage: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            preconditionFailure("FAIL: \(what) was allowed through, but nothing may leave without a circuit")
        } catch let err as RelayError {
            guard case .transportUnavailable(let reason) = err else {
                preconditionFailure("FAIL: \(what) threw \(err) instead of being blocked by the transport")
            }
            precondition(reason == expectedMessage, "FAIL: \(what) reported \"\(reason)\", expected \"\(expectedMessage)\"")
        } catch {
            preconditionFailure("FAIL: \(what) threw \(error) instead of a relay error")
        }
    }

    static func main() async throws {
        let waiting = "Väntar på Tor-krets..."
        let envelope = EncryptedEnvelope(v: 2, envelopeID: "test-envelope", kind: "text", ephemeralPub: "", ciphertext: "", createdAt: Date().timeIntervalSince1970)
        guard let queue = RelayQueue.create() else { preconditionFailure("FAIL: could not create a queue") }

        // ---------- fail closed ----------

        // Nothing installed at all. This is the state RelayClient.shared starts in, so a build that
        // forgets to install the transport cannot send a single byte.
        let bare = RelayClient()
        precondition(bare.transport == nil, "FAIL: a fresh client must have no route")
        await expectBlocked("send with no transport", waiting) { try await bare.send(envelope, toQueue: queue.queueId) }
        await expectBlocked("fetch with no transport", waiting) { _ = try await bare.fetch(queue: queue) }
        await expectBlocked("batch fetch with no transport", waiting) { _ = try await bare.fetchBatch(queues: [queue]) }

        // A transport that exists but has no finished circuit blocks just as hard, and says why.
        let engine = FakeTorEngine()
        let tor = TorTransportManager(engine: engine)
        let client = RelayClient(transport: tor)
        precondition(tor.state == .disconnected, "FAIL: a transport starts disconnected")
        precondition(tor.currentSession() == nil, "FAIL: no session before a circuit exists")
        await expectBlocked("send before bootstrap", waiting) { try await client.send(envelope, toQueue: queue.queueId) }

        tor.start()
        precondition(engine.startCount == 1, "FAIL: start must reach the engine")
        precondition(tor.state == .bootstrapping(progress: 10), "FAIL: the engine's progress must reach the transport, got \(tor.state)")
        precondition(tor.currentSession() == nil, "FAIL: no session while still bootstrapping")
        await expectBlocked("send at 10 percent", "Väntar på Tor-krets... 10 %") { try await client.send(envelope, toQueue: queue.queueId) }
        await expectBlocked("batch fetch at 10 percent", "Väntar på Tor-krets... 10 %") { _ = try await client.fetchBatch(queues: [queue]) }

        // An engine that fails reports its reason, and the reason is what the user is shown.
        let brokenEngine = FakeTorEngine()
        brokenEngine.failWith = "Tor kunde inte nå nätverket."
        let brokenTor = TorTransportManager(engine: brokenEngine)
        let brokenClient = RelayClient(transport: brokenTor)
        brokenTor.start()
        precondition(brokenTor.state == .error("Tor kunde inte nå nätverket."), "FAIL: an engine error must reach the transport")
        precondition(brokenTor.currentSession() == nil, "FAIL: no session in the error state")
        await expectBlocked("send after an engine error", "Tor kunde inte nå nätverket.") { try await brokenClient.send(envelope, toQueue: queue.queueId) }

        // ---------- the route, once there is one ----------

        engine.finishBootstrap(port: 39050)
        precondition(tor.state == .connected, "FAIL: a finished bootstrap must reach the transport")
        guard let session = tor.currentSession() else { preconditionFailure("FAIL: a finished circuit must yield a session") }
        precondition(tor.currentSession() === session, "FAIL: the session must be reused while the circuit lives")

        let cfg = session.configuration
        // The proxy is the whole point: one SOCKSv5 configuration, and no cache, cookies or shared state.
        precondition(cfg.proxyConfigurations.count == 1, "FAIL: expected exactly one proxy configuration, got \(cfg.proxyConfigurations.count)")
        precondition(cfg.urlCache == nil, "FAIL: the Tor session must not cache to disk")
        precondition(cfg.httpCookieStorage == nil, "FAIL: the Tor session must hold no cookies")
        precondition(cfg.httpShouldSetCookies == false, "FAIL: the Tor session must not set cookies")
        precondition(cfg.httpCookieAcceptPolicy == .never, "FAIL: the Tor session must accept no cookies")
        precondition(cfg.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData, "FAIL: the Tor session must ignore caches")
        precondition(cfg.waitsForConnectivity == false, "FAIL: the Tor session must not queue requests while offline")
        precondition(cfg.timeoutIntervalForRequest > 15, "FAIL: a circuit needs a longer timeout than a direct connection")

        // A port the Network framework cannot express must yield no session rather than an unproxied one.
        precondition(TorTransportManager.makeSession(socksPort: 0) == nil, "FAIL: port 0 must not produce a session")
        precondition(TorTransportManager.makeSession(socksPort: 9050) != nil, "FAIL: a valid port must produce a session")

        // The relay is addressed as an onion service, over the circuit, and never as a clearnet host.
        precondition(tor.baseURL.host()?.hasSuffix(".onion") == true, "FAIL: the relay must be an onion address, got \(tor.baseURL)")
        precondition(TorTransportManager.defaultOnionURL.absoluteString == "http://imckedpxfo2ydt3yxghnb5xqn6obrugzw7y5i6kwk63szh5v6nafq2ad.onion", "FAIL: the onion address changed")

        // ---------- nothing survives ----------

        guard let liveDirectory = tor.currentStateDirectory else { preconditionFailure("FAIL: a running engine must have a directory") }
        precondition(FileManager.default.fileExists(atPath: liveDirectory.path), "FAIL: the engine's directory must exist while it runs")
        precondition(engine.lastDirectory == liveDirectory, "FAIL: the engine must be started into that directory")
        precondition(tor.holdsSession, "FAIL: the transport should be holding the session it handed out")

        // Losing the circuit has to take the session with it in the same breath, or a request could
        // still go out on a session whose proxy is no longer there.
        engine.report(.bootstrapping(progress: 40))
        precondition(!tor.holdsSession, "FAIL: the session must die the moment the circuit does")
        precondition(tor.currentSession() == nil, "FAIL: no session once the circuit is gone")
        await expectBlocked("send after losing the circuit", "Väntar på Tor-krets... 40 %") { try await client.send(envelope, toQueue: queue.queueId) }

        // Backgrounding tears everything down and deletes what the engine wrote.
        engine.finishBootstrap(port: 39050)
        precondition(tor.currentSession() != nil, "FAIL: the circuit came back, so the session should too")
        tor.enterBackground()
        precondition(tor.state == .disconnected, "FAIL: backgrounding must disconnect")
        precondition(engine.stopCount >= 1, "FAIL: backgrounding must stop the engine")
        precondition(tor.currentStateDirectory == nil, "FAIL: no directory may be held after a teardown")
        precondition(!FileManager.default.fileExists(atPath: liveDirectory.path), "FAIL: the engine's directory must be deleted, not just forgotten")
        precondition(!tor.holdsSession, "FAIL: no session may survive backgrounding")
        await expectBlocked("send after backgrounding", waiting) { try await client.send(envelope, toQueue: queue.queueId) }

        // Burning the identity rotates the circuit and starts over in a different directory, so the
        // new identity never appears on the circuit the old one used.
        tor.start()
        engine.finishBootstrap(port: 39050)
        guard let beforeBurn = tor.currentStateDirectory else { preconditionFailure("FAIL: expected a directory before the burn") }
        let stopsBeforeBurn = engine.stopCount
        tor.burnIdentity()
        precondition(engine.newCircuitCount == 1, "FAIL: burning must ask the engine for a new circuit")
        precondition(engine.stopCount > stopsBeforeBurn, "FAIL: burning must stop the old circuit")
        precondition(!FileManager.default.fileExists(atPath: beforeBurn.path), "FAIL: the burned circuit's directory must be deleted")
        guard let afterBurn = tor.currentStateDirectory else { preconditionFailure("FAIL: expected a fresh directory after the burn") }
        precondition(afterBurn != beforeBurn, "FAIL: a burn must not reuse the old directory")
        precondition(!tor.state.isConnected, "FAIL: a burned circuit is not connected until it bootstraps again")
        await expectBlocked("send straight after a burn", "Väntar på Tor-krets... 10 %") { try await client.send(envelope, toQueue: queue.queueId) }

        // Two starts in a row must not leave an orphaned directory behind.
        let firstDirectory = tor.currentStateDirectory
        tor.start()
        precondition(tor.currentStateDirectory != firstDirectory, "FAIL: restarting must use a fresh directory")
        if let orphan = firstDirectory {
            precondition(!FileManager.default.fileExists(atPath: orphan.path), "FAIL: the previous directory must be deleted on restart")
        }
        // A start while connected is a no-op, so returning to the foreground does not drop a live circuit.
        engine.finishBootstrap(port: 39050)
        let connectedDirectory = tor.currentStateDirectory
        let startsBefore = engine.startCount
        tor.start()
        precondition(engine.startCount == startsBefore, "FAIL: start must be a no-op while connected")
        precondition(tor.currentStateDirectory == connectedDirectory, "FAIL: a live circuit must keep its directory")

        // ---------- status text ----------

        precondition(TorConnectionState.disconnected.statusText == waiting, "FAIL: the disconnected text is what Etapp 12 asks for")
        precondition(TorConnectionState.bootstrapping(progress: 0).statusText == waiting, "FAIL: zero progress reads as plain waiting")
        precondition(TorConnectionState.bootstrapping(progress: 73).statusText == "Väntar på Tor-krets... 73 %", "FAIL: progress is shown")
        precondition(TorConnectionState.connected.statusText == "Ansluten via Tor.", "FAIL: connected text")
        precondition(TorConnectionState.error("x").statusText == "x", "FAIL: an error shows its own reason")
        precondition(TorConnectionState.connected.isConnected, "FAIL: connected is connected")
        precondition(!TorConnectionState.bootstrapping(progress: 99).isConnected, "FAIL: 99 percent is not connected")

        // ---------- an engine that cannot be restarted in-process ----------

        // The embedded engine is the real case: tor_run_main never returns, so its working directory
        // has to survive a teardown. Deleting it under a live tor would break the circuit, but the
        // transport must still refuse every request while the circuit is down.
        let pinnedEngine = FakeTorEngine()
        pinnedEngine.canRestartInProcess = false
        let pinnedTor = TorTransportManager(engine: pinnedEngine)
        let pinnedClient = RelayClient(transport: pinnedTor)
        pinnedTor.start()
        pinnedEngine.finishBootstrap(port: 39051)
        guard let pinnedDirectory = pinnedTor.currentStateDirectory else { preconditionFailure("FAIL: expected a directory") }
        precondition(FileManager.default.fileExists(atPath: pinnedDirectory.path), "FAIL: the pinned directory must exist")
        precondition(pinnedTor.currentSession() != nil, "FAIL: a connected pinned engine must yield a session")

        pinnedTor.enterBackground()
        precondition(pinnedTor.state == .disconnected, "FAIL: backgrounding must still disconnect")
        precondition(!pinnedTor.holdsSession, "FAIL: the session must still die on backgrounding")
        precondition(pinnedTor.currentSession() == nil, "FAIL: no session while the circuit is down")
        await expectBlocked("send after backgrounding a pinned engine", waiting) { try await pinnedClient.send(envelope, toQueue: queue.queueId) }
        precondition(pinnedTor.currentStateDirectory == pinnedDirectory, "FAIL: a pinned engine keeps its directory")
        precondition(FileManager.default.fileExists(atPath: pinnedDirectory.path), "FAIL: the pinned directory must not be deleted under a running tor")

        // Coming back to the foreground reuses the same directory rather than starting a second tor.
        let startsBeforeResume = pinnedEngine.startCount
        pinnedTor.start()
        precondition(pinnedEngine.startCount == startsBeforeResume + 1, "FAIL: resuming must reach the engine")
        precondition(pinnedTor.currentStateDirectory == pinnedDirectory, "FAIL: resuming must reuse the directory")
        pinnedEngine.finishBootstrap(port: 39051)
        precondition(pinnedTor.currentSession() != nil, "FAIL: the session must come back with the circuit")

        // Burning the identity also keeps the directory, but must still rotate the circuit and block.
        let circuitsBeforeBurn = pinnedEngine.newCircuitCount
        pinnedTor.burnIdentity()
        precondition(pinnedEngine.newCircuitCount == circuitsBeforeBurn + 1, "FAIL: burning must rotate the circuit")
        precondition(pinnedTor.currentStateDirectory == pinnedDirectory, "FAIL: burning keeps the pinned directory")
        precondition(!pinnedTor.state.isConnected, "FAIL: a burned circuit is not connected")
        await expectBlocked("send straight after burning a pinned engine", "Väntar på Tor-krets... 10 %") { try await pinnedClient.send(envelope, toQueue: queue.queueId) }

        // ---------- bootstrap-phase parsing ----------

        precondition(TorBootstrapPhase.progress("NOTICE BOOTSTRAP PROGRESS=100 TAG=done SUMMARY=\"Done\"") == 100, "FAIL: parse a finished phase")
        precondition(TorBootstrapPhase.progress("NOTICE BOOTSTRAP PROGRESS=5 TAG=conn SUMMARY=\"Connecting\"") == 5, "FAIL: parse an early phase")
        precondition(TorBootstrapPhase.progress("NOTICE BOOTSTRAP TAG=done") == nil, "FAIL: a phase without progress yields nothing")
        precondition(TorBootstrapPhase.progress(nil) == nil, "FAIL: no phase yields nothing")

        tor.stop()
        brokenTor.stop()
        pinnedTor.stop()
        print("PASS: fail-closed relay transport, SOCKS5-only session, ephemeral Tor state, teardown on background and identity burn, pinned-directory engine, bootstrap-phase parsing")
    }
}
