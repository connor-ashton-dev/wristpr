import SwiftUI

/// A quiet dark palette in the spirit of Linear: near-black surfaces, hairline borders, one accent.
enum Theme {
    static let canvas = Color(hex: 0x0E0E10)
    static let sidebar = Color(hex: 0x0A0A0B)
    static let card = Color.white.opacity(0.025)
    static let border = Color.white.opacity(0.07)
    static let hover = Color.white.opacity(0.06)
    static let text = Color(hex: 0xEDEDEF)
    static let muted = Color(hex: 0x8A8F98)
    static let faint = Color(hex: 0x5C6068)
    static let accent = Color(hex: 0x5E6AD2)
    static let green = Color(hex: 0x4CB782)
    static let amber = Color(hex: 0xF2994A)
    static let red = Color(hex: 0xEB5757)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension Receiver.State {
    var title: String {
        switch self {
        case .starting: "Starting"
        case .problem: "Bluetooth problem"
        case .noMic: "No microphone"
        case .notPaired: "Not paired"
        case .pairing: "Pairing"
        case .waiting: "Ready"
        case .connecting: "Connecting"
        case .live: "Live"
        }
    }

    var color: Color {
        switch self {
        case .live: Theme.green
        case .waiting: Theme.accent
        case .connecting, .pairing: Theme.amber
        case .problem, .noMic, .notPaired: Theme.red
        case .starting: Theme.faint
        }
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
    }
}

struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(Theme.faint)
    }
}

struct PageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
            Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.muted)
        }
        .padding(.bottom, 8)
    }
}

/// A small status light; it breathes while live.
struct StatusDot: View {
    let color: Color
    var pulsing = false
    @State private var glow = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .shadow(color: color.opacity(pulsing ? (glow ? 0.9 : 0.2) : 0), radius: 5)
            .onAppear { glow = true }
            .animation(pulsing ? .easeInOut(duration: 1.2).repeatForever() : .default, value: glow)
            .accessibilityHidden(true)
    }
}

struct Pill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }
}

/// A label and value on one line, like a settings row.
struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).foregroundStyle(Theme.text).textSelection(.enabled)
        }
        .font(.system(size: 13))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(destructive ? Theme.red : Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.hover.opacity(configuration.isPressed ? 2 : 1), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border))
    }
}
