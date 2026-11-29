import Foundation

public enum MCPReadAccess: String, Codable, Equatable, Sendable {
    case readable, missingLedger, permissionDenied, unreadable, unreachable

    /// Read the database through a read-only connection. The regular store may apply pending iPhone entries on load.
    public static func checkLedger(at url: URL) -> Self {
        do {
            try FileHandle(forReadingFrom: url).close()
            if url.pathExtension.lowercased() == "json" {
                _ = try JSONFileLedgerStore(url: url).load()
                return .readable
            }
            #if canImport(SQLite3)
            let db = try SQLiteDB(url: url, readOnly: true, allowCreate: false)
            guard try !db.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'transactions'").isEmpty else {
                return .unreadable
            }
            _ = try db.query("SELECT id FROM transactions LIMIT 1")
            return .readable
            #else
            return .unreadable
            #endif
        } catch {
            if isPermissionError(error) { return .permissionDenied }
            let info = error as NSError
            if info.domain == NSCocoaErrorDomain,
               [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(info.code) { return .missingLedger }
            return .unreadable
        }
    }

    public static func isPermissionError(_ error: Error) -> Bool {
        let info = error as NSError
        if info.domain == NSCocoaErrorDomain, [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(info.code) { return true }
        if info.domain == NSPOSIXErrorDomain, [Int(EACCES), Int(EPERM)].contains(info.code) { return true }
        let description = (info.userInfo[NSLocalizedDescriptionKey] as? String ?? info.localizedDescription).lowercased()
        return ["authorization denied", "permission denied", "operation not permitted", "not authorized"].contains(where: description.contains)
    }
}

/// One record per known AI tool. Only the result and time are stored. Separate files let different tools report independently.
public struct MCPClientActivity: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case handshake, succeeded, failed, permissionDenied
    }

    public let outcome: Outcome
    public let time: Date

    public static var directory: URL {
        LedgerStores.appSupportFolder.appendingPathComponent("mcp-activity", isDirectory: true)
    }

    public static func latest(for app: AIApp, directory source: URL = directory) -> Self? {
        let url = source.appendingPathComponent(app.rawValue + ".json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    public static func record(client: String, outcome: Outcome, at time: Date = Date(), directory target: URL = directory) {
        guard ProcessInfo.processInfo.environment["XIAXIA_SELFTEST"] != "1",
              let app = AIApp.from(clientName: client) else { return }
        let entry = Self(outcome: outcome, time: time)
        guard let data = try? JSONEncoder().encode(entry) else { return }
        let file = target.appendingPathComponent(app.rawValue + ".json")
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try? withLedgerFileLock(at: file) {
            if let previous = latest(for: app, directory: target), previous.time > time { return }
            try data.write(to: file, options: .atomic)
        }
    }
}
