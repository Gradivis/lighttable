import Foundation

/// One line of the audit trail. Arguments are redacted before they get here; the token is never included.
public struct AuditEntry: Codable, Equatable, Sendable {
    public let time: Date
    /// The tool invoked, or the meta call (`verify_connection`, `search_tools`, ...), or `-` when refused before a request was read.
    public let tool: String
    public let arguments: JSON
    /// `ok`, `needs_confirmation`, or the error code (`token_refused`, `peer_refused`, `switch_off`, `unknown_tool`, ...).
    public let resultCode: String

    public init(time: Date = Date(), tool: String, arguments: JSON, resultCode: String) {
        self.time = time
        self.tool = tool
        self.arguments = arguments
        self.resultCode = resultCode
    }
}

public protocol AuditLog: AnyObject, Sendable {
    func record(_ entry: AuditEntry)
}

/// Appends one JSON line per entry to a 0600 file, which the host's audit view can read back with `entries()`.
/// When the next line would take the file past `maxBytes` it is rotated (`x.jsonl` → `x.jsonl.1` → `x.jsonl.2` ...),
/// keeping at most `keptFiles` files in all, so the trail never grows past about `maxBytes * keptFiles`.
public final class JSONLinesAuditLog: AuditLog, @unchecked Sendable {
    public let fileURL: URL
    public let maxBytes: Int
    public let keptFiles: Int
    private let lock = NSLock()

    public init(fileURL: URL, maxBytes: Int = 1 << 20, keptFiles: Int = 3) {
        self.fileURL = fileURL
        self.maxBytes = maxBytes
        self.keptFiles = max(1, keptFiles)
    }

    public func record(_ entry: AuditEntry) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        if lstat(fileURL.path, &info) == 0, Int(info.st_size) + line.count > maxBytes { rotate() }
        let fd = open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        line.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
    }

    /// Oldest first, across the rotated files. A line that does not decode (a torn write, a hand edit) is skipped.
    public func entries() throws -> [AuditEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return generationURLs.reversed().flatMap { url -> [AuditEntry] in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap { try? decoder.decode(AuditEntry.self, from: Data($0.utf8)) }
        }
    }

    /// The live file first, then `.1`, `.2`, ...
    private var generationURLs: [URL] {
        [fileURL] + (1..<keptFiles).map { URL(fileURLWithPath: fileURL.path + ".\($0)") }
    }

    private func rotate() {
        let urls = generationURLs
        guard urls.count > 1 else { unlink(fileURL.path); return }
        for index in stride(from: urls.count - 1, to: 0, by: -1) {
            rename(urls[index - 1].path, urls[index].path)
        }
    }
}
