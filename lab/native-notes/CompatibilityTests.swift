import Foundation

struct Vector: Decodable {
    let name, text, pw, key, r, id, iv, nativeIV, ct, vh, t, rh, read, revoke, nativeExpected: String
    let flag: UInt8
}
struct Result: Encodable { let name, ct, vh, read, revoke: String }
struct TestFailure: Error { let name: String }
func check(_ condition: Bool, _ name: String) throws {
    guard condition else { throw TestFailure(name: name) }
    print("PASS: \(name)")
}
func rejects(_ name: String, _ operation: () throws -> Void) throws {
    do { try operation() } catch { print("PASS: \(name)"); return }
    throw TestFailure(name: name)
}
@main
struct CompatibilityTests {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw TestFailure(name: "arguments") }
        let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        var results: [Result] = []
        for v in vectors {
            let key = try RabbitV1.unb64(v.key, count: 32)
            let r = try RabbitV1.unb64(v.r, count: 32)
            let id = try RabbitV1.unb64(v.id, count: 16)
            let iv = try RabbitV1.unb64(v.iv, count: 12)
            let nativeIV = try RabbitV1.unb64(v.nativeIV, count: 12)
            let ct = try RabbitV1.unb64(v.ct, count: v.ct.utf8.count * 3 / 4)
            let d = try RabbitV1.derive(key: key, flag: v.flag, pw: v.pw)
            try check(RabbitV1.b64(d.t) == v.t, "\(v.name) authorization token")
            try check(RabbitV1.b64(try RabbitV1.hash(r)) == v.rh, "\(v.name) revocation hash")
            let opened = try RabbitV1.open(ct, iv: iv, key: key, flag: v.flag, pw: v.pw)
            try check(Data(opened.utf8) == Data(v.text.utf8), "\(v.name) native opens web")
            let sealed = try RabbitV1.seal(v.text, key: key, flag: v.flag, pw: v.pw, iv: nativeIV)
            try check(RabbitV1.b64(sealed.ct) == v.nativeExpected, "\(v.name) exact ciphertext and tag")
            try check(RabbitV1.b64(sealed.vh) == v.vh, "\(v.name) read verifier")
            let read = try RabbitV1.link(type: 1, flag: v.flag, id: id, key: key)
            let revoke = try RabbitV1.link(type: 2, flag: 0, id: id, key: r)
            try check(read == v.read && revoke == v.revoke, "\(v.name) canonical links")
            let parsed = try RabbitV1.parseLink(read, type: 1)
            let rev = try RabbitV1.parseLink(revoke, type: 2)
            try check(parsed.flag == v.flag && parsed.id == id && parsed.key == key && rev.id == id && rev.key == r, "\(v.name) link parse")
            var corrupted = ct
            corrupted[corrupted.startIndex] ^= 1
            let tampered = corrupted
            try rejects("\(v.name) altered ciphertext") { _ = try RabbitV1.open(tampered, iv: iv, key: key, flag: v.flag, pw: v.pw) }
            if v.flag == 1 {
                try rejects("\(v.name) wrong password") { _ = try RabbitV1.open(ct, iv: iv, key: key, flag: v.flag, pw: "wrong-password-123") }
            }
            results.append(Result(name: v.name, ct: RabbitV1.b64(sealed.ct), vh: RabbitV1.b64(sealed.vh), read: read, revoke: revoke))
        }
        let k = Data(repeating: 1, count: 32), id = Data(repeating: 2, count: 16)
        let good = try RabbitV1.link(type: 1, flag: 0, id: id, key: k)
        try rejects("empty note") { _ = try RabbitV1.note("") }
        try rejects("note over limit") { _ = try RabbitV1.note(String(repeating: "🐇", count: 10001)) }
        try rejects("short password") { _ = try RabbitV1.password(String(repeating: "a", count: 11)) }
        try rejects("long password") { _ = try RabbitV1.password(String(repeating: "a", count: 257)) }
        try rejects("wrong key size") { _ = try RabbitV1.derive(key: Data(count: 31), flag: 0, pw: "") }
        try rejects("unsupported flag") { _ = try RabbitV1.derive(key: k, flag: 2, pw: "") }
        try rejects("padded fragment") { _ = try RabbitV1.parseLink(good + "=", type: 1) }
        try rejects("wrong fragment type") { _ = try RabbitV1.parseLink(good, type: 2) }
        try rejects("invalid revocation flag") { _ = try RabbitV1.link(type: 2, flag: 1, id: id, key: k) }
        try rejects("unsupported version") { _ = try RabbitV1.parseLink(RabbitV1.b64(Data([2, 1, 0]) + id + k), type: 1) }
        try rejects("invalid base64 alphabet") { _ = try RabbitV1.unb64("a+", count: 1) }
        try rejects("noncanonical base64 padding bits") { _ = try RabbitV1.unb64("AB", count: 1) }
        try rejects("wrong nonce length") { _ = try RabbitV1.seal("x", key: k, flag: 0, pw: "", iv: Data(count: 11)) }
        try JSONEncoder().encode(results).write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
    }
}
