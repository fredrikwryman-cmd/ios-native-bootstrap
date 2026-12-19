import Foundation

struct ContractFailure: Error { let name: String }
func expect(_ condition: Bool, _ name: String) throws {
    guard condition else { throw ContractFailure(name: name) }
    print("PASS: \(name)")
}
func response(_ req: URLRequest, _ status: Int, _ data: Data, url: URL? = nil) -> (Data, URLResponse) {
    (data, HTTPURLResponse(url: url ?? req.url!, statusCode: status, httpVersion: "HTTP/1.1",
                           headerFields: ["Content-Type": "application/json"])!)
}
@main
struct APIContractTests {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw ContractFailure(name: "fixture path") }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let id = Data(repeating: 42, count: 16)
        let expiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let valid = try JSONSerialization.data(withJSONObject: ["id": RabbitV1.b64(id), "expires_at": expiry])
        for (index, ttl) in NotesTTL.allCases.enumerated() {
            let text = "Syntetisk anteckning 🐇 \(index)"
            let password: String? = index.isMultiple(of: 2) ? nil : "test-password-123"
            var posted: [String: Any] = [:]
            var calls = 0
            let note = try await NativeNotesAPI.create(text: text, password: password, ttl: ttl) { req in
                calls += 1
                try expect(req.url?.absoluteString == "https://rabbitnotes.se/api/v1/notes" && req.httpMethod == "POST", "fixed create endpoint")
                try expect(req.value(forHTTPHeaderField: "Origin") == "https://rabbitnotes.se" &&
                           req.value(forHTTPHeaderField: "Content-Type") == "application/json", "request headers")
                try req.httpBody!.write(to: folder.appendingPathComponent("notes-\(index).json"))
                posted = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
                try expect(Set(posted.keys) == Set(["v","iv","ct","vh","rh","ttl"]), "only encrypted protocol fields")
                try expect(posted["v"] as? Int == 1 && posted["ttl"] as? String == ttl.rawValue, "protocol version and TTL")
                return response(req, 201, valid)
            }
            try expect(calls == 1, "one create request")
            let read = try RabbitV1.parseLink(note.readURL.fragment!, type: 1)
            let revoke = try RabbitV1.parseLink(note.revokeFragment, type: 2)
            try expect(read.id == id && revoke.id == id && read.key != revoke.key, "independent read and revoke secrets")
            try expect(read.flag == (password == nil ? 0 : 1), "password flag")
            let ct = posted["ct"] as! String
            let plain = try RabbitV1.open(RabbitV1.unb64(ct, count: ct.utf8.count * 3 / 4),
                                          iv: RabbitV1.unb64(posted["iv"] as! String, count: 12),
                                          key: read.key, flag: read.flag, pw: password ?? "")
            try expect(Data(plain.utf8) == Data(text.utf8), "actual request decrypts using returned fragment")
            let auth = try RabbitV1.derive(key: read.key, flag: read.flag, pw: password ?? "")
            try expect(posted["vh"] as? String == RabbitV1.b64(try RabbitV1.hash(auth.t)), "read verifier")
            try expect(posted["rh"] as? String == RabbitV1.b64(try RabbitV1.hash(revoke.key)), "revoke verifier")
            // Simulate server's atomic delete and hash verification; no live requests.
            let sealedResponse = try JSONSerialization.data(withJSONObject: ["v": 1, "iv": posted["iv"]!, "ct": posted["ct"]!])
            let expectedToken = RabbitV1.b64(auth.t)
            var remaining = true
            var openCalls = 0
            let openTransport: NativeNotesAPI.Transport = { req in
                openCalls += 1
                try expect(req.url?.absoluteString == "https://rabbitnotes.se/api/v1/open" && req.httpMethod == "POST", "fixed open endpoint")
                try expect(req.value(forHTTPHeaderField: "Origin") == "https://rabbitnotes.se", "open origin")
                let raw = req.httpBody!
                let body = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
                try expect(Set(body.keys) == Set(["v","id","t"]) && body["id"] as? String == RabbitV1.b64(id), "open body contains only authorization fields")
                if remaining && body["t"] as? String == expectedToken {
                    remaining = false
                    try raw.write(to: folder.appendingPathComponent("open-\(index).json"))
                    return response(req, 200, sealedResponse)
                }
                return response(req, 404, Data("{}".utf8))
            }
            if password != nil {
                let short = await NativeNotesAPI.open(note.readURL, password: "short", transport: openTransport)
                if case .wrongPasswordOrUnavailable = short {} else { throw ContractFailure(name: "short password") }
                try expect(openCalls == 0, "short password no network")
                let wrong = await NativeNotesAPI.open(note.readURL, password: "wrong-password-123", transport: openTransport)
                if case .wrongPasswordOrUnavailable = wrong {} else { throw ContractFailure(name: "wrong password") }
                try expect(remaining, "wrong password retains synthetic server note")
            }
            let opened = await NativeNotesAPI.open(note.readURL, password: password ?? "", transport: openTransport)
            if case .opened(let value) = opened {
                try expect(Data(value.utf8) == Data(text.utf8), "native reader decrypts matching response")
            } else { throw ContractFailure(name: "read failed") }
            try expect(!remaining, "successful open consumes synthetic server note")
            let replay = await NativeNotesAPI.open(note.readURL, password: password ?? "", transport: openTransport)
            switch (password == nil, replay) {
            case (true, .unavailable), (false, .wrongPasswordOrUnavailable): print("PASS: replay yields no plaintext")
            default: throw ContractFailure(name: "replay")
            }
            // Password-protected 404 must never permanently tombstone a note.
            let missing404 = await NativeNotesAPI.open(note.readURL, password: password ?? "") { req in
                response(req, 404, Data("{}".utf8))
            }
            switch (password == nil, missing404) {
            case (true, .unavailable), (false, .wrongPasswordOrUnavailable):
                print("PASS: protected 404 stays retryable; unprotected 404 unavailable")
            default: throw ContractFailure(name: "404 classification")
            }
            let missing410 = await NativeNotesAPI.open(note.readURL, password: password ?? "") { req in
                response(req, 410, Data("{}".utf8))
            }
            if case .unavailable = missing410 { print("PASS: HTTP 410 unavailable") }
            else { throw ContractFailure(name: "410 classification") }
            for status in [500,503,302,400,403] {
                var count = 0
                let result = await NativeNotesAPI.open(note.readURL, password: password ?? "") { req in
                    count += 1; return response(req, status, Data("{}".utf8))
                }
                if case .unconfirmed = result {} else { throw ContractFailure(name: "ambiguous open") }
                try expect(count == 1, "ambiguous \(status) has no automatic retry")
            }
            let limited = await NativeNotesAPI.open(note.readURL, password: password ?? "") { req in
                (Data(), HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After":"17"])!)
            }
            if case .rateLimited(17) = limited { print("PASS: rate limit respected") }
            else { throw ContractFailure(name: "rate limit") }
            var damaged = try RabbitV1.unb64(ct, count: ct.utf8.count * 3 / 4)
            damaged[damaged.startIndex] ^= 1
            let tampered = try JSONSerialization.data(withJSONObject: ["v":1, "iv":posted["iv"]!, "ct":RabbitV1.b64(damaged)])
            for invalid in [Data("{}".utf8), tampered] {
                let result = await NativeNotesAPI.open(note.readURL, password: password ?? "") { req in response(req, 200, invalid) }
                if case .unconfirmed = result { print("PASS: malformed or tampered success no plaintext") }
                else { throw ContractFailure(name: "invalid success") }
            }
            try await NativeNotesAPI.revoke(note.revokeFragment) { req in
                try req.httpBody!.write(to: folder.appendingPathComponent("revoke-\(index).json"))
                let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
                try expect(req.url?.absoluteString == "https://rabbitnotes.se/api/v1/revoke" && req.httpMethod == "POST", "fixed revoke endpoint")
                try expect(Set(body.keys) == Set(["v","id","r"]) && body["id"] as? String == RabbitV1.b64(id) &&
                           body["r"] as? String == RabbitV1.b64(revoke.key), "revoke request carries no read key")
                return response(req, 202, Data("{}".utf8))
            }
        }
        for status in [400, 403, 429, 500, 503, 302, 200] {
            var calls = 0
            do {
                _ = try await NativeNotesAPI.create(text: "x", password: nil, ttl: .day) { req in
                    calls += 1; return response(req, status, valid)
                }
                throw ContractFailure(name: "accepted non-201")
            } catch let error as NotesAPIError {
                switch (status,error) {
                case (400,.rejected(400)),(403,.rejected(403)),(429,.rejected(429)),(500,.unconfirmed),(503,.unconfirmed),(302,.unconfirmed),(200,.unconfirmed): break
                default: throw ContractFailure(name: "wrong status classification")
                }
                try expect(calls == 1, "non-201 \(status) rejected without app retry")
            }
        }
        for invalid in [Data("{}".utf8), Data("{\"id\":\"bad\",\"expires_at\":\"bad\"}".utf8)] {
            do {
                _ = try await NativeNotesAPI.create(text: "x", password: nil, ttl: .day) { req in response(req, 201, invalid) }
                throw ContractFailure(name: "accepted malformed success")
            } catch NotesAPIError.unconfirmed { print("PASS: malformed success rejected") }
        }
        do {
            _ = try await NativeNotesAPI.create(text: "x", password: nil, ttl: .day) { req in
                response(req, 201, valid, url: URL(string: "https://example.invalid/")!)
            }
            throw ContractFailure(name: "accepted other origin")
        } catch NotesAPIError.unconfirmed { print("PASS: different response origin rejected") }
        var attempts = 0
        do {
            _ = try await NativeNotesAPI.create(text: "x", password: nil, ttl: .day) { _ in
                attempts += 1; throw URLError(.timedOut)
            }
            throw ContractFailure(name: "accepted timeout")
        } catch is URLError { try expect(attempts == 1, "timeout no app retry") }
        for url in ["https://example.invalid/n#test", "https://rabbitnotes.se/n#invalid", "http://rabbitnotes.se/n#invalid"] {
            var count = 0
            let result = await NativeNotesAPI.open(URL(string: url)!, password: "") { req in
                count += 1; return response(req, 404, Data())
            }
            if case .unavailable = result {} else { throw ContractFailure(name: "invalid read link") }
            try expect(count == 0, "invalid reader URL no network")
        }
        let maxText = String(repeating: "🐇", count: 10000)
        let key = Data(repeating: 3, count: 32)
        let iv = Data(repeating: 4, count: 12)
        let maxSealed = try RabbitV1.seal(maxText, key: key, flag: 0, pw: "", iv: iv)
        let maxFragment = try RabbitV1.link(type: 1, flag: 0, id: id, key: key)
        let maxURL = URL(string: "https://rabbitnotes.se/sv/n#" + maxFragment)!
        let maxResponse = try JSONSerialization.data(withJSONObject: ["v":1, "iv":RabbitV1.b64(iv), "ct":RabbitV1.b64(maxSealed.ct)])
        let maxOpened = await NativeNotesAPI.open(maxURL, password: "") { req in response(req, 200, maxResponse) }
        if case .opened(let value) = maxOpened { try expect(value == maxText, "maximum Unicode ciphertext response accepted") }
        else { throw ContractFailure(name: "maximum response") }
        let broken = await NativeNotesAPI.open(maxURL, password: "") { _ in throw URLError(.timedOut) }
        if case .unconfirmed = broken { print("PASS: read timeout is unconfirmed") }
        else { throw ContractFailure(name: "read timeout") }
        print("PASS: API contract suite completed")
    }
}
