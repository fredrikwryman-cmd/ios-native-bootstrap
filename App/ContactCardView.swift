import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// Detaljsida per kontakt. Reached from the contact list and from the contact's name in the chat.
struct ContactCardView: View {
    let contactID: String
    /// Shown as a sheet from the chat header, and pushed from the contact list. The sheet needs its
    /// own way out; the pushed one already has the navigation bar's.
    var presentedAsSheet = false
    @ObservedObject var store: ContactStore = .shared
    @ObservedObject var profiles: ProfileStore = .shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var banner: String?

    private var contact: TrustedContact? { store.contact(id: contactID) }

    var body: some View {
        Group {
            if let contact {
                card(contact)
            } else {
                ContentUnavailableView("Kontakten finns inte längre", systemImage: "person.slash")
            }
        }
        .navigationTitle("Kontaktkort")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            if !presentedAsSheet {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Label("Tillbaka", systemImage: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .accessibilityLabel("Tillbaka")
                }
            }
            if presentedAsSheet { ToolbarItem(placement: .topBarTrailing) { Button("Klar") { dismiss() } } }
        }
    }

    private func card(_ contact: TrustedContact) -> some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    AvatarView(avatar: .builtIn(BuiltInAvatars.index(forID: contact.id)),
                               initial: contact.name, side: 56, testPortrait: contact.isSelfTest == true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(contact.name).font(.headline)
                        Label(contact.verified ? "Verifierad · E2EE" : "Overifierad · E2EE",
                              systemImage: contact.verified ? "checkmark.seal.fill" : "exclamationmark.shield")
                            .font(.caption)
                            .foregroundStyle(contact.verified ? .green : .secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                if let image = Self.qrImage(for: contact.safetyNumber) {
                    HStack {
                        Spacer()
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 190, height: 190)
                            .accessibilityLabel("QR-kod med kontaktens säkerhetsnummer")
                        Spacer()
                    }
                }
                Text(contact.safetyNumber)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .center)
                // ETAPP 15: what this particular pairing actually got. Per contact, because it depends on
                // what both telephones could do on the day they were paired, and claiming the hybrid on a
                // pairing that only got the classical half would be worse than saying nothing.
                HStack(spacing: 6) {
                    Image(systemName: contact.isPostQuantum ? "checkmark.shield.fill" : "shield")
                        .foregroundStyle(contact.isPostQuantum ? .green : .secondary)
                    Text(contact.isPostQuantum ? "Nyckelutbyte: X25519 + ML-KEM-768" : "Nyckelutbyte: X25519")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
            } header: {
                Text("Säkerhetsnummer")
            } footer: {
                Text("Jämför säkerhetsnumren eller skanna QR-koden när ni ses.")
            }

            Section {
                Button {
                    store.setVerified(id: contact.id, verified: !contact.verified)
                    banner = contact.verified ? "Verifieringen togs bort." : "Kontakten är markerad som verifierad."
                } label: {
                    Label(contact.verified ? "Ta bort verifiering" : "Markera som verifierad",
                          systemImage: contact.verified ? "seal" : "checkmark.seal")
                }
                if let banner {
                    Text(banner).font(.caption).foregroundStyle(.green)
                }
            }

            Section {
                Picker("Självförstör efter", selection: Binding(
                    get: { contact.burnAfterReadingSeconds ?? 0 },
                    set: { store.setBurnAfterReading(id: contact.id, seconds: $0 == 0 ? nil : $0) }
                )) {
                    Text("Standard (\(profiles.profile.defaultBurn.title))").tag(0)
                    ForEach(BurnAfterReading.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
            } header: {
                Text("Självförstörande meddelanden")
            }

            Section {
                Button("Radera kontakt", role: .destructive) { confirmDelete = true }
            } footer: {
                Text("Kontakten och dess nycklar raderas permanent. Gamla meddelanden går inte längre att öppna.")
            }
        }
        .alert("Radera \(contact.name)?", isPresented: $confirmDelete) {
            Button("Avbryt", role: .cancel) {}
            Button("Radera", role: .destructive) {
                store.removeContact(id: contact.id)
                dismiss()
            }
        }
    }

    /// Rendered on the device. Nothing about the contact leaves the phone to produce it.
    static func qrImage(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

