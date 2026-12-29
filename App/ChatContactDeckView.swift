// RabbitNotes-ChatContactDeck
// Facit ur artefakten: kort 156x192, bild 136.8, marginal 9.6, namn 20.4,
// radie 19.2, bildradie 12, hogskala 1.0416667, lime #aee80c,
// fokus 330x478, fokusbild 240, fokusradi 36/27, fjaeder response 0.5 damping 0.74
import SwiftUI

struct DeckTestContact: Identifiable {
    let id: String; let name: String; let handle: String; let role: String
    let imageName: String; let status: String; let online: Bool
    let contacts: String; let notesSent: Int; let notesReceived: Int
}

struct ChatContactDeckView: View {
    var onStartChat: (DeckTestContact) -> Void = { _ in }
    var onAddContact: () -> Void = {}
    var onBack: () -> Void = {}
    private let ink = Color(red: 0.09, green: 0.09, blue: 0.14)
    private let lime = Color(red: 0.682, green: 0.910, blue: 0.047)
    private let paper = Color(red: 0.985, green: 0.98, blue: 0.995)
    private let cardW: CGFloat = 156
    private let cardH: CGFloat = 192
    private let cardPad: CGFloat = 9.6
    private let photoH: CGFloat = 136.8
    private let nameSize: CGFloat = 20.4
    private let pileScale: CGFloat = 1.0416667
    private let rotations: [Double] = [-5, 3, -2, 4, -3, 1]
    private let contacts: [DeckTestContact] = [
        .init(id: "hannibal", name: "Hannibal", handle: "@hannibal", role: "Gourmet", imageName: "deck-hannibal", status: "online", online: true, contacts: "184", notesSent: 96, notesReceived: 141),
        .init(id: "doll-face", name: "Doll Face", handle: "@dollface", role: "Dockmakare", imageName: "deck-doll-face", status: "online", online: true, contacts: "73", notesSent: 58, notesReceived: 84),
        .init(id: "forge", name: "Forge", handle: "@forge", role: "Sångare", imageName: "deck-forge", status: "online", online: true, contacts: "162", notesSent: 123, notesReceived: 287),
        .init(id: "dr-crane", name: "Dr Crane", handle: "@drcrane", role: "Psykolog", imageName: "deck-dr-crane", status: "aktiv för 12 min sedan", online: false, contacts: "58", notesSent: 41, notesReceived: 67),
        .init(id: "leatherface", name: "Leatherface", handle: "@leatherface", role: "Slaktare", imageName: "deck-leatherface", status: "online", online: true, contacts: "129", notesSent: 88, notesReceived: 203),
        .init(id: "pennywise", name: "Pennywise", handle: "@pennywise", role: "Clown", imageName: "deck-pennywise", status: "aktiv för 1 tim sedan", online: false, contacts: "91", notesSent: 74, notesReceived: 118)
    ]
    @State private var spread = false
    @State private var order: [Int] = Array(0..<6).shuffled()
    @State private var positions: [String: CGSize] = [:]
    @State private var rots: [String: Double] = [:]
    @State private var drags: [String: CGSize] = [:]
    @State private var focused: DeckTestContact?
    @Namespace private var morph

    var body: some View {
        GeometryReader { geo in
            ZStack {
                paper.ignoresSafeArea()
                VStack(spacing: 0) {
                    header
                    pile(size: geo.size)
                    Text(spread ? "Dra ett kort · Tryck på ett kort för fokus" : "Tryck på högen för att sprida kontakterna")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ink.opacity(0.55))
                        .frame(height: 62)
                        .padding(.bottom, 104)
                }
                if let c = focused { focus(c, size: geo.size) }
            }
        }
        .preferredColorScheme(.light)
    }

    private var header: some View {
        ZStack {
            Text("Chattar").font(.system(size: 48.4, weight: .semibold)).foregroundStyle(ink)
                .offset(y: 8)
            HStack {
                Button(action: {}) {
                    Image(systemName: "arrow.left").font(.system(size: 30.8, weight: .semibold))
                        .foregroundStyle(ink).frame(width: 50.6, height: 50.6)
                        .background(lime, in: Circle())
                }
                Spacer()
                Button(action: {}) {
                    Image(systemName: "plus").font(.system(size: 30.8, weight: .semibold))
                        .foregroundStyle(ink).frame(width: 50.6, height: 50.6)
                        .background(lime, in: Circle())
                }
            }.padding(.horizontal, 20)
        }.frame(height: 76).padding(.top, 6)
    }

    private func pile(size: CGSize) -> some View {
        let areaH = max(360, size.height - 330)
        return ZStack {
            ForEach(Array(contacts.enumerated()), id: \.element.id) { index, c in
                if focused?.id != c.id {
                    card(c)
                        .matchedGeometryEffect(id: c.id, in: morph)
                        .scaleEffect(spread ? 1 : pileScale)
                        .rotationEffect(.degrees(spread ? (rots[c.id] ?? 0) : rotations[order[index]]))
                        .offset(offset(c, index: index))
                        .zIndex(Double(order[index]))
                        .onTapGesture { tap(c, size: size, areaH: areaH) }
                        .gesture(drag(c, size: size, areaH: areaH))
                }
            }
        }.frame(width: size.width, height: areaH).clipped()
    }

    private func card(_ c: DeckTestContact) -> some View {
        VStack(spacing: 0) {
            Image(c.imageName).resizable().scaledToFill()
                .frame(width: cardW - cardPad * 2, height: photoH)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(c.name).font(.system(size: nameSize, weight: .semibold))
                .foregroundStyle(ink).lineLimit(1)
                .frame(height: cardH - cardPad - photoH)
        }
        .padding(.horizontal, cardPad).padding(.top, cardPad)
        .frame(width: cardW, height: cardH)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 19.2))
        .shadow(color: Color(red: 0.10, green: 0.10, blue: 0.22).opacity(0.16), radius: 14, y: 6)
    }

    private func focus(_ c: DeckTestContact, size: CGSize) -> some View {
        let w = min(330, size.width - 28)
        return ZStack {
            ink.opacity(0.45).ignoresSafeArea()
                .onTapGesture { withAnimation(.spring(response: 0.5, dampingFraction: 0.74)) { focused = nil } }
            VStack(spacing: 0) {
                Image(c.imageName).resizable().scaledToFill()
                    .frame(width: w - 20, height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 27))
                Text(c.name).font(.system(size: 34, weight: .bold)).foregroundStyle(ink).padding(.top, 14)
                Text("\(c.handle) · \(c.role)").font(.system(size: 15)).foregroundStyle(ink.opacity(0.6))
                HStack(spacing: 36) {
                    VStack { Text(c.contacts).font(.system(size: 20, weight: .bold)); Text("Kontakter").font(.system(size: 13)).foregroundStyle(ink.opacity(0.6)) }
                    VStack { Text("\(c.notesSent)/\(c.notesReceived)").font(.system(size: 20, weight: .bold)); Text("RabbitNotes").font(.system(size: 13)).foregroundStyle(ink.opacity(0.6)) }
                }.padding(.top, 16)
                Button(action: {}) {
                    Text("Starta chatt").font(.system(size: 17, weight: .semibold)).foregroundStyle(ink)
                        .frame(maxWidth: .infinity).frame(height: 54).background(lime, in: Capsule())
                }.padding(.top, 18)
            }
            .padding(10).frame(width: w, height: 478)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 36))
            .shadow(color: .black.opacity(0.3), radius: 34, y: 8)
            .matchedGeometryEffect(id: c.id, in: morph)
            .padding(.bottom, 90)
        }.zIndex(100)
    }

    private func tap(_ c: DeckTestContact, size: CGSize, areaH: CGFloat) {
        if !spread { spreadCards(size: size, areaH: areaH) }
        else { withAnimation(.spring(response: 0.5, dampingFraction: 0.74)) { focused = c } }
    }

    private func spreadCards(size: CGSize, areaH: CGFloat) {
        let fractions: [CGFloat] = [0.08, 0.34, 0.52, 0.70, 0.86, 0.98].shuffled()
        let baseAngle = CGFloat.random(in: 0..<(2 * .pi))
        let maxX = max(36, size.width / 2 - cardW / 2 - 8)
        let maxY = max(36, areaH / 2 - cardH / 2 - 8)
        var pos: [String: CGSize] = [:]; var rot: [String: Double] = [:]
        for (i, c) in contacts.enumerated() {
            let angle = baseAngle + CGFloat(i) * 2 * .pi / 6 + CGFloat.random(in: -0.42...0.42)
            let frac = min(1, max(0, fractions[i] + CGFloat.random(in: -0.07...0.07)))
            pos[c.id] = CGSize(width: cos(angle) * maxX * frac, height: sin(angle) * maxY * frac)
            rot[c.id] = Double.random(in: -20...20)
        }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.74)) {
            positions = pos; rots = rot; spread = true
        }
    }

    private func drag(_ c: DeckTestContact, size: CGSize, areaH: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { if spread { drags[c.id] = $0.translation } }
            .onEnded { v in
                guard spread else { return }
                let b = positions[c.id] ?? .zero
                let x = min(max(b.width + v.translation.width, -(size.width / 2 - cardW / 2 - 6)), size.width / 2 - cardW / 2 - 6)
                let y = min(max(b.height + v.translation.height, -(areaH / 2 - cardH / 2 - 6)), areaH / 2 - cardH / 2 - 6)
                withAnimation(.spring(response: 0.5, dampingFraction: 0.74)) {
                    positions[c.id] = CGSize(width: x, height: y); drags[c.id] = .zero
                }
            }
    }

    private func offset(_ c: DeckTestContact, index: Int) -> CGSize {
        if spread {
            let b = positions[c.id] ?? .zero; let d = drags[c.id] ?? .zero
            return CGSize(width: b.width + d.width, height: b.height + d.height)
        }
        let k = CGFloat(order[index]) - 2.5
        return CGSize(width: k * 1.6, height: k * 1.2)
    }
}

struct DeckChatView: View {
    let contact: DeckTestContact
    var onClose: () -> Void = {}
    var body: some View { Text(contact.name) }
}
