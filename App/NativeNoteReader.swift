import SwiftUI

// Only non-sensitive outcome metadata leaves this sheet.
enum ReaderCardOutcome {
    case opened, unavailable, uncertain
}
struct NativeNoteReader: View {
    private enum Phase {
        case sealed, opening, retry(String, Date?), opened, terminal(String)
    }
    let url: URL
    var inline = false
    var onClose: (() -> Void)? = nil
    let onOutcome: (ReaderCardOutcome) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var phase: Phase = .sealed
    @State private var password = ""
    @State private var plaintext = ""
    @State private var task: Task<Void, Never>?
    @State private var generation = UUID()
    private var valid: Bool { (try? NativeNotesAPI.requiresPassword(url)) != nil }
    private var protectedNote: Bool { (try? NativeNotesAPI.requiresPassword(url)) == true }
    private var opening: Bool { if case .opening = phase { return true }; return false }
    private var isOpened: Bool { if case .opened = phase { return true }; return false }

    var body: some View {
        Group {
            if inline { readerContent }
            else { NavigationStack { readerContent } }
        }
        .task { if inline && !protectedNote { open() } }
        .interactiveDismissDisabled(opening || isOpened)
        .onDisappear { invalidate() }
        .onChange(of: scenePhase) { _, value in
            if value != .active {
                invalidate()
                if inline { onClose?() } else { dismiss() }
            }
        }
        .privacySensitive()
    }

    private var readerContent: some View {
        VStack(spacing: 0) {
            if inline {
                HStack {
                    Text("Engångsanteckning").font(.headline)
                    Spacer()
                    Button(isOpened ? "Stäng och bränn" : "Stäng") { invalidate(); onClose?() }
                }.padding(12)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !inline {
                    Label("Rabbit/Notes", systemImage: "lock.shield")
                        .font(.title2.bold())
                    Text("Engångsanteckning").font(.headline)
                    }
                    if !valid {
                        Text("Ofullständig eller ogiltig länk.")
                    } else {
                        switch phase {
                        case .sealed:
                            sealedControls(message: nil, until: nil)
                        case .retry(let message, let until):
                            sealedControls(message: message, until: until)
                        case .opening:
                            ProgressView("Öppnar anteckningen…")
                            Text("En avbruten öppning kan innebära att anteckningen förbrukas.")
                                .font(.footnote).foregroundStyle(.secondary)
                        case .opened:
                            Label("Öppnad", systemImage: "checkmark.seal")
                            if scenePhase == .active {
                                Text(verbatim: plaintext)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                                    .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 12))
                                    .textSelection(.disabled)
                                    .privacySensitive()
                                    .accessibilityIdentifier("note-plaintext")
                            }
                            Text("Kan inte öppnas igen. Innehållet försvinner när du stänger vyn.")
                                .font(.footnote).foregroundStyle(.secondary)
                        case .terminal(let message):
                            Text(message)
                            Text("Ingen automatisk återöppning görs.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(uiColor: .secondarySystemBackground))
            .navigationTitle("Engångsanteckning")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !inline {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Stäng") { invalidate(); dismiss() }
                }
                }
            }
        }
    }

    private func sealedControls(message: String?, until: Date?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Förseglad · gäller en öppning", systemImage: "lock")
            Text("Anteckningen kan förbrukas när du trycker på Öppna en gång.")
                .font(.subheadline)
            if protectedNote {
                SecureField("Lösenord", text: $password)
                    .textContentType(.none)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("note-password")
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Button("Öppna en gång", systemImage: "lock.open") { open() }
                    .buttonStyle(.borderedProminent)
                    .disabled((protectedNote && (try? RabbitV1.password(password)) == nil) ||
                              (until.map { $0 > context.date } ?? false))
                    .accessibilityIdentifier("open-note")
                if let until, until > context.date {
                    Text("Tillfälligt spärrad. Försök igen om \(Int(ceil(until.timeIntervalSince(context.date)))) s.")
                        .font(.caption)
                }
            }
        }
    }

    private func open() {
        guard task == nil, valid, scenePhase == .active else { return }
        switch phase {
        case .sealed: break
        case .retry(_, let until): if let until, until > Date() { return }
        default: return
        }
        guard !protectedNote || (try? RabbitV1.password(password)) != nil else { return }
        let supplied = password
        password = ""
        let token = UUID()
        generation = token
        phase = .opening
        task = Task {
            let result = await NativeNotesAPI.open(url, password: supplied)
            guard !Task.isCancelled, generation == token else { return }
            task = nil
            switch result {
            case .opened(let text):
                plaintext = text
                phase = .opened
                onOutcome(.opened)
            case .wrongPasswordOrUnavailable:
                phase = .retry("Otillgänglig eller fel lösenord.", nil)
            case .rateLimited(let seconds):
                phase = .retry("Tillfälligt spärrad.", Date().addingTimeInterval(TimeInterval(seconds)))
            case .unavailable:
                phase = .terminal("Anteckningen är inte tillgänglig.")
                onOutcome(.unavailable)
            case .unconfirmed:
                phase = .terminal("Öppningen kunde inte bekräftas. Anteckningen kan ha förbrukats.")
                onOutcome(.uncertain)
            }
        }
    }

    private func invalidate() {
        generation = UUID()
        if opening {
            onOutcome(.uncertain)
        }
        task?.cancel()
        task = nil
        password = ""
        plaintext = ""
        phase = .terminal("Läsvyn är stängd.")
    }
}
