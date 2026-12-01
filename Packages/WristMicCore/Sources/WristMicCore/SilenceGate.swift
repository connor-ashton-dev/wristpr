/// Decides which frames are worth sending. Quiet frames aren't, so the Bluetooth radio can rest
/// during pauses. It keeps sending for a moment after speech so word endings survive, and sends
/// the quiet frame just before speech starts so the first sound isn't cut off.
public struct SilenceGate {
    /// RMS level, in raw sample units, below which a block counts as quiet.
    /// shortcut: a fixed level of 60 (about -55 dBFS) suits a quiet room; switch to tracking the noise floor if a noisy room keeps it sending.
    let threshold: Double
    /// Quiet blocks still sent after the last loud one.
    let hangover: Int
    private var quietRun = 0
    private var held: [UInt8]?

    /// The defaults assume 20 ms blocks, so the hangover is half a second.
    public init(threshold: Double = 60, hangover: Int = 25) {
        self.threshold = threshold
        self.hangover = hangover
    }

    /// Returns the frames to send now for one block: none, the frame, or the held frame then the frame.
    public mutating func frames(for samples: [Int16], encoded frame: [UInt8]) -> [[UInt8]] {
        let sumOfSquares = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        let isLoud = (sumOfSquares / Double(max(samples.count, 1))).squareRoot() >= threshold
        quietRun = isLoud ? 0 : quietRun + 1
        if quietRun > hangover {
            held = frame
            return []
        }
        defer { held = nil }
        return (held.map { [$0] } ?? []) + [frame]
    }
}
