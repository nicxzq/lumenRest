/// Read-only decoder for the observed CloudStore Night Light state envelope.
/// Unknown layouts are deliberately reported as unavailable.
enum NightLightState {
    static func isActive(in bytes: [UInt8]) -> Bool? {
        let header: [UInt8] = [0x43, 0x42, 1, 0]
        var envelope = Cursor(bytes[...])
        guard envelope.consume(header + [0x0A, 0x02, 1, 0, 0x2A, 0x06]),
              envelope.varint() != nil,
              envelope.consume([0x2A, 0x2B, 0x0E]),
              let length = envelope.varint(), length <= UInt64(envelope.remaining.count),
              let payload = envelope.take(Int(length)),
              envelope.consume([0, 0, 0]), envelope.remaining.isEmpty else { return nil }

        var state = Cursor(payload)
        guard state.consume(header) else { return nil }
        var active = false
        var usable = true
        var lastField = -1
        while let tag = state.take(1)?.first {
            if tag == 0 {
                return state.remaining.isEmpty ? active && usable : nil
            }
            let field: Int
            let type = tag & 0x1F
            switch tag >> 5 {
            case 0...5: field = Int(tag >> 5)
            case 6:
                guard let id = state.take(1)?.first else { return nil }
                field = Int(id)
            default: return nil
            }
            guard field > lastField, let value = state.varint() else { return nil }
            lastField = field
            switch (field, type) {
            case (0, 16) where value == 0: active = true
            case (10, 16) where value == 0 || value == 2: break
            case (20, 6): break
            case (30, 2) where value <= 1: usable = value == 1
            default: return nil
            }
        }
        return nil
    }

    private struct Cursor {
        var remaining: ArraySlice<UInt8>

        init(_ remaining: ArraySlice<UInt8>) { self.remaining = remaining }

        mutating func consume(_ expected: [UInt8]) -> Bool {
            guard remaining.starts(with: expected) else { return false }
            remaining = remaining.dropFirst(expected.count)
            return true
        }

        mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
            guard count <= remaining.count else { return nil }
            let prefix = remaining.prefix(count)
            remaining = remaining.dropFirst(count)
            return prefix
        }

        mutating func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard let byte = remaining.popFirst(), shift != 63 || byte <= 1 else { return nil }
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
            }
            return nil
        }
    }
}
