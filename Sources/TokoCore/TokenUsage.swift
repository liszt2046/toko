import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct TokenCount: Equatable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheWrite = 0
    public var cacheRead = 0

    public init(input: Int = 0, output: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
    }

    public var total: Int { input + output + cacheWrite + cacheRead }

    static func + (a: TokenCount, b: TokenCount) -> TokenCount {
        TokenCount(
            input: a.input + b.input, output: a.output + b.output,
            cacheWrite: a.cacheWrite + b.cacheWrite, cacheRead: a.cacheRead + b.cacheRead
        )
    }
}

/// Tokens used by Claude Code on this Mac. Calendar days in the user's time
/// zone; the week and the month include today.
public struct TokenUsage: Equatable, Sendable {
    public var today = TokenCount()
    public var last7Days = TokenCount()
    public var last30Days = TokenCount()
    public init() {}
}

/// Adds up the token counts in Claude Code's local session files.
///
/// The format of those files is not a documented interface, so lines that
/// don't look as expected are skipped.
public actor TranscriptScanner {
    struct Entry { var key: String; var date: Date; var tokens: TokenCount }

    private struct CachedFile {
        var offset: UInt64
        var entries: [Entry]
    }

    private var cache: [String: CachedFile] = [:]
    /// For tests, which check that nothing is read twice.
    private(set) var bytesRead = 0

    public init() {}

    public func usage(in projects: URL, now: Date = Date(), calendar: Calendar = .current) -> TokenUsage {
        let today = calendar.startOfDay(for: now)
        guard let week = calendar.date(byAdding: .day, value: -6, to: today),
              let month = calendar.date(byAdding: .day, value: -29, to: today)
        else { return TokenUsage() }

        // Resumed sessions copy earlier messages into a new file, and one
        // message can span several lines, so each message counts once.
        var messages: [String: Entry] = [:]
        var seen: Set<String> = []
        for file in Self.sessionFiles(in: projects, modifiedSince: month) {
            seen.insert(file.path)
            for entry in entries(of: file) where entry.date >= month && entry.date <= now {
                if let known = messages[entry.key], known.tokens.total >= entry.tokens.total { continue }
                messages[entry.key] = entry
            }
        }
        cache = cache.filter { seen.contains($0.key) }

        var usage = TokenUsage()
        for entry in messages.values {
            usage.last30Days = usage.last30Days + entry.tokens
            if entry.date >= week { usage.last7Days = usage.last7Days + entry.tokens }
            if entry.date >= today { usage.today = usage.today + entry.tokens }
        }
        return usage
    }

    private static func sessionFiles(in folder: URL, modifiedSince cutoff: Date) -> [URL] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys)
        ) else { return [] }
        return walker.compactMap { item in
            guard let url = item as? URL, url.pathExtension == "jsonl",
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified >= cutoff
            else { return nil }
            return url
        }
    }

    /// Session files only grow, so each scan reads just the new part.
    private func entries(of file: URL) -> [Entry] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0

        var cached = cache[file.path] ?? CachedFile(offset: 0, entries: [])
        if size < cached.offset { cached = CachedFile(offset: 0, entries: []) }
        guard size > cached.offset, (try? handle.seek(toOffset: cached.offset)) != nil else {
            return cached.entries
        }

        var pending = Data()
        var reachedEnd = false
        while !reachedEnd {
            // On Apple platforms each chunk would otherwise stay in memory
            // until the whole scan is over.
            releasingMemory {
                guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else {
                    reachedEnd = true
                    return
                }
                bytesRead += chunk.count
                // Only the new part can hold a line end that wasn't seen before.
                guard let end = chunk.lastIndex(of: 0x0A) else {
                    pending.append(chunk)
                    return
                }
                pending.append(chunk[chunk.startIndex...end])
                Self.forEachLine(in: pending) { line in
                    if let entry = Self.parse(line) { cached.entries.append(entry) }
                }
                cached.offset += UInt64(pending.count)
                // The last line may still be being written: leave it for next time.
                pending = Data(chunk[chunk.index(after: end)...])
            }
        }
        cache[file.path] = cached
        return cached.entries
    }

    private func releasingMemory(_ body: () -> Void) {
        #if canImport(Darwin)
        autoreleasepool { body() }
        #else
        body()
        #endif
    }

    /// `memchr` rather than `Data.split`, which looks at one byte at a time.
    private static func forEachLine(in data: Data, _ body: (Data) -> Void) {
        data.withUnsafeBytes { bytes in
            guard var start = bytes.baseAddress else { return }
            let end = start + bytes.count
            while start < end, let newline = memchr(start, 0x0A, end - start) {
                let line = UnsafeRawPointer(newline)
                if line > start {
                    body(Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: start), count: line - start, deallocator: .none))
                }
                start = line + 1
            }
        }
    }

    private struct Line: Decodable {
        struct Message: Decodable {
            struct Usage: Decodable {
                var input_tokens: Int?
                var output_tokens: Int?
                var cache_creation_input_tokens: Int?
                var cache_read_input_tokens: Int?
            }
            var id: String?
            var usage: Usage?
        }
        var type: String
        var timestamp: String
        var requestId: String?
        var uuid: String?
        var message: Message?
    }

    private static let marker = Data("\"usage\"".utf8)

    static func parse(_ line: Data) -> Entry? {
        // Most lines are not responses. Skip those without decoding them.
        guard line.range(of: marker) != nil,
              let decoded = try? JSONDecoder().decode(Line.self, from: Data(line)),
              decoded.type == "assistant",
              let usage = decoded.message?.usage,
              let date = Self.date(decoded.timestamp),
              let id = decoded.message?.id ?? decoded.uuid
        else { return nil }
        return Entry(
            key: id + "|" + (decoded.requestId ?? ""),
            date: date,
            tokens: TokenCount(
                input: max(0, usage.input_tokens ?? 0),
                output: max(0, usage.output_tokens ?? 0),
                cacheWrite: max(0, usage.cache_creation_input_tokens ?? 0),
                cacheRead: max(0, usage.cache_read_input_tokens ?? 0)
            )
        )
    }

    private static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }
}
