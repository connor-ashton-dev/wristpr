/// IMA ADPCM: 4 bits per sample, so 16 kHz speech needs 64 kbit/s instead of 256 kbit/s.
/// That keeps the Bluetooth radio idle most of the time and costs almost no CPU.
///
/// Block layout, little-endian: UInt16 sample count, Int16 predictor, UInt8 step index,
/// then one 4-bit code per sample, low nibble first. Each block carries the coder state it
/// starts from, so the Mac can decode any block on its own.
public enum IMAADPCM {
    static let indexTable: [Int] = [-1, -1, -1, -1, 2, 4, 6, 8]

    static let stepTable: [Int32] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230,
        253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963,
        1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327,
        3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487,
        12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
    ]

    /// Applies one code to the coder state. The encoder and decoder share this so they
    /// stay in lockstep.
    static func advance(_ predictor: Int32, _ index: Int, _ code: UInt8) -> (Int32, Int) {
        let step = stepTable[index]
        var delta = step >> 3
        if code & 4 != 0 { delta += step }
        if code & 2 != 0 { delta += step >> 1 }
        if code & 1 != 0 { delta += step >> 2 }
        let next = code & 8 != 0 ? predictor - delta : predictor + delta
        return (min(max(next, -32768), 32767), min(max(index + indexTable[Int(code & 7)], 0), 88))
    }

    /// Decodes one block, or returns nil when it is malformed.
    public static func decodeBlock(_ block: [UInt8]) -> [Int16]? {
        guard block.count >= 5 else { return nil }
        let count = Int(block[0]) | Int(block[1]) << 8
        guard block.count == 5 + (count + 1) / 2, block[4] <= 88 else { return nil }
        var predictor = Int32(Int16(bitPattern: UInt16(block[2]) | UInt16(block[3]) << 8))
        var index = Int(block[4])
        var samples: [Int16] = []
        samples.reserveCapacity(count)
        for i in 0..<count {
            let byte = block[5 + i / 2]
            (predictor, index) = advance(predictor, index, i % 2 == 0 ? byte & 0x0F : byte >> 4)
            samples.append(Int16(predictor))
        }
        return samples
    }
}

/// Encodes a continuous stream of samples into self-contained blocks.
public struct IMAADPCMEncoder {
    private var predictor: Int32 = 0
    private var index = 0

    public init() {}

    public mutating func encodeBlock(_ samples: [Int16]) -> [UInt8] {
        precondition(samples.count <= Int(UInt16.max))
        let start = UInt16(bitPattern: Int16(predictor))
        var block: [UInt8] = [
            UInt8(samples.count & 0xFF), UInt8(samples.count >> 8),
            UInt8(start & 0xFF), UInt8(start >> 8), UInt8(index),
        ]
        block.reserveCapacity(5 + (samples.count + 1) / 2)
        var low: UInt8?
        for sample in samples {
            let code = encode(sample)
            if let pending = low {
                block.append(pending | code << 4)
                low = nil
            } else {
                low = code
            }
        }
        if let pending = low { block.append(pending) }
        return block
    }

    private mutating func encode(_ sample: Int16) -> UInt8 {
        let step = IMAADPCM.stepTable[index]
        var diff = Int32(sample) - predictor
        var code: UInt8 = 0
        if diff < 0 {
            code = 8
            diff = -diff
        }
        if diff >= step { code |= 4; diff -= step }
        if diff >= step >> 1 { code |= 2; diff -= step >> 1 }
        if diff >= step >> 2 { code |= 1 }
        (predictor, index) = IMAADPCM.advance(predictor, index, code)
        return code
    }
}
