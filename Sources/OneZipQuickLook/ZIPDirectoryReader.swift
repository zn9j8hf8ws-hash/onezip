import CoreFoundation
import Foundation

struct ZIPDirectoryEntry {
    let name: String
    let isDirectory: Bool
    let compressedSize: Int64
    let uncompressedSize: Int64
}

enum ZIPDirectoryReader {
    static func read(url: URL) throws -> [ZIPDirectoryEntry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        let tailLength = min(fileSize, 65_557)
        try handle.seek(toOffset: fileSize - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
        guard let eocdOffset = lastSignature(
            Data([0x50, 0x4B, 0x05, 0x06]),
            in: tail
        ) else {
            throw ZIPError.invalidArchive
        }

        var totalEntries = Int(readUInt16(tail, at: eocdOffset + 10))
        var centralDirectorySize = Int64(readUInt32(tail, at: eocdOffset + 12))
        var centralDirectoryOffset = Int64(readUInt32(tail, at: eocdOffset + 16))

        if totalEntries == 0xFFFF
            || centralDirectorySize == 0xFFFF_FFFF
            || centralDirectoryOffset == 0xFFFF_FFFF {
            let zip64 = try readZip64EndRecord(
                handle: handle,
                eocdAbsoluteOffset: Int64(fileSize - tailLength) + Int64(eocdOffset)
            )
            totalEntries = zip64.entries
            centralDirectorySize = zip64.directorySize
            centralDirectoryOffset = zip64.directoryOffset
        }

        guard centralDirectorySize >= 0,
              centralDirectorySize <= 128 * 1024 * 1024,
              centralDirectoryOffset >= 0,
              centralDirectoryOffset + centralDirectorySize <= fileSize else {
            throw ZIPError.invalidArchive
        }

        try handle.seek(toOffset: UInt64(centralDirectoryOffset))
        let directory = try handle.read(upToCount: Int(centralDirectorySize)) ?? Data()
        return try parseCentralDirectory(directory, expectedEntries: totalEntries)
    }

    private static func readZip64EndRecord(
        handle: FileHandle,
        eocdAbsoluteOffset: Int64
    ) throws -> (entries: Int, directorySize: Int64, directoryOffset: Int64) {
        let locatorOffset = eocdAbsoluteOffset - 20
        guard locatorOffset >= 0 else { throw ZIPError.invalidArchive }
        try handle.seek(toOffset: UInt64(locatorOffset))
        let locator = try handle.read(upToCount: 20) ?? Data()
        guard readUInt32(locator, at: 0) == 0x0706_4B50 else {
            throw ZIPError.invalidArchive
        }
        let recordOffset = readUInt64(locator, at: 8)
        try handle.seek(toOffset: recordOffset)
        let record = try handle.read(upToCount: 56) ?? Data()
        guard readUInt32(record, at: 0) == 0x0606_4B50 else {
            throw ZIPError.invalidArchive
        }
        return (
            entries: Int(readUInt64(record, at: 32)),
            directorySize: Int64(readUInt64(record, at: 40)),
            directoryOffset: Int64(readUInt64(record, at: 48))
        )
    }

    private static func parseCentralDirectory(
        _ data: Data,
        expectedEntries: Int
    ) throws -> [ZIPDirectoryEntry] {
        var entries: [ZIPDirectoryEntry] = []
        var offset = 0
        while offset + 46 <= data.count, entries.count < expectedEntries {
            guard readUInt32(data, at: offset) == 0x0201_4B50 else {
                throw ZIPError.invalidArchive
            }
            let flags = readUInt16(data, at: offset + 8)
            var compressedSize = Int64(readUInt32(data, at: offset + 20))
            var uncompressedSize = Int64(readUInt32(data, at: offset + 24))
            let nameLength = Int(readUInt16(data, at: offset + 28))
            let extraLength = Int(readUInt16(data, at: offset + 30))
            let commentLength = Int(readUInt16(data, at: offset + 32))
            let nameStart = offset + 46
            let extraStart = nameStart + nameLength
            let nextOffset = extraStart + extraLength + commentLength
            guard nextOffset <= data.count else {
                throw ZIPError.invalidArchive
            }

            let nameData = data.subdata(in: nameStart..<extraStart)
            let name = decodeName(nameData, isUTF8: flags & 0x0800 != 0)

            if compressedSize == 0xFFFF_FFFF || uncompressedSize == 0xFFFF_FFFF {
                let extra = data.subdata(in: extraStart..<(extraStart + extraLength))
                let zip64Values = parseZip64Extra(extra)
                if uncompressedSize == 0xFFFF_FFFF, let value = zip64Values.uncompressed {
                    uncompressedSize = value
                }
                if compressedSize == 0xFFFF_FFFF, let value = zip64Values.compressed {
                    compressedSize = value
                }
            }

            entries.append(
                ZIPDirectoryEntry(
                    name: name,
                    isDirectory: name.hasSuffix("/"),
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize
                )
            )
            offset = nextOffset
        }
        return entries
    }

    private static func decodeName(_ data: Data, isUTF8: Bool) -> String {
        if isUTF8, let value = String(data: data, encoding: .utf8) {
            return value
        }
        let encodings: [String.Encoding] = [
            .utf8,
            String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                )
            ),
            String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.big5.rawValue)
                )
            ),
            .shiftJIS,
            .isoLatin1
        ]
        for encoding in encodings {
            if let value = String(data: data, encoding: encoding) {
                return value
            }
        }
        return "?"
    }

    private static func parseZip64Extra(
        _ data: Data
    ) -> (uncompressed: Int64?, compressed: Int64?) {
        var offset = 0
        while offset + 4 <= data.count {
            let identifier = readUInt16(data, at: offset)
            let length = Int(readUInt16(data, at: offset + 2))
            let valueStart = offset + 4
            guard valueStart + length <= data.count else { break }
            if identifier == 0x0001 {
                var valueOffset = valueStart
                var uncompressed: Int64?
                var compressed: Int64?
                if valueOffset + 8 <= valueStart + length {
                    uncompressed = Int64(readUInt64(data, at: valueOffset))
                    valueOffset += 8
                }
                if valueOffset + 8 <= valueStart + length {
                    compressed = Int64(readUInt64(data, at: valueOffset))
                }
                return (uncompressed, compressed)
            }
            offset = valueStart + length
        }
        return (nil, nil)
    }

    private static func lastSignature(_ signature: Data, in data: Data) -> Int? {
        guard data.count >= signature.count else { return nil }
        var index = data.count - signature.count
        while index >= 0 {
            if data.subdata(in: index..<(index + signature.count)) == signature {
                return index
            }
            index -= 1
        }
        return nil
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        return data.withUnsafeBytes {
            UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        }
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        return data.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        guard offset + 8 <= data.count else { return 0 }
        return data.withUnsafeBytes {
            UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
        }
    }

    enum ZIPError: Error {
        case invalidArchive
    }
}
