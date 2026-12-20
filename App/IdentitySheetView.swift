import SwiftUI
import CoreImage.CIFilterBuiltins
import AVFoundation

struct IdentitySheetView: View {
    @ObservedObject var identity: IdentityManager
    @ObservedObject var store: ContactStore
    @ObservedObject var profiles: ProfileStore = .shared
    @Environment(\.dismiss) private var dismiss
    var embedded: Bool = false

    @State private var aliasDraft: String = ""
    @State private var profileAlias: String = ""
    @State private var pasteCode: String = ""
    @State private var statusBanner: String?
    @State private var showScanner = false
    @State private var showBurnConfirm = false

    var body: some View {
        NavigationStack {
            List {
                Section("Profil") {
                    HStack {
                        Spacer()
                        AvatarView(avatar: profiles.profile.avatar, initial: profiles.profile.alias,
                                   side: 96, generation: profiles.avatarGeneration,
                                   showsOnlineDot: profiles.profile.showsOnlineStatus)
                        Spacer()
                    }.padding(.vertical, 12)
                    ProfileEditor(profiles: profiles, alias: $profileAlias, showsAlias: false, showsPortrait: false, showsCarousel: false, showsOnlineStatus: false)
                    TextField("Visningsnamn (valfritt)", text: $profileAlias)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .onChange(of: profileAlias) { _, value in profiles.setAlias(value) }
                }
                Section("Din kryptografiska enhetsidentitet") {
                    HStack {
                        TextField("Kodnamn", text: $aliasDraft).textInputAutocapitalization(.words)
                        Button("Spara") { identity.updateDisplayName(aliasDraft); statusBanner = "Kodnamn uppdaterat." }
                            .buttonStyle(.borderedProminent).tint(.green)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Eget nyckelfingeravtryck (Keychain)").font(.caption).foregroundStyle(.secondary)
                        Text(identity.ownFingerprint).font(.system(.footnote, design: .monospaced))
                    }
                    if let queue = store.inviteQueue(), let qr = makeQRCode(from: identity.inviteURL(inboxQueue: queue)?.absoluteString ?? identity.inviteCode(inboxQueue: queue)) {
                        HStack {
                            Spacer()
                            Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                                .frame(width: 180, height: 180).padding(10).background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                            Spacer()
                        }.padding(.vertical, 6)
                    }
                    HStack(spacing: 12) {
                        Button {
                            if let queue = store.inviteQueue() {
                                UIPasteboard.general.string = identity.inviteURL(inboxQueue: queue)?.absoluteString ?? identity.inviteCode(inboxQueue: queue)
                                statusBanner = "Inbjudningslänk kopierad."
                            }
                        } label: { Label("Kopiera länk", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        if let queue = store.inviteQueue(), let url = identity.inviteURL(inboxQueue: queue) {
                            ShareLink(item: url) { Label("Dela ID", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                                .buttonStyle(.borderedProminent).tint(.green)
                        }
                    }
                }
                Section("Lägg till kontakt (QR eller kod)") {
                    Button { showScanner = true } label: { Label("Skanna kontaktens QR-kod", systemImage: "qrcode.viewfinder") }
                    HStack {
                        TextField("Klistra in rabbit://contact?d=...", text: $pasteCode)
                            .font(.system(.footnote, design: .monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never)
                        Button("Lägg till") { importRaw(pasteCode) }
                            .disabled(pasteCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if !store.contacts.isEmpty {
                    Section("Betrodda kontakter (\(store.contacts.count))") {
                        ForEach(store.contacts) { c in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(c.name).font(.headline)
                                    Spacer()
                                    if c.verified { Label("Verifierad", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green) }
                                    else { Text("Overifierad").font(.caption).foregroundStyle(.orange) }
                                }
                                Text("Säkerhetsnummer: \(c.safetyNumber)").font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                                HStack {
                                    Button(c.id == store.activeContact?.id ? "Aktiv i chatt" : "Välj i chatt") { store.selectedContactID = c.id }
                                        .buttonStyle(.bordered).controlSize(.small)
                                    Button(c.verified ? "Avverifiera" : "Markera verifierad") { store.setVerified(id: c.id, verified: !c.verified) }
                                        .buttonStyle(.bordered).controlSize(.small)
                                }
                            }.padding(.vertical, 4)
                        }.onDelete { offsets in offsets.map { store.contacts[$0].id }.forEach { store.removeContact(id: $0) } }
                    }
                }
                if let statusBanner { Section { Text(statusBanner).font(.footnote).foregroundStyle(.green) } }
                Section {
                    Button(role: .destructive) { showBurnConfirm = true } label: { Label("Bränn identitet & radera nycklar", systemImage: "flame.fill") }
                } footer: { Text("Raderar dina privata nycklar i Keychain och alla kontakter omedelbart och skapar ett nytt anonymt ID.") }
            }
            .navigationTitle("Identitet & Nycklar").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The BURN button belongs in the tab's own bar, not in the modal sheet, where the
                // sheet already covers it.
                if embedded { ToolbarItem(placement: .topBarLeading) { BurnButton() } }
                if !embedded { ToolbarItem(placement: .topBarTrailing) { Button("Klar") { dismiss() } } }
            }
            .onAppear {
                aliasDraft = identity.displayName
                profileAlias = profiles.profile.alias
            }
            .sheet(isPresented: $showScanner) { QRCodeScannerSheet { scanned in showScanner = false; importRaw(scanned) } }
            .confirmationDialog("Bränna din nuvarande identitet?", isPresented: $showBurnConfirm, titleVisibility: .visible) {
                Button("Bränn nycklar & skapa nytt ID", role: .destructive) { store.wipeAll(); identity.burnIdentity(); TorTransportManager.shared.burnIdentity(); aliasDraft = identity.displayName; statusBanner = "Ny kryptografisk identitet skapad." }
                Button("Avbryt", role: .cancel) {}
            }
        }
    }
    private func importRaw(_ raw: String) {
        switch store.importContact(from: raw, identity: identity) {
        case .success(let contact):
            pasteCode = ""; statusBanner = "Kontakt tillagd: \(contact.name)"
            sendIntroduction(to: contact)
        case .failure(let err): statusBanner = err.localizedDescription
        }
    }

    // ETAPP 10: the scanner answers on the sharer's queue with its own reply queue, so both sides end up
    // with one outgoing and one incoming queue for the pair. Sent as an ordinary envelope.
    private func sendIntroduction(to contact: TrustedContact) {
        guard let outbox = contact.outboxQueueId, let inbox = contact.inboxQueue, contact.isSelfTest != true,
              // ETAPP 11: the introduction also hands over the ratchet key this side chose when the
              // contact was imported, which is what lets the other side replay the same first step.
              let announce = store.ratchetAnnounceKey(for: contact.id) else { return }
        Task { @MainActor in
            do {
                let env = try CryptoEnvelopeEngine.sealIntroduction(replyQueue: inbox, ratchetPublicBase64: announce,
                                                                    kemCiphertextBase64: store.ratchetKemCiphertext(for: contact.id),
                                                                    toQueue: outbox, recipientDHPubBase64: contact.dhPubBase64, recipientSigPubBase64: contact.sigPubBase64, sender: identity)
                await RelayJitter.wait()
                try await RelayClient.shared.send(env, toQueue: outbox)
            } catch {
                statusBanner = "Kontakten sparades, men svarskön kunde inte skickas. Öppna chatten och skicka ett meddelande för att försöka igen."
            }
        }
    }
    private func makeQRCode(from string: String) -> UIImage? {
        let context = CIContext(); let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

private struct QRCodeScannerSheet: UIViewControllerRepresentable {
    let onScanned: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerVC { ScannerVC(onScanned: onScanned) }
    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}
    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        let onScanned: (String) -> Void; private let session = AVCaptureSession(); private var finished = false
        init(onScanned: @escaping (String) -> Void) { self.onScanned = onScanned; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidLoad() {
            super.viewDidLoad(); view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
            session.addInput(input); let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output); output.setMetadataObjectsDelegate(self, queue: .main); output.metadataObjectTypes = [.qr]
            let preview = AVCaptureVideoPreviewLayer(session: session); preview.frame = view.bounds; preview.videoGravity = .resizeAspectFill; view.layer.addSublayer(preview)
            DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
        }
        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !finished, let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject, let val = obj.stringValue else { return }
            finished = true; session.stopRunning(); onScanned(val)
        }
    }
}
