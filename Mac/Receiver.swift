import CoreBluetooth
import CryptoKit
import Foundation
import WristMicCore

/// Advertises itself over Bluetooth LE, accepts the Watch's L2CAP channel, runs the encrypted handshake,
/// and plays the decoded audio into the virtual mic, which dictation apps then hear as a microphone.
final class Receiver: NSObject, ObservableObject, CBPeripheralManagerDelegate, StreamDelegate {
    enum State {
        case starting, problem, noMic, notPaired, pairing, waiting, connecting, live
    }

    @Published private(set) var state = State.starting
    /// One line explaining `state`.
    @Published private(set) var detail = "Starting…"
    @Published private(set) var isPaired = KeyStore.pairedKey != nil
    /// Set while the user compares codes with a new Watch.
    @Published private(set) var pairingCode: String?
    /// Recent input levels from 0 to 1, oldest first, for the meter.
    @Published private(set) var levels = [Float](repeating: 0, count: 48)
    @Published private(set) var liveSince: Date?
    @Published private(set) var bytesReceived = 0
    @Published private(set) var micName: String?
    @Published var boost: Double = UserDefaults.standard.object(forKey: "boost") as? Double ?? 4 {
        didSet {
            UserDefaults.standard.set(boost, forKey: "boost")
            speaker.gain = Float(boost)
        }
    }

    /// The paired Watch's key, shortened for people to compare.
    var pairedFingerprint: String? {
        KeyStore.pairedKey.map { SHA256.hash(data: $0).prefix(6).map { String(format: "%02X", $0) }.joined(separator: " ") }
    }

    private let identity = KeyStore.identity()
    private var handshake: MacHandshake?
    private var session: SecureSession?
    /// The new Watch's key while its code is on screen.
    private var pendingWatchKey: Data?
    /// Bytes waiting for the channel; only ever the handshake's keys message.
    private var outgoing: [UInt8] = []
    /// Set by Pair Watch: the next unknown Watch may pair, after the user compares codes.
    private var isPairing = false
    private var framesSinceLevel = 0
    /// False until advertising starts; until then `state` shows Bluetooth's status.
    private var bluetoothReady = false

    private var manager: CBPeripheralManager!
    private var channel: CBL2CAPChannel?
    private var reader = FrameReader()
    private let speaker = VirtualMicSpeaker()

    override init() {
        super.init()
        speaker.gain = Float(boost)
        speaker.onMicChange = { [weak self] in
            guard let self else { return }
            self.micName = self.speaker.micName
            if self.state != .live { self.updateIdleState() }
        }
        micName = speaker.micName
        manager = CBPeripheralManager(delegate: self, queue: nil)
    }

    // MARK: Actions

    func startPairing() {
        isPairing = true
        updateIdleState()
    }

    func cancelPairing() {
        isPairing = false
        if pairingCode != nil {
            pairingCode = nil
            reject("Pairing cancelled.")
        } else {
            updateIdleState()
        }
    }

    /// The user confirmed the Watch shows `code`. Checking the code they saw, not whatever is pending now,
    /// stops another Watch from swapping in a different key just before the click.
    func confirmPairing(code: String) {
        guard let pendingWatchKey, code == pairingCode else { return }
        KeyStore.pairedKey = pendingWatchKey
        self.pendingWatchKey = nil
        pairingCode = nil
        isPaired = true
        isPairing = false
        goLive()
    }

    func forgetWatch() {
        KeyStore.pairedKey = nil
        isPaired = false
        closeChannel()
        updateIdleState()
    }

    // MARK: Bluetooth

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else {
            bluetoothReady = false
            set(.problem, "Bluetooth is off, or Wrist Mic isn't allowed to use it.")
            return
        }
        peripheral.publishL2CAPChannel(withEncryption: false)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didPublishL2CAPChannel PSM: CBL2CAPPSM, error: Error?) {
        if let error {
            set(.problem, "Couldn't open a Bluetooth channel: \(error.localizedDescription)")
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
            set(.problem, "Couldn't start Bluetooth: \(error.localizedDescription)")
            return
        }
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [service.uuid],
            CBAdvertisementDataLocalNameKey: "Wrist Mic",
        ])
        bluetoothReady = true
        updateIdleState()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let channel else { return }
        // Don't let a newcomer knock out a pairing whose code is on screen.
        guard pairingCode == nil else {
            channel.inputStream.close()
            channel.outputStream.close()
            return
        }
        // Low latency (the usual default) wakes the Watch's radio more often than an 8 KB/s stream needs.
        if let central = channel.peer as? CBCentral {
            peripheral.setDesiredConnectionLatency(.medium, for: central)
        }
        closeChannel()
        self.channel = channel
        reader = FrameReader()
        handshake = MacHandshake(identity: identity)
        outgoing = []
        for stream in [channel.inputStream, channel.outputStream] as [Stream] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .default)
            stream.open()
        }
        set(.connecting, "Securing the connection…")
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        guard let channel, aStream === channel.inputStream || aStream === channel.outputStream else { return }
        switch eventCode {
        case .hasBytesAvailable:
            var bytes = [UInt8](repeating: 0, count: 4096)
            while channel.inputStream.hasBytesAvailable, self.channel === channel {
                let count = channel.inputStream.read(&bytes, maxLength: bytes.count)
                guard count > 0 else { break }
                bytesReceived += count
                for message in reader.append(Array(bytes[..<count])) where self.channel === channel {
                    handle(message)
                }
            }
        case .hasSpaceAvailable:
            writeOutgoing()
        case .endEncountered, .errorOccurred:
            closeChannel()
            updateIdleState()
        default:
            break
        }
    }

    // MARK: Encryption

    private func handle(_ message: [UInt8]) {
        if session != nil {
            // A frame that fails to open was tampered with, replayed or reordered: drop the Watch.
            guard let block = session?.open(message) else { return reject("Dropped the Watch after a bad audio frame.") }
            if state == .live, let samples = IMAADPCM.decodeBlock(block) { play(samples) }
        } else if let keys = handshake?.keysMessage(answering: message) {
            outgoing = Frame.wrap(keys)
            writeOutgoing()
        } else if let result = handshake?.finish(revealMessage: message) {
            session = result.session
            if result.peerKey == KeyStore.pairedKey {
                goLive()
            } else if isPairing {
                // One attempt per Pair Watch: any other Watch is rejected while this code is on screen.
                isPairing = false
                pendingWatchKey = result.peerKey
                pairingCode = result.code
                set(.pairing, "Check that your Watch shows the same code.")
            } else {
                reject("An unpaired Watch tried to connect.")
            }
        } else {
            reject("The Watch's handshake failed.")
        }
    }

    private func goLive() {
        speaker.streamDidStart()
        liveSince = Date()
        bytesReceived = 0
        set(.live, "Receiving audio from your Watch.")
    }

    private func play(_ samples: [Int16]) {
        speaker.play(samples)
        // Every third 20 ms frame is plenty for the meter.
        framesSinceLevel += 1
        guard framesSinceLevel >= 3 else { return }
        framesSinceLevel = 0
        let meanSquare = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(samples.count, 1))
        let decibels = 10 * log10(max(meanSquare, 1) / (32768 * 32768)) + 20 * log10(boost)
        levels.removeFirst()
        levels.append(Float(min(max((decibels + 60) / 60, 0), 1)))
    }

    private func reject(_ reason: String) {
        closeChannel()
        updateIdleState()
        detail = reason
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
        pendingWatchKey = nil
        pairingCode = nil
        liveSince = nil
        levels = [Float](repeating: 0, count: levels.count)
    }

    private func updateIdleState() {
        if !bluetoothReady {
            return
        } else if micName == nil {
            set(.noMic, "Install the Wristpr mic on the Microphone page.")
        } else if isPairing {
            set(.pairing, "Tap the mic on your Watch to pair it.")
        } else if !isPaired {
            set(.notPaired, "Pair your Watch to start.")
        } else {
            set(.waiting, "Tap the mic on your Watch to start talking.")
        }
    }

    private func set(_ state: State, _ detail: String) {
        self.state = state
        self.detail = detail
    }
}
