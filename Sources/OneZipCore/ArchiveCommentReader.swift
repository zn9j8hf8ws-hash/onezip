import Foundation

/// 从原始压缩包文件里读取压缩包注释（只读、不做任何修改）。
/// 支持 ZIP / ZIP64（EOCD 注释字段）与 RAR5（CMT 服务块）。
public enum ArchiveCommentReader {
    public static func read(from url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        let ext = url.pathExtension.lowercased()
        let raw: Data?
        switch ext {
        case "zip", "zipx", "jar", "apk", "war":
            raw = zipComment(from: handle)
        case "rar":
            raw = rar5Comment(from: handle)
        default:
            raw = nil
        }
        guard let raw, !raw.isEmpty else { return nil }
        let text = decode(raw)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func decode(_ data: Data) -> String {
        if let value = String(data: data, encoding: .utf8), !value.isEmpty {
            return value
        }
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        if let value = String(data: data, encoding: gb18030), !value.isEmpty {
            return value
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func zipComment(from handle: FileHandle) -> Data? {
        let fileSize = handle.seekToEndOfFile()
        guard fileSize > 22 else { return nil }
        let windowSize = min(fileSize, 65_557)
        handle.seek(toFileOffset: fileSize - windowSize)
        guard let window = try? handle.read(upToCount: Int(windowSize)),
              window.count >= 22 else {
            return nil
        }
        let bytes = [UInt8](window)
        var index = bytes.count - 22
        while index >= 0 {
            if bytes[index] == 0x50,
               bytes[index + 1] == 0x4b,
               bytes[index + 2] == 0x05,
               bytes[index + 3] == 0x06 {
                let length = Int(bytes[index + 20]) | (Int(bytes[index + 21]) << 8)
                let commentStart = index + 22
                if commentStart + length == bytes.count {
                    return Data(bytes[commentStart..<(commentStart + length)])
                }
            }
            index -= 1
        }
        return nil
    }

    private static func rar5Comment(from handle: FileHandle) -> Data? {
        handle.seek(toFileOffset: 0)
        guard let data = try? handle.read(upToCount: 256 * 1024),
              data.count > 8 else {
            return nil
        }
        let bytes = [UInt8](data)
        let signature: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]
        guard Array(bytes.prefix(8)) == signature else { return nil }
        var offset = 8
        while offset + 4 <= bytes.count {
            offset += 4 // HEAD_CRC
            guard let (headerSize, bodyStart) = vint(bytes, offset),
                  headerSize > 0,
                  headerSize <= UInt64(bytes.count - bodyStart) else {
                return nil
            }
            guard let (type, p1) = vint(bytes, bodyStart),
                  let (flags, p2) = vint(bytes, p1) else {
                return nil
            }
            var cursor = p2
            if flags & 0x0001 != 0 {
                guard let (_, next) = vint(bytes, cursor) else { return nil }
                cursor = next
            }
            var dataSize = 0
            if flags & 0x0002 != 0 {
                guard let (size, next) = vint(bytes, cursor) else { return nil }
                dataSize = Int(size)
                cursor = next
            }
            let bodyEnd = bodyStart + Int(headerSize)
            if type == 3 {
                guard let (nameSize, nameStart) = vint(bytes, cursor) else {
                    return nil
                }
                let nameEnd = nameStart + Int(nameSize)
                if nameEnd <= bytes.count {
                    let name = String(
                        decoding: bytes[nameStart..<nameEnd],
                        as: UTF8.self
                    )
                    if name == "CMT", dataSize > 0, bodyEnd + dataSize <= bytes.count {
                        return Data(bytes[bodyEnd..<(bodyEnd + dataSize)])
                    }
                }
            }
            if type == 5 { return nil }
            offset = bodyEnd + dataSize
        }
        return nil
    }

    /// RAR5 变长整数：每 7 位一组，最高位为续位。
    private static func vint(
        _ bytes: [UInt8],
        _ start: Int
    ) -> (UInt64, Int)? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        var index = start
        while index < bytes.count, shift < 64 {
            let byte = bytes[index]
            value |= UInt64(byte & 0x7F) << shift
            index += 1
            if byte & 0x80 == 0 {
                return (value, index)
            }
            shift += 7
        }
        return nil
    }
}