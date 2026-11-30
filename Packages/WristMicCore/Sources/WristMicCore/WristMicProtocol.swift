/// What the Watch and the Mac agree on.
///
/// The Mac advertises `serviceUUID` over Bluetooth LE. Its one characteristic holds the
/// L2CAP channel number (PSM) as a little-endian UInt16. The Watch opens that channel and
/// writes `Frame`s, each carrying one IMA ADPCM block of 16 kHz mono audio.
public enum WristMicProtocol {
    public static let serviceUUID = "C3056595-15B8-478D-871C-BEB6805B638E"
    public static let psmCharacteristicUUID = "D13314A5-173D-4567-B880-F7850AD58E95"
    public static let sampleRate = 16_000.0
}

/// Length-prefixed frames, because an L2CAP channel is a byte stream with no message boundaries.
public enum Frame {
    /// Prefixes `payload` with its length as a little-endian UInt16.
    public static func wrap(_ payload: [UInt8]) -> [UInt8] {
        precondition(payload.count <= Int(UInt16.max))
        return [UInt8(payload.count & 0xFF), UInt8(payload.count >> 8)] + payload
    }
}

/// Collects stream bytes and returns each complete frame's payload.
public struct FrameReader {
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func append(_ bytes: [UInt8]) -> [[UInt8]] {
        buffer += bytes
        var frames: [[UInt8]] = []
        var start = 0
        while buffer.count - start >= 2 {
            let length = Int(buffer[start]) | Int(buffer[start + 1]) << 8
            guard buffer.count - start - 2 >= length else { break }
            frames.append(Array(buffer[(start + 2)..<(start + 2 + length)]))
            start += 2 + length
        }
        buffer.removeFirst(start)
        return frames
    }
}
