import Foundation
import Combine
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Drop code

/// A short code the user can read out or type on the desktop, which both sides turn into the same
/// one-way relay queue. The code is the secret: 16 characters out of a 32-letter alphabet is 80 bits,
/// and the queue's fetch token is derived from it rather than transmitted. The alphabet leaves out
/// I, O, 0 and 1 so the code survives being read aloud or written on paper.
enum DropCode {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static let length = 16
    static let groupSize = 4

    static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        // 32 divides 256, so taking the low 5 bits of a uniform byte stays uniform.
        return String(bytes.map { alphabet[Int($0 & 31)] })
    }

    /// Accepts the code as written anywhere: spaced, hyphenated, lowercase.
    static func normalize(_ raw: String) -> String? {
        let kept = raw.uppercased().filter { alphabet.contains($0) }
        guard kept.count == length else { return nil }
        return String(kept)
    }

    static func grouped(_ code: String) -> String {
        stride(from: 0, to: code.count, by: groupSize).map { offset in
            let start = code.index(code.startIndex, offsetBy: offset)
            let end = code.index(start, offsetBy: min(groupSize, code.count - offset))
            return String(code[start..<end])
        }.joined(separator: " ")
    }

    /// Same code on both sides, same queue on both sides. Nothing about the queue travels with it.
    static func queue(forCode raw: String) -> RelayQueue? {
        guard let code = normalize(raw) else { return nil }
        let key = SymmetricKey(data: Data(code.utf8))
        let token = HKDF<SHA256>.deriveKey(inputKeyMaterial: key,
                                          salt: Data("rabbit-drop-v1".utf8),
                                          info: Data("queue-token".utf8),
                                          outputByteCount: 32)
        let raw32 = token.withUnsafeBytes { Data($0) }
        let encoded = raw32.base64EncodedString()
        guard let id = RelayQueue.queueId(forToken: encoded) else { return nil }
        return RelayQueue(queueId: id, fetchToken: encoded)
    }
}

// MARK: - Profile

/// How long a received message lives before it burns itself. The default is the shortest one that is
/// still usable, not the longest.
enum BurnAfterReading: Int, CaseIterable, Codable, Identifiable {
    case tenSeconds = 10
    case thirtySeconds = 30
    case oneMinute = 60
    case fiveMinutes = 300
    case oneHour = 3600
    case oneDay = 86_400

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .tenSeconds: return "10 sekunder"
        case .thirtySeconds: return "30 sekunder"
        case .oneMinute: return "1 minut"
        case .fiveMinutes: return "5 minuter"
        case .oneHour: return "1 timme"
        case .oneDay: return "24 timmar"
        }
    }
}

/// ETAPP 14: how long a chat bubble lives, resolved once and the same way everywhere. The contact
/// card's own time wins over the profile's default; 0 means no timer at all.
enum BurnPolicy {
    static func seconds(contactOverride: Int?, fallback: BurnAfterReading) -> Int {
        guard let contactOverride else { return fallback.rawValue }
        return max(0, contactOverride)
    }

    /// mm:ss, and h:mm:ss from an hour up. The chat's own countdown draws the same shape in JS, and
    /// the node tests run that function to check it against these rules.
    static func clock(_ seconds: Int) -> String {
        let total = max(0, seconds)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Which picture represents the user. A built-in avatar is an index into the shipped set; a custom one
/// is a file the app re-encoded itself, so it carries no camera metadata.
enum AvatarChoice: Codable, Equatable {
    case builtIn(Int)
    case custom
}

/// ETAPP 16: appens utseende. Ljust är standard vid första start. Rena värden utan SwiftUI, så att
/// standardvalet går att testa i ett kommandoradsbygge; vyerna översätter till ColorScheme.
enum AppTheme: String, Codable, CaseIterable, Identifiable, Equatable {
    case light, dark, system

    /// Vad en app utan sparat val ska visa. Beslutet ligger här, på ett ställe, i stället för utspritt
    /// i varje vy som råkar behöva det.
    static let fallback: AppTheme = .light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "Ljust"
        case .dark: return "Mörkt"
        case .system: return "Följ iOS"
        }
    }

    /// true = mörkt, false = ljust, nil = låt iOS bestämma. Webbvyn kan inte be om "följ iOS" på egen
    /// hand, så den får det upplösta värdet från SwiftUI i stället för att gissa själv.
    var prefersDark: Bool? {
        switch self {
        case .light: return false
        case .dark: return true
        case .system: return nil
        }
    }

    /// Vad webbvyns data-theme ska stå på när iOS-läget redan är upplöst till ljust eller mörkt.
    static func webToken(dark: Bool) -> String { dark ? "dark" : "light" }
}

struct Profile: Codable, Equatable {
    var alias: String
    var avatar: AvatarChoice
    /// Off unless the user turns it on. Showing when someone is awake is a leak in its own right.
    var showsOnlineStatus: Bool
    var defaultBurn: BurnAfterReading
    var dropCode: String
    /// ETAPP 15: the user's own switch for cover traffic. Off by default: it keeps the radio and the
    /// relay busy around the clock, which costs battery and data, so it is theirs to turn on. Optional
    /// so a profile stored before Etapp 15 still decodes instead of being thrown away and replaced with
    /// a fresh one, which would silently take the user's alias and avatar with it.
    var coverTraffic: Bool?
    /// ETAPP 16: valt tema. Optional av samma skäl som coverTraffic: en profil sparad före Etapp 16
    /// ska avkodas, inte kastas. Saknas valet gäller Ljust.
    var theme: AppTheme?

    var usesCoverTraffic: Bool { coverTraffic ?? false }
    var appTheme: AppTheme { theme ?? AppTheme.fallback }

    static func fresh() -> Profile {
        Profile(alias: "",
                avatar: .builtIn(BuiltInAvatars.randomIndex()),
                showsOnlineStatus: false,
                defaultBurn: .fiveMinutes,
                dropCode: DropCode.generate(),
                coverTraffic: false,
                theme: AppTheme.fallback)
    }
}

/// The shipped avatar set. The names are what the asset catalog is expected to contain; anything that
/// is not there yet falls back to a drawn placeholder keyed off the same index, so the set works with
/// nought images in the catalog and grows to thirty by dropping files in with these names.
enum BuiltInAvatars {
    static let count = 24
    static func name(_ index: Int) -> String { String(format: "avatar-%02d", (index % count) + 1) }
    static func randomIndex() -> Int { Int.random(in: 0..<count) }

    /// A stable colour pair per index, used both to tint the real image's ring and to draw the
    /// placeholder when the image is missing.
    static func hue(_ index: Int) -> Double { Double((index % count) * 360 / count) }

    /// A contact has no avatar of its own yet, so one is derived from its id. Swift's `hashValue` is
    /// seeded per launch and would hand the same contact a different face every time the app starts,
    /// so this walks the bytes instead.
    static func index(forID id: String) -> Int {
        var acc: UInt32 = 2_166_136_261
        for byte in id.utf8 {
            acc = (acc ^ UInt32(byte)) &* 16_777_619
        }
        return Int(acc % UInt32(count))
    }
}

/// Alias, picture, online status, default burn time and drop code. Everything but the picture itself
/// lives in the same device-only Keychain store as the lock, so one burn clears both.
final class ProfileStore: ObservableObject {
    static let account = "profile"
    static let shared = ProfileStore(store: KeychainStealthStore())

    private let store: SecureKeyValueStore
    private let fileManager: FileManager

    @Published private(set) var profile: Profile
    /// Bumped whenever the custom picture changes, so SwiftUI reloads a file whose path never changes.
    @Published private(set) var avatarGeneration: UInt64 = 0

    init(store: SecureKeyValueStore, fileManager: FileManager = .default) {
        self.store = store
        self.fileManager = fileManager
        if let data = store.read(Self.account), let saved = try? JSONDecoder().decode(Profile.self, from: data) {
            self.profile = saved
        } else {
            self.profile = Profile.fresh()
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        store.write(data, account: Self.account)
    }

    func setAlias(_ alias: String) {
        profile.alias = String(alias.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        persist()
    }

    func setAvatar(_ choice: AvatarChoice) { profile.avatar = choice; persist() }
    func setShowsOnlineStatus(_ on: Bool) { profile.showsOnlineStatus = on; persist() }
    func setCoverTraffic(_ on: Bool) { profile.coverTraffic = on; persist() }
    func setTheme(_ theme: AppTheme) { profile.theme = theme; persist() }
    func setDefaultBurn(_ burn: BurnAfterReading) { profile.defaultBurn = burn; persist() }

    func rollDropCode() {
        profile.dropCode = DropCode.generate()
        persist()
    }

    func shuffleAvatar() {
        setAvatar(.builtIn(BuiltInAvatars.randomIndex()))
    }

    var dropQueue: RelayQueue? { DropCode.queue(forCode: profile.dropCode) }

    // MARK: The custom picture

    var customAvatarURL: URL? {
        guard let base = try? fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true) else { return nil }
        return base.appendingPathComponent("avatar.jpg", isDirectory: false)
    }

    func removeCustomAvatar() {
        if let url = customAvatarURL { try? fileManager.removeItem(at: url) }
        avatarGeneration &+= 1
        if case .custom = profile.avatar { shuffleAvatar() }
    }

    /// Writes already-stripped JPEG bytes. Kept separate from the stripping itself so the file side is
    /// testable without UIKit.
    @discardableResult
    func storeStrippedAvatar(_ jpeg: Data) -> Bool {
        guard let url = customAvatarURL, !jpeg.isEmpty else { return false }
        do {
            try jpeg.write(to: url, options: [.atomic])
            #if canImport(UIKit)
            try? fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            #endif
        } catch {
            return false
        }
        avatarGeneration &+= 1
        setAvatar(.custom)
        return true
    }

    /// Resets to a brand-new profile and deletes the picture. Called from the burn.
    func wipe() {
        if let url = customAvatarURL { try? fileManager.removeItem(at: url) }
        store.remove(Self.account)
        profile = Profile.fresh()
        avatarGeneration &+= 1
    }
}

#if canImport(UIKit)
/// Strips every piece of camera metadata by never carrying it across: the picture is decoded to
/// pixels, redrawn into a fresh square bitmap and re-encoded. EXIF, GPS, TIFF, IPTC and maker notes
/// live in the container, and the container is thrown away. The redraw also caps the size, so a
/// 48-megapixel original does not end up in the app container.
enum AvatarImport {
    static let side: CGFloat = 512

    static func strippedJPEG(from data: Data, quality: CGFloat = 0.85) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        return strippedJPEG(from: image, quality: quality)
    }

    static func strippedJPEG(from image: UIImage, quality: CGFloat = 0.85) -> Data? {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let square = renderer.image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            // Aspect fill, centred: a portrait and a landscape both end up as the same square crop.
            let scale = max(side / max(image.size.width, 1), side / max(image.size.height, 1))
            let width = image.size.width * scale
            let height = image.size.height * scale
            image.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
        }
        return square.jpegData(compressionQuality: quality)
    }
}
#endif
