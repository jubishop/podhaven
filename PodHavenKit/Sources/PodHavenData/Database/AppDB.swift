// Copyright Justin Bishop, 2025

public import FactoryKit
public import Foundation
public import GRDB
public import Logging
public import PodHavenKit

extension Container {
  // The app registers its database as it starts, before anything can read one.
  public var appDB: Factory<AppDB> {
    Factory(self) { Assert.fatal("The app has registered no database") }.scope(.cached)
  }

  public func makeRepo() -> any Databasing {
    let appDB = appDB()
    return Repo(reader: appDB.reader, writer: appDB.writer)
  }

  public func makeQueue() -> any Queueing {
    let appDB = appDB()
    return Queue(reader: appDB.reader, writer: appDB.writer)
  }

  public func makeRecommendationRepo() -> any Recommending {
    let appDB = appDB()
    return RecommendationRepo(reader: appDB.reader, writer: appDB.writer)
  }
}

public struct AppDB: Sendable {
  // What the app does for its database, with services that the package doesn't hold.
  public struct Hooks: Sendable {
    public enum LaunchStep: Sendable {
      case databaseMigrated
      case siriCatalogPublicationStarted
      case siriCatalogPublicationFinished
    }

    // Starts a background task with a name, and returns what ends it.
    public typealias StartBackgroundTask =
      @Sendable (_ name: String) async -> @Sendable () async -> Void

    public let record: @Sendable (LaunchStep) -> Void
    public let startBackgroundTask: StartBackgroundTask
    public let isWriteProbeEnabled: @Sendable () -> Bool

    public init(
      record: @escaping @Sendable (LaunchStep) -> Void,
      startBackgroundTask: @escaping StartBackgroundTask,
      isWriteProbeEnabled: @escaping @Sendable () -> Bool
    ) {
      self.record = record
      self.startBackgroundTask = startBackgroundTask
      self.isWriteProbeEnabled = isWriteProbeEnabled
    }
  }

  private static let log = Log.as(LogSubsystem.Database.appDB)

  #if DEBUG
  public static func inMemory() -> AppDB {
    Self.log.debug("creating inMemory AppDB")
    do {
      let dbQueue = try DatabaseQueue(configuration: makeConfiguration())
      try migratedInMemoryTemplate.backup(to: dbQueue)
      return AppDB(dbQueue)
    } catch {
      Assert.fatal("Failed to initialize inMemory AppDB queue: \(ErrorKit.message(for: error))")
    }
  }

  // Copying one migrated database is far cheaper than rerunning every migration per database. A
  // fresh container keeps migrations from reading or changing the caller's defaults.
  private static let migratedInMemoryTemplate: DatabaseQueue = {
    do {
      let template = try DatabaseQueue(configuration: makeConfiguration())
      try Container.$shared.withValue(Container()) { try Schema.makeMigrator().migrate(template) }
      return template
    } catch {
      Assert.fatal("Failed to initialize inMemory AppDB template: \(ErrorKit.message(for: error))")
    }
  }()
  #endif

  public static var onDiskURL: URL {
    AppInfo.documentsDirectory.appendingPathComponent("db.sqlite")
  }

  // Returns without waiting for the migrations after `Schema.lastSettingsMigration`, so a large
  // library's pending migrations never hold the main thread past a launch watchdog. They run on
  // the writer as a barrier, which holds every read until they finish; writes wait for `migrated`.
  // `makeHooks` runs after the settings migrations, so it can read settings.
  public static func launch(
    path: String,
    siriCatalogFile: SiriCatalogFile,
    makeHooks: () -> Hooks
  ) throws -> AppDB {
    Self.log.debug("creating onDisk AppDB")
    let openedAt = Container.shared.continuousClockNow()()
    let dbPool = try DatabasePool(path: path, configuration: makeConfiguration())
    let migrator = Schema.makeMigrator()
    let settingsMigrated = try dbPool.read { db in
      try migrator.appliedIdentifiers(db).contains(Schema.lastSettingsMigration)
    }
    if !settingsMigrated {
      try migrator.migrate(dbPool, upTo: Schema.lastSettingsMigration)
    }
    let appDB = AppDB(dbPool, migrating: true)
    let hooks = makeHooks()
    appDB.startSiriCatalog(siriCatalogFile, openedAt: openedAt, hooks: hooks)
    let writeProbe = WriteProbe(isEnabled: hooks.isWriteProbeEnabled)
    migrator
      .asyncMigrate(dbPool) { result in
        let db: Database
        do { db = try result.get() } catch {
          Assert.fatal("Schema migration failed: \(ErrorKit.message(for: error))")
        }
        hooks.record(.databaseMigrated)
        db.add(transactionObserver: writeProbe, extent: .databaseLifetime)
        // Queued from inside the barrier, the held jobs run before any write `migrated` releases.
        appDB.migration { state in
          if case .running(let held) = state {
            for job in held { dbPool.asyncWriteWithoutTransaction(job) }
          }
          state = .finished
        }
        appDB.migrated.open()
      }
    return appDB
  }

  #if DEBUG
  public static func onDisk(at url: URL) -> AppDB {
    Self.log.debug("creating onDisk AppDB at \(url.path)")
    do {
      let dbPool = try DatabasePool(path: url.path, configuration: makeConfiguration())
      try migratedInMemoryTemplate.backup(to: dbPool)
      return AppDB(dbPool)
    } catch {
      Assert.fatal("Failed to initialize onDisk AppDB pool: \(ErrorKit.message(for: error))")
    }
  }
  #endif

  // MARK: - Shorthand Expression Constants

  public static let noOp = true.sqlExpression

  // MARK: - Private Static Helpers

  // Bounds the per-table sampling each `optimize()` may do, so periodic stats
  // maintenance stays cheap even when SQLite examines every table for drift.
  private static let analysisLimit = 400
  private static let optimizeMask = 0x1fffe

  private static func makeConfiguration(qos: DispatchQoS? = nil) -> Configuration {
    var config = Configuration()
    if let qos = qos { config.qos = qos }

    config.maximumReaderCount = 10
    #if os(iOS)
    // GRDB's own release holds a background task without an expiration handler until the writer
    // is free, so the app releases memory itself on backgrounding and memory warnings.
    config.automaticMemoryManagement = false
    #endif

    config.prepareDatabase { db in
      try db.execute(sql: "PRAGMA analysis_limit=\(analysisLimit)")
    }

    return config
  }

  // MARK: - Initialization

  // Writer jobs that must run before every write are held while migrations run.
  private enum Migration: Sendable {
    case running(held: [@Sendable (Database) -> Void])
    case finished
  }

  private let db: any DatabaseWriter
  private let migration: ThreadSafe<Migration>
  // The migration barrier holds reads but not writes queued on the writer before it starts.
  private let migrated = AsyncLatch<Void>()
  // Pulses after a write settles a stored playback position, for observations
  // whose tracked region leaves playback progress out.
  private let settledPlaybackPositions = Broadcast<Void>(())
  private let siriCatalogPublication = ThreadSafe<AsyncLatch<Void>?>(nil)
  private let siriCatalogPublisher = ThreadSafe<SiriCatalogPublisher?>(nil)
  private init(_ db: some DatabaseWriter, migrating: Bool = false) {
    self.db = db
    migration = ThreadSafe(migrating ? .running(held: []) : .finished)
    if !migrating { migrated.open() }
  }

  public var reader: Reader { Reader(self) }
  public var writer: Writer { Writer(self) }

  // The catalog stays unreadable until the launch check, queued on the writer ahead of any
  // library write, keeps it or a publication off the writer replaces it, so a stale snapshot is
  // never readable.
  public func startSiriCatalog(
    _ file: SiriCatalogFile,
    openedAt: ContinuousClock.Instant? = nil,
    hooks: Hooks
  ) {
    let published = AsyncLatch<Void>()
    siriCatalogPublication(published)
    do { try file.setAside() } catch {
      Self.log.caughtError("Could not set Siri catalog aside before launch check", error)
      do { try file.invalidate() } catch {
        Self.log.caughtError("Could not invalidate Siri catalog before launch publication", error)
      }
    }
    let publisher = SiriCatalogPublisher(
      file: file,
      reader: db,
      startBackgroundTask: hooks.startBackgroundTask
    )
    siriCatalogPublisher(publisher)
    let now = Container.shared.continuousClockNow()
    let launchCheck: @Sendable (Database) -> Void = { db in
      publisher.observe(db)
      hooks.record(.siriCatalogPublicationStarted)
      let openDuration: Duration? = if let openedAt { now() - openedAt } else { nil }
      publisher.launch(db, openDuration: openDuration) {
        hooks.record(.siriCatalogPublicationFinished)
        published.open()
      }
    }
    let held = migration { state -> Bool in
      guard case .running(let held) = state else { return false }
      state = .running(held: held + [launchCheck])
      return true
    }
    if !held { db.asyncWriteWithoutTransaction(launchCheck) }
  }

  // Waits for the launch check, any publication it needs, and any commit publication, so the
  // catalog reflects the committed library unless its publication failed or a newer commit is
  // pending.
  public func siriCatalogPublished() async throws {
    if let published = siriCatalogPublication(), !published.isOpen {
      Self.log.debug("Waiting for the launch Siri catalog publication")
      try await published.wait()
    }
    try await siriCatalogPublisher()?.published()
  }

  public struct Reader: DatabaseReading {
    private let appDB: AppDB

    fileprivate init(_ appDB: AppDB) {
      self.appDB = appDB
    }

    @discardableResult public func read<Value: Sendable>(
      _ value: @Sendable (Database) throws -> Value
    ) async throws -> Value {
      try await appDB.db.read(value)
    }

    @discardableResult public func read<Value>(
      _ value: (Database) throws -> Value
    ) throws -> Value {
      try appDB.db.read(value)
    }

    public func observe<Value: Equatable>(
      _ block: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncValueObservation<Value> {
      ValueObservation.tracking(block)
        .removeDuplicates()
        .values(in: appDB.db)
    }

    public func observe<Value: Sendable>(
      _ block: @escaping @Sendable (Database) throws -> Value,
      removeDuplicatesBy predicate: @escaping @Sendable (Value, Value) -> Bool
    ) -> AsyncValueObservation<Value> {
      ValueObservation.tracking(block)
        .removeDuplicates(by: predicate)
        .values(in: appDB.db)
    }

    // Wakes for `regions` rather than everything `fetch` reads, so `fetch` may
    // select playback progress without playback checkpoints re-running it.
    // Settled positions and `refreshes` re-run it instead.
    public func observe<Value: Equatable & Sendable>(
      regions: [any DatabaseRegionConvertible],
      refreshes: @escaping @Sendable () -> any AsyncSequence<Void, Never> & Sendable,
      fetch: @escaping @Sendable (Database) throws -> Value
    ) -> SettledPlaybackObservation<Value> {
      let db = appDB.db
      let settled = appDB.settledPlaybackPositions
      return SettledPlaybackObservation(
        observe: {
          ValueObservation.tracking(regions: regions, fetch: fetch)
            .removeDuplicates()
            .values(in: db)
        },
        refreshes: { [settled.stream().dropFirst(), refreshes()] }
      )
    }
  }

  public struct Writer: Sendable {
    private let appDB: AppDB

    fileprivate init(_ appDB: AppDB) {
      self.appDB = appDB
    }

    @discardableResult public func write<Value: Sendable>(
      level: Logger.Level = .debug,
      label: String? = nil,
      fileID: String = #fileID,
      function: String = #function,
      _ updates: @Sendable (Database) throws -> Value
    ) async throws -> Value {
      let label = label ?? "\(fileID):\(function)"
      let now = Container.shared.continuousClockNow()
      let requestedAt = now()
      AppDB.log.log(level: level, "db write requested: \(label)")

      do {
        try await appDB.migrated.wait()
        let result: (value: Value, wait: Duration, transaction: Duration) =
          try await appDB.db.write { db in
            let acquiredAt = now()
            let wait = acquiredAt - requestedAt
            AppDB.log.log(level: level, "db write acquired: \(label) after \(wait)")

            let value = try updates(db)
            let transaction = now() - acquiredAt
            return (value, wait, transaction)
          }

        AppDB.log.log(
          level: level,
          """
          db write completed: \(label) \
          total=\(now() - requestedAt) \
          wait=\(result.wait) \
          transaction=\(result.transaction)
          """
        )
        return result.value
      } catch {
        AppDB.log.log(level: level, "db write failed: \(label) after \(now() - requestedAt)")
        throw error
      }
    }

    // Call after the write that settled a position commits, so refreshed
    // observations read it.
    func notifySettledPlaybackPosition() {
      appDB.settledPlaybackPositions.new(())
    }
  }

  // MARK: - Export

  // A large library takes seconds to copy, so every export runs off the main actor.

  // Writes a self-contained SQLite file (WAL merged via GRDB backup) for sharing or copying.
  @concurrent public func exportSnapshot(to destinationURL: URL) async throws {
    let destination = try DatabaseQueue(
      path: destinationURL.path,
      configuration: Self.makeConfiguration()
    )
    try db.backup(to: destination)
  }

  // Keeps one snapshot in the directory; the atomic swap leaves a reader of the
  // earlier snapshot its open file. Exports to one directory must not overlap,
  // since each removes whatever an interrupted one left there. A failed one leaves
  // nothing, since its partial copy could be what filled the disk.
  @concurrent public func exportSnapshot(
    named filename: String,
    in directory: URL
  ) async throws -> URL {
    let fileManager = FileManager.default
    let exportURL = directory.appendingPathComponent(filename)
    do {
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
      for entry in try fileManager.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil
      ) where entry.lastPathComponent != filename {
        try fileManager.removeItem(at: entry)
      }
      let stagingURL = directory.appendingPathComponent(UUID().uuidString)
      try await exportSnapshot(to: stagingURL)
      _ = try fileManager.replaceItemAt(exportURL, withItemAt: stagingURL)
    } catch {
      await removeSnapshots(in: directory)
      throw error
    }
    return exportURL
  }

  @concurrent public func removeSnapshots(in directory: URL) async {
    do {
      try FileManager.default.removeItem(at: directory)
    } catch {
      if !ErrorKit.isMissingFile(error) {
        Self.log.caughtError("Failed to remove database snapshot at \(directory.path)", error)
      }
    }
  }

  public struct FileStats: Sendable {
    public let pageCount: Int
    public let freelistCount: Int
    public let pageSize: Int

    public var byteCount: Int { pageCount * pageSize }
    public var freeByteCount: Int { freelistCount * pageSize }
    public var freeFraction: Double {
      pageCount > 0 ? Double(freelistCount) / Double(pageCount) : 0
    }
  }

  public func fileStats() async throws -> FileStats {
    try await db.read { db in
      FileStats(
        pageCount: try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0,
        freelistCount: try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0,
        pageSize: try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0
      )
    }
  }

  // SQLite never refreshes its planner statistics on its own, so the migration's
  // one-time ANALYZE goes stale as the library grows. Re-running optimize on a
  // recurring lifecycle signal re-ANALYZEs only the tables whose stats have
  // drifted. The mask keeps SQLite's default optimize behavior while checking
  // every table, even when this connection did not run the read-heavy queries.
  public func optimize() async throws {
    try await migrated.wait()
    try await db.writeWithoutTransaction { db in
      try db.execute(sql: "PRAGMA optimize=\(Self.optimizeMask)")
    }
  }

  // A pool closes its idle readers at once and busy ones after their reads.
  public func releaseMemory() async throws {
    if let pool = db as? DatabasePool { pool.releaseMemoryEventually() }
    try await db.writeWithoutTransaction { db in db.releaseMemory() }
    Self.log.debug("releaseMemory: released connection memory")
  }

  #if DEBUG
  public var unsafeTestDB: any DatabaseWriter { db }
  #endif
}
