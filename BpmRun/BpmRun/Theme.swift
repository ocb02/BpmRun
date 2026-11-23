import SwiftUI

/// 목업(https://claude.ai/artifact/CcDTAUkNg5inSvdXN6nWGx)의 색·글꼴. 어두운 배경 하나만 쓴다.
enum Theme {
    static let background = Color(hex: 0x0E0F12)
    static let card = Color(hex: 0x17191E)
    static let line = Color(hex: 0x2A2E36)
    static let text = Color(hex: 0xF2F3F5)
    static let secondary = Color(hex: 0x9BA1AC)
    static let tertiary = Color(hex: 0xC9CDD4)
    static let heart = Color(hex: 0xFF6B6B)
    static let music = Color(hex: 0x5AA9FF)
    static let ok = Color(hex: 0x35D0A0)
    static let warn = Color(hex: 0xFFB547)

    /// 심박수·BPM 같은 큰 숫자. 자릿수 폭을 고정해 숫자가 바뀌어도 흔들리지 않게.
    static func number(_ size: CGFloat) -> Font {
        .system(size: size, weight: .bold, design: .rounded).monospacedDigit()
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// 둥근 카드.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// 카드 위쪽의 아이콘 + 작은 제목.
struct CardLabel: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
    }
}

/// 상태 점 + 글자 (예: "Spotify 연결됨").
struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(text).font(.caption).foregroundStyle(Theme.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.card, in: Capsule())
    }
}

extension TimeInterval {
    /// 1450 → "24:10"
    var clockText: String {
        let total = Int(self)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
