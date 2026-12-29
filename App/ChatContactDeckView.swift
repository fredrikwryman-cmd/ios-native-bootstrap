// RabbitNotes-ChatContactDeck
import SwiftUI

struct DeckTestContact: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let color: Color
}

struct ChatContactDeckView: View {
    var onStartChat: (DeckTestContact) -> Void = { _ in }
    var onAddContact: () -> Void = {}
    var onBack: () -> Void = {}

    private let ink = Color(red: 0.10, green: 0.09, blue: 0.13)
    private let lime = Color(red: 0.76, green: 0.99, blue: 0.16)
    private let paper = Color(red: 0.985, green: 0.98, blue: 0.995)

    private let contacts: [DeckTestContact] = [
        .init(id: "hannibal", name: "Hannibal", symbol: "fork.knife", color: Color(red: 0.45, green: 0.12, blue: 0.14)),
        .init(id: "dollface", name: "Doll Face", symbol: "theatermasks.fill", color: Color(red: 0.72, green: 0.55, blue: 0.48)),
        .init(id: "forge", name: "Forge", symbol: "hammer.fill", color: Color(red: 0.30, green: 0.28, blue: 0.32)),
        .init(id: "drcrane", name: "Dr Crane", symbol: "cross.case.fill", color: Color(red: 0.35, green: 0.42, blue: 0.38)),
        .init(id: "leatherface", name: "Leatherface", symbol: "scissors", color: Color(red: 0.55, green: 0.36, blue: 0.20)),
        .init(id: "pennywise", name: "Pennywise", symbol: "balloon.fill", color: Color(red: 0.75, green: 0.16, blue: 0.18))
    ]

    @State private var spread = false
    @State private var positions: [String: CGSize] = [:]
    @State private var rotations: [String: Double] = [:]
    @State private var dragOffsets: [String: CGSize] = [:]
    @State private var focused: DeckTestContact?
    @Namespace private var morph

    var body: some View {
        GeometryReader { geo in
            ZStack {
                paper.ignoresSafeArea()
                VStack(spacing: 0) {
                    header
                    pileArea(size: geo.size)
                    Text("Kontakter \(contacts.count)  ·  123/287 RabbitNotes")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ink.opacity(0.55))
                        .padding(.bottom, 118)
                }
                if let contact = focused {
                    focusOverlay(contact, size: geo.size)
                }
            }
        }
        .preferredColorScheme(.light)
    }

    private var header: some View {
        ZStack {
            Text("Chattar")
                .font(.system(size: 30, weight: .black))
                .fontWidth(.condensed)
                .foregroundStyle(ink)
            HStack {
                Button(action: onBack) {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(ink)
                        .frame(width: 48, height: 48)
                        .background(lime, in: Circle())
                }
                .accessibilityLabel("Tillbaka")
                Spacer()
                Button(action: onAddContact) {
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(ink)
                        .frame(width: 48, height: 48)
                        .background(lime, in: Circle())
                }
                .accessibilityLabel("Lägg till kontakt")
            }
            .padding(.horizontal, 22)
        }
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private func pileArea(size: CGSize) -> some View {
        let areaW = size.width
        let areaH = max(320, size.height - 260)
        return ZStack {
            ForEach(Array(contacts.enumerated()), id: \.element.id) { index, contact in
                if focused?.id != contact.id {
                    card(contact, width: spread ? 138 : 165)
                        .matchedGeometryEffect(id: contact.id, in: morph)
                        .rotationEffect(.degrees(rotation(for: contact, index: index)))
                        .offset(offset(for: contact, index: index))
                        .zIndex(Double(index))
                        .onTapGesture { tap(contact, areaW: areaW, areaH: areaH) }
                        .gesture(drag(contact, areaW: areaW, areaH: areaH))
                }
            }
        }
        .frame(width: areaW, height: areaH)
        .clipped()
    }

    private func card(_ contact: DeckTestContact, width: CGFloat) -> some View {
        VStack(spacing: 8) {
            ZStack {
                LinearGradient(colors: [contact.color, contact.color.opacity(0.55)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: contact.symbol)
                    .font(.system(size: width * 0.34, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .frame(width: width - 16, height: width * 1.02)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(contact.name)
                .font(.system(size: 16, weight: .bold))
                .fontWidth(.condensed)
                .foregroundStyle(ink)
                .lineLimit(1)
        }
        .padding(8)
        .padding(.bottom, 6)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.20), radius: 10, y: 5)
    }

    private func focusOverlay(_ contact: DeckTestContact, size: CGSize) -> some View {
        ZStack {
            ink.opacity(0.45).ignoresSafeArea()
                .onTapGesture { withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { focused = nil } }
            VStack(spacing: 16) {
                card(contact, width: min(270, size.width * 0.72))
                    .matchedGeometryEffect(id: contact.id, in: morph)
                Button {
                    onStartChat(contact)
                } label: {
                    Text("Starta chatt")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 34)
                        .frame(height: 52)
                        .background(lime, in: Capsule())
                }
            }
            .padding(.bottom, 90)
        }
        .zIndex(100)
    }

    private func tap(_ contact: DeckTestContact, areaW: CGFloat, areaH: CGFloat) {
        if !spread {
            spreadCards(areaW: areaW, areaH: areaH)
        } else {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { focused = contact }
        }
    }

    private func spreadCards(areaW: CGFloat, areaH: CGFloat) {
        var newPositions: [String: CGSize] = [:]
        var newRotations: [String: Double] = [:]
        for contact in contacts {
            newPositions[contact.id] = CGSize(
                width: CGFloat.random(in: -areaW * 0.27...areaW * 0.27),
                height: CGFloat.random(in: -areaH * 0.30...areaH * 0.30))
            newRotations[contact.id] = Double.random(in: -14...14)
        }
        withAnimation(.spring(response: 0.55, dampingFraction: 0.82)) {
            positions = newPositions
            rotations = newRotations
            spread = true
        }
    }

    private func drag(_ contact: DeckTestContact, areaW: CGFloat, areaH: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard spread else { return }
                dragOffsets[contact.id] = value.translation
            }
            .onEnded { value in
                guard spread else { return }
                let base = positions[contact.id] ?? .zero
                let x = min(max(base.width + value.translation.width, -areaW * 0.30), areaW * 0.30)
                let y = min(max(base.height + value.translation.height, -areaH * 0.34), areaH * 0.34)
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    positions[contact.id] = CGSize(width: x, height: y)
                    dragOffsets[contact.id] = .zero
                }
            }
    }

    private func offset(for contact: DeckTestContact, index: Int) -> CGSize {
        if spread {
            let base = positions[contact.id] ?? .zero
            let drag = dragOffsets[contact.id] ?? .zero
            return CGSize(width: base.width + drag.width, height: base.height + drag.height)
        }
        return CGSize(width: CGFloat(index - 2) * 4, height: CGFloat(index - 2) * 3)
    }

    private func rotation(for contact: DeckTestContact, index: Int) -> Double {
        spread ? (rotations[contact.id] ?? 0) : Double(index - 2) * 3.5
    }
}
struct DeckChatView: View {
    let contact: DeckTestContact
    var onClose: () -> Void = {}
    @State private var draft = ""
    @State private var messages: [String] = []
    private let ink = Color(red: 0.10, green: 0.09, blue: 0.13)
    private let lime = Color(red: 0.76, green: 0.99, blue: 0.16)
    private let paper = Color(red: 0.985, green: 0.98, blue: 0.995)
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(ink)
                        .frame(width: 44, height: 44)
                        .background(lime, in: Circle())
                }
                ZStack {
                    Circle().fill(contact.color)
                    Image(systemName: contact.symbol).foregroundStyle(.white)
                }
                .frame(width: 44, height: 44)
                Text(contact.name)
                    .font(.system(size: 20, weight: .black))
                    .fontWidth(.condensed)
                    .foregroundStyle(ink)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .trailing, spacing: 8) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                        Text(message)
                            .foregroundStyle(ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(lime.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(18)
            }
            HStack(spacing: 10) {
                TextField("Skriv ett meddelande", text: $draft)
                    .textFieldStyle(.roundedBorder)
                Button {
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    messages.append(text)
                    draft = ""
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(ink)
                        .frame(width: 42, height: 42)
                        .background(lime, in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 108)
        }
        .background(paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(.light)
    }
}
