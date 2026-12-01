import AVFoundation
import CoreAudio
import CoreBluetooth
import SwiftUI
import WristMicCore

@main
struct WristMicMacApp: App {
    @StateObject private var receiver = Receiver()

    var body: some Scene {
        MenuBarExtra("Wrist Mic", systemImage: receiver.isStreaming ? "mic.fill" : "mic") {
            Text(receiver.status)
            Divider()
            if receiver.isPaired {
                Button("Forget Watch", action: receiver.forgetWatch)
            } else {
                Button("Pair Watch…", action: receiver.startPairing)
            }
            Divider()
            Button("Quit Wrist Mic") { NSApplication.shared.terminate(nil) }
        }
    }
}

/// Advertises itself over Bluetooth LE, accepts the Watch's L2CAP channel, and plays the
/// decoded audio into the virtual mic, which dictation apps then hear as a microphone.
final class Receiver: NSObject, ObservableObject, CBPeripheralManagerDelegate, StreamDelegate {
    @Published var status = "Starting…"
    @Published var isStreaming = false
    @Published var isPaired = KeyStore.pairedKey != nil

    private let identity = KeyStore.identity()
    private var handshake: MacHandshake?
    private var session: SecureSession?
    /// Bytes waiting for the channel; only ever the handshake's keys message.
    private var outgoing: [UInt8] = []
    /// Set by "Pair Watch…": the next unknown Watch may pair, after the user compares codes.
    private var isPairing = false

    private var manager: CBPeripheralManager!
    private var channel: CBL2CAPChannel?
    private var reader = FrameReader()
    private let speaker = VirtualMicSpeaker()

    override init() {
        super.init()
        speaker.onMicChange = { [weak self] in
            guard let self, !self.isStreaming else { return }
            self.updateIdleStatus()
        }
        manager = CBPeripheralManager(delegate: self, queue: nil)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else {
            status = "Bluetooth is off or not allowed"
            return
        }
        peripheral.publishL2CAPChannel(withEncryption: false)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didPublishL2CAPChannel PSM: CBL2CAPPSM, error: Error?) {
        if let error {
            status = "Couldn't open channel: \(error.localizedDescription)"
            return
        }
        let characteristic = CBMutableCharacteristic(
            type: CBUUID(string: WristMicProtocol.psmCharacteristicUUID),
            properties: .read,
            value: Data([UInt8(PSM & 0xFF), UInt8(PSM >> 8)]),
            permissions: .readable
        )
        let service = CBMutableService(type: CBUUID(string: WristMicProtocol.serviceUUID), primary: true)
        service.characteristics = [characteristic]
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            status = "Couldn't add service: \(error.localizedDescription)"
            return
        }
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [service.uuid],
            CBAdvertisementDataLocalNameKey: "Wrist Mic",
        ])
        updateIdleStatus()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let channel else { return }
        // Low latency (the usual default) wakes the Watch's radio more often than an 8 KB/s stream needs.
        if let central = channel.peer as? CBCentral {
            peripheral.setDesiredConnectionLatency(.medium, for: central)
        }
        closeChannel()
        self.channel = channel
        reader = FrameReader()
        handshake = MacHandshake(identity: identity)
        session = nil
        outgoing = []
        for stream in [channel.inputStream, channel.outputStream] as [Stream] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .default)
            stream.open()
        }
        status = "Watch connecting…"
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        guard let channel, aStream === channel.inputStream || aStream === channel.outputStream else { return }
        switch eventCode {
        case .hasBytesAvailable:
            var bytes = [UInt8](repeating: 0, count: 4096)
            while channel.inputStream.hasBytesAvailable, self.channel === channel {
                let count = channel.inputStream.read(&bytes, maxLength: bytes.count)
                guard count > 0 else { break }
                for message in reader.append(Array(bytes[..<count])) where self.channel === channel {
                    handle(message)
                }
            }
        case .hasSpaceAvailable:
            writeOutgoing()
        case .endEncountered, .errorOccurred:
            closeChannel()
            updateIdleStatus()
        default:
            break
        }
    }

    // MARK: Encryption

    private func handle(_ message: [UInt8]) {
        if session != nil {
            // A frame that fails to open was tampered with, replayed or reordered: drop the Watch.
            guard let block = session?.open(message) else { return reject("Rejected a bad audio frame.") }
            if isStreaming, let samples = IMAADPCM.decodeBlock(block) { speaker.play(samples) }
        } else if let keys = handshake?.keysMessage(answering: message) {
            outgoing = Frame.wrap(keys)
            writeOutgoing()
        } else if let result = handshake?.finish(revealMessage: message) {
            session = result.session
            if result.peerKey == KeyStore.pairedKey || (isPairing && confirmPairing(code: result.code)) {
                KeyStore.pairedKey = result.peerKey
                isPaired = true
                isPairing = false
                isStreaming = true
                speaker.streamDidStart()
                status = "Watch is talking"
            } else {
                reject(isPairing ? "Pairing cancelled." : "An unpaired Watch tried to connect. Choose Pair Watch… to pair it.")
                isPairing = false
            }
        } else {
            reject("The Watch's handshake failed.")
        }
    }

    /// Asks the user to compare codes. Blocks the menu bar app while it waits, which is fine during pairing.
    private func confirmPairing(code: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Pair this Watch?"
        alert.informativeText = "Pair only if your Watch shows \(code)."
        alert.addButton(withTitle: "Pair")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    func startPairing() {
        isPairing = true
        status = "Pairing: tap the mic on your Watch."
    }

    func forgetWatch() {
        KeyStore.pairedKey = nil
        isPaired = false
        closeChannel()
        updateIdleStatus()
    }

    private func reject(_ reason: String) {
        closeChannel()
        status = reason
    }

    private func writeOutgoing() {
        guard let output = channel?.outputStream, output.hasSpaceAvailable, !outgoing.isEmpty else { return }
        let written = outgoing.withUnsafeBufferPointer { output.write($0.baseAddress!, maxLength: $0.count) }
        if written > 0 { outgoing.removeFirst(written) }
    }

    private func closeChannel() {
        guard let channel else { return }
        for stream in [channel.inputStream, channel.outputStream] as [Stream] {
            stream.delegate = nil
            stream.close()
            stream.remove(from: .main, forMode: .default)
        }
        self.channel = nil
        handshake = nil
        session = nil
        isStreaming = false
    }

    private func updateIdleStatus() {
        guard let micName = speaker.micName else {
            status = "No virtual mic. Run Driver/install.sh"
            return
        }
        status = isPaired ? "Waiting for Watch. Pick “\(micName)” as your mic." : "No Watch paired. Choose Pair Watch…"
    }
}

/// Plays audio into the virtual mic's output, so it comes back out of the mic's input.
/// It never falls back to the speakers, which would echo your voice around the room.
final class VirtualMicSpeaker {
    /// The mic to pick in a dictation app, or nil when no virtual mic is installed.
    private(set) var micName: String?
    /// Called on the main thread when the mic appears, disappears or changes.
    var onMicChange: (() -> Void)?

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: WristMicProtocol.sampleRate, channels: 1, interleaved: false)!
    /// More queued audio than this is lag, not speech worth keeping.
    private let maxBacklogSamples = Int(WristMicProtocol.sampleRate * 0.3)
    /// Hard cap even while catching up. The Watch saves about 3 s at most, so only a misbehaving sender reaches this.
    private let maxCatchUpSamples = Int(WristMicProtocol.sampleRate * 4)
    /// Samples scheduled but not yet played. Only touched on the main thread.
    private var queuedSamples = 0
    /// Bumped on each reset, so callbacks for dropped buffers don't change the new count.
    private var generation = 0
    /// True from connecting until the queue first empties: the backlog until then is speech the Watch
    /// saved while connecting, so it plays instead of being dropped as lag.
    private var catchingUp = false

    init() {
        engine.attach(node)
        // Core Audio restarting (for example when the driver is reinstalled) stops the engine.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, !self.engine.isRunning else { return }
            self.start()
        }
        start()
    }

    /// Call when the Watch connects.
    func streamDidStart() {
        catchingUp = true
    }

    func play(_ samples: [Int16]) {
        guard engine.isRunning, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        // A backlog from a Bluetooth hiccup would delay every later word, so drop it and jump to live.
        if queuedSamples > (catchingUp ? maxCatchUpSamples : maxBacklogSamples) {
            catchingUp = false
            resetQueue()
        }
        buffer.frameLength = buffer.frameCapacity
        let channel = buffer.floatChannelData![0]
        for (i, sample) in samples.enumerated() { channel[i] = boostedSample(sample) }
        queuedSamples += samples.count
        let scheduledIn = generation
        node.scheduleBuffer(buffer) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == scheduledIn else { return }
                self.queuedSamples -= samples.count
                if self.queuedSamples == 0 { self.catchingUp = false }
            }
        }
    }

    /// Points the engine at the virtual mic and starts it. Safe to call again.
    private func start() {
        engine.stop()
        resetQueue()
        micName = nil
        defer { onMicChange?() }
        // shortcut: the BlackHole fallback keeps pre-driver setups working; drop it once everyone uses Driver/install.sh.
        guard let (device, name) = Self.device(uid: Self.wristprOutputUID).map({ ($0, "Wristpr") }) ?? Self.outputDevice(containing: "BlackHole"),
              let unit = engine.outputNode.audioUnit
        else { return }
        var id = device
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else { return }
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
            node.play()
            micName = name
        } catch {
            NSLog("Wrist Mic: audio engine failed to start: \(error)")
        }
    }

    private func resetQueue() {
        node.stop()
        if engine.isRunning { node.play() }
        queuedSamples = 0
        generation += 1
    }

    /// The hidden "Wristpr Mirror" output that Driver/install.sh creates; whatever plays into it comes out of the "Wristpr" mic.
    private static let wristprOutputUID = "Wristpr_2_UID"

    /// Finds a device by UID. The Wristpr output is hidden, so it isn't in the device list.
    private static func device(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func outputDevice(containing fragment: String) -> (AudioDeviceID, String)? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return nil }

        for device in devices {
            var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &nameSize, &name) == noErr,
                  let value = name?.takeRetainedValue() as String?
            else { continue }
            if value.contains(fragment) { return (device, value) }
        }
        return nil
    }
}
