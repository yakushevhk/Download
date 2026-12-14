import Foundation

public struct TorrentFileInfo: Hashable, Sendable {
    public var path: String
    public var size: Int64

    public init(path: String, size: Int64) {
        self.path = path
        self.size = size
    }
}

public struct TorrentMetadata: Hashable, Sendable {
    public var name: String
    public var files: [TorrentFileInfo]
    public var totalSize: Int64

    public init(name: String, files: [TorrentFileInfo]) {
        self.name = name
        self.files = files
        self.totalSize = files.reduce(0) { $0 + $1.size }
    }

    public func size(forFileIndices indices: [Int]?) -> Int64 {
        guard let indices else { return totalSize }
        return indices.reduce(Int64(0)) { partial, index in
            guard files.indices.contains(index) else { return partial }
            return partial + files[index].size
        }
    }
}

public enum TorrentMetadataError: Error {
    case invalidTorrent
}

public enum TorrentMetadataParser {
    public static func parse(fileAt url: URL) throws -> TorrentMetadata {
        try parse(data: Data(contentsOf: url))
    }

    public static func parse(data: Data) throws -> TorrentMetadata {
        var parser = BencodeParser(data: data)
        guard let root = try parser.parseValue().dictionaryValue,
              let info = root["info"]?.dictionaryValue else {
            throw TorrentMetadataError.invalidTorrent
        }
        let name = sanitizedPath(info["name"]?.stringValue ?? "torrent", fallback: "torrent")
        var files: [TorrentFileInfo] = []

        if let list = info["files"]?.arrayValue {
            for file in list {
                guard let dictionary = file.dictionaryValue,
                      let length = dictionary["length"]?.integerValue else { continue }
                let components = dictionary["path"]?.arrayValue?.compactMap(\.stringValue) ?? []
                let rawPath = components.joined(separator: "/")
                let path = components.isEmpty ? name : sanitizedPath(rawPath, fallback: "_")
                files.append(TorrentFileInfo(path: path, size: length))
            }
        } else if let length = info["length"]?.integerValue {
            files.append(TorrentFileInfo(path: name, size: length))
        }

        guard !files.isEmpty else { throw TorrentMetadataError.invalidTorrent }
        return TorrentMetadata(name: name, files: files)
    }

    private static func sanitizedPath(_ rawValue: String, fallback: String) -> String {
        let components = rawValue
            .split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .map(String.init)
            .map(sanitizedComponent)
            .filter { !$0.isEmpty }
        return components.isEmpty ? fallback : components.joined(separator: "/")
    }

    private static func sanitizedComponent(_ rawValue: String) -> String {
        let value = String(rawValue.map { character in
            let isControl = character.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
            if isControl || character == "/" || character == "\\" { return "_" }
            return character
        })
        if value.isEmpty { return "" }
        if value.allSatisfy({ $0 == "." }) {
            return String(repeating: "_", count: value.count)
        }
        return value
    }
}

private indirect enum BencodeValue {
    case bytes(Data)
    case integer(Int64)
    case list([BencodeValue])
    case dictionary([String: BencodeValue])

    var stringValue: String? {
        guard case .bytes(let data) = self else { return nil }
        return String(data: data, encoding: .utf8)
    }

    var integerValue: Int64? {
        guard case .integer(let value) = self else { return nil }
        return value
    }

    var arrayValue: [BencodeValue]? {
        guard case .list(let value) = self else { return nil }
        return value
    }

    var dictionaryValue: [String: BencodeValue]? {
        guard case .dictionary(let value) = self else { return nil }
        return value
    }
}

private struct BencodeParser {
    let data: Data
    var index: Data.Index

    init(data: Data) {
        self.data = data
        self.index = data.startIndex
    }

    mutating func parseValue() throws -> BencodeValue {
        guard index < data.endIndex else { throw TorrentMetadataError.invalidTorrent }
        switch data[index] {
        case UInt8(ascii: "i"):
            return .integer(try parseInteger())
        case UInt8(ascii: "l"):
            index = data.index(after: index)
            var values: [BencodeValue] = []
            while try consumeEnd() == false {
                values.append(try parseValue())
            }
            return .list(values)
        case UInt8(ascii: "d"):
            index = data.index(after: index)
            var dictionary: [String: BencodeValue] = [:]
            while try consumeEnd() == false {
                let keyData = try parseByteString()
                guard let key = String(data: keyData, encoding: .utf8) else {
                    throw TorrentMetadataError.invalidTorrent
                }
                dictionary[key] = try parseValue()
            }
            return .dictionary(dictionary)
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            return .bytes(try parseByteString())
        default:
            throw TorrentMetadataError.invalidTorrent
        }
    }

    private mutating func parseInteger() throws -> Int64 {
        guard data[index] == UInt8(ascii: "i") else { throw TorrentMetadataError.invalidTorrent }
        index = data.index(after: index)
        guard let end = data[index...].firstIndex(of: UInt8(ascii: "e")) else { throw TorrentMetadataError.invalidTorrent }
        guard let value = Int64(String(decoding: data[index..<end], as: UTF8.self)) else { throw TorrentMetadataError.invalidTorrent }
        index = data.index(after: end)
        return value
    }

    private mutating func parseByteString() throws -> Data {
        var lengthText = ""
        while index < data.endIndex, data[index] >= UInt8(ascii: "0"), data[index] <= UInt8(ascii: "9") {
            lengthText.append(Character(UnicodeScalar(data[index])))
            index = data.index(after: index)
        }
        guard index < data.endIndex, data[index] == UInt8(ascii: ":"), let length = Int(lengthText), length >= 0 else {
            throw TorrentMetadataError.invalidTorrent
        }
        index = data.index(after: index)
        guard let end = data.index(index, offsetBy: length, limitedBy: data.endIndex), end <= data.endIndex else {
            throw TorrentMetadataError.invalidTorrent
        }
        let value = data[index..<end]
        index = end
        return Data(value)
    }

    private mutating func consumeEnd() throws -> Bool {
        guard index < data.endIndex else { throw TorrentMetadataError.invalidTorrent }
        if data[index] == UInt8(ascii: "e") {
            index = data.index(after: index)
            return true
        }
        return false
    }
}
