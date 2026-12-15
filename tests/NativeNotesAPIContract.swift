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
        print("PASS: API contract suite completed")
    }
}
