import AVFoundation
import CoreBluetooth
import SwiftUI
import WristMicCore

@main
struct WristMicWatchApp: App {
    @StateObject private var mic = WatchMic()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 8) {
                Button(action: mic.toggle) {
                    Image(systemName: mic.isOn ? "stop.fill" : "mic.fill")
                        .font(.system(size: 40))
                        .frame(maxWidth: .infinity, minHeight: 90)
                }
                .tint(mic.isOn ? .red : .blue)
                Text(mic.status)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                if let code = mic.pairingCode {
                    Text(code).font(.title3.monospacedDigit())
                    Button("Matches Mac", action: mic.confirmPairing)
                }
            }
        }
    }
}

/// Records the mic, compresses it, and streams it to the Mac over a Bluetooth LE L2CAP channel.
///
/// Recording starts the moment you tap, before the Mac is found, so the first words aren't lost:
/// audio waits in `waiting` until a trusted, encrypted session is up (see `SecureChannel`).
/// Everything shuts off when you tap stop.
final class WatchMic: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate, StreamDelegate {
    @Published var isOn = false
    @Published var status = "Tap to talk"
    /// Shown while pairing with a new Mac, to compare with the code on the Mac.
    @Published var pairingCode: String?

    private let serviceUUID = CBUUID(string: WristMicProtocol.serviceUUID)
    private let psmUUID = CBUUID(string: WristMicProtocol.psmCharacteristicUUID)
    /// 20 ms of audio per frame: small enough to add little delay, big enough to keep the radio idle between sends.
    private let blockSamples = 320
    /// About 3 seconds of audio. Past that, new blocks are dropped until the Mac catches up.
    private let maxWaitingBlocks = 150
    /// Sealed audio is only queued for the channel up to this many bytes; the rest waits unsealed.
    private let maxPendingBytes = 4_000

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var channel: CBL2CAPChannel?
    /// Restarts a connect that hangs; CoreBluetooth never times one out.
    private var connectTimeout: DispatchWorkItem?
    private let engine = AVAudioEngine()
    private var encoder = IMAADPCMEncoder()
    private var gate = SilenceGate()
    private var unsent: [Int16] = []
    /// Encoded audio blocks not yet sealed. They survive a reconnect, because nothing has been sent.
    private var waiting: [[UInt8]] = []
    /// Bytes ready for the channel: handshake messages and sealed audio.
    private var pending: [UInt8] = []

    private let identity = KeyStore.identity()
    private var handshake: WatchHandshake?
    private var session: SecureSession?
    /// The Mac's key from the current handshake, pinned once the user confirms the code.
    private var macKey: Data?
    private var trusted = false
    private var reader = FrameReader()

    func toggle() {
        isOn ? stop() : start()
    }

    private func start() {
        isOn = true
        encoder = IMAADPCMEncoder()
        gate = SilenceGate()
        unsent = []
        waiting = []
        pending = []
        do {
            try startRecording()
        } catch {
            stop()
            status = "Mic error: \(error.localizedDescription)"
            return
        }
        status = "Finding Mac…"
        if let central, central.state == .poweredOn {
            central.scanForPeripherals(withServices: [serviceUUID])
        } else if central == nil {
            central = CBCentralManager(delegate: self, queue: nil)
        }
    }

    private func stop() {
        isOn = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false)
        flush()
        disconnect()
        status = "Tap to talk"
    }

    // MARK: Recording

    private func startRecording() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard
            let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: WristMicProtocol.sampleRate, channels: 1, interleaved: true),
            let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        else { throw CocoaError(.featureUnsupported) }

        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * outputFormat.sampleRate / inputFormat.sampleRate) + 16
            guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
            var consumed = false
            converter.convert(to: converted, error: nil) { _, inputStatus in
                if consumed {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                inputStatus.pointee = .haveData
                return buffer
            }
            guard let data = converted.int16ChannelData else { return }
            let samples = Array(UnsafeBufferPointer(start: data[0], count: Int(converted.frameLength)))
            DispatchQueue.main.async { self?.enqueue(samples) }
        }
        try engine.start()
    }

    private func enqueue(_ samples: [Int16]) {
        guard isOn else { return }
        unsent += samples
        while unsent.count >= blockSamples {
            let block = Array(unsent.prefix(blockSamples))
            unsent.removeFirst(blockSamples)
            // Encode every block so the coder state stays continuous, even when the gate skips sending it.
            for toSend in gate.frames(for: block, encoded: encoder.encodeBlock(block)) where waiting.count < maxWaitingBlocks {
                waiting.append(toSend)
            }
        }
        flush()
    }

    /// Seals waiting audio once the session is trusted, then writes what the channel will take.
    private func flush() {
        while trusted, session != nil, !waiting.isEmpty, pending.count < maxPendingBytes {
            pending += Frame.wrap(session!.seal(waiting.removeFirst()))
        }
        guard let output = channel?.outputStream, output.hasSpaceAvailable, !pending.isEmpty else { return }
        let written = pending.withUnsafeBufferPointer { output.write($0.baseAddress!, maxLength: $0.count) }
        if written > 0 { pending.removeFirst(written) }
    }

    // MARK: Bluetooth

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard isOn else { return }
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: [serviceUUID])
        } else {
            status = "Bluetooth is off or not allowed"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
        status = "Connecting…"
        let timeout = DispatchWorkItem { [weak self] in self?.reconnect() }
        connectTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([serviceUUID])
    }

    // These also arrive for a connection we already cancelled; acting on those would tear down the new one.
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral === self.peripheral { reconnect() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral === self.peripheral { reconnect() }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else { return reconnect() }
        peripheral.discoverCharacteristics([psmUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == psmUUID }) else { return reconnect() }
        peripheral.readValue(for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value, value.count == 2 else { return reconnect() }
        let bytes = [UInt8](value)
        peripheral.openL2CAPChannel(CBL2CAPPSM(bytes[0]) | CBL2CAPPSM(bytes[1]) << 8)
    }

    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard isOn, let channel else { return reconnect() }
        connectTimeout?.cancel()
        self.channel = channel
        for stream in [channel.outputStream, channel.inputStream] as [Stream] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .default)
            stream.open()
        }
        let handshake = WatchHandshake(identity: identity)
        self.handshake = handshake
        pending = Frame.wrap(handshake.commitMessage)
        status = "Securing…"
        flush()
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .hasSpaceAvailable:
            flush()
        case .hasBytesAvailable:
            readFromMac()
        case .errorOccurred, .endEncountered:
            reconnect()
        default:
            break
        }
    }

    // MARK: Encryption

    /// The Mac only ever sends one message: its keys, answering our commit.
    private func readFromMac() {
        guard let input = channel?.inputStream else { return }
        var bytes = [UInt8](repeating: 0, count: 256)
        while input.hasBytesAvailable {
            let count = input.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { break }
            for message in reader.append(Array(bytes[..<count])) {
                guard session == nil, let handshake, let result = handshake.finish(keysMessage: message) else { return reconnect() }
                pending += Frame.wrap(handshake.revealMessage)
                session = result.session
                macKey = result.peerKey
                if result.peerKey == KeyStore.pairedKey {
                    trusted = true
                    status = "Live"
                } else {
                    pairingCode = result.code
                    status = "New Mac. Check its code:"
                }
                flush()
            }
        }
    }

    /// Called when the user confirms that the code matches the Mac's.
    func confirmPairing() {
        KeyStore.pairedKey = macKey
        pairingCode = nil
        trusted = true
        status = "Live"
        flush()
    }

    /// Starts over after any failure while still recording. Sealed bytes are dropped because the old
    /// channel may have received half a frame; unsealed audio in `waiting` carries over.
    private func reconnect() {
        disconnect()
        guard isOn, let central else { return }
        status = "Reconnecting…"
        central.scanForPeripherals(withServices: [serviceUUID])
    }

    /// Stops scanning and drops the current connection and its session. Clearing the delegate stops
    /// the peripheral's late callbacks from reaching us. Unsealed audio in `waiting` is kept.
    private func disconnect() {
        central?.stopScan()
        connectTimeout?.cancel()
        closeChannel()
        pending = []
        handshake = nil
        session = nil
        macKey = nil
        trusted = false
        pairingCode = nil
        reader = FrameReader()
        if let peripheral {
            peripheral.delegate = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
    }

    private func closeChannel() {
        guard let channel else { return }
        for stream in [channel.outputStream, channel.inputStream] as [Stream] {
            stream.delegate = nil
            stream.close()
            stream.remove(from: .main, forMode: .default)
        }
        self.channel = nil
    }
}
