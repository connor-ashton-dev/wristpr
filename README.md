# Wrist Mic

Use your Apple Watch as a microphone for Mac Dictation.

The Watch records your voice, compresses it, and streams it to the Mac over Bluetooth LE. A menu bar app on the Mac plays it into [BlackHole](https://github.com/ExistentialAudio/BlackHole), a virtual audio device, so Dictation hears it as a microphone.

## Setup

1. On the Mac, install the tools and the virtual mic:
   ```bash
   brew install xcodegen blackhole-2ch
   ```
2. Generate the project and open it:
   ```bash
   xcodegen generate && open WristMic.xcodeproj
   ```
3. In each target's **Signing & Capabilities**, choose your team. If Xcode says a bundle ID is taken, change `dev.wristmic` in `project.yml` and generate again.
4. Run **WristMicMac** on the Mac. A mic icon appears in the menu bar. Allow Bluetooth when asked.
5. Run **WristMicWatch** on your Watch. Allow the microphone and Bluetooth when asked.
6. In **System Settings → Keyboard → Dictation**, set the microphone source to **BlackHole 2ch**.

## Use

Tap the mic on the Watch, start Dictation on the Mac, and talk. Tap stop when you're done; the Watch then turns off the mic and Bluetooth.

## Layout

- `Packages/WristMicCore`: the audio compression (IMA ADPCM) and framing the Watch and Mac share. Run `swift test` there.
- `Watch/`: the watch-only app.
- `Mac/`: the menu bar receiver.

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
