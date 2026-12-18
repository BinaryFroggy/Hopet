import Foundation

/// Length prefix (UInt32 BE) + JSON payload encoding/decoding (architecture doc §8.2).
public enum FrameCodec {
    public static let maxPayloadBytes: Int = 1 * 1024 * 1024 // 1 MB safety cap

    public static func encode(_ payload: Data) -> Data {
        precondition(payload.count <= UInt32.max)
        var lengthBE = UInt32(payload.count).bigEndian
        var data = Data(bytes: &lengthBE, count: MemoryLayout<UInt32>.size)
        data.append(payload)
        return data
    }

    /// Streaming decode: pops as many complete frames as possible from an accumulating buffer.
    /// Returns (frames, remainingBuffer).
    public static func decode(buffer: Data) -> ([Data], Data) {
        var cursor = 0
        var frames: [Data] = []
        while buffer.count - cursor >= 4 {
            let lengthSlice = buffer[(buffer.startIndex + cursor)..<(buffer.startIndex + cursor + 4)]
            let length = lengthSlice.withUnsafeBytes { raw -> UInt32 in
                raw.loadUnaligned(as: UInt32.self).bigEndian
            }
            guard length <= maxPayloadBytes else {
                // Frame too large → discard the entire buffer
                return ([], Data())
            }
            let need = Int(length)
            if buffer.count - cursor - 4 < need { break }
            let start = buffer.startIndex + cursor + 4
            let end   = start + need
            frames.append(buffer[start..<end])
            cursor += 4 + need
        }
        return (frames, buffer.subdata(in: (buffer.startIndex + cursor)..<buffer.endIndex))
    }
}
