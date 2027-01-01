// TransferEncoding.swift — undoes base64 and quoted-printable, the two ways mail wraps content so
// that it survives old servers. Damaged input gives as much as can be read, never an error.

import Foundation

enum TransferEncoding {
    /// `name` is the Content-Transfer-Encoding header. 7bit, 8bit, binary and unknown names mean
    /// "as is". Hyphens are ignored: some senders write "base-64".
    static func decode(_ bytes: Data, name: String?) -> Data {
        let name = (name ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
        switch name {
        case "base64": return base64(bytes)
        case "quotedprintable": return quotedPrintable(bytes)
        default: return bytes
        }
    }

    static func base64(_ bytes: Data) -> Data {
        // Foundation is fast but refuses missing padding, or text after the end (mailing lists add footers).
        Data(base64Encoded: bytes, options: .ignoreUnknownCharacters) ?? lenientBase64(bytes)
    }

    /// Decodes up to the first "=", skipping anything that isn't base64.
    private static func lenientBase64(_ bytes: Data) -> Data {
        var output = Data(capacity: bytes.count / 4 * 3)
        var buffer: UInt32 = 0
        var bits: UInt32 = 0
        for byte in bytes {
            let value: UInt8
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): value = byte - 65
            case UInt8(ascii: "a")...UInt8(ascii: "z"): value = byte - 71
            case UInt8(ascii: "0")...UInt8(ascii: "9"): value = byte + 4
            case UInt8(ascii: "+"): value = 62
            case UInt8(ascii: "/"): value = 63
            case UInt8(ascii: "="): return output
            default: continue
            }
            // Six bits come in per character; a byte goes out whenever eight have collected.
            buffer = (buffer << 6 | UInt32(value)) & 0xFFFF
            bits += 6
            if bits >= 8 {
                bits -= 8
                output.append(UInt8(truncatingIfNeeded: buffer >> bits))
            }
        }
        return output
    }

    static func quotedPrintable(_ bytes: Data) -> Data {
        let input = [UInt8](bytes)
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var index = 0
        while index < input.count {
            let byte = input[index]
            guard byte == UInt8(ascii: "=") else {
                output.append(byte)
                index += 1
                continue
            }
            if index + 2 < input.count, let high = hex(input[index + 1]), let low = hex(input[index + 2]) {
                output.append(high << 4 | low)
                index += 3
                continue
            }
            // "=" at the end of a line joins it to the next one. Spaces may have crept in after it.
            var end = index + 1
            while end < input.count, input[end] == 0x20 || input[end] == 0x09 { end += 1 }
            if end == input.count {
                index = end
            } else if input[end] == 0x0A {
                index = end + 1
            } else if input[end] == 0x0D {
                index = end + 1
                if index < input.count, input[index] == 0x0A { index += 1 }
            } else {
                output.append(byte)  // a stray "=": keep it
                index += 1
            }
        }
        return Data(output)
    }

    static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - 48
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - 55
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - 87
        default: return nil
        }
    }
}
