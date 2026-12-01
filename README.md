# Wrist Mic

Use your Apple Watch as a microphone for your Mac: for Dictation, or any dictation app.

The Watch records your voice, compresses it, encrypts it, and streams it to the Mac over Bluetooth LE. An app on the Mac plays it into a virtual microphone called **Wristpr**, so any app that can pick a microphone hears your Watch.

You need a paid Apple Developer account to install the Watch app on your own Watch.

## Setup

1. On the Mac, get the BlackHole submodule and install XcodeGen:
   ```bash
   git submodule update --init
   brew install xcodegen
   ```
2. Set your signing team and a bundle ID prefix you own:
   ```bash
   cp Local.example.xcconfig Local.xcconfig
   ```
   Then edit `Local.xcconfig`. Your team ID is at [developer.apple.com/account](https://developer.apple.com/account) under Membership. Git ignores this file.
3. Generate the project and open it:
   ```bash
   xcodegen generate && open WristMic.xcodeproj
   ```
4. Run **WristMicMac** on the Mac and allow Bluetooth. On its **Microphone** page, click **Install** to add the Wristpr mic (asks for your password once). `./Driver/install.sh` does the same from the terminal.
5. Run **WristMicWatch** on your Watch. Allow the microphone and Bluetooth when asked.
6. Pair them once: click **Pair Watch** on the Mac app's **Watch** page, then tap the mic on the Watch. Both show a 6-digit code; pair only if they match.
7. In **System Settings → Keyboard → Dictation**, set the microphone source to **Wristpr**. For another dictation app, choose **Wristpr** as its microphone. If you already use BlackHole and skip the driver, the app plays into BlackHole 2ch instead. The app's Overview page always names the mic to pick.

## Use

Tap the mic on the Watch, start Dictation on the Mac, and talk. Tap stop when you're done; the Watch then turns off the mic and Bluetooth.

## Layout

- `Packages/WristMicCore`: the audio compression (IMA ADPCM), framing and silence detection the Watch and Mac share. Run `swift test` there.
- `Watch/`: the watch-only app.
- `Mac/`: the Mac app: Bluetooth receiver, virtual mic output, and the window (`Mac/UI`).
- `Driver/`: builds the Wristpr virtual mic from [BlackHole](https://github.com/ExistentialAudio/BlackHole), included as a git submodule.

## Contributing

Issues and pull requests are welcome. CI runs the package tests and builds both apps unsigned. Please test changes on a real Watch, because the Simulator has no Bluetooth.

## Status

Works on an Apple Watch Series 10 (watchOS 26.6) with a Mac. It keeps recording with your wrist down and from the clock face. Any app that lets you pick a microphone works, not just Dictation. On a 37-minute test with it Live, the Watch used about 6–7% battery an hour.

Known issues:

- Untested past about 40 minutes: watchOS may still stop a long background session.
- If the Mac app says "No resources available for L2CAP", restart Bluetooth (`sudo pkill bluetoothd`) and reopen the app.

## Security

Bluetooth pairing isn't available between a Watch app and a Mac, so Wrist Mic encrypts the audio itself with CryptoKit (`Packages/WristMicCore/Sources/WristMicCore/SecureChannel.swift`). Each connection runs a commit-then-reveal handshake mixing four X25519 key agreements, so sessions are forward secret and both sides prove their long-term keys. The first time, both screens show a 6-digit code; matching codes rule out anyone in the middle. Audio frames are sealed with ChaCha20-Poly1305 under a counter, so tampered, replayed or reordered frames are rejected. The Mac only accepts audio from the paired Watch. This design hasn't had an outside review.

## Troubleshooting setup

- **The Watch never shows up in Xcode, or Developer Mode is missing on the Watch:** office and public Wi‑Fi often stop devices from seeing each other. Put the Mac on your iPhone's Personal Hotspot, with the iPhone plugged in. Then open Xcode's Devices window (**Product → Destination → Manage Devices…**). Once the Watch appears, the Developer Mode switch shows up on the Watch.

## License

MIT, except the Wristpr virtual mic. It is built from BlackHole, which is GPL-3.0 and is pulled in as a git submodule, not copied into this repo. Copyright for BlackHole belongs to Existential Audio Inc.
