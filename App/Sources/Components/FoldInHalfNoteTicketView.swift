import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public struct NoteTicketMetadata: Equatable, Sendable {
    public let id: String
    public let title: String
    public let sentAtText: String
    public let validForText: String
    public let statusText: String
    public let isOwnOutgoing: Bool
    public let isBurned: Bool

    public init(id: String, title: String, sentAtText: String, validForText: String,
                statusText: String, isOwnOutgoing: Bool, isBurned: Bool) {
        self.id = id
        self.title = title
        self.sentAtText = sentAtText
        self.validForText = validForText
        self.statusText = statusText
        self.isOwnOutgoing = isOwnOutgoing
        self.isBurned = isBurned
    }
}

public struct FoldInHalfNoteTicketView: View {
    public let metadata: NoteTicketMetadata
    public let devUnlockEnabled: Bool
    public let onDecryptAndOpen: () async -> String?

    @State private var topFoldAngle: Double = 0
    @State private var bottomFoldAngle: Double = 0
    @State private var cardSquash: CGFloat = 1
    @State private var isOpened = false
    @State private var isAnimating = false
    @State private var decryptedBody: String?

    private let cardWidth: CGFloat = 236
    private let cardHeight: CGFloat = 216
    private let cornerRadius: CGFloat = 24

    public init(metadata: NoteTicketMetadata, devUnlockEnabled: Bool,
                onDecryptAndOpen: @escaping () async -> String?) {
        self.metadata = metadata
        self.devUnlockEnabled = devUnlockEnabled
        self.onDecryptAndOpen = onDecryptAndOpen
    }

    public var canOpenTicket: Bool {
        if metadata.isBurned && !isOpened { return false }
        if metadata.isOwnOutgoing { return devUnlockEnabled }
        return true
    }

    public var body: some View {
        ZStack {
            if isOpened {
                backPaperFace
                    .rotation3DEffect(.degrees(bottomFoldAngle), axis: (x: 1, y: 0, z: 0),
                                      anchor: .center, perspective: 0.45)
            } else {
                ZStack {
                    frontHalf(isTop: false)
                        .overlay(Color.black.opacity(min(0.45, max(0, topFoldAngle / 180) * 0.55)).allowsHitTesting(false))
                    frontHalf(isTop: true)
                        .overlay(Color.black.opacity(topFoldAngle <= 90 ? (topFoldAngle / 90) * 0.70 : 0.70).allowsHitTesting(false))
                        .overlay { if topFoldAngle > 90 { paperCreaseOverlay } }
                        .rotation3DEffect(.degrees(-topFoldAngle), axis: (x: 1, y: 0, z: 0),
                                          anchor: .center, perspective: 0.45)
                }
            }
        }
        .frame(width: cardWidth, height: cardHeight)
        .scaleEffect(x: 1, y: cardSquash, anchor: .center)
        .shadow(color: .black.opacity(0.22), radius: 12, x: 0, y: 6)
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onTapGesture { triggerFoldOpen() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isOpened ? "Öppnad krypterad anteckning" : "Krypterad engångsanteckning")
    }

    private func triggerFoldOpen() {
        guard !isOpened, !isAnimating, canOpenTicket else { return }
        isAnimating = true
        Task {
            let text = await onDecryptAndOpen()
            await MainActor.run {
                guard let text else {
                    isAnimating = false
                    return
                }
                decryptedBody = text
                withAnimation(.easeIn(duration: 0.42)) { topFoldAngle = 180 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                    #if canImport(UIKit)
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    #endif
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.55)) { cardSquash = 0.96 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.70)) { cardSquash = 1 }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
                        bottomFoldAngle = -145
                        isOpened = true
                        withAnimation(.spring(response: 0.50, dampingFraction: 0.75)) { bottomFoldAngle = 0 }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.52) { isAnimating = false }
                    }
                }
            }
        }
    }

    private func frontHalf(isTop: Bool) -> some View {
        frontTicketFull.mask(
            VStack(spacing: 0) {
                if isTop {
                    Rectangle().frame(height: cardHeight / 2)
                    Color.clear.frame(height: cardHeight / 2)
                } else {
                    Color.clear.frame(height: cardHeight / 2)
                    Rectangle().frame(height: cardHeight / 2)
                }
            }
        )
    }

    private var frontTicketFull: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.94, green: 0.44, blue: 0.46),
                                              Color(red: 0.67, green: 0.34, blue: 0.68)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(Color.white.opacity(0.08)).frame(width: 240, height: 240).offset(x: 75, y: 55)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: metadata.isOwnOutgoing && devUnlockEnabled ? "wrench.and.screwdriver.fill" : "lock.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(metadata.isOwnOutgoing && devUnlockEnabled ? "DEV · EGEN ANTECKNING" : "KRYPTERAD · ENGÅNGS")
                        .font(.system(size: 10, weight: .bold, design: .rounded)).tracking(0.8)
                    Spacer()
                }
                .foregroundColor(.white.opacity(0.88)).padding(.top, 16).padding(.horizontal, 18)
                Spacer(minLength: 6)
                Text(metadata.title.isEmpty ? "Hemlig anteckning" : metadata.title)
                    .font(.system(size: 21, weight: .bold, design: .rounded)).foregroundColor(.white)
                    .lineLimit(2).padding(.horizontal, 18).padding(.bottom, 12)
                Rectangle().fill(Color.black.opacity(0.22)).frame(height: 1)
                    .overlay(Rectangle().fill(Color.white.opacity(0.28)).frame(height: 1).offset(y: 1))
                Text(canOpenTicket ? "Tryck för att vika upp och läsa en gång" : "Skickad · Kan ej öppnas av avsändare")
                    .font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.85))
                    .padding(.top, 10).padding(.horizontal, 18)
                Spacer(minLength: 8)
                HStack(spacing: 12) {
                    ticketMetaCol(label: "SKICKAD", value: metadata.sentAtText)
                    ticketMetaCol(label: "GILTIG", value: metadata.validForText)
                    ticketMetaCol(label: "STATUS", value: metadata.statusText)
                }
                .padding(.horizontal, 18).padding(.bottom, 16)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var backPaperFace: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(red: 0.96, green: 0.94, blue: 0.90))
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.open.fill")
                    Text("ÖPPNAD · EN GÅNG")
                    Spacer()
                }
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(Color(red: 0.35, green: 0.31, blue: 0.27))
                Text(decryptedBody ?? "")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundColor(Color(red: 0.18, green: 0.16, blue: 0.14))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .textSelection(.disabled)
                HStack {
                    Text(metadata.statusText)
                    Spacer()
                    Image(systemName: "flame.fill")
                }
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(Color(red: 0.45, green: 0.39, blue: 0.33))
            }
            .padding(16)
            paperCreaseOverlay
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var paperCreaseOverlay: some View {
        VStack(spacing: 0) {
            Spacer()
            Rectangle().fill(Color.black.opacity(0.18)).frame(height: 1)
                .overlay(Rectangle().fill(Color.white.opacity(0.42)).frame(height: 1).offset(y: 1))
            Spacer()
        }
        .allowsHitTesting(false)
    }

    private func ticketMetaCol(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 8.5, weight: .bold)).tracking(0.7).foregroundColor(.white.opacity(0.72))
            Text(value).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(.white)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
