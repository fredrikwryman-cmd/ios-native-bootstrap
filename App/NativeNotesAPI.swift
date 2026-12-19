import Foundation
import Security
import CryptoKit
import CoreFoundation

// Prototype transport. Fixed origin, no redirects, no cookies, no persistent URL cache.
enum NotesTTL: String, CaseIterable, Identifiable, Sendable {
    case hour = "1h", day = "24h", week = "7d", month = "30d"
    var id: String { rawValue }
    var title: String {
        switch self { case .hour: return "1 timme"; case .day: return "24 timmar"; case .week: return "7 dagar"; case .month: return "30 dagar" }
    }
}
struct CreatedNote: Sendable {
    let readURL: URL
    let revokeFragment: String
    let expiresAt: Date
}
enum NativeOpenResult: Sendable {
    case opened(String)
    case wrongPasswordOrUnavailable
    case unavailable
    case rateLimited(Int)
    case unconfirmed
}
enum NotesAPIError: Error {
    case invalidInput, rejected(Int), unconfirmed
}
final class NoNotesRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
enum NativeNotesAPI {
    private static let origin = "https://rabbitnotes.se"
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)
    // Rabbit/Notes validates the exact canonical JSON bytes, not just decoded fields.
    // Encode string values safely, with the key order defined by server validator.mjs.
    private static func canonicalBody(_ fields: [(String, String)]) throws -> Data {
        var parts = ["\"v\":1"]
        for (key, value) in fields {
            let encoded = try JSONEncoder().encode(value)
            guard let string = String(data: encoded, encoding: .utf8) else { throw NotesAPIError.invalidInput }
            parts.append("\"\(key)\":\(string)")
        }
        return Data(("{" + parts.joined(separator: ",") + "}").utf8)
    }
    private struct CreateResponse: Decodable { let id, expires_at: String }
    private static func random(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let result = data.withUnsafeMutableBytes { raw in
            SecRandomCopyBytes(kSecRandomDefault, count, raw.baseAddress!)
        }
        guard result == errSecSuccess else { throw NotesAPIError.invalidInput }
        return data
    }
    private static func post(_ route: String, _ body: Data, base: String = origin, transport: Transport) async throws -> (Data, HTTPURLResponse) {
        guard ["notes", "revoke", "open"].contains(route), [origin, "https://rabbitnotes.onrender.com"].contains(base) else { throw NotesAPIError.invalidInput }
        let url = URL(string: base + "/api/v1/" + route)!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(base, forHTTPHeaderField: "Origin")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = body
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse, http.url == url,
              data.count <= (route == "open" ? 54000 : 4096) else { throw NotesAPIError.unconfirmed }
        return (data, http)
    }
    private static func liveTransport(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: NoNotesRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }
    static func create(text: String, password: String?, ttl: NotesTTL) async throws -> CreatedNote {
        try await create(text: text, password: password, ttl: ttl, transport: liveTransport)
    }
    static func create(text: String, password: String?, ttl: NotesTTL, transport: Transport) async throws -> CreatedNote {
        let flag: UInt8 = password == nil ? 0 : 1
        _ = try RabbitV1.note(text)
        if let password { _ = try RabbitV1.password(password) }
        var key = try random(32), revoke = try random(32)
        defer { key.resetBytes(in: 0..<key.count); revoke.resetBytes(in: 0..<revoke.count) }
        let iv = try random(12)
        let sealed = try RabbitV1.seal(text, key: key, flag: flag, pw: password ?? "", iv: iv)
        let body = try canonicalBody([("iv", RabbitV1.b64(iv)), ("ct", RabbitV1.b64(sealed.ct)),
                                      ("vh", RabbitV1.b64(sealed.vh)), ("rh", RabbitV1.b64(try RabbitV1.hash(revoke))),
                                      ("ttl", ttl.rawValue)])
        let (data, response) = try await post("notes", body, transport: transport)
        let status = response.statusCode
        guard status == 201 else {
            if [400, 403, 405, 413, 415, 429].contains(status) { throw NotesAPIError.rejected(status) }
            throw NotesAPIError.unconfirmed
        }
        guard let result = try? JSONDecoder().decode(CreateResponse.self, from: data),
              let id = try? RabbitV1.unb64(result.id, count: 16) else { throw NotesAPIError.unconfirmed }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractional = parser.date(from: result.expires_at)
        parser.formatOptions = [.withInternetDateTime]
        guard let expiry = fractional ?? parser.date(from: result.expires_at), expiry > Date() else {
            throw NotesAPIError.unconfirmed
        }
        let fragment = try RabbitV1.link(type: 1, flag: flag, id: id, key: key)
        let revokeFragment = try RabbitV1.link(type: 2, flag: 0, id: id, key: revoke)
        guard let url = URL(string: origin + "/sv/n#" + fragment) else { throw NotesAPIError.unconfirmed }
        return CreatedNote(readURL: url, revokeFragment: revokeFragment, expiresAt: expiry)
    }
    // A 202 is conditional acknowledgment, not proof the note existed when revoked.
    static func revoke(_ fragment: String) async throws {
        try await revoke(fragment, transport: liveTransport)
    }
    static func revoke(_ fragment: String, transport: Transport) async throws {
        let link = try RabbitV1.parseLink(fragment, type: 2)
        let body = try canonicalBody([("id", RabbitV1.b64(link.id)), ("r", RabbitV1.b64(link.key))])
        let (_, response) = try await post("revoke", body, transport: transport)
        guard response.statusCode == 202 else { throw NotesAPIError.unconfirmed }
    }

    private static func readLink(_ url: URL) throws -> (String, RabbitV1.Link) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == "https", let host = c.host,
              ["rabbitnotes.se", "rabbitnotes.onrender.com"].contains(host),
              c.user == nil, c.password == nil, c.port == nil,
              ["/n", "/n.html", "/sv/n", "/en/n"].contains(c.percentEncodedPath),
              c.percentEncodedQuery == nil || ["b=1","b=2","b=3","b=4","b=5"].contains(c.percentEncodedQuery!),
              let fragment = c.percentEncodedFragment else { throw NotesAPIError.invalidInput }
        return ("https://" + host, try RabbitV1.parseLink(fragment, type: 1))
    }
    static func requiresPassword(_ url: URL) throws -> Bool {
        try readLink(url).1.flag == 1
    }
    static func open(_ url: URL, password: String) async -> NativeOpenResult {
        await open(url, password: password, transport: liveTransport)
    }
    static func open(_ url: URL, password: String, transport: Transport) async -> NativeOpenResult {
        guard let (base, link) = try? readLink(url) else { return .unavailable }
        if link.flag == 1 && (try? RabbitV1.password(password)) == nil {
            return .wrongPasswordOrUnavailable
        }
        do {
            try Task.checkCancellation()
            let derived = try RabbitV1.derive(key: link.key, flag: link.flag, pw: password)
            try Task.checkCancellation()
            let body = try canonicalBody([("id", RabbitV1.b64(link.id)), ("t", RabbitV1.b64(derived.t))])
            let (data, response) = try await post("open", body, base: base, transport: transport)
            try Task.checkCancellation()
            switch response.statusCode {
            case 404: return link.flag == 1 ? .wrongPasswordOrUnavailable : .unavailable
            case 410: return .unavailable
            case 429:
                let raw = response.value(forHTTPHeaderField: "Retry-After") ?? ""
                let seconds = (raw.utf8.count <= 8 && raw.utf8.allSatisfy { (48...57).contains($0) }) ? (Int(raw) ?? 0) : 0
                return .rateLimited(max(1, seconds))
            case 200: break
            default: return .unconfirmed
            }
            // Server deletes atomically before a successful response. Never retry a malformed 200.
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(obj.keys) == Set(["v", "iv", "ct"]),
                  let version = obj["v"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
                  version.doubleValue == 1,
                  let iv = obj["iv"] as? String, let ct = obj["ct"] as? String,
                  (23...53355).contains(ct.utf8.count) else { return .unconfirmed }
            let nonce = try RabbitV1.unb64(iv, count: 12)
            let ciphertext = try RabbitV1.unb64(ct, count: ct.utf8.count * 3 / 4)
            guard (17...40016).contains(ciphertext.count) else { return .unconfirmed }
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
                                            ciphertext: ciphertext.dropLast(16), tag: ciphertext.suffix(16))
            let aad = Data("rabbitnotes/v1/aad".utf8) + Data([1, link.flag])
            var plain = try AES.GCM.open(box, using: derived.aes, authenticating: aad)
            defer { plain.resetBytes(in: 0..<plain.count) }
            try Task.checkCancellation()
            guard let text = String(validating: plain, as: UTF8.self) else { return .unconfirmed }
            return .opened(try RabbitV1.note(text))
        } catch { return .unconfirmed }
    }
}
