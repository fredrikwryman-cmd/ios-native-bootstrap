import SwiftUI
import UIKit

/// One avatar, wherever it is shown. A built-in avatar is read from the asset catalog by name; when
/// that name is not in the catalog yet it falls back to a drawn disc keyed off the same index, so the
/// set is complete from the first build and becomes real artwork by dropping files in under those
/// names. A custom picture is read from the file the app itself re-encoded.
struct AvatarView: View {
    let avatar: AvatarChoice
    let initial: String
    var side: CGFloat = 44
    /// Changes whenever the custom file is rewritten, so the image is re-read rather than cached.
    var generation: UInt64 = 0
    var showsOnlineDot = false
    var testPortrait = false

    var body: some View {
        ZStack {
            content
        }
        .frame(width: side, height: side)
        // ETAPP 17: samma mjuka squircle överallt i appen. Formen ligger här, i den enda vy som ritar
        // en avatar, så att profilsidan, kontaktlistan, kontaktkortet, säkerhetscentret och karusellen
        // inte kan hamna i otakt med varandra. Radien är en andel av sidan, inte ett fast tal, så
        // silhuetten ser likadan ut på 28 punkter som på 122.
        .clipShape(AvatarView.shape(side: side))
        .overlay(alignment: .bottomTrailing) {
            if showsOnlineDot {
                Circle()
                    .fill(Color.green)
                    .frame(width: side * 0.26, height: side * 0.26)
                    .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                    .offset(x: side * 0.04, y: side * 0.04)
            }
        }
    }

    /// Formen, på ett ställe. Allt som vill rita en ram, en markering eller en skugga runt en avatar
    /// ska be om den här och inte bygga en egen.
    static func shape(side: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: AvatarGeometry.cornerRadius(forSide: side), style: .continuous)
    }

    @ViewBuilder
    private var content: some View {
        if testPortrait, let image = UIImage(named: "mudvayne-test-avatar") {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
        switch avatar {
        case .custom:
            if let url = ProfileStore.shared.customAvatarURL,
               let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill().id(generation)
            } else {
                placeholder(hue: 150)
            }
        case .builtIn(let index):
            if let image = UIImage(named: BuiltInAvatars.name(index)) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                placeholder(hue: BuiltInAvatars.hue(index))
            }
        }
        }
    }

    private func placeholder(hue: Double) -> some View {
        ZStack {
            LinearGradient(colors: [Color(hue: hue / 360, saturation: 0.42, brightness: 0.52),
                                    Color(hue: hue / 360, saturation: 0.55, brightness: 0.24)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(initial.isEmpty ? "?" : String(initial.prefix(1)).uppercased())
                .font(.system(size: side * 0.42, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
        }
    }
}

