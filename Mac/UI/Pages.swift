import ServiceManagement
import SwiftUI

// MARK: Overview

struct OverviewPage: View {
    @EnvironmentObject private var receiver: Receiver
    @Binding var page: Page

    var body: some View {
        PageHeader(title: "Overview", subtitle: "Your Apple Watch, as a microphone for this Mac.")

        Card {
            HStack(spacing: 8) {
                StatusDot(color: receiver.state.color, pulsing: receiver.state == .live)
                Text(receiver.state.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            }
            Text(receiver.detail).font(.system(size: 13)).foregroundStyle(Theme.muted)
            LevelMeter(levels: receiver.levels, active: receiver.state == .live)
                .frame(height: 56)
                .padding(.top, 4)
        }

        HStack(spacing: 12) {
            StatCard(label: "Session") {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(receiver.liveSince.map { elapsed(from: $0, to: context.date) } ?? "—")
                }
            }
            StatCard(label: "Received") {
                Text(receiver.liveSince == nil ? "—" : ByteCountFormatter.string(fromByteCount: Int64(receiver.bytesReceived), countStyle: .file))
            }
            StatCard(label: "Input device") {
                Text(receiver.micName ?? "—")
            }
        }

        if receiver.state != .live {
            Card {
                SectionLabel(text: "Getting started")
                Step(done: receiver.micName != nil, title: "Install the Wristpr mic") { page = .microphone }
                Step(done: receiver.isPaired, title: "Pair your Watch") { page = .watch }
                Step(done: false, title: "Pick “\(receiver.micName ?? "Wristpr")” as the mic in Dictation, Hex or any app", action: nil)
            }
        }
    }

    private func elapsed(from start: Date, to now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(start))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Bars for recent input levels, newest on the right.
struct LevelMeter: View {
    let levels: [Float]
    let active: Bool

    var body: some View {
        GeometryReader { geometry in
            HStack(alignment: .center, spacing: 3) {
                ForEach(levels.indices, id: \.self) { index in
                    let level = Double(levels[index])
                    Capsule()
                        .fill(active ? Theme.accent.opacity(0.35 + 0.65 * level) : Theme.border)
                        .frame(height: max(3, geometry.size.height * level))
                }
            }
            .frame(maxHeight: .infinity)
            .animation(.easeOut(duration: 0.12), value: levels)
        }
        .accessibilityLabel("Input level")
    }
}

struct StatCard<Value: View>: View {
    let label: String
    @ViewBuilder var value: Value

    var body: some View {
        Card {
            SectionLabel(text: label)
            value
                .font(.system(size: 17, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.text)
                .lineLimit(1)
        }
    }
}

struct Step: View {
    let done: Bool
    let title: String
    let action: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? Theme.green : Theme.faint)
            Text(title).foregroundStyle(done ? Theme.muted : Theme.text)
            Spacer()
            if let action, !done {
                Button("Open", action: action).buttonStyle(SecondaryButtonStyle())
            }
        }
        .font(.system(size: 13))
    }
}

// MARK: Watch

struct WatchPage: View {
    @EnvironmentObject private var receiver: Receiver

    var body: some View {
        PageHeader(title: "Watch", subtitle: "Pair once. After that your Watch connects on its own, encrypted end to end.")

        if let code = receiver.pairingCode {
            Card {
                SectionLabel(text: "Pairing code")
                Text(code)
                    .font(.system(size: 40, weight: .medium, design: .monospaced))
                    .tracking(8)
                    .foregroundStyle(Theme.text)
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                Text("Does your Watch show the same code? Pair only if it does. A different code means someone may be in the middle.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                HStack {
                    Button("Codes match") { receiver.confirmPairing(code: code) }.buttonStyle(PrimaryButtonStyle())
                    Button("Cancel", action: receiver.cancelPairing).buttonStyle(SecondaryButtonStyle())
                }
            }
        } else if receiver.state == .pairing {
            Card {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your Watch").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                }
                Text("Open Wrist Mic on your Watch and tap the mic. Both screens will show a 6-digit code.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                Button("Cancel", action: receiver.cancelPairing).buttonStyle(SecondaryButtonStyle())
            }
        } else if receiver.isPaired {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: "applewatch")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.text)
                        .frame(width: 36, height: 36)
                        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Apple Watch").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                        Text("Key \(receiver.pairedFingerprint ?? "")")
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.muted)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Pill(text: receiver.state == .live ? "Connected" : "Paired", color: receiver.state == .live ? Theme.green : Theme.muted)
                }
                Rectangle().fill(Theme.border).frame(height: 1)
                HStack {
                    Text("Forget this Watch to pair a different one.").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Forget Watch", action: receiver.forgetWatch).buttonStyle(SecondaryButtonStyle(destructive: true))
                }
            }
        } else {
            Card {
                Image(systemName: "applewatch.radiowaves.left.and.right")
                    .font(.system(size: 28)).foregroundStyle(Theme.muted)
                Text("No Watch paired").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                Text("Pairing swaps keys between your Watch and this Mac, so only your Watch can send audio here.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                Button("Pair Watch", action: receiver.startPairing).buttonStyle(PrimaryButtonStyle())
            }
        }

        Card {
            SectionLabel(text: "Security")
            InfoRow(label: "Encryption", value: "ChaCha20-Poly1305, end to end")
            InfoRow(label: "Key exchange", value: "X25519, new keys every session")
            InfoRow(label: "Who can connect", value: "Only your paired Watch")
        }
    }
}

// MARK: Microphone

struct MicrophonePage: View {
    @EnvironmentObject private var receiver: Receiver
    @State private var installed = VirtualMicInstaller.isInstalled
    @State private var installing = false
    @State private var installError: String?

    var body: some View {
        PageHeader(title: "Microphone", subtitle: "Your Watch shows up on this Mac as a microphone called Wristpr.")

        Card {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Wristpr virtual mic").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                    Text(installed
                         ? "Pick “Wristpr” as the microphone in Dictation, Hex, Zoom or any other app."
                         : "Installing asks for your password once, then restarts macOS audio for a moment.")
                        .font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Pill(text: installed ? "Installed" : "Not installed", color: installed ? Theme.green : Theme.amber)
            }
            if !installed, receiver.micName != nil {
                Text("Until then, audio goes to \(receiver.micName!).").font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            HStack {
                Button(installed ? "Reinstall" : "Install") { install() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(installing)
                if installing { ProgressView().controlSize(.small) }
            }
            if let installError {
                Text(installError).font(.system(size: 12)).foregroundStyle(Theme.red)
            }
        }

        Card {
            HStack {
                SectionLabel(text: "Boost")
                Spacer()
                Text(String(format: "%.1f×", receiver.boost))
                    .font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.text)
            }
            Slider(value: $receiver.boost, in: 1...8, step: 0.5)
                .tint(Theme.accent)
                .accessibilityLabel("Boost")
            Text("Your wrist is farther from your mouth than a headset. Raise this if dictation misses quiet words; lower it if loud speech sounds harsh.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
        }
    }

    private func install() {
        installing = true
        installError = nil
        // The password prompt blocks, so run it off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            let error = VirtualMicInstaller.install()
            DispatchQueue.main.async {
                installing = false
                installError = error
                installed = VirtualMicInstaller.isInstalled
            }
        }
    }
}

// MARK: General

struct GeneralPage: View {
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        PageHeader(title: "General", subtitle: "How Wrist Mic runs on this Mac.")

        Card {
            Toggle(isOn: $openAtLogin) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open at login").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                    Text("Keep Wrist Mic ready so your Watch connects as soon as you tap.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            .toggleStyle(.switch)
            .tint(Theme.accent)
            .onChange(of: openAtLogin) { _, enabled in setOpenAtLogin(enabled) }
            if let loginError {
                Text(loginError).font(.system(size: 12)).foregroundStyle(Theme.red)
            }
        }

        Card {
            SectionLabel(text: "About")
            InfoRow(label: "Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")
            InfoRow(label: "Audio", value: "16 kHz mono, IMA ADPCM")
            InfoRow(label: "Transport", value: "Bluetooth LE, L2CAP")
            HStack {
                Text("Source").foregroundStyle(Theme.muted)
                Spacer()
                Link("github.com/connor-ashton-dev/wristpr", destination: URL(string: "https://github.com/connor-ashton-dev/wristpr")!)
                    .foregroundStyle(Theme.accent)
            }
            .font(.system(size: 13))
        }
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            try enabled ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
