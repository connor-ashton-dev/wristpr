import Foundation
import XCTest
@testable import WristMicCore

final class WristMicCoreTests: XCTestCase {
    /// Runs a full handshake between a Watch and a Mac, optionally through `tamper`, which can rewrite the Mac's keys message.
    private func handshake(watch: IdentityKey, mac: IdentityKey, tamper: ([UInt8]) -> [UInt8] = { $0 }) -> (HandshakeResult, HandshakeResult)? {
        let watchSide = WatchHandshake(identity: watch)
        var macSide = MacHandshake(identity: mac)
        guard let keys = macSide.keysMessage(answering: watchSide.commitMessage),
              let watchResult = watchSide.finish(keysMessage: tamper(keys)),
              let macResult = macSide.finish(revealMessage: watchSide.revealMessage)
        else { return nil }
        return (watchResult, macResult)
    }

    func testHandshakeAgreesAndAuthenticatesBothSides() throws {
        let watch = IdentityKey(), mac = IdentityKey()
        let (watchResult, macResult) = try XCTUnwrap(handshake(watch: watch, mac: mac))
        XCTAssertEqual(watchResult.code, macResult.code)
        XCTAssertEqual(watchResult.code.count, 6)
        XCTAssertEqual(watchResult.peerKey, mac.publicKey.rawRepresentation)
        XCTAssertEqual(macResult.peerKey, watch.publicKey.rawRepresentation)

        var watchSession = watchResult.session, macSession = macResult.session
        let first = watchSession.seal([1, 2, 3]), second = watchSession.seal([4, 5])
        XCTAssertEqual(macSession.open(first), [1, 2, 3])
        XCTAssertEqual(macSession.open(second), [4, 5])
        // A replayed frame fails, because the counter has moved on.
        XCTAssertNil(macSession.open(second))
    }

    func testTamperedAudioFails() throws {
        var (watchResult, macResult) = try XCTUnwrap(handshake(watch: IdentityKey(), mac: IdentityKey()))
        var frame = watchResult.session.seal([9, 9, 9])
        frame[2] ^= 1
        XCTAssertNil(macResult.session.open(frame))
    }

    func testManInTheMiddleShowsDifferentCodes() throws {
        // An attacker swaps in their own keys; it can't know the Mac's private keys, so the codes differ.
        let attacker = MacHandshake(identity: IdentityKey())
        var attackerCopy = attacker
        let (watchResult, macResult) = try XCTUnwrap(handshake(watch: IdentityKey(), mac: IdentityKey()) { _ in
            attackerCopy.keysMessage(answering: WatchHandshake(identity: IdentityKey()).commitMessage)!
        })
        XCTAssertNotEqual(watchResult.code, macResult.code)
        XCTAssertNotEqual(watchResult.peerKey, macResult.peerKey)
    }

    func testOnlyOneCommitIsAnswered() {
        var mac = MacHandshake(identity: IdentityKey())
        XCTAssertNotNil(mac.keysMessage(answering: WatchHandshake(identity: IdentityKey()).commitMessage))
        XCTAssertNil(mac.keysMessage(answering: WatchHandshake(identity: IdentityKey()).commitMessage))
    }

    func testRevealMustMatchCommit() {
        var mac = MacHandshake(identity: IdentityKey())
        _ = mac.keysMessage(answering: WatchHandshake(identity: IdentityKey()).commitMessage)
        XCTAssertNil(mac.finish(revealMessage: WatchHandshake(identity: IdentityKey()).revealMessage))
    }

    func testSilenceGateSkipsPausesButKeepsWordEdges() {
        var gate = SilenceGate(threshold: 60, hangover: 2, leadIn: 2)
        let quiet = [Int16](repeating: 10, count: 320)
        let loud = [Int16](repeating: 1_000, count: 320)

        XCTAssertEqual(gate.frames(for: loud, encoded: [1]), [[1]])
        // Two quiet frames after speech still go out, so word endings aren't clipped.
        XCTAssertEqual(gate.frames(for: quiet, encoded: [2]), [[2]])
        XCTAssertEqual(gate.frames(for: quiet, encoded: [3]), [[3]])
        // Past the hangover, quiet frames are held back.
        XCTAssertEqual(gate.frames(for: quiet, encoded: [4]), [])
        XCTAssertEqual(gate.frames(for: quiet, encoded: [5]), [])
        XCTAssertEqual(gate.frames(for: quiet, encoded: [6]), [])
        // When speech starts again, the last two quiet frames go out first, oldest first.
        XCTAssertEqual(gate.frames(for: loud, encoded: [7]), [[5], [6], [7]])
        XCTAssertEqual(gate.frames(for: loud, encoded: [8]), [[8]])
    }

    func testBoostIsLinearForSpeechAndNeverClips() {
        XCTAssertEqual(boostedSample(4096), 0.5, accuracy: 0.0001)
        XCTAssertEqual(boostedSample(-4096), -0.5, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(boostedSample(.max), 1)
        XCTAssertGreaterThanOrEqual(boostedSample(.min), -1)
        XCTAssertGreaterThan(boostedSample(.max), boostedSample(8_000))
    }

    func testEncodesFirstSamplesLikeTheIMAReference() {
        // Worked by hand from the IMA ADPCM algorithm, starting from predictor 0, index 0:
        // 100 -> code 7, predictor 11, index 8; -100 -> code 15, predictor -19, index 16.
        var encoder = IMAADPCMEncoder()
        let first = encoder.encodeBlock([100, -100])
        XCTAssertEqual(first, [2, 0, 0, 0, 0, 0xF7])
        XCTAssertEqual(IMAADPCM.decodeBlock(first), [11, -19])

        // The next block starts from the state the first one ended in.
        XCTAssertEqual(Array(encoder.encodeBlock([0]).prefix(5)), [1, 0, 0xED, 0xFF, 16])
    }

    func testBlocksDecodeOnTheirOwnAndKeepSpeechQuality() {
        let samples = (0..<16_000).map { i -> Int16 in
            let t = Double(i) / 16_000
            return Int16(8_000 * sin(2 * .pi * 220 * t) + 3_000 * sin(2 * .pi * 1_730 * t))
        }
        var encoder = IMAADPCMEncoder()
        var decoded: [Int16] = []
        var start = 0
        // Uneven block sizes, including odd ones, cover the half-filled last byte.
        for size in [1_600, 333, 1, 7, 4_000].cycled(toCover: samples.count) {
            let end = min(start + size, samples.count)
            guard start < end else { break }
            let block = encoder.encodeBlock(Array(samples[start..<end]))
            guard let part = IMAADPCM.decodeBlock(block) else { return XCTFail("block failed to decode") }
            decoded += part
            start = end
        }
        XCTAssertEqual(decoded.count, samples.count)

        let signal = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        let noise = zip(samples, decoded).reduce(0.0) { $0 + pow(Double($1.0) - Double($1.1), 2) }
        XCTAssertGreaterThan(10 * log10(signal / noise), 25)
    }

    func testRejectsMalformedBlocks() {
        XCTAssertNil(IMAADPCM.decodeBlock([3, 0, 0, 0, 0, 0x11]))
        XCTAssertNil(IMAADPCM.decodeBlock([1, 0, 0, 0, 89, 0]))
    }

    func testFrameReaderReassemblesFramesSplitAnywhere() {
        let payloads: [[UInt8]] = [[1, 2, 3], [], [UInt8](repeating: 9, count: 300)]
        let stream = payloads.flatMap(Frame.wrap)
        for split in 0...stream.count {
            var reader = FrameReader()
            let frames = reader.append(Array(stream[..<split])) + reader.append(Array(stream[split...]))
            XCTAssertEqual(frames, payloads, "split at \(split)")
        }
    }
}

private extension Array where Element == Int {
    func cycled(toCover total: Int) -> [Int] {
        var sizes: [Int] = []
        var covered = 0
        while covered < total {
            let size = self[sizes.count % count]
            sizes.append(size)
            covered += size
        }
        return sizes
    }
}
