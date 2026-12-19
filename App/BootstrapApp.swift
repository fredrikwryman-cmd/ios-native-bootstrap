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

    var body: some View {
        NavigationStack {
            Form {
                Section("Skapa engångsanteckning") {
                    if let ready = readyNote {
                        Label("Krypterad engC�ngslänk redo", systemImage: "checkmark.shield.fill").foregroundStyle(.green)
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
                Section {
                    HStack {
                        Text(showDropCode ? DropCode.grouped(profiles.profile.dropCode) : "···· ···· ···· ····")
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button { showDropCode.toggle() } label: {
                            Image(systemName: showDropCode ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showDropCode ? "Dölj drop-kod" : "Visa drop-kod")
                    }
                    HStack(spacing: 12) {
                        Button { UIPasteboard.general.string = DropCode.grouped(profiles.profile.dropCode); copiedCode = true } label: {
                            Label("Kopiera", systemImage: "doc.on.doc").frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered)
                        Button { profiles.rollDropCode(); inbox.purge(); copiedCode = false; showDropCode = true } label: {
                            Label("Ny kod", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered)
                    }
                    if copiedCode { Text("Drop-koden är kopierad.").font(.caption).foregroundStyle(.green) }
                } header: {
                    Text("Din drop-kod")
                } footer: {
                    Text("Skriv in koden på rabbitnotes.se för att skicka en engångsanteckning hit. Koden är hela hemligheten: både kön och nyckeln härleds ur den, så servern ser bara en stängd blob. En ny kod gör den gamla värdelös.")
                }

                Section {
                    if inbox.drops.isEmpty {
                        Text("Inga mottagna anteckningar.").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(inbox.drops) { drop in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(drop.text).font(.body).textSelection(.enabled)
                                HStack {
                                    Text(drop.receivedAt.formatted(date: .omitted, time: .shortened))
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Radera", role: .destructive) { inbox.forget(drop) }.font(.caption)
                                }
                            }.padding(.vertical, 2)
                        }
                    }
                    Button { Task { await inbox.refresh() } } label: {
                        HStack {
                            Label("Hämta nya", systemImage: "tray.and.arrow.down").frame(maxWidth: .infinity)
                            if inbox.busy { ProgressView() }
                        }
                    }.buttonStyle(.bordered).disabled(inbox.busy)
                    if let status = inbox.status { Text(status).font(.caption).foregroundStyle(.secondary) }
                } header: {
                    Text("Mottagna anteckningar")
                } footer: {
                    Text("Mottagna anteckningar ligger bara i minnet. De försvinner när appen stängs, låses eller brinner.")
                }

                Section("Öppna mottagen engångsanteckning") {
                    TextField("Klistra in https://rabbitnotes.se...", text: $incomingLink).font(.system(.footnote, design: .monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button { if let url = parsedIncomingURL { incomingLink = ""; readerURL = url } } label: { Label("Öppna anteckning", systemImage: "lock.open").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).disabled(parsedIncomingURL == nil)
                }
                if let statusMessage { Section { Text(statusMessage).font(.footnote).foregroundStyle(.secondary) } }
            }
            .navigationTitle("Anteckningar").autocorrectionDisabled(false)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { BurnButton() } }
            .task { await inbox.refresh() }
            .onChange(of: protectedNote) { _, enabled in if !enabled { password = "" } }
            .sheet(item: $readerURL) { url in NativeNoteReader(url: url) { outcome in switch outcome { case .opened: statusMessage = "Anteckningen öppnades och har raderas från servern."; case .unavailable: statusMessage = "Anteckningen är redan öppnad, återkallad eller utgången."; case .uncertain: statusMessage = "Öppningen kunde inte bekräftas." } } }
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
