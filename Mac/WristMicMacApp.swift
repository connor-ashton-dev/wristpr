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
            Button("Quit Wrist Mic") { NSApplication.shared.terminate(nil) }
        }
    }
}

/// Advertises itself over Bluetooth LE, accepts the Watch's L2CAP channel, and plays the
/// decoded audio into BlackHole, which then shows up as a microphone for Dictation.
final class Receiver: NSObject, ObservableObject, CBPeripheralManagerDelegate, StreamDelegate {
    @Published var status = "Starting…"
    @Published var isStreaming = false

    private var manager: CBPeripheralManager!
    private var channel: CBL2CAPChannel?
    private var reader = FrameReader()
    private let speaker = VirtualMicSpeaker()

    override init() {
        super.init()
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
        channel.inputStream.delegate = self
        channel.inputStream.schedule(in: .main, forMode: .default)
        channel.inputStream.open()
        isStreaming = true
        status = "Watch is talking"
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        guard let input = aStream as? InputStream, input === channel?.inputStream else { return }
        switch eventCode {
        case .hasBytesAvailable:
            var bytes = [UInt8](repeating: 0, count: 4096)
            while input.hasBytesAvailable {
                let count = input.read(&bytes, maxLength: bytes.count)
                guard count > 0 else { break }
                for block in reader.append(Array(bytes[..<count])) {
                    if let samples = IMAADPCM.decodeBlock(block) { speaker.play(samples) }
                }
            }
        case .endEncountered, .errorOccurred:
            closeChannel()
            updateIdleStatus()
        default:
            break
        }
    }

    private func closeChannel() {
        guard let input = channel?.inputStream else { return }
        input.delegate = nil
        input.close()
        input.remove(from: .main, forMode: .default)
        channel = nil
        isStreaming = false
    }

    private func updateIdleStatus() {
        status = speaker.deviceName.map { "Waiting for Watch → \($0)" }
            ?? "No virtual mic. Run Driver/install.sh"
    }
}

/// Plays audio into the BlackHole output, so it comes back out of BlackHole's input as a mic.
/// It never falls back to the speakers, which would echo your voice around the room.
final class VirtualMicSpeaker {
    let deviceName: String?
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: WristMicProtocol.sampleRate, channels: 1, interleaved: false)!

    init() {
        guard let (device, name) = Self.device(uid: "Wristpr_2_UID", name: "Wristpr") ?? Self.outputDevice(containing: "BlackHole"),
              let unit = engine.outputNode.audioUnit
        else {
            deviceName = nil
            return
        }
        var id = device
        let result = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        deviceName = result == noErr ? name : nil
        guard deviceName != nil else { return }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
            node.play()
        } catch {
            NSLog("Wrist Mic: audio engine failed to start: \(error)")
        }
    }

    /// Samples scheduled but not yet played. Only touched on the main thread.
    private var queuedSamples = 0
    /// Bumped on each reset, so callbacks for dropped buffers don't change the new count.
    private var generation = 0

    func play(_ samples: [Int16]) {
        guard engine.isRunning, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        // A backlog (from connecting, or a Bluetooth hiccup) would delay every later word, so drop it and jump to live.
        if queuedSamples > Int(WristMicProtocol.sampleRate * 0.3) {
            node.stop()
            node.play()
            queuedSamples = 0
            generation += 1
        }
        buffer.frameLength = buffer.frameCapacity
        let channel = buffer.floatChannelData![0]
        // The wrist mic sits far from your mouth, so boost it; tanh rounds off peaks instead of clipping.
        for (i, sample) in samples.enumerated() { channel[i] = tanh(4 * Float(sample) / 32768) }
        queuedSamples += samples.count
        let scheduledIn = generation
        node.scheduleBuffer(buffer) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == scheduledIn else { return }
                self.queuedSamples -= samples.count
            }
        }
    }

    /// Finds a device by UID. The Wristpr driver's output is hidden, so it isn't in the device list.
    private static func device(uid: String, name: String) -> (AudioDeviceID, String)? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? (device, name) : nil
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
