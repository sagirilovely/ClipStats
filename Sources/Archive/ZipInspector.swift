import Foundation
import CoreFoundation

/// 直接读 ZIP 中央目录，判断文件名是否使用非 UTF-8 的本地编码（典型：GBK）。
///
/// 7zz 在 macOS 上会把这类文件名解成乱码；提前发现后可以切换 bsdtar + hdrcharset 兜底。
enum ZipInspector {

    static let gb18030: String.Encoding = {
        let encoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        return String.Encoding(rawValue: encoding)
    }()

    static func hasLegacyNames(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() != "7z" else { return false }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize > 22 else { return false }
        let tailLength = min(fileSize, 66_000)
        handle.seek(toFileOffset: fileSize - tailLength)
        let tailData = handle.readData(ofLength: Int(tailLength))
        let tail = [UInt8](tailData)
        guard let eocd = lastEOCD(in: tail) else { return false }

        var centralOffset = UInt64(le32(tail, eocd + 16))
        var centralSize = UInt64(le32(tail, eocd + 12))

        // Zip64：EOCD 字段饱和时读 Zip64 EOCD
        if centralOffset == 0xFFFF_FFFF || centralSize == 0xFFFF_FFFF {
            if eocd >= 20, le32(tail, eocd - 20) == 0x0706_4B50 {
                let zip64Offset = le64(tail, eocd - 20 + 8)
                if zip64Offset <= fileSize, fileSize - zip64Offset >= 56 {
                    handle.seek(toFileOffset: zip64Offset)
                    let header = [UInt8](handle.readData(ofLength: 56))
                    if header.count >= 56, le32(header, 0) == 0x0606_4B50 {
                        centralSize = le64(header, 40)
                        centralOffset = le64(header, 48)
                    }
                }
            }
        }

        guard centralOffset < fileSize, centralSize > 0,
              centralSize <= fileSize - centralOffset else { return false }
        let readable = min(centralSize, UInt64(64 * 1024 * 1024))
        handle.seek(toFileOffset: centralOffset)
        let central = [UInt8](handle.readData(ofLength: Int(readable)))
        guard central.count >= 46 else { return false }

        var index = 0
        while index + 46 <= central.count {
            guard le32(central, index) == 0x0201_4B50 else { break }
            let flags = le16(central, index + 8)
            let nameLength = le16(central, index + 28)
            let extraLength = le16(central, index + 30)
            let commentLength = le16(central, index + 32)
            let nameStart = index + 46
            let nameEnd = nameStart + nameLength
            guard nameEnd <= central.count else { break }
            let nameData = Data(central[nameStart..<nameEnd])
            if (flags & 0x0800) == 0, isLikelyLegacy(nameData) {
                return true
            }
            index = nameEnd + extraLength + commentLength
        }
        return false
    }

    // MARK: - 私有

    private static func lastEOCD(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        var index = bytes.count - 22
        while index >= 0 {
            if bytes[index] == 0x50, bytes[index + 1] == 0x4B,
               bytes[index + 2] == 0x05, bytes[index + 3] == 0x06 {
                return index
            }
            index -= 1
        }
        return nil
    }

    private static func isLikelyLegacy(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.contains(where: { $0 >= 0x80 }) else { return false }
        let utf8 = String(data: data, encoding: .utf8)
        guard let gb = String(data: data, encoding: gb18030), containsCJK(gb) else { return false }
        return !(utf8.map(containsCJK) ?? false)
    }

    private static func containsCJK(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0x3000...0x303F, 0xFF00...0xFFEF:
                return true
            default:
                break
            }
        }
        return false
    }

    private static func le16(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset + 2 <= bytes.count else { return 0 }
        return Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
    }

    private static func le32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func le64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        guard offset + 8 <= bytes.count else { return 0 }
        var value: UInt64 = 0
        for index in (0..<8).reversed() {
            value = (value << 8) | UInt64(bytes[offset + index])
        }
        return value
    }
}
