import SwiftUI
import Foundation
import UIKit

@main
struct BootstrapApp: App {
    var body: some Scene { WindowGroup { StudioRoot() } }
}

// BEGIN NOTE LINK POLICY
// Only explicit HTTPS note links; allow the public Rabbit/Notes image selector b=1...5.
enum NoteLinkPolicy {
    static let hosts: Set<String> = ["rabbitnotes.se", "rabbitnotes.onrender.com"]
    static let readerPaths: Set<String> = ["/n", "/n.html", "/sv/n", "/en/n"]
    static let creatorPaths: Set<String> = ["/", "/index.html", "/app", "/app.html", "/create", "/create.html", "/sv", "/en", "/sv/", "/en/", "/sv/app", "/en/app", "/sv/create", "/en/create"]

    static func components(_ raw: String) -> URLComponents? {
        guard !raw.isEmpty,
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }),
              let c = URLComponents(string: raw),
              c.scheme?.lowercased() == "https",
              let host = c.host?.lowercased(), hosts.contains(host),
              c.user == nil, c.password == nil, c.port == nil else { return nil }
        if let query = c.percentEncodedQuery {
            guard readerPaths.contains(c.percentEncodedPath),
                  ["b=1", "b=2", "b=3", "b=4", "b=5"].contains(query) else { return nil }
        }
        return c
    }

    static func readerURL(_ raw: String) -> URL? {
        guard let c = components(raw), readerPaths.contains(c.percentEncodedPath),
              let fragment = c.percentEncodedFragment, !fragment.isEmpty,
              let url = URL(string: raw), url.absoluteString == raw else { return nil }
        return url
    }

    static func allowsNavigation(_ url: URL, initial: URL, reading: Bool) -> Bool {
        guard let c = components(url.absoluteString),
              let start = components(initial.absoluteString),
              c.host?.lowercased() == start.host?.lowercased() else { return false }
        if reading {
            return c.percentEncodedPath == start.percentEncodedPath
                && c.percentEncodedQuery == start.percentEncodedQuery
                && c.percentEncodedFragment == start.percentEncodedFragment
                && !(c.percentEncodedFragment ?? "").isEmpty
        }
        return creatorPaths.contains(c.percentEncodedPath)
            && c.percentEncodedFragment == nil
    }
}
// END NOTE LINK POLICY

// All preview artwork is bundled from Rabbit/Notes; never fetch the reader URL for a preview.
struct NotePreview {
    let language: String
    let imageNumber: String
    let host: String

    init(url: URL) {
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        language = c?.percentEncodedPath.hasPrefix("/en/") == true ? "en" : "sv"
        imageNumber = c?.queryItems?.first(where: { $0.name == "b" })?.value ?? "0"
        host = c?.host ?? "rabbitnotes.se"
    }

    var title: String {
        language == "en" ? "You have received an encrypted message" : "Du har fått ett krypterat meddelande"
    }
}

enum NotePreviewArtwork {
    private static let swedish = load("RabbitNotesPreviewSV")
    private static let english = load("RabbitNotesPreviewEN")

    private static func load(_ name: String) -> [String: UIImage] {
        guard let asset = NSDataAsset(name: name),
              let entries = try? JSONDecoder().decode([String: String].self, from: asset.data) else { return [:] }
        return entries.compactMapValues { encoded in
            guard let data = Data(base64Encoded: encoded) else { return nil }
            return UIImage(data: data)
        }
    }

    static func image(for preview: NotePreview) -> UIImage? {
        let images = preview.language == "en" ? english : swedish
        return images[preview.imageNumber]
    }
}

struct NotePreviewCard: View {
    let preview: NotePreview
    let attempted: Bool
    var revoked = false
    var opened = false
    var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let artwork = NotePreviewArtwork.image(for: preview) {
                Image(uiImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
            } else {
                Text("Förhandsbild saknas")
                    .font(.caption)
                    .frame(maxWidth: .infinity, minHeight: 88)
                    .background(Color(red: 0.95, green: 0.94, blue: 0.91))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(preview.title)
                    .font(.headline)
                    .foregroundStyle(Color.black)
                    .fixedSize(horizontal: false, vertical: true)
                Text(preview.host)
                    .font(.subheadline)
                    .foregroundStyle(Color(white: 0.38))
                if attempted || revoked || opened || unavailable {
                    Label(revoked ? "Återkallelse bekräftad (villkorad)" : opened ? "Öppnad" : unavailable ? "Otillgänglig" : "Öppning ej bekräftad", systemImage: "lock")
                        .font(.caption)
                        .foregroundStyle(Color(white: 0.38))
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.90, green: 0.89, blue: 0.85))
        }
        .frame(maxWidth: 320)
        .clipShape(RoundedRectangle(cornerRadius: 19))
        .accessibilityElement(children: .combine)
    }
}

struct NotesTabView: View {
    @ObservedObject var inbox: DropInboxModel
    @ObservedObject private var profiles: ProfileStore = .shared
    @State private var receiving = true
    @State private var showDropCode = false
    @State private var copiedCode = false
    @State private var draft = ""
    @State private var ttl: NotesTTL = .day
    @State private var protectedNote = false
    @State private var password = ""
    @State private var readyNote: CreatedNote?
    @State private var creating = false
    @State private var revoking = false
    @State private var statusMessage: String?
    @State private var uncertainCreate = false
    @State private var incomingLink = ""
    @State private var readerURL: URL?

    private var canEncrypt: Bool {
        !creating && !revoking && !uncertainCreate &&
        (try? RabbitV1.note(draft)) != nil &&
        (!protectedNote || (try? RabbitV1.password(password)) != nil)
    }

    private var parsedIncomingURL: URL? {
        NoteLinkPolicy.readerURL(incomingLink.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private let ink = Color(red: 0.10, green: 0.09, blue: 0.13)
    private let canvas = Color(red: 0.98, green: 0.97, blue: 0.99)
    private let lime = Color(red: 0.74, green: 0.99, blue: 0.09)

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Label("RABBITNOTES", systemImage: "hare")
                        .font(.system(size: 19, weight: .black, design: .rounded))
                        .foregroundStyle(ink)
                    Spacer()
                    BurnButton()
                }
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 25)

                Text("ANTECKNINGAR")
                    .font(.system(size: 38, weight: .black, design: .rounded))
                    .foregroundStyle(ink)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 20)

                HStack(spacing: 0) {
                    modeButton("Skriv", selected: !receiving) { receiving = false }
                    modeButton("Ta emot", selected: receiving) { receiving = true }
                }
                .padding(4)
                .background(Color(red: 0.91, green: 0.90, blue: 0.93), in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 18)
                .padding(.bottom, 15)

                if receiving { receivePage } else { writePage }
            }
            .background(canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .task { await inbox.refresh() }
            .onChange(of: protectedNote) { _, enabled in if !enabled { password = "" } }
            .sheet(item: $readerURL) { url in
                NativeNoteReader(url: url) { outcome in
                    switch outcome {
                    case .opened: statusMessage = "Anteckningen öppnades och har raderats från servern."
                    case .unavailable: statusMessage = "Anteckningen är redan öppnad, återkallad eller utgången."
                    case .uncertain: statusMessage = "Öppningen kunde inte bekräftas."
                    }
                }
            }
        }
    }

    private func modeButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? ink : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(selected ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private var receivePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("DIN DROP-KOD")
                    VStack(alignment: .leading, spacing: 13) {
                        HStack {
                            Text(showDropCode ? DropCode.grouped(profiles.profile.dropCode) : "••••  ••••  ••••  ••••")
                                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .textSelection(showDropCode ? .enabled : .disabled)
                            Spacer(minLength: 8)
                            Button { showDropCode.toggle() } label: {
                                Image(systemName: showDropCode ? "eye.slash" : "eye")
                                    .font(.system(size: 20))
                            }
                            .accessibilityLabel(showDropCode ? "Dölj drop-kod" : "Visa drop-kod")
                        }
                        Text("Dela bara med mottagaren.")
                            .font(.system(size: 14)).foregroundStyle(.secondary)
                        Divider()
                        HStack {
                            Button {
                                UIPasteboard.general.string = DropCode.grouped(profiles.profile.dropCode)
                                copiedCode = true
                            } label: { Label("Kopiera", systemImage: "doc.on.doc") }
                            Spacer()
                            Button {
                                profiles.rollDropCode()
                                inbox.purge()
                                copiedCode = false
                                showDropCode = false
                            } label: { Label("Ny kod", systemImage: "arrow.counterclockwise") }
                        }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ink)
                        if copiedCode {
                            Text("Drop-koden är kopierad.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(red: 0.91, green: 0.89, blue: 0.96), in: RoundedRectangle(cornerRadius: 20))
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("MOTTAGNA ANTECKNINGAR")
                    VStack(alignment: .leading, spacing: 17) {
                        if inbox.drops.isEmpty {
                            Label("Inga mottagna anteckningar", systemImage: "tray")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(ink)
                        } else {
                            ForEach(inbox.drops) { drop in
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(drop.text).textSelection(.enabled)
                                    HStack {
                                        Text(drop.receivedAt.formatted(date: .omitted, time: .shortened))
                                            .font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                        Button("Radera", role: .destructive) { inbox.forget(drop) }
                                    }
                                }
                                Divider()
                            }
                        }
                        if let status = inbox.status, inbox.lastRefreshFailed {
                            Text(status)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Color(red: 0.66, green: 0.18, blue: 0.31))
                        }
                        Button { Task { await inbox.refresh() } } label: {
                            HStack {
                                Label("Hämta igen", systemImage: "arrow.counterclockwise")
                                if inbox.busy { ProgressView().tint(.white) }
                            }
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 23).padding(.vertical, 13)
                            .background(ink, in: Capsule())
                        }
                        .disabled(inbox.busy)
                        Text("Sparas i minnet tills appen stängs eller låses.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white, in: RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(ink.opacity(0.13)))
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("ÖPPNA VIA LÄNK")
                    HStack(spacing: 11) {
                        Image(systemName: "link")
                        TextField("Klistra in din rabbitnotes.se-länk", text: $incomingLink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .font(.system(size: 15))
                    .padding(17)
                    .background(.white, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(ink.opacity(0.13)))

                    Button {
                        if let url = parsedIncomingURL { incomingLink = ""; readerURL = url }
                    } label: {
                        Label("Öppna anteckning", systemImage: "lock.open")
                            .font(.system(size: 16, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(parsedIncomingURL == nil ? Color.secondary : ink)
                    .background(parsedIncomingURL == nil ? Color(red: 0.90, green: 0.89, blue: 0.91) : lime, in: Capsule())
                    .disabled(parsedIncomingURL == nil)
                }
                if let statusMessage {
                    Text(statusMessage).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
    }

    private var writePage: some View {
        Form {
                Section("Skapa engångsanteckning") {
                    if let ready = readyNote {
                        Label("Krypterad engångslänk redo", systemImage: "checkmark.shield.fill").foregroundStyle(.green)
                        Text(ready.readURL.absoluteString).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        Text("Giltig till \(ready.expiresAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Button { UIPasteboard.general.string = ready.readURL.absoluteString; statusMessage = "Engångslänk kopierad till urklipp." } label: { Label("Kopiera länk", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                                ShareLink(item: ready.readURL) { Label("Dela", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(.green)
                        }
                        Button("Återkalla anteckning", role: .destructive) { revokeReady(ready) }.disabled(revoking)
                        Button("Ny anteckning") { resetForm() }.disabled(revoking)
                    } else {
                        TextField("Skriv hemlig engångsanteckning...", text: $draft, axis: .vertical).lineLimit(3...8).disabled(creating)
                        Picker("Giltighet", selection: $ttl) { ForEach(NotesTTL.allCases) { option in Text(option.title).tag(option) } }.disabled(creating)
                        Toggle("Skydda med lösenord", isOn: $protectedNote).disabled(creating)
                        if protectedNote { SecureField("Lösenord (minst 12 tecken)", text: $password).textContentType(.none).autocorrectionDisabled().textInputAutocapitalization(.never).disabled(creating) }
                        HStack { Text("\(draft.unicodeScalars.count) / 10 000").font(.caption).foregroundStyle(.secondary); Spacer(); if creating { ProgressView() } }
                        if uncertainCreate { Button("Bekrafta nytt försök") { uncertainCreate = false; statusMessage = nil }.disabled(creating) } else { Button { createNote() } label: { Label("Skapa engångslänk", systemImage: "lock.fill").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(.green).disabled(!canEncrypt) }
                    }
                }
            if let statusMessage {
                Section { Text(statusMessage).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }

    private func resetForm() { draft = ""; password = ""; protectedNote = false; ttl = .day; readyNote = nil; statusMessage = nil; uncertainCreate = false }

    private func createNote() {
        guard canEncrypt else { return }
        let text = draft, pw: String? = protectedNote ? password : nil, chosenTTL = ttl
        creating = true; statusMessage = nil
        Task {
            defer { creating = false }
            do {
                let created = try await Task.detached(priority: .userInitiated) { try await NativeNotesAPI.create(text: text, password: pw, ttl: chosenTTL) }.value
                draft = ""; password = ""; readyNote = created
            } catch NotesAPIError.rejected(let status) { statusMessage = "Servern avvisade begäran (HTTP (\(status)))." }
            catch { uncertainCreate = true; statusMessage = "Skapandet kunde inte bekräftas. Ett nytt försök kan skapa en ny anteckning." }
        }
    }

    private func revokeReady(_ ready: CreatedNote) {
        guard !revoking else { return }
        revoking = true; statusMessage = nil
        Task {
            defer { revoking = false }
            do { try await NativeNotesAPI.revoke(ready.revokeFragment); resetForm(); statusMessage = "Aterkallelse villkorat bekräftad." } catch { statusMessage = "Aterkallelse kunde inte bekräftas. Försök igen." }
        }
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

