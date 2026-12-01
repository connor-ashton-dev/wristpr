/// Decides which frames are worth sending. Quiet frames aren't, so the Bluetooth radio can rest
/// during pauses. It keeps sending for a moment after speech so word endings survive, and sends
/// the last few quiet frames when speech starts so soft openings like "s" or "f" aren't cut off.
public struct SilenceGate {
    /// RMS level, in raw sample units, below which a block counts as quiet.
    /// shortcut: a fixed level of 60 (about -55 dBFS) suits a quiet room; switch to tracking the noise floor if a noisy room keeps it sending.
    let threshold: Double
    /// Quiet blocks still sent after the last loud one.
    let hangover: Int
    /// Quiet blocks held back and sent just before speech resumes.
    let leadIn: Int
    private var quietRun = 0
    private var held: [[UInt8]] = []

    /// The defaults assume 20 ms blocks: half a second of hangover and 160 ms of lead-in.
    public init(threshold: Double = 60, hangover: Int = 25, leadIn: Int = 8) {
        self.threshold = threshold
        self.hangover = hangover
        self.leadIn = leadIn
    }

    /// Returns the frames to send now for one block: none, just this frame, or the held lead-in then this frame.
    public mutating func frames(for samples: [Int16], encoded frame: [UInt8]) -> [[UInt8]] {
        let sumOfSquares = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        let isLoud = (sumOfSquares / Double(max(samples.count, 1))).squareRoot() >= threshold
        quietRun = isLoud ? 0 : quietRun + 1
        if quietRun > hangover {
            held.append(frame)
            if held.count > leadIn { held.removeFirst() }
            return []
        }
        defer { held = [] }
        return held + [frame]
    }
}
