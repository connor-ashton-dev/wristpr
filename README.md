# Wrist Mic

Use your Apple Watch as a microphone for your Mac: for Dictation, or any dictation app.

The Watch records your voice, compresses it, and streams it to the Mac over Bluetooth LE. A menu bar app on the Mac plays it into [BlackHole](https://github.com/ExistentialAudio/BlackHole), a virtual audio device, so any app that can pick a microphone hears your Watch.

You need a paid Apple Developer account to install the Watch app on your own Watch.

## Setup

1. On the Mac, install the tools and the virtual mic:
   ```bash
   brew install xcodegen blackhole-2ch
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
4. Run **WristMicMac** on the Mac. A mic icon appears in the menu bar. Allow Bluetooth when asked.
5. Run **WristMicWatch** on your Watch. Allow the microphone and Bluetooth when asked.
6. In **System Settings → Keyboard → Dictation**, set the microphone source to **BlackHole 2ch**. For another dictation app, choose **BlackHole 2ch** as its microphone.

## Use

Tap the mic on the Watch, start Dictation on the Mac, and talk. Tap stop when you're done; the Watch then turns off the mic and Bluetooth.

## Layout

- `Packages/WristMicCore`: the audio compression (IMA ADPCM), framing and silence detection the Watch and Mac share. Run `swift test` there.
- `Watch/`: the watch-only app.
- `Mac/`: the menu bar receiver.

## Contributing

Issues and pull requests are welcome. CI runs the package tests and builds both apps unsigned. Please test changes on a real Watch, because the Simulator has no Bluetooth.

## Status

Works on an Apple Watch Series 10 (watchOS 26.6) with a Mac. It keeps recording with your wrist down and from the clock face. Any app that can use BlackHole as a mic works, not just Dictation.

Known issues:

- Untested past short sessions: watchOS may still stop a long background session, and battery drain isn't measured yet.
- If the Mac app says "No resources available for L2CAP", restart Bluetooth (`sudo pkill bluetoothd`) and reopen the app.
- The Bluetooth channel is unencrypted, so anyone nearby with the right tools could listen in.

## Troubleshooting setup

- **The Watch never shows up in Xcode, or Developer Mode is missing on the Watch:** office and public Wi‑Fi often stop devices from seeing each other. Put the Mac on your iPhone's Personal Hotspot, with the iPhone plugged in. Then open Xcode's Devices window (**Product → Destination → Manage Devices…**). Once the Watch appears, the Developer Mode switch shows up on the Watch.

## License

MIT. BlackHole is a separate project under its own license and isn't included here.
