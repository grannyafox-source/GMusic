import Foundation

/// What a file's sound really is. Atmos in music files is Dolby Digital Plus with an extra layer of placed sounds.
public enum SoundKind: String, Codable, Hashable, Sendable {
    case standard, dolby, atmos

    /// Reads the `dec3` description that MP4 files keep about a Dolby Digital Plus track (ETSI TS 102 366, annex F).
    public static func fromDEC3(_ data: Data) -> (kind: SoundKind, objects: Int) {
        var bits = Bits(data)
        _ = bits.read(13)
        for _ in 0...(bits.read(3) ?? 0) {
            guard bits.read(2 + 5 + 1 + 1 + 3 + 3 + 1 + 3) != nil, let dependent = bits.read(4) else { return (.dolby, 0) }
            _ = bits.read(dependent > 0 ? 9 : 1)
        }
        guard bits.read(7) != nil, let extended = bits.read(1), extended == 1 else { return (.dolby, 0) }
        return (.atmos, bits.read(8) ?? 0)
    }
    private struct Bits {
        let bytes: [UInt8]; var at = 0
        init(_ data: Data) { bytes = [UInt8](data) }
        mutating func read(_ count: Int) -> Int? {
            guard at + count <= bytes.count * 8 else { return nil }
            var value = 0
            for _ in 0..<count { value = value << 1 | Int(bytes[at / 8] >> (7 - UInt8(at % 8)) & 1); at += 1 }
            return value
        }
    }
}
