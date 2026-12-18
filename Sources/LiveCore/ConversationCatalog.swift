import Foundation
import SQLite3

/// Reads only Codex's local conversation-name metadata. The index supplies regular
/// desktop conversations; the read-only state table also includes named subagents.
final class ConversationCatalog {
    private struct Stamp: Equatable {
        let modified: Date?
        let size: Int?
        static func of(_ url: URL) -> Stamp? {
            guard let values = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
            return Stamp(modified: values[.modificationDate] as? Date, size: (values[.size] as? NSNumber)?.intValue)
        }
    }
    private struct IndexRecord: Decodable {
        let id: String
        let thread_name: String
        let updated_at: String?
    }

    private let home: URL
    private var indexStamp: Stamp?
    private var database: URL?
    private var databaseStamp: Stamp?
    private var walStamp: Stamp?
    private var indexedNames: [String: String] = [:]
    private var databaseNames: [String: String] = [:]
    private var previousNames: [String: String]?
    private var refreshCount = 0

    init(home: URL) { self.home = home }

    /// Returns a snapshot only when the title map changes.
    func refresh() -> [String: String]? {
        let index = home.appendingPathComponent("session_index.jsonl")
        if let stamp = Stamp.of(index), stamp != indexStamp, let contents = try? Data(contentsOf: index) {
            indexedNames = Self.decodeIndex(contents)
            indexStamp = stamp
        }
        if database == nil || refreshCount % 30 == 0 || database.map({ Stamp.of($0) == nil }) == true {
            let latest = latestStateDatabase()
            if latest != database {
                database = latest
                databaseStamp = nil
                walStamp = nil
                databaseNames = [:]
            }
        }
        refreshCount += 1
        if let database {
            let main = Stamp.of(database)
            let wal = Stamp.of(URL(fileURLWithPath: database.path + "-wal"))
            if main != databaseStamp || wal != walStamp {
                if let names = readDatabaseNames(database) {
                    databaseNames = names
                    databaseStamp = main
                    walStamp = wal
                }
            }
        }
        // The local state table stores the user-visible name, not its unrelated first-message title.
        let names = indexedNames.merging(databaseNames) { _, current in current }
        guard previousNames != names else { return nil }
        previousNames = names
        return names
    }

    static func decodeIndex(_ contents: Data) -> [String: String] {
        let decoder = JSONDecoder()
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var result: [String: (name: String, date: Date?)] = [:]
        for line in contents.split(separator: 10) {
            guard let record = try? decoder.decode(IndexRecord.self, from: Data(line)) else { continue }
            let date = record.updated_at.flatMap(timestamp.date(from:))
            if let old = result[record.id]?.date, let date, old > date { continue }
            result[record.id] = (record.thread_name.trimmingCharacters(in: .whitespacesAndNewlines), date)
        }
        return result.compactMapValues { $0.name.isEmpty ? nil : $0.name }
    }

    private func latestStateDatabase() -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> (URL, Int)? in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "sqlite", name.hasPrefix("state_"), let version = Int(name.dropFirst(6)) else { return nil }
            return (url, version)
        }.max { $0.1 < $1.1 }?.0
    }

    private func readDatabaseNames(_ url: URL) -> [String: String]? {
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard status == SQLITE_OK, let handle else { return nil }
        sqlite3_busy_timeout(handle, 80)
        var statement: OpaquePointer?
        let query = "SELECT id, name FROM threads WHERE name IS NOT NULL AND length(trim(name)) > 0"
        guard sqlite3_prepare_v2(handle, query, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        var names: [String: String] = [:]
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return names }
            guard step == SQLITE_ROW else { return nil }
            guard let rawID = sqlite3_column_text(statement, 0), let rawName = sqlite3_column_text(statement, 1) else { continue }
            let name = String(cString: rawName).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { names[String(cString: rawID)] = name }
        }
    }
}
