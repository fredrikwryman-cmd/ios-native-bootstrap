import Foundation
import Network
import Combine

// ETAPP 12: all relay traffic leaves the device through a Tor circuit, or it does not leave at all.
//
// The point is the IP address. Everything from Etapp 09 to 11 hides what is said and who says it, but
// the relay still sees where the packet came from, and so does everyone between the phone and the relay.
// Routing to an onion service removes that: the circuit hides the client from the service, the onion
// address hides the service from the network, and neither end learns the other's address.
//
// Two rules hold this together:
//
//   Fail closed. There is no direct route. RelayClient is handed a transport, and a transport that is
//   not on a finished circuit hands back no session at all, so a send cannot quietly fall back to the
//   phone's own IP while Tor is still bootstrapping or has died. A blocked message is a far smaller
//   problem than a message that silently reveals where the sender is.
//
//   Nothing survives. The engine is started into a freshly named directory, the session is ephemeral,
//   and backgrounding or burning the identity tears both down. A new start is a new directory, so the
//   client never reuses the onion-client keys or the guard selection of a previous run.
//
// The circuit itself comes from a TorEngine. That boundary exists because the engine is the one piece
// that has to be a third-party dependency, and because the command-line test binaries can exercise
// every rule above against a fake engine without linking Tor at all.

/// What the UI and StudioHost are told. `progress` is Tor's own bootstrap percentage, 0...100.
enum TorConnectionState: Equatable {
    case disconnected
    case bootstrapping(progress: Int)
    case connected
    case error(String)

    /// Shown to the user as-is. The bootstrapping text is the string Etapp 12 asks for.
    var statusText: String {
        switch self {
        case .disconnected: return "Väntar på Tor-krets..."
        case .bootstrapping(let p): return p > 0 ? "Väntar på Tor-krets... \(p) %" : "Väntar på Tor-krets..."
        case .connected: return "Ansluten via Tor."
        case .error(let reason): return reason
        }
    }

    var isConnected: Bool { if case .connected = self { return true }; return false }
}

/// The circuit provider. One implementation wraps a real Tor client; the tests use a fake one.
///
/// An implementation must: report every state change through `onStateChange`, including bootstrap
/// progress; publish its SOCKS5 listener port only once it is actually accepting connections; keep all
/// state inside the directory it is handed; and leave nothing behind after `stop()`.
protocol TorEngine: AnyObject {
    var onStateChange: ((TorConnectionState) -> Void)? { get set }
    /// The loopback port the engine's SOCKS5 listener is on. Nil until it is listening.
    var socksPort: UInt16? { get }
    /// True when the engine can be torn down and started again in the same process. Tor's own entry
    /// point runs its main loop until the process exits, so the embedded engine answers false and the
    /// transport then keeps the working directory alive instead of deleting it under a running tor.
    var canRestartInProcess: Bool { get }
    /// Persistent, app-private directory for embedded engines that remain alive for the process.
    var stateDirectoryRoot: URL? { get }
    func start(stateDirectory: URL)
    func stop()
    /// Drop the current circuit and build a new one. Used when the identity is burned.
    func requestNewCircuit()
}

extension TorEngine {
    var stateDirectoryRoot: URL? { nil }
}

/// The engine this build ships with: none. It reports an error instead of a circuit, which keeps the
/// app fail-closed and truthful rather than silently routing around Tor.
final class UnavailableTorEngine: TorEngine {
    var onStateChange: ((TorConnectionState) -> Void)?
    private(set) var socksPort: UInt16?
    let canRestartInProcess = true
    static let reason = "Ingen Tor-motor är inbyggd i det här bygget. Trafiken är blockerad."

    func start(stateDirectory: URL) { onStateChange?(.error(Self.reason)) }
    func stop() { socksPort = nil; onStateChange?(.disconnected) }
    func requestNewCircuit() {}
}

// proxyConfigurations and ProxyConfiguration need iOS 17 / macOS 14. The app targets iOS 18, and the
// test binary is built against the current macOS SDK, so neither needs an availability guard.
final class TorTransportManager: ObservableObject, RelayTransport {
    /// The relay's onion service. Overridable so a build can be pointed somewhere else without a
    /// code change, but there is no plain-HTTPS fallback: the override has to be another onion.
    static let defaultOnionURL = URL(string: "http://imckedpxfo2ydt3yxghnb5xqn6obrugzw7y5i6kwk63szh5v6nafq2ad.onion")!
    static let shared = TorTransportManager(engine: TorTransportManager.productionEngine())

    /// The engine the app ships with. A build without the Tor package falls back to the unavailable
    /// engine, which blocks everything, rather than to anything that would leave traffic unprotected.
    static func productionEngine() -> TorEngine {
        #if canImport(CTor) && canImport(TorCore)
        return EmbeddedTorEngine()
        #else
        return UnavailableTorEngine()
        #endif
    }

    let baseURL: URL
    @Published private(set) var state: TorConnectionState = .disconnected
    /// Called on every state change, in addition to the published property, so a consumer outside
    /// SwiftUI (the web bridge) does not have to hold a subscription to learn the circuit is gone.
    var onStateChange: ((TorConnectionState) -> Void)?

    private let engine: TorEngine
    private let fileManager: FileManager
    private var stateDirectory: URL?
    private var liveSession: URLSession?

    init(baseURL: URL = TorTransportManager.defaultOnionURL, engine: TorEngine = UnavailableTorEngine(), fileManager: FileManager = .default) {
        self.baseURL = baseURL
        self.engine = engine
        self.fileManager = fileManager
        engine.onStateChange = { [weak self] next in self?.apply(next) }
    }

    // MARK: lifecycle

    /// Build a circuit. Each start gets its own directory, so nothing from a previous run is reused.
    func start() {
        if case .connected = state { return }
        startFresh()
    }

    private func startFresh() {
        // An engine that cannot be restarted is still running in its directory, so the directory stays
        // and the same one is handed back. Deleting it under a live tor would break the circuit.
        let keepDirectory = !engine.canRestartInProcess && stateDirectory != nil
        tearDown(reportingState: nil, keepingDirectory: keepDirectory)
        let directory: URL
        if keepDirectory, let existing = stateDirectory {
            directory = existing
        } else {
            let root = engine.stateDirectoryRoot ?? fileManager.temporaryDirectory
            let fresh = engine.stateDirectoryRoot == nil
                ? root.appendingPathComponent("tor-\(UUID().uuidString)", isDirectory: true)
                : root.appendingPathComponent("tor", isDirectory: true)
            do {
                if fileManager.fileExists(atPath: fresh.path) { try fileManager.removeItem(at: fresh) }
                try fileManager.createDirectory(at: fresh, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var excluded = fresh
                try excluded.setResourceValues(values)
            } catch {
                apply(.error("Tor kunde inte skapa sin arbetskatalog."))
                return
            }
            stateDirectory = fresh
            directory = fresh
        }
        apply(.bootstrapping(progress: 0))
        engine.start(stateDirectory: directory)
    }

    /// Stop the circuit, drop the session and delete everything the engine wrote.
    func stop() { tearDown(reportingState: .disconnected, keepingDirectory: !engine.canRestartInProcess) }

    /// The app is no longer in front. Krav 4: the circuit goes down and the temporary keys go with it.
    func enterBackground() { stop() }

    /// Krav 4: burning the identity must not leave the old circuit in place, because the relay would
    /// otherwise see the new identity arrive on the same circuit the old one used.
    func burnIdentity() {
        engine.requestNewCircuit()
        startFresh()
    }

    /// Same rotation on demand, from the security centre. Separate from burnIdentity so the button in
    /// the settings tab cannot be mistaken in the code for the one that destroys the keys.
    func requestNewCircuit() {
        engine.requestNewCircuit()
        startFresh()
    }

    private func tearDown(reportingState next: TorConnectionState?, keepingDirectory keep: Bool = false) {
        liveSession?.invalidateAndCancel()
        liveSession = nil
        engine.stop()
        if !keep, let directory = stateDirectory {
            try? fileManager.removeItem(at: directory)
            stateDirectory = nil
        }
        if let next { apply(next) }
    }

    private func apply(_ next: TorConnectionState) {
        // Losing the circuit has to invalidate the session in the same breath. A session that outlived
        // its circuit is the one way a request could still go out unprotected.
        if !next.isConnected, liveSession != nil {
            liveSession?.invalidateAndCancel()
            liveSession = nil
        }
        state = next
        onStateChange?(next)
    }

    // MARK: RelayTransport

    /// Nil unless there is a finished circuit and a listener to hand it to. This is the fail-closed gate.
    func currentSession() -> URLSession? {
        guard case .connected = state, let port = engine.socksPort else { return nil }
        if let existing = liveSession { return existing }
        // A port the Network framework will not accept means there is no proxy to point at, and a
        // session without a proxy is a direct connection. Refuse instead.
        guard let fresh = Self.makeSession(socksPort: port) else { return nil }
        liveSession = fresh
        return fresh
    }

    var blockedReason: String { state.statusText }

    /// The session every relay request goes through.
    ///
    /// `proxyConfigurations` is the route, not `connectionProxyDictionary`: the SOCKS keys in the old
    /// dictionary are macOS-only and are ignored on iOS, so configuring SOCKS that way would have sent
    /// every request out directly with no error at all. A SOCKSv5 ProxyConfiguration also resolves the
    /// destination name at the proxy, which is what keeps a .onion address out of the device's DNS.
    /// The proxy itself is addressed by loopback IP, never by name, so there is nothing to look up.
    /// Returns nil rather than an unproxied session if the port cannot be expressed as an endpoint.
    static func makeSession(socksPort: UInt16) -> URLSession? {
        // Port 0 is "any port", never a listener. Treat it as no proxy at all rather than building a
        // session that would connect directly.
        guard socksPort != 0, let port = NWEndpoint.Port(rawValue: socksPort) else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        // Circuits are slow compared to a direct connection; the old 12 s would time out mid-handshake.
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 60
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        // Few parallel streams over the circuit: a burst of connections is both slow over Tor and a
        // more distinctive traffic pattern than a couple of sequential requests.
        cfg.httpMaximumConnectionsPerHost = 2
        cfg.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: .hostPort(host: .ipv4(.loopback), port: port))]
        return URLSession(configuration: cfg)
    }

    // MARK: test seams

    /// The directory the engine is currently using, so a test can prove it is gone after a teardown.
    var currentStateDirectory: URL? { stateDirectory }
    /// Whether a session is being held. A test uses it to prove the session dies with the circuit.
    var holdsSession: Bool { liveSession != nil }
}

// ===================== ETAPP 12b: den inbyggda Tor-motorn =====================
//
// En hård begränsning formar allt här. Tor:s ingång, tor_run_main, kör tor:s huvudloop och återvänder
// aldrig, och iCepas TORThread hävdar i en assertion att det bara får finnas en per process. Tor går
// därför inte att stänga av och starta om inne i en körande app.
//
// Det en nedrivning kan göra är att ta tor av nätet (DisableNetwork 1), kasta kretsarna (SIGNAL NEWNYM)
// och dra tillbaka SOCKS-porten. Det är precis vad transporten behöver för att vägra trafik: utan port
// finns ingen session, och utan session går ingenting ut. Arbetskatalogen kan däremot inte raderas
// medan tor äger den. Den får ett slumpat namn en gång per appstart, och rester från tidigare starter
// sopas bort vid första starten, så ingenting följer med mellan körningar.
#if canImport(CTor) && canImport(TorCore)
import CTor
import TorCore

final class EmbeddedTorEngine: TorEngine {
    var onStateChange: ((TorConnectionState) -> Void)?
    private(set) var socksPort: UInt16?
    // Se kommentaren ovan: tor_run_main återvänder aldrig.
    let canRestartInProcess = false
    var stateDirectoryRoot: URL? {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    private let queue = DispatchQueue(label: "se.rabbitnotes.ios.tor.engine")
    private let fileManager: FileManager
    private var thread: TorThread?
    private var controller: TorController?
    private var configuration: TorConfiguration?
    private var statusToken: Any?
    private var circuitToken: Any?
    private var waiter: DispatchWorkItem?
    private var askedForPort = false

    /// Hur länge vi väntar på att tor ska skriva sin kontrollportsfil: 90 försök à 0,5 s.
    private static let controlPortAttempts = 90

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    // MARK: TorEngine

    func start(stateDirectory: URL) {
        queue.async { [weak self] in self?.beginStart(stateDirectory) }
    }

    func stop() {
        queue.async { [weak self] in self?.suspend() }
    }

    func requestNewCircuit() {
        queue.async { [weak self] in
            guard let controller = self?.controller, controller.isConnected else { return }
            controller.resetConnection { _ in }
        }
    }

    // MARK: start

    private func beginStart(_ stateDirectory: URL) {
        if thread != nil {
            // Tor kör redan i processen. Koppla tillbaka den till nätet i stället för att försöka
            // starta en andra instans, vilket TORThread förbjuder.
            if let controller, controller.isConnected {
                resume()
            } else if let configuration {
                awaitControlPort(configuration, attemptsLeft: Self.controlPortAttempts)
            } else {
                report(.error("Tor kunde inte återansluta till kontrollporten."))
            }
            return
        }
        sweepLeftovers(keeping: stateDirectory)

        let config = TorConfiguration()
        config.dataDirectory = stateDirectory
        config.cookieAuthentication = true
        config.autoControlPort = false
        config.ignoreMissingTorrc = true
        config.avoidDiskWrites = true
        config.clientOnly = true
        // socksPort-egenskapen skriver bara ut ett fast portnummer. "auto" måste gå via options.
        // Explicit loopback TCP listeners avoid Unix socket path length limits in the iOS container.
        config.options.setObject("127.0.0.1:auto", forKey: "ControlPort" as NSString)
        config.options.setObject(config.controlPortFile?.path ?? "", forKey: "ControlPortWriteToFile" as NSString)
        config.options.setObject("127.0.0.1:auto", forKey: "SocksPort" as NSString)
        // Ingen lokal DNS-port: namnuppslagning sker hos proxyn, aldrig på enheten.
        config.options.setObject("0", forKey: "DNSPort" as NSString)
        // Avvisa SOCKS-anrop som bär en IP i stället för ett namn. Vi talar bara med en onion-adress,
        // så ett IP-baserat anrop vore ett tecken på att uppslagningen skett lokalt.
        config.options.setObject("1", forKey: "SafeSocks" as NSString)
        config.options.setObject("1", forKey: "SafeLogging" as NSString)
        configuration = config

        let torThread = TorThread(configuration: config)
        thread = torThread
        torThread.start()
        report(.bootstrapping(progress: 0))
        awaitControlPort(config, attemptsLeft: Self.controlPortAttempts)
    }

    /// Tor skriver kontrollportsfilen och autentiseringskakan en kort stund efter starten.
    private func awaitControlPort(_ config: TorConfiguration, attemptsLeft: Int) {
        guard attemptsLeft > 0 else {
            report(.error("Tor svarade inte på kontrollporten."))
            return
        }
        if let file = config.controlPortFile,
           let cookie = config.cookie, !cookie.isEmpty,
           let raw = try? String(contentsOf: file, encoding: .utf8), raw.contains(":") {
            attach(controlPortFile: file, cookie: cookie, config: config, attemptsLeft: attemptsLeft)
            return
        }
        let next = DispatchWorkItem { [weak self] in
            self?.awaitControlPort(config, attemptsLeft: attemptsLeft - 1)
        }
        waiter = next
        queue.asyncAfter(deadline: .now() + 0.5, execute: next)
    }

    private func attach(controlPortFile file: URL, cookie: Data, config: TorConfiguration, attemptsLeft: Int) {
        let controller = TorController(controlPortFile: file)
        do {
            // TorController's control-port-file initializer connects immediately. Calling connect()
            // again on that already-live channel returns false, so only retry when initialization
            // did not establish the channel.
            if !controller.isConnected {
                try controller.connect()
            }
            guard controller.isConnected else {
                retryControlPort(config, attemptsLeft: attemptsLeft)
                return
            }
        } catch {
            retryControlPort(config, attemptsLeft: attemptsLeft)
            return
        }
        controller.authenticate(with: cookie) { [weak self] success, _ in
            guard let self else { return }
            self.queue.async {
                guard success else {
                    controller.disconnect()
                    self.retryControlPort(config, attemptsLeft: attemptsLeft)
                    return
                }
                self.controller = controller
                self.observeBootstrap(controller)
            }
        }
    }

    private func retryControlPort(_ config: TorConfiguration, attemptsLeft: Int) {
        guard attemptsLeft > 1 else {
            report(.error("Tor-kontrollporten är inte ansluten."))
            return
        }
        let next = DispatchWorkItem { [weak self] in
            self?.awaitControlPort(config, attemptsLeft: attemptsLeft - 1)
        }
        waiter = next
        queue.asyncAfter(deadline: .now() + 0.5, execute: next)
    }

    private func observeBootstrap(_ controller: TorController) {
        // Procenten först. Observatören nedan är den som slår på STATUS_CLIENT-strömmen.
        statusToken = controller.addObserver(forStatusEvents: { [weak self] _, _, action, arguments in
            guard action == "BOOTSTRAP", let raw = arguments?["PROGRESS"], let progress = Int(raw) else { return false }
            self?.queue.async { self?.handle(progress: progress, controller: controller) }
            return false
        })
        // Den här registrerar prenumerationen och frågar dessutom direkt om en krets redan finns.
        // Det är vad som fångar en återupptagning, där tor aldrig spelar upp bootstrap-händelserna igen.
        circuitToken = controller.addObserver(forCircuitEstablished: { [weak self] established in
            guard established else { return }
            self?.queue.async { self?.handle(progress: 100, controller: controller) }
        })
    }

    private func handle(progress: Int, controller: TorController) {
        guard progress >= 100 else {
            report(.bootstrapping(progress: max(0, min(99, progress))))
            return
        }
        // Porten hämtas en gång per färdig bootstrap, inte en gång per händelse.
        guard !askedForPort else { return }
        askedForPort = true
        controller.getSocks5Address { [weak self] host, port, error in
            guard let self else { return }
            self.queue.async { self.adopt(host: host, port: port, error: error) }
        }
    }

    private func adopt(host: String?, port: NSNumber?, error: Error?) {
        guard error == nil, let number = port?.intValue, number > 0, number <= 65535 else {
            askedForPort = false
            report(.error("Tor startade men lämnade ingen SOCKS5-port."))
            return
        }
        // Porten måste ligga på loopback. Allt annat betyder att proxyn inte är den vi startade.
        let reported = host ?? ""
        guard reported == "localhost" || reported == "127.0.0.1" || reported == "::1" else {
            askedForPort = false
            report(.error("Tor rapporterade en SOCKS5-adress utanför loopback."))
            return
        }
        // Porten publiceras först här, vid 100 % bootstrap, och alltid före .connected: transporten
        // läser den direkt efter att ha sett tillståndet.
        DispatchQueue.main.async { [weak self] in
            self?.socksPort = UInt16(number)
            self?.onStateChange?(.connected)
        }
    }

    // MARK: teardown and resume

    private func suspend() {
        waiter?.cancel()
        waiter = nil
        askedForPort = false
        // Porten dras tillbaka först. Transporten vägrar trafik i samma ögonblick, oavsett om
        // kommandona nedan hinner fram.
        report(.disconnected)
        guard let controller, controller.isConnected else { return }
        controller.setConfs(Self.disableNetwork(true)) { _, _ in }
        controller.resetConnection { _ in }
    }

    private func resume() {
        guard let controller, controller.isConnected else {
            report(.error("Tor-kontrollporten är inte ansluten."))
            return
        }
        askedForPort = false
        report(.bootstrapping(progress: 0))
        controller.setConfs(Self.disableNetwork(false)) { [weak self] success, _ in
            guard let self else { return }
            self.queue.async {
                guard success else {
                    self.report(.error("Tor kunde inte kopplas tillbaka till nätverket."))
                    return
                }
                // Kretsobservatören från första starten lever kvar och fångar CIRCUIT_ESTABLISHED.
                controller.resetConnection { _ in }
            }
        }

    }

    /// SETCONF DisableNetwork. setConfs tar nyckel och värde som separata fält i en ordbok.
    private static func disableNetwork(_ disabled: Bool) -> [[AnyHashable: Any]] {
        [["key": "DisableNetwork", "value": disabled ? "1" : "0"]]
    }

    // MARK: helpers

    /// Allt som tor skrev under en tidigare appstart tas bort vid den första starten i den här.
    private func sweepLeftovers(keeping current: URL) {
        let root = fileManager.temporaryDirectory
        guard let entries = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix("tor-") && entry.lastPathComponent != current.lastPathComponent {
            try? fileManager.removeItem(at: entry)
        }
    }

    /// Varje tillståndsbesked går till huvudtråden, och en förlorad krets drar alltid med sig porten.
    private func report(_ state: TorConnectionState) {
        DispatchQueue.main.async { [weak self] in
            if !state.isConnected { self?.socksPort = nil }
            self?.onStateChange?(state)
        }
    }
}
#endif
