import Foundation

public enum ParentAuthMethod: String, Codable, CaseIterable, Equatable {
    case pinOrSystemAuth
    case pinOnly
    case systemAuthOnly
}

public struct ParentLockConfig: Codable, Equatable {
    public var isEnabled: Bool
    public var authMethod: ParentAuthMethod
    public var pinSaltHex: String?
    public var pinHashHex: String?
    public var lockBreakEscape: Bool
    public var keepAliveOnForceQuit: Bool

    public init(
        isEnabled: Bool = false,
        authMethod: ParentAuthMethod = .pinOrSystemAuth,
        pinSaltHex: String? = nil,
        pinHashHex: String? = nil,
        lockBreakEscape: Bool = true,
        keepAliveOnForceQuit: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.authMethod = authMethod
        self.pinSaltHex = pinSaltHex
        self.pinHashHex = pinHashHex
        self.lockBreakEscape = lockBreakEscape
        self.keepAliveOnForceQuit = keepAliveOnForceQuit
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ParentLockConfig()
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled
        authMethod = try values.decodeIfPresent(ParentAuthMethod.self, forKey: .authMethod) ?? defaults.authMethod
        pinSaltHex = try values.decodeIfPresent(String.self, forKey: .pinSaltHex)
        pinHashHex = try values.decodeIfPresent(String.self, forKey: .pinHashHex)
        lockBreakEscape = try values.decodeIfPresent(Bool.self, forKey: .lockBreakEscape) ?? defaults.lockBreakEscape
        keepAliveOnForceQuit = try values.decodeIfPresent(Bool.self, forKey: .keepAliveOnForceQuit)
            ?? defaults.keepAliveOnForceQuit
    }

    public var hasPinConfigured: Bool {
        guard let salt = pinSaltHex, let hash = pinHashHex else { return false }
        return !salt.isEmpty && !hash.isEmpty
    }

    public var isEffectivelyActive: Bool {
        guard isEnabled else { return false }
        switch authMethod {
        case .pinOnly:
            return hasPinConfigured
        case .systemAuthOnly, .pinOrSystemAuth:
            return true
        }
    }

    public static func isValidPinFormat(_ pin: String) -> Bool {
        let scalars = Array(pin.unicodeScalars)
        guard (4...8).contains(scalars.count) else { return false }
        return scalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    @discardableResult
    public mutating func setPin(_ pin: String) -> Bool {
        guard Self.isValidPinFormat(pin) else { return false }
        let salt = Self.generateSaltHex()
        pinSaltHex = salt
        pinHashHex = Self.hashPin(pin, saltHex: salt)
        return true
    }

    public mutating func clearPin() {
        pinSaltHex = nil
        pinHashHex = nil
    }

    public func verifyPin(_ candidate: String) -> Bool {
        guard hasPinConfigured,
              let salt = pinSaltHex,
              let expectedHex = pinHashHex,
              Self.isValidPinFormat(candidate) else {
            return false
        }
        let actualHex = Self.hashPin(candidate, saltHex: salt)
        let actualBytes = Array(actualHex.utf8)
        let expectedBytes = Array(expectedHex.utf8)
        guard actualBytes.count == expectedBytes.count else { return false }
        var diff: UInt8 = 0
        for index in actualBytes.indices {
            diff |= actualBytes[index] ^ expectedBytes[index]
        }
        return diff == 0
    }

    public static func generateSaltHex(byteCount: Int = 16) -> String {
        let count = max(1, byteCount)
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: count)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255, using: &rng)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func hashPin(_ pin: String, saltHex: String, rounds: Int = 10_000) -> String {
        let count = max(1, rounds)
        let prefix = Array("\(saltHex):\(pin):".utf8)
        var digest = Data(sha256Bytes(Data(Array("\(saltHex):\(pin)".utf8))))
        for _ in 0..<count {
            var input = Data(capacity: prefix.count + digest.count)
            input.append(contentsOf: prefix)
            input.append(digest)
            digest = Data(sha256Bytes(input))
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ data: Data) -> String {
        sha256Bytes(data).map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256Bytes(_ data: Data) -> [UInt8] {
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
        ]

        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
        ]

        var padded = [UInt8](data)
        let bitLength = UInt64(padded.count) &* 8
        padded.append(0x80)
        while (padded.count % 64) != 56 {
            padded.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            padded.append(UInt8((bitLength >> shift) & 0xff))
        }

        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
            (x >> n) | (x << (32 - n))
        }

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: padded.count, by: 64) {
            for i in 0..<16 {
                let offset = chunkStart + i * 4
                w[i] = (UInt32(padded[offset]) << 24)
                    | (UInt32(padded[offset + 1]) << 16)
                    | (UInt32(padded[offset + 2]) << 8)
                    | UInt32(padded[offset + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]

            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                hh = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }

        var output = [UInt8]()
        output.reserveCapacity(32)
        for word in h {
            output.append(UInt8((word >> 24) & 0xff))
            output.append(UInt8((word >> 16) & 0xff))
            output.append(UInt8((word >> 8) & 0xff))
            output.append(UInt8(word & 0xff))
        }
        return output
    }
}
