import SwiftUI

@main
struct WristMicMacApp: App {
    @StateObject private var receiver = Receiver()

    var body: some Scene {
        // A single window; closing it keeps the app running, so audio keeps flowing. The Dock icon reopens it.
        Window("Wrist Mic", id: "main") {
            ContentView()
                .environmentObject(receiver)
                .frame(width: 820, height: 560)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}
