import Foundation

public typealias EntityID = String

/// Sortable unique IDs (Crockford base32, 48-bit ms timestamp + 80-bit randomness).
/// Monotonic: IDs generated within the same millisecond still sort in creation order.
public enum ULID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let state = LockedState()

    private final class LockedState: @unchecked Sendable {  // guarded by `lock`
        private let lock = NSLock()
        private var lastTime: UInt64 = 0
        private var lastRandom: [UInt8] = Array(repeating: 0, count: 10)

        func next(now: UInt64, entropy: () -> [UInt8]) -> (UInt64, [UInt8]) {
            lock.lock()
            defer { lock.unlock() }
            if now > lastTime {
                lastTime = now
                lastRandom = entropy()
            } else {
                // Same (or earlier) millisecond: increment the random part.
                var i = 9
                while i >= 0 {
                    if lastRandom[i] == 255 { lastRandom[i] = 0; i -= 1 } else { lastRandom[i] += 1; break }
                }
            }
            return (lastTime, lastRandom)
        }
    }

    public static func generate(date: Date = Date()) -> EntityID {
        let ms = UInt64(max(0, date.timeIntervalSince1970 * 1000))
        let (time, random) = state.next(now: ms) {
            (0..<10).map { _ in UInt8.random(in: 0...255) }
        }
        return encode(time: time, random: random)
    }

    static func encode(time: UInt64, random: [UInt8]) -> String {
        var chars = [Character]()
        chars.reserveCapacity(26)
        for shift in stride(from: 45, through: 0, by: -5) {
            chars.append(alphabet[Int((time >> UInt64(shift)) & 31)])
        }
        // 80 random bits → 16 chars
        var bits: UInt = 0
        var bitCount = 0
        for byte in random {
            bits = (bits << 8) | UInt(byte)
            bitCount += 8
            while bitCount >= 5 {
                bitCount -= 5
                chars.append(alphabet[Int((bits >> UInt(bitCount)) & 31)])
            }
            bits &= (1 << UInt(bitCount)) - 1
        }
        return String(chars)
    }

    public static func isValid(_ string: String) -> Bool {
        string.count == 26 && string.allSatisfy { alphabet.contains($0) }
    }
}
