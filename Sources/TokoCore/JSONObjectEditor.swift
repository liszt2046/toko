import Foundation

/// Changes one top-level value in a JSON object and leaves every other byte
/// alone. Re-encoding the whole file would reorder and reformat settings that
/// people maintain by hand.
struct JSONObjectEditor {
    enum EditError: Error, Equatable { case notAnObject, duplicateKey(String) }

    private struct Member {
        var key: String
        var keyStart: Int
        var value: Range<Int>
    }

    private(set) var bytes: [UInt8]
    private var members: [Member] = []
    private var open = 0
    private var close = 0

    init(_ data: Data) throws {
        bytes = Array(data)
        try parse()
    }

    var data: Data { Data(bytes) }
    var isEmpty: Bool { members.isEmpty }

    func rawValue(_ key: String) throws -> String? {
        guard let index = try index(of: key) else { return nil }
        return String(decoding: bytes[members[index].value], as: UTF8.self)
    }

    mutating func set(_ key: String, raw: String) throws {
        if let index = try index(of: key) {
            bytes.replaceSubrange(members[index].value, with: Array(raw.utf8))
        } else {
            let name = String(decoding: try JSONEncoder().encode(key), as: UTF8.self)
            if let last = members.last {
                let previousEnd = members.count > 1 ? members[members.count - 2].value.upperBound : open + 1
                let gap = bytes[previousEnd..<last.keyStart].filter { Self.isSpace($0) }
                bytes.insert(
                    contentsOf: Array(",".utf8) + gap + Array("\(name): \(raw)".utf8),
                    at: last.value.upperBound
                )
            } else {
                bytes.replaceSubrange((open + 1)..<close, with: Array("\n  \(name): \(raw)\n".utf8))
            }
        }
        try parse()
    }

    mutating func remove(_ key: String) throws {
        guard let index = try index(of: key) else { return }
        if index > 0 {
            bytes.removeSubrange(members[index - 1].value.upperBound..<members[index].value.upperBound)
        } else if members.count > 1 {
            bytes.removeSubrange(members[0].keyStart..<members[1].keyStart)
        } else {
            bytes.removeSubrange((open + 1)..<close)
        }
        try parse()
    }

    private func index(of key: String) throws -> Int? {
        let matches = members.indices.filter { members[$0].key == key }
        guard matches.count < 2 else { throw EditError.duplicateKey(key) }
        return matches.first
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }

    /// Foundation validates the syntax first, so the walk below only has to
    /// find where things start and end.
    private mutating func parse() throws {
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            throw EditError.notAnObject
        }
        members = []
        var position = 0
        func skipSpace() { while position < bytes.count, Self.isSpace(bytes[position]) { position += 1 } }
        func skipString() {
            position += 1
            while position < bytes.count, bytes[position] != UInt8(ascii: "\"") {
                position += bytes[position] == UInt8(ascii: "\\") ? 2 : 1
            }
            position += 1
        }

        skipSpace()
        guard position < bytes.count, bytes[position] == UInt8(ascii: "{") else { throw EditError.notAnObject }
        open = position
        position += 1
        while true {
            skipSpace()
            guard position < bytes.count else { throw EditError.notAnObject }
            if bytes[position] == UInt8(ascii: "}") { break }
            if bytes[position] == UInt8(ascii: ",") { position += 1; continue }

            let keyStart = position
            skipString()
            guard position <= bytes.count,
                  let key = try? JSONDecoder().decode(String.self, from: Data(bytes[keyStart..<position]))
            else { throw EditError.notAnObject }
            skipSpace()
            position += 1 // the colon
            skipSpace()

            let valueStart = position
            var depth = 0
            scan: while position < bytes.count {
                switch bytes[position] {
                case UInt8(ascii: "\""):
                    skipString()
                    continue scan
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    if depth == 0 { break scan }
                    depth -= 1
                case UInt8(ascii: ","):
                    if depth == 0 { break scan }
                default:
                    break
                }
                position += 1
            }
            var valueEnd = position
            while valueEnd > valueStart, Self.isSpace(bytes[valueEnd - 1]) { valueEnd -= 1 }
            members.append(Member(key: key, keyStart: keyStart, value: valueStart..<valueEnd))
        }
        close = position
    }
}
