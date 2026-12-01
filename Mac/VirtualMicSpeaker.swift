import AVFoundation
import CoreAudio
import WristMicCore

/// Plays audio into the virtual mic's output, so it comes back out of the mic's input.
/// It never falls back to the speakers, which would echo your voice around the room.
final class VirtualMicSpeaker {
    /// The mic to pick in a dictation app, or nil when no virtual mic is installed.
    private(set) var micName: String?
    /// Called on the main thread when the mic appears, disappears or changes.
    var onMicChange: (() -> Void)?
    /// How much to raise the wrist mic's level. Set from the Microphone page.
    var gain: Float = 4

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
        for (i, sample) in samples.enumerated() { channel[i] = boostedSample(sample, gain: gain) }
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
