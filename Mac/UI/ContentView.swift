import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", watch = "Watch", microphone = "Microphone", general = "General"

    var id: Self { self }

    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .watch: "applewatch"
        case .microphone: "waveform"
        case .general: "gearshape"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var receiver: Receiver
    @State private var page = Page.overview

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.border).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch page {
                    case .overview: OverviewPage(page: $page)
                    case .watch: WatchPage()
                    case .microphone: MicrophonePage()
                    case .general: GeneralPage()
                    }
                }
                .padding(28)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.canvas)
        }
        .background(Theme.sidebar)
        .ignoresSafeArea()
        // A Watch asking to pair takes you to the page with the code.
        .onChange(of: receiver.pairingCode) { _, code in
            if code != nil { page = .watch }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 6))
                Text("Wrist Mic").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 16)

            ForEach(Page.allCases) { item in
                Button { page = item } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.system(size: 13))
                        .foregroundStyle(page == item ? Theme.text : Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(page == item ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            HStack(spacing: 8) {
                StatusDot(color: receiver.state.color, pulsing: receiver.state == .live)
                Text(receiver.state.title).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .padding(8)
        }
        .padding(.horizontal, 12)
        .padding(.top, 48)
        .padding(.bottom, 12)
        .frame(width: 200)
    }
}
