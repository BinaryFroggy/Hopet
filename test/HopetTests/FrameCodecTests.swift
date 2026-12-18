import XCTest
@testable import Hopet

final class FrameCodecTests: XCTestCase {
    private let payload = Data(#"{"event":"stop"}"#.utf8)

    func testEncodePrefixesBigEndianLength() {
        let frame = FrameCodec.encode(payload)
        XCTAssertEqual(Array(frame.prefix(4)), [0, 0, 0, UInt8(payload.count)])
        XCTAssertEqual(frame.dropFirst(4), payload)
    }

    func testRoundTrip() {
        let (frames, rest) = FrameCodec.decode(buffer: FrameCodec.encode(payload))
        XCTAssertEqual(frames, [payload])
        XCTAssertTrue(rest.isEmpty)
    }

    func testEmptyPayloadRoundTrips() {
        let (frames, rest) = FrameCodec.decode(buffer: FrameCodec.encode(Data()))
        XCTAssertEqual(frames, [Data()])
        XCTAssertTrue(rest.isEmpty)
    }

    func testDecodesSeveralFramesFromOneBuffer() {
        let second = Data("second".utf8)
        let (frames, rest) = FrameCodec.decode(buffer: FrameCodec.encode(payload) + FrameCodec.encode(second))
        XCTAssertEqual(frames, [payload, second])
        XCTAssertTrue(rest.isEmpty)
    }

    func testFrameSplitAcrossBuffersIsReassembled() {
        let wire = FrameCodec.encode(payload) + FrameCodec.encode(Data("next".utf8))
        for cut in 1..<wire.count {
            var buffer = Data()
            var decoded: [Data] = []
            for chunk in [wire.prefix(cut), wire.dropFirst(cut)] {
                buffer.append(chunk)
                let (frames, rest) = FrameCodec.decode(buffer: buffer)
                decoded += frames
                buffer = rest
            }
            XCTAssertEqual(decoded, [payload, Data("next".utf8)], "cut at \(cut)")
            XCTAssertTrue(buffer.isEmpty, "cut at \(cut)")
        }
    }

    func testFrameAfterOddLengthPayloadDecodes() {
        let odd = Data("abc".utf8)
        let (frames, rest) = FrameCodec.decode(buffer: FrameCodec.encode(odd) + FrameCodec.encode(payload))
        XCTAssertEqual(frames, [odd, payload])
        XCTAssertTrue(rest.isEmpty)
    }

    func testIncompleteHeaderIsKept() {
        let (frames, rest) = FrameCodec.decode(buffer: Data([0, 0]))
        XCTAssertTrue(frames.isEmpty)
        XCTAssertEqual(rest, Data([0, 0]))
    }

    func testDecodesFromSlicedBufferWithNonZeroStartIndex() {
        let wire = Data([0xFF]) + FrameCodec.encode(payload)
        let (frames, rest) = FrameCodec.decode(buffer: wire.dropFirst())
        XCTAssertEqual(frames, [payload])
        XCTAssertTrue(rest.isEmpty)
    }

    func testPayloadAtCapIsAccepted() {
        let big = Data(repeating: 0x61, count: FrameCodec.maxPayloadBytes)
        let (frames, rest) = FrameCodec.decode(buffer: FrameCodec.encode(big))
        XCTAssertEqual(frames.map(\.count), [FrameCodec.maxPayloadBytes])
        XCTAssertTrue(rest.isEmpty)
    }

    func testDeclaredLengthOverCapDiscardsWholeBuffer() {
        let oversize = FrameCodec.encode(Data(repeating: 0x61, count: FrameCodec.maxPayloadBytes + 1))
        let (frames, rest) = FrameCodec.decode(buffer: FrameCodec.encode(payload) + oversize)
        XCTAssertTrue(frames.isEmpty)
        XCTAssertTrue(rest.isEmpty)
    }

    func testOverCapHeaderAloneIsDiscarded() {
        var length = UInt32(FrameCodec.maxPayloadBytes + 1).bigEndian
        let header = Data(bytes: &length, count: 4)
        let (frames, rest) = FrameCodec.decode(buffer: header)
        XCTAssertTrue(frames.isEmpty)
        XCTAssertTrue(rest.isEmpty)
    }

    func testCapIsOneMebibyte() {
        XCTAssertEqual(FrameCodec.maxPayloadBytes, 1_048_576)
    }
}
