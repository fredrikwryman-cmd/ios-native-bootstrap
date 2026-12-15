import Foundation
import CryptoKit
import CommonCrypto

// Offline compatibility lab only. Not connected to the app or a live server.
enum RabbitV1Error: Error { case invalidInput, invalidEncoding, derivationFailed }
enum RabbitV1 {
    struct Sealed { let iv: Data; let ct: Data; let vh: Data }
    struct Link { let type: UInt8; let flag: UInt8; let id: Data; let key: Data }
    private static func bytes(_ s: String) -> Data { Data(s.utf8) }
    static func b64(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func unb64(_ s: String, count: Int) throws -> Data {
        guard !s.isEmpty, s.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) ||
            (48...57).contains($0) || $0 == 45 || $0 == 95
        }) else { throw RabbitV1Error.invalidEncoding }
        let padded = s.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (4 - s.utf8.count % 4) % 4)
        guard let d = Data(base64Encoded: padded), d.count == count, b64(d) == s else {
            throw RabbitV1Error.invalidEncoding
        }
        return d
    }
    static func hash(_ d: Data) throws -> Data {
        guard d.count == 32 else { throw RabbitV1Error.invalidInput }
        return Data(SHA256.hash(data: d))
    }
    static func note(_ s: String) throws -> String {
        guard (1...10000).contains(s.unicodeScalars.count) else { throw RabbitV1Error.invalidInput }
        return s
    }
    static func password(_ s: String) throws -> String {
        let n = s.precomposedStringWithCanonicalMapping
        guard (12...256).contains(n.unicodeScalars.count) else { throw RabbitV1Error.invalidInput }
        return n
    }
    private static func hkdf(_ data: Data, info: Data, count: Int) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: data), salt: Data(),
                               info: info, outputByteCount: count).withUnsafeBytes { Data($0) }
    }
    private static func pbkdf(_ password: String, salt: Data) throws -> Data {
        let input = bytes(password)
        var output = Data(count: 32)
        let result = output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            input.withUnsafeBytes { (pass: UnsafeRawBufferPointer) in
                salt.withUnsafeBytes { (s: UnsafeRawBufferPointer) in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        pass.baseAddress!.assumingMemoryBound(to: Int8.self), input.count,
                        s.baseAddress!.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        out.baseAddress!.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        guard result == kCCSuccess else { throw RabbitV1Error.derivationFailed }
        return output
    }
    static func derive(key: Data, flag: UInt8, pw: String) throws -> (aes: SymmetricKey, t: Data) {
        guard key.count == 32, flag <= 1 else { throw RabbitV1Error.invalidInput }
        let salt = hkdf(key, info: bytes("rabbitnotes/v1/pw-salt"), count: 16)
        let kp = flag == 1 ? try pbkdf(password(pw), salt: salt) : Data(repeating: 0, count: 32)
        let ikm = key + kp
        let enc = hkdf(ikm, info: bytes("rabbitnotes/v1/enc") + Data([flag]), count: 32)
        let t = hkdf(ikm, info: bytes("rabbitnotes/v1/auth") + Data([flag]), count: 32)
        return (SymmetricKey(data: enc), t)
    }
    private static func aad(_ flag: UInt8) -> Data { bytes("rabbitnotes/v1/aad") + Data([1, flag]) }
    // IV is explicitly passed in the offline lab; fixed IVs are for synthetic tests ONLY.
    static func seal(_ text: String, key: Data, flag: UInt8, pw: String, iv: Data) throws -> Sealed {
        guard iv.count == 12 else { throw RabbitV1Error.invalidInput }
        let plain = bytes(try note(text))
        let d = try derive(key: key, flag: flag, pw: pw)
        let box = try AES.GCM.seal(plain, using: d.aes, nonce: AES.GCM.Nonce(data: iv),
                                   authenticating: aad(flag))
        return Sealed(iv: iv, ct: box.ciphertext + box.tag, vh: try hash(d.t))
    }
    static func open(_ ct: Data, iv: Data, key: Data, flag: UInt8, pw: String) throws -> String {
        guard iv.count == 12, (17...40016).contains(ct.count) else { throw RabbitV1Error.invalidInput }
        let d = try derive(key: key, flag: flag, pw: pw)
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv),
                                     ciphertext: ct.dropLast(16), tag: ct.suffix(16))
        let plain = try AES.GCM.open(box, using: d.aes, authenticating: aad(flag))
        guard let text = String(validating: plain, as: UTF8.self) else { throw RabbitV1Error.invalidEncoding }
        return try note(text)
    }
    static func link(type: UInt8, flag: UInt8, id: Data, key: Data) throws -> String {
        guard type == 1 || type == 2, flag <= 1, type != 2 || flag == 0,
              id.count == 16, key.count == 32 else { throw RabbitV1Error.invalidInput }
        return b64(Data([1, type, flag]) + id + key)
    }
    static func parseLink(_ fragment: String, type: UInt8) throws -> Link {
        let a = Array(try unb64(fragment, count: 51))
        guard type == 1 || type == 2, a[0] == 1, a[1] == type,
              a[2] <= 1, type != 2 || a[2] == 0 else { throw RabbitV1Error.invalidInput }
        return Link(type: type, flag: a[2], id: Data(a[3..<19]), key: Data(a[19..<51]))
    }
}
