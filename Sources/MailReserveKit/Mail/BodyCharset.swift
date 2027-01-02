// BodyCharset.swift — turns the bytes of a message body into text, using the charset the email names.
//
// Real mail names charsets wrongly all the time, so this always returns something readable. It is
// separate from `EncodedWords` (headers) on purpose: archive file names are built from decoded
// subjects, so the way headers are decoded must never change.

import Foundation

enum BodyCharset {
    /// `charset` is the name from Content-Type, or nil when the email doesn't say.
    static func decode(_ bytes: Data, charset: String?) -> String {
        let name = (charset ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        switch name {
        case "utf-8", "utf8":
            // Keeps the good text and puts "\u{FFFD}" where bytes are broken, e.g. in a cut-off file.
            return String(decoding: bytes, as: UTF8.self)
        case "iso-8859-1", "latin1", "windows-1252", "cp1252":
            // Mail that says Latin-1 is nearly always Windows-1252 (curly quotes); browsers do the same.
            return windows1252(bytes)
        case "iso-8859-15", "latin9":
            return latin9(bytes)
        default:
            if let encoding = encodings[name], let text = String(data: bytes, encoding: encoding) { return text }
            // No charset, "us-ascii" with accents in it, or one we don't know.
            return String(data: bytes, encoding: .utf8) ?? windows1252(bytes)
        }
    }

    static func windows1252(_ bytes: Data) -> String {
        // Five byte values mean nothing in Windows-1252, which makes the strict decoder give up.
        String(data: bytes, encoding: .windowsCP1252) ?? String(data: bytes, encoding: .isoLatin1)
            ?? String(decoding: bytes, as: UTF8.self)
    }

    /// Latin-1 with eight characters swapped, most usefully the euro sign.
    private static func latin9(_ bytes: Data) -> String {
        let swapped: [UInt8: Unicode.Scalar] = [
            0xA4: "€", 0xA6: "Š", 0xA8: "š", 0xB4: "Ž", 0xB8: "ž", 0xBC: "Œ", 0xBD: "œ", 0xBE: "Ÿ",
        ]
        var text = String.UnicodeScalarView()
        for byte in bytes { text.append(swapped[byte] ?? Unicode.Scalar(byte)) }
        return String(text)
    }

    private static let encodings: [String: String.Encoding] = [
        "utf-16": .utf16, "utf-16le": .utf16LittleEndian, "utf-16be": .utf16BigEndian,
        "iso-8859-2": .isoLatin2, "windows-1250": .windowsCP1250, "windows-1251": .windowsCP1251,
        "windows-1253": .windowsCP1253, "windows-1254": .windowsCP1254,
        "shift_jis": .shiftJIS, "iso-2022-jp": .iso2022JP, "euc-jp": .japaneseEUC,
        "gb2312": coreFoundation(0x0632), "gbk": coreFoundation(0x0632), "gb18030": coreFoundation(0x0632),
        "big5": coreFoundation(0x0A03), "euc-kr": coreFoundation(0x0940), "ks_c_5601-1987": coreFoundation(0x0940),
        "koi8-r": coreFoundation(0x0A02), "iso-8859-5": coreFoundation(0x0205), "iso-8859-7": coreFoundation(0x0207),
        "iso-8859-9": coreFoundation(0x0209),
    ]

    /// Encodings Foundation supports but has no named constant for: a CoreFoundation number with the
    /// top bit set. Where a platform lacks one, decoding returns nil and `decode` falls back.
    private static func coreFoundation(_ number: UInt) -> String.Encoding {
        String.Encoding(rawValue: 0x8000_0000 | number)
    }
}
