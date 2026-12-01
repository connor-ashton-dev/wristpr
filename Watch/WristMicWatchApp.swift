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
            }
        }
    }
}

/// Records the mic, compresses it, and streams it to the Mac over a Bluetooth LE L2CAP channel.
///
/// Recording starts the moment you tap, before the Mac is found, so the first words aren't lost:
/// audio waits in `pending` until the channel opens. Everything shuts off when you tap stop.
final class WatchMic: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate, StreamDelegate {
    @Published var isOn = false
    @Published var status = "Tap to talk"

    private let serviceUUID = CBUUID(string: WristMicProtocol.serviceUUID)
    private let psmUUID = CBUUID(string: WristMicProtocol.psmCharacteristicUUID)
    /// 20 ms of audio per frame: small enough to add little delay, big enough to keep the radio idle between sends.
    private let blockSamples = 320
    /// About 3 seconds of compressed audio. Past that, new frames are dropped until the Mac catches up.
    private let maxPendingBytes = 24_000

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var channel: CBL2CAPChannel?
    /// Restarts a connect that hangs; CoreBluetooth never times one out.
    private var connectTimeout: DispatchWorkItem?
    private let engine = AVAudioEngine()
    private var encoder = IMAADPCMEncoder()
    private var gate = SilenceGate()
    private var unsent: [Int16] = []
    private var pending: [UInt8] = []

    func toggle() {
        isOn ? stop() : start()
    }

    private func start() {
        isOn = true
        encoder = IMAADPCMEncoder()
        gate = SilenceGate()
        unsent = []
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
            let frame = Frame.wrap(encoder.encodeBlock(block))
            for toSend in gate.frames(for: block, encoded: frame) {
                // Drop whole new frames rather than old bytes, because the front frame may be half sent.
                if pending.count + toSend.count <= maxPendingBytes { pending += toSend }
            }
        }
        flush()
    }

    private func flush() {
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
        channel.outputStream.delegate = self
        channel.outputStream.schedule(in: .main, forMode: .default)
        channel.outputStream.open()
        status = "Live"
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .hasSpaceAvailable:
            flush()
        case .errorOccurred, .endEncountered:
            reconnect()
        default:
            break
        }
    }

    /// Starts over after any failure while still recording. The backlog is dropped because the old
    /// channel may have received half of its first frame.
    private func reconnect() {
        disconnect()
        guard isOn, let central else { return }
        pending = []
        status = "Reconnecting…"
        central.scanForPeripherals(withServices: [serviceUUID])
    }

    /// Stops scanning and drops the current connection. Clearing the delegate stops its late callbacks from reaching us.
    private func disconnect() {
        central?.stopScan()
        connectTimeout?.cancel()
        closeChannel()
        if let peripheral {
            peripheral.delegate = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
    }

    private func closeChannel() {
        guard let output = channel?.outputStream else { return }
        output.delegate = nil
        output.close()
        output.remove(from: .main, forMode: .default)
        channel = nil
    }
}
