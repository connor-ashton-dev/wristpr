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

Early and untested on real hardware. Open questions:

- Whether watchOS keeps recording after you lower your wrist. If not, the fallback is to run the stream as a CallKit VoIP call.
- The Bluetooth channel is unencrypted, so anyone nearby with the right tools could listen in.

## License

MIT. BlackHole is a separate project under its own license and isn't included here.
