import Foundation
import OSLog
import SQLite3
import Testing
@testable import MealPlan

@Suite(.serialized)
struct StoreUUIDRepairTests {
    private let logger = Logger(subsystem: "MealPlanTests", category: "uuid-repair")

    @Test func healthyPreflightDoesNotAcquireWriteTransaction() throws {
        let (url, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let outcome = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)

        #expect(outcome == .healthy)
        #expect(!outcome.didAcquireWriteTransaction)
    }

    @Test func repairsLegacyNullUUIDsAndRepeatedLaunchIsReadOnly() throws {
        let (url, directory) = try makeStore(nullRows: 3)
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)
        let second = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)

        #expect(first == .repaired(rows: 3))
        #expect(first.didAcquireWriteTransaction)
        #expect(second == .healthy)
        #expect(!second.didAcquireWriteTransaction)
        #expect(try uuidCount(in: url, where: "IS NULL") == 0)
        #expect(try uuidCount(in: url, where: "IS NOT NULL") == 3)
    }

    @Test func concurrentWriterDoesNotMakeHealthyPreflightWaitForWriteLock() throws {
        let (url, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try open(url)
        defer { sqlite3_close(writer) }
        #expect(sqlite3_exec(writer, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)

        let started = ContinuousClock.now
        let outcome = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)
        let duration = started.duration(to: .now)

        #expect(outcome == .healthy)
        #expect(!outcome.didAcquireWriteTransaction)
        #expect(duration < .seconds(1))
        #expect(sqlite3_exec(writer, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
    }

    @Test func interruptedWriteCanBeRetriedWithoutLosingLegacyRows() throws {
        let (url, directory) = try makeStore(nullRows: 2)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try open(url)
        #expect(sqlite3_exec(writer, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(writer, "UPDATE ZDish SET ZUUID = randomblob(16)", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(writer, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(writer)

        let retry = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)
        #expect(retry == .repaired(rows: 2))
        #expect(try uuidCount(in: url, where: "IS NULL") == 0)
    }

    @Test func committedWALRowsSurviveRecoveryAndUUIDRepair() throws {
        let (url, directory) = try makeStoreWithCommittedWALRow()
        defer { try? FileManager.default.removeItem(at: directory) }

        let outcome = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)

        #expect(outcome == .repaired(rows: 1))
        #expect(try uuidCount(in: url, where: "IS NULL") == 0)
        #expect(try uuidCount(in: url, where: "IS NOT NULL") == 2)
        #expect(try payloads(in: url) == ["committed-before-launch", "committed-before-launch"])
    }

    @Test func legacyStoreContentionIsBoundedAndRelaunchRepairsIt() throws {
        let (url, directory) = try makeStore(nullRows: 1)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try open(url)
        #expect(sqlite3_exec(writer, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)

        let started = ContinuousClock.now
        let contended = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)
        let duration = started.duration(to: .now)
        #expect(duration < .seconds(2))
        guard case .contended = contended else {
            sqlite3_exec(writer, "ROLLBACK", nil, nil, nil)
            sqlite3_close(writer)
            Issue.record("Expected the UUID repair write transaction to report contention")
            return
        }

        #expect(sqlite3_exec(writer, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(writer)
        #expect(StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger) == .repaired(rows: 1))
        #expect(try uuidCount(in: url, where: "IS NULL") == 0)
    }

    /// #183: a WAL-mode store without its `-wal` (as left by a restore or a
    /// device transfer) opens read-only, then fails the first query with
    /// SQLITE_CANTOPEN. The sidecar recheck must open it without changing it.
    @Test func walModeStoreWithoutSidecarsPassesPreflightUnchanged() throws {
        let (url, directory) = try makeWALStoreWithoutSidecars(nullRows: 0, rows: 3)
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = try Data(contentsOf: url)

        let outcome = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)

        #expect(outcome == .healthy)
        #expect(!outcome.didAcquireWriteTransaction)
        #expect(try Data(contentsOf: url) == before)
        #expect(try uuidCount(in: url, where: "IS NOT NULL") == 3)
    }

    @Test func walModeStoreWithoutSidecarsStillRepairsNullUUIDs() throws {
        let (url, directory) = try makeWALStoreWithoutSidecars(nullRows: 2, rows: 1)
        defer { try? FileManager.default.removeItem(at: directory) }

        let outcome = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)

        #expect(outcome == .repaired(rows: 2))
        #expect(try uuidCount(in: url, where: "IS NULL") == 0)
        #expect(try uuidCount(in: url, where: "IS NOT NULL") == 3)
    }

    /// An unreadable sidecar is not recoverable by the recheck. It must be
    /// reported with the statement that failed and the extended code, and the
    /// store must be left in place.
    @Test func unreadableSidecarReportsFailingStatementAndKeepsStore() throws {
        let (url, directory) = try makeStoreWithCommittedWALRow()
        let wal = URL(filePath: url.path + "-wal")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: wal.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: wal.path)

        let outcome = StoreUUIDRepair.repairMissingUUIDs(at: url, logger: logger)

        guard case .failed(let stage, let code) = outcome else {
            Issue.record("Expected a failed preflight, got \(outcome)")
            return
        }
        #expect(stage.hasPrefix("preflight.recheck.sqlite_master"))
        #expect(code & 0xff == SQLITE_CANTOPEN)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: wal.path))
    }

    private func makeWALStoreWithoutSidecars(nullRows: Int, rows: Int) throws -> (URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MealPlanUUIDRepair-NoWAL-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "MealPlan.sqlite")
        let database = try open(url)
        #expect(sqlite3_exec(database, "PRAGMA journal_mode=WAL", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(database, "CREATE TABLE ZDish (Z_PK INTEGER PRIMARY KEY, ZUUID BLOB)", nil, nil, nil) == SQLITE_OK)
        for _ in 0..<rows {
            #expect(sqlite3_exec(database, "INSERT INTO ZDish (ZUUID) VALUES (randomblob(16))", nil, nil, nil) == SQLITE_OK)
        }
        for _ in 0..<nullRows {
            #expect(sqlite3_exec(database, "INSERT INTO ZDish (ZUUID) VALUES (NULL)", nil, nil, nil) == SQLITE_OK)
        }
        #expect(sqlite3_exec(database, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(database)
        try? FileManager.default.removeItem(at: URL(filePath: url.path + "-wal"))
        try? FileManager.default.removeItem(at: URL(filePath: url.path + "-shm"))
        return (url, directory)
    }

    private func makeStore(nullRows: Int = 0) throws -> (URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MealPlanUUIDRepair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "MealPlan.sqlite")
        let database = try open(url)
        defer { sqlite3_close(database) }
        #expect(sqlite3_exec(database, "CREATE TABLE ZDish (Z_PK INTEGER PRIMARY KEY, ZUUID BLOB)", nil, nil, nil) == SQLITE_OK)
        for _ in 0..<nullRows {
            #expect(sqlite3_exec(database, "INSERT INTO ZDish (ZUUID) VALUES (NULL)", nil, nil, nil) == SQLITE_OK)
        }
        return (url, directory)
    }

    /// Copies a committed WAL without its shared-memory index, which forces
    /// SQLite's next opener to rebuild the index and recover the committed row.
    private func makeStoreWithCommittedWALRow() throws -> (URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MealPlanUUIDRepair-WAL-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appending(path: "source.sqlite")
        let url = directory.appending(path: "MealPlan.sqlite")
        let database = try open(source)
        #expect(sqlite3_exec(database, "PRAGMA journal_mode=WAL", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(database, "PRAGMA wal_autocheckpoint=0", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(database, "CREATE TABLE ZDish (Z_PK INTEGER PRIMARY KEY, ZUUID BLOB, ZPAYLOAD TEXT)", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(database, "INSERT INTO ZDish (ZUUID, ZPAYLOAD) VALUES (randomblob(16), 'committed-before-launch')", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(database, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(database, "INSERT INTO ZDish (ZUUID, ZPAYLOAD) VALUES (NULL, 'committed-before-launch')", nil, nil, nil) == SQLITE_OK)

        let sourceWAL = URL(filePath: source.path + "-wal")
        try FileManager.default.copyItem(at: source, to: url)
        try FileManager.default.copyItem(at: sourceWAL, to: URL(filePath: url.path + "-wal"))
        sqlite3_close(database)
        return (url, directory)
    }

    private func open(_ url: URL) throws -> OpaquePointer {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw TestError.sqliteOpen(result)
        }
        sqlite3_busy_timeout(database, 100)
        return database
    }

    private func uuidCount(in url: URL, where condition: String) throws -> Int {
        let database = try open(url)
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM ZDish WHERE ZUUID \(condition)", -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw TestError.sqliteOpen(result) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw TestError.sqliteOpen(sqlite3_errcode(database)) }
        return Int(sqlite3_column_int(statement, 0))
    }

    private func payloads(in url: URL) throws -> [String] {
        let database = try open(url)
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(database, "SELECT ZPAYLOAD FROM ZDish ORDER BY Z_PK", -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw TestError.sqliteOpen(result) }
        defer { sqlite3_finalize(statement) }
        var values: [String] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return values }
            guard step == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else {
                throw TestError.sqliteOpen(sqlite3_errcode(database))
            }
            values.append(String(cString: value))
        }
    }

    private enum TestError: Error {
        case sqliteOpen(Int32)
    }
}
