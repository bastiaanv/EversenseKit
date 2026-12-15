extension Data {
    init?(hexString: String) {
        // Validate up front: empty input, odd length or any non-hex digit is
        // rejected instead of silently dropping nibbles or dividing by zero.
        guard !hexString.isEmpty, hexString.count.isMultiple(of: 2), hexString.allSatisfy(\.isHexDigit) else {
            return nil
        }

        var bytes = [UInt8]()
        bytes.reserveCapacity(hexString.count / 2)

        var pair = ""
        for char in hexString {
            pair.append(char)
            guard pair.count == 2 else { continue }
            guard let byte = UInt8(pair, radix: 16) else { return nil }
            bytes.append(byte)
            pair = ""
        }

        self.init(bytes)
    }

    func hexString() -> String {
        let format = "%02hhx"
        return map { String(format: format, $0) }.joined()
    }

    func base64Safe() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }

    func toUtf8String() -> String {
        var output = ""

        for byte in self {
            if byte == 0 {
                // Skip empty characters
                continue
            }

            output.append(String(byte.char))
        }

        return output
    }

    static func randomSecure(length: Int) throws -> Data {
        try SecRandomNumberGenerator.randomBytes(count: length)
    }

    func toUInt64() -> UInt64? {
        guard count <= 8 else {
            return nil
        }

        var result: UInt64 = 0
        for i in 0 ..< count {
            let shifted = UInt64(self[i]) << (8 * i)
            result |= shifted
        }

        return result
    }

    func toInt64() -> Int64? {
        guard count <= 8 else {
            return nil
        }

        var result: Int64 = 0
        for i in 0 ..< count {
            let shifted = Int64(self[i]) << (8 * i)
            result |= shifted
        }

        return result
    }
}

extension UInt64 {
    func toData(length: Int) -> Data {
        // A negative count would trap in Data(count:), and lengths > 8 cannot be
        // represented (the shift would also trap). Invalid lengths yield empty data.
        guard (0 ... 8).contains(length) else {
            return Data()
        }

        var output = Data(count: length)
        for i in 0 ..< length {
            output[i] = UInt8((self >> (i * 8)) & 0xFF)
        }

        return output
    }
}

extension Int64 {
    func toData(length: Int) -> Data {
        // A negative count would trap in Data(count:), and lengths > 8 cannot be
        // represented (the shift would also trap). Invalid lengths yield empty data.
        guard (0 ... 8).contains(length) else {
            return Data()
        }

        var output = Data(count: length)
        for i in 0 ..< length {
            output[i] = UInt8((self >> (i * 8)) & 0xFF)
        }

        return output
    }
}

extension UInt8 {
    var char: Character {
        Character(UnicodeScalar(self))
    }
}
