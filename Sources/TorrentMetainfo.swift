import Foundation
import CryptoKit

/// Reads the file list from local .torrent bytes without rewriting the metainfo.
enum TorrentMetainfo {
    static let maximumMetadataBytes = 32 * 1024 * 1024

    enum Preview: Equatable, Sendable {
        case available([TorrentFile])
        case unsupported
    }

    enum ParseError: Error {
        case invalidMetainfo
        case previewUnavailable
    }

    struct Inspection: Sendable {
        let preview: Preview
        let payloadFilenames: [String]

        fileprivate static let unsupported = Inspection(preview: .unsupported, payloadFilenames: [])
    }

    static func preview(_ data: Data) throws -> Preview {
        try inspect(data).preview
    }

    static func inspect(_ data: Data) throws -> Inspection {
        // Limit preview work independently of the ordinary add flow.
        guard data.count <= maximumMetadataBytes else { return Inspection.unsupported }
        do {
            return try data.withUnsafeBytes { bytes in
                var decoder = Decoder(bytes: bytes)
                let value = try decoder.readValue()
                // Transmission ends parsing once the top-level value is complete.
                guard case .dictionary(let root) = value else { throw ParseError.invalidMetainfo }
                let preview: Preview
                do {
                    preview = .available(try decoder.files(in: root))
                } catch ParseError.previewUnavailable {
                    preview = .unsupported
                }
                let filenames = (try? decoder.payloadFilenames(in: root)) ?? []
                return Inspection(preview: preview, payloadFilenames: filenames)
            }
        } catch ParseError.previewUnavailable {
            return Inspection.unsupported
        }
    }

    /// Validate a complete v1 or hybrid file before an unattended add, even
    /// when filename display or exact RPC file indices cannot be previewed.
    static func automaticAddInfoHash(_ data: Data) throws -> String {
        guard data.count <= maximumMetadataBytes else { throw ParseError.previewUnavailable }
        return try data.withUnsafeBytes { bytes in
            var decoder = Decoder(bytes: bytes)
            guard case .dictionary(let root) = try decoder.readValue(),
                  decoder.onlyTrailingWhitespace, let range = decoder.infoRange else {
                throw ParseError.invalidMetainfo
            }
            try decoder.validateAutomaticAdd(root)
            return Insecure.SHA1.hash(data: Data(bytes[range])).map { String(format: "%02x", $0) }.joined()
        }
    }

    private typealias Dictionary = [Data: Entry]

    private struct Entry {
        let value: Value
        let offset: Int
    }

    private enum Value {
        case bytes(Range<Int>)
        case number(Int64)
        case list([Value])
        case dictionary(Dictionary)
    }

    private struct Decoder {
        let bytes: UnsafeRawBufferPointer
        private var offset = 0
        private var nodesRemaining = 100_000
        private(set) var infoRange: Range<Int>?

        init(bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

        private var next: UInt8? { offset == bytes.count ? nil : bytes[offset] }
        var onlyTrailingWhitespace: Bool { bytes[offset...].allSatisfy { $0 == 9 || $0 == 10 || $0 == 13 || $0 == 32 } }

        mutating func readValue(depth: Int = 0) throws -> Value {
            guard depth <= 32, nodesRemaining > 0 else { throw ParseError.previewUnavailable }
            nodesRemaining -= 1
            switch next {
            case 105: // i
                offset += 1
                let start = offset
                if next == 45 { offset += 1 } // -
                guard let byte = next, (48...57).contains(byte) else { throw ParseError.invalidMetainfo }
                while let byte = next, (48...57).contains(byte) { offset += 1 }
                guard next == 101, offset - start <= 20,
                      let number = Int64(String(decoding: bytes[start..<offset], as: UTF8.self)) else {
                    throw ParseError.invalidMetainfo
                }
                offset += 1
                return .number(number)
            case 108: // l
                offset += 1
                var list: [Value] = []
                while next != 101 { list.append(try readValue(depth: depth + 1)) }
                offset += 1
                return .list(list)
            case 100: // d
                offset += 1
                var dictionary: Dictionary = [:]
                while next != 101 {
                    let keyOffset = offset
                    let key = Data(bytes[try readBytes()])
                    guard dictionary[key] == nil else { throw ParseError.invalidMetainfo }
                    let valueStart = offset
                    let value = try readValue(depth: depth + 1)
                    if depth == 0, key == self.key("info") { infoRange = valueStart..<offset }
                    dictionary[key] = Entry(value: value, offset: keyOffset)
                }
                offset += 1
                return .dictionary(dictionary)
            default:
                return .bytes(try readBytes())
            }
        }

        private mutating func readBytes() throws -> Range<Int> {
            let start = offset
            var length = 0
            while let byte = next, (48...57).contains(byte) {
                length = length * 10 + Int(byte - 48)
                guard length <= bytes.count else { throw ParseError.invalidMetainfo }
                offset += 1
            }
            guard offset > start, next == 58 else { throw ParseError.invalidMetainfo } // :
            offset += 1
            guard length <= bytes.count - offset else { throw ParseError.invalidMetainfo }
            let range = offset..<(offset + length)
            offset += length
            return range
        }

        func files(in root: Dictionary) throws -> [TorrentFile] {
            guard case .dictionary(let info) = root[key("info")]?.value else {
                // Transmission <= 3 can store magnet metadata in a .torrent file.
                if case .dictionary(let magnet) = root[key("magnet-info")]?.value,
                   case .bytes(let hash) = magnet[key("info_hash")]?.value, hash.count == 20 {
                    throw ParseError.previewUnavailable
                }
                throw ParseError.invalidMetainfo
            }
            guard case .bytes(let pieces) = info[key("pieces")]?.value else {
                // Transmission 4.x reads hybrid torrents using their v1 list.
                // Leave v2-only metadata to the daemon without guessing indices.
                if case .number(2) = info[key("meta version")]?.value,
                   case .dictionary(let tree) = info[key("file tree")]?.value, !tree.isEmpty {
                    throw ParseError.previewUnavailable
                }
                throw ParseError.invalidMetainfo
            }
            let pieceLength = try validatedPieceLength(in: root, info: info, pieces: pieces)
            let name = try rootName(in: info)
            let files: [TorrentFile]
            if let entry = info[key("files")] {
                guard info[key("length")] == nil, case .list(let items) = entry.value, !items.isEmpty else {
                    throw ParseError.invalidMetainfo
                }
                files = try items.enumerated().map { index, item in
                    guard case .dictionary(let file) = item else { throw ParseError.invalidMetainfo }
                    let parts = try path(in: file)
                    return try makeFile(index: index, path: ([name] + parts).joined(separator: "/"), length: file[key("length")]?.value)
                }
            } else {
                files = [try makeFile(index: 0, path: name, length: info[key("length")]?.value)]
            }
            var total: Int64 = 0
            var paths = Set<String>()
            for file in files {
                let (sum, overflow) = total.addingReportingOverflow(file.length)
                guard !overflow else { throw ParseError.invalidMetainfo }
                total = sum
                guard paths.insert(file.name).inserted else { throw ParseError.previewUnavailable }
            }
            guard (total - 1) / pieceLength + 1 == Int64(pieces.count / 20) else {
                throw ParseError.invalidMetainfo
            }
            for file in files {
                var path = file.name[...]
                while let slash = path.lastIndex(of: "/") {
                    path = path[..<slash]
                    guard !paths.contains(String(path)) else { throw ParseError.previewUnavailable }
                }
            }
            return files
        }

        private func validatedPieceLength(in root: Dictionary, info: Dictionary, pieces: Range<Int>) throws -> Int64 {
            // Transmission recognizes the historical top-level key as well
            // and uses the last integer it encounters in the stream.
            let pieceLengthKey = key("piece length")
            let pieceLengths = [root[pieceLengthKey], info[pieceLengthKey]].compactMap { field -> (offset: Int, value: Int64)? in
                guard let field, case .number(let value) = field.value else { return nil }
                return (field.offset, value)
            }
            guard !pieces.isEmpty, pieces.count.isMultiple(of: 20),
                  let pieceLength = pieceLengths.max(by: { $0.offset < $1.offset })?.value,
                  pieceLength > 0, pieceLength <= UInt32.max else { throw ParseError.invalidMetainfo }
            return pieceLength
        }

        func validateAutomaticAdd(_ root: Dictionary) throws {
            guard case .dictionary(let info) = root[key("info")]?.value,
                  case .bytes(let pieces) = info[key("pieces")]?.value,
                  hasByteString(info[key("name")]?.value) || hasByteString(info[key("name.utf-8")]?.value) else {
                throw ParseError.invalidMetainfo
            }
            let pieceLength = try validatedPieceLength(in: root, info: info, pieces: pieces)
            var total: Int64 = 0
            if let entry = info[key("files")] {
                guard info[key("length")] == nil, case .list(let items) = entry.value, !items.isEmpty else {
                    throw ParseError.invalidMetainfo
                }
                for item in items {
                    guard case .dictionary(let file) = item,
                          case .number(let length) = file[key("length")]?.value, length >= 0 else {
                        throw ParseError.invalidMetainfo
                    }
                    // The daemon resolves the encoding and path aliases. Only
                    // the preview needs to predict its choice and bound tree depth.
                    guard [file[key("path")], file[key("path.utf-8")]].contains(where: { field in
                        guard case .list(let path) = field?.value, !path.isEmpty else { return false }
                        return path.allSatisfy { hasByteString($0) }
                    }) else {
                        throw ParseError.invalidMetainfo
                    }
                    let (sum, overflow) = total.addingReportingOverflow(length)
                    guard !overflow else { throw ParseError.invalidMetainfo }
                    total = sum
                }
            } else if case .number(let length) = info[key("length")]?.value {
                total = length
            }
            guard total > 0, (total - 1) / pieceLength + 1 == Int64(pieces.count / 20) else {
                throw ParseError.invalidMetainfo
            }
        }

        private func hasByteString(_ value: Value?) -> Bool {
            guard case .bytes(let range) = value else { return false }
            return !range.isEmpty
        }

        /// Leaf names have no RPC index dependency. For example, names are
        /// still known when an empty file makes the index preview unavailable.
        /// A partial list could let a lower-priority folder rule win.
        func payloadFilenames(in root: Dictionary) throws -> [String] {
            guard case .dictionary(let info) = root[key("info")]?.value,
                  case .bytes = info[key("pieces")]?.value else { return [] }
            if let entry = info[key("files")] {
                guard info[key("length")] == nil, case .list(let items) = entry.value else { return [] }
                var filenames: [String] = []
                for item in items {
                    guard case .dictionary(let file) = item else { return [] }
                    guard try isPayload(file) else { continue }
                    guard let name = try path(in: file).last else { return [] }
                    filenames.append(name)
                }
                return filenames
            }
            guard try isPayload(info) else { return [] }
            return [try rootName(in: info)]
        }

        private func isPayload(_ file: Dictionary) throws -> Bool {
            if let attribute = file[key("attr")]?.value {
                guard case .bytes(let range) = attribute else { throw ParseError.previewUnavailable }
                // BEP 47 marks padding with the ASCII p flag in any position.
                if bytes[range].contains(UInt8(ascii: "p")) { return false }
            }
            guard case .number(let length) = file[key("length")]?.value, length >= 0 else {
                throw ParseError.invalidMetainfo
            }
            return true
        }

        private func rootName(in info: Dictionary) throws -> String {
            guard let value = rootNameValue(in: info) else { throw ParseError.invalidMetainfo }
            return try component(value)
        }

        private func rootNameValue(in info: Dictionary) -> Value? {
            let name = info[key("name")]
            let utf8 = info[key("name.utf-8")]
            return [name, utf8].compactMap({ $0 }).max(by: { $0.offset < $1.offset })?.value
        }

        private func path(in file: Dictionary) throws -> [String] {
            try pathValues(in: file).map(component)
        }

        private func pathValues(in file: Dictionary) throws -> [Value] {
            let original = file[key("path")]
            let utf8 = file[key("path.utf-8")]
            if let original, let utf8, original.offset > utf8.offset { throw ParseError.previewUnavailable }
            guard case .list(let elements) = (utf8 ?? original)?.value, !elements.isEmpty else {
                throw ParseError.invalidMetainfo
            }
            // Bound tree depth even though path components are encoded as a flat list.
            guard elements.count <= 32 else { throw ParseError.previewUnavailable }
            return elements
        }

        private func component(_ value: Value) throws -> String {
            guard case .bytes(let range) = value, !range.isEmpty else { throw ParseError.invalidMetainfo }
            // Legacy encodings and daemon/platform-dependent path sanitization
            // can change the displayed name. Keep ordinary add available.
            guard range.count <= 255, let name = String(bytes: bytes[range], encoding: .utf8),
                  name == name.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.hasSuffix("."), name.rangeOfCharacter(from: Self.reservedCharacters) == nil else {
                throw ParseError.previewUnavailable
            }
            let stem = name.prefix { $0 != "." }.uppercased()
            guard !Self.reservedNames.contains(stem) else { throw ParseError.previewUnavailable }
            return name
        }

        private func makeFile(index: Int, path: String, length: Value?) throws -> TorrentFile {
            guard case .number(let length) = length, length >= 0 else { throw ParseError.invalidMetainfo }
            // Some Transmission 4.0 versions skip empty files. Do not use
            // indices that could target different files on those daemons.
            guard length > 0, path.utf8.count <= 4096 else { throw ParseError.previewUnavailable }
            return TorrentFile(index: index, name: path, length: length, bytesCompleted: 0,
                               wanted: true, priorityRaw: FilePriority.normal.rawValue)
        }

        private func key(_ name: String) -> Data { Data(name.utf8) }

        private static let reservedCharacters = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        private static let reservedNames: Set<String> = ["CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4",
                                                        "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3",
                                                        "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"]
    }
}
