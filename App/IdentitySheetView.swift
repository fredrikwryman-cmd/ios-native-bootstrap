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

    private let ink = Color(red: 0.10, green: 0.09, blue: 0.13)
    private let lime = Color(red: 0.74, green: 0.99, blue: 0.09)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        Text("♧  RABBITNOTES").font(.system(size: 19, weight: .black, design: .rounded))
                        Spacer()
                        if embedded { BurnButton() }
                        else { Button("Klar") { dismiss() } }
                    }
                    .padding(.bottom, 6)

                    Text("IDENTITET")
                        .font(.system(size: 42, weight: .black, design: .rounded))
                        .foregroundStyle(ink)

                    VStack(alignment: .leading, spacing: 19) {
                        Label("ENHETSIDENTITET", systemImage: "person.text.rectangle")
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(lime)

                        HStack(spacing: 12) {
                            TextField("Kodnamn", text: $aliasDraft)
                                .font(.system(size: 25, weight: .medium))
                                .foregroundStyle(.white)
                                .textInputAutocapitalization(.words)
                            Button("Spara") {
                                identity.updateDisplayName(aliasDraft)
                                statusBanner = "Kodnamn uppdaterat."
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(Color.white.opacity(0.10), in: Capsule())
                        }

                        Divider().overlay(Color.white.opacity(0.16))
                        Text("Nyckelfingeravtryck").font(.subheadline).foregroundStyle(.white.opacity(0.63))
                        Text(identity.ownFingerprint)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(.white)
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)

                        if let queue = store.inviteQueue(),
                           let qr = makeQRCode(from: identity.inviteURL(inboxQueue: queue)?.absoluteString ?? identity.inviteCode(inboxQueue: queue)) {
                            HStack {
                                Spacer()
                                Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                                    .frame(width: 142, height: 142)
                                    .padding(12)
                                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                                Spacer()
                            }
                        }
                    }
                    .padding(19)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ink, in: RoundedRectangle(cornerRadius: 22))

                    HStack(spacing: 10) {
                        Button {
                            if let queue = store.inviteQueue() {
                                UIPasteboard.general.string = identity.inviteURL(inboxQueue: queue)?.absoluteString ?? identity.inviteCode(inboxQueue: queue)
                                statusBanner = "Inbjudningslänk kopierad."
                            }
                        } label: {
                            Label("Kopiera länk", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 14)
                        .background(Color(red: 0.91, green: 0.90, blue: 0.93), in: Capsule())

                        if let queue = store.inviteQueue(), let url = identity.inviteURL(inboxQueue: queue) {
                            ShareLink(item: url) {
                                Label("Dela ID", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 14)
                            .background(lime, in: Capsule())
                        }
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ink)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("LÄGG TILL KONTAKT")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        VStack(spacing: 0) {
                            Button { showScanner = true } label: {
                                HStack {
                                    Label("Skanna kontaktens QR-kod", systemImage: "qrcode.viewfinder")
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                }
                                .foregroundStyle(ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 15)
                            Divider()
                            HStack {
                                TextField("Klistra in inbjudningslänk", text: $pasteCode)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                Button("Lägg till") { importRaw(pasteCode) }
                                    .disabled(pasteCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            .padding(.vertical, 15)
                        }
                        .font(.system(size: 15))
                        .padding(.horizontal, 16)
                        .background(.white, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.black.opacity(0.12)))
                    }

                    Button(role: .destructive) { showBurnConfirm = true } label: {
                        Label("Bränn identitet och radera nycklar", systemImage: "flame")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .padding(.leading, 7)

                    if !store.contacts.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("BETRODDA KONTAKTER")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(.secondary)
                            ForEach(store.contacts) { contact in
                                HStack {
                                    Text(contact.name)
                                    Spacer()
                                    Button("Välj i chatt") { store.selectedContactID = contact.id }
                                        .font(.caption)
                                }
                                .padding(15)
                                .background(.white, in: RoundedRectangle(cornerRadius: 14))
                            }
                        }
                    }

                    if let statusBanner {
                        Text(statusBanner).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 150)
            }
            .background(Color(red: 0.98, green: 0.97, blue: 0.99).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                aliasDraft = identity.displayName
                profileAlias = profiles.profile.alias
            }
            .sheet(isPresented: $showScanner) {
                QRCodeScannerSheet { scanned in showScanner = false; importRaw(scanned) }
            }
            .confirmationDialog("Bränna din nuvarande identitet?", isPresented: $showBurnConfirm, titleVisibility: .visible) {
                Button("Bränn nycklar & skapa nytt ID", role: .destructive) {
                    store.wipeAll()
                    identity.burnIdentity()
                    TorTransportManager.shared.burnIdentity()
                    aliasDraft = identity.displayName
                    statusBanner = "Ny kryptografisk identitet skapad."
                }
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

