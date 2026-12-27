import Darwin
import Foundation

// The private file is 0600 from creation, even with the normal GUI
// process umask. Publish only a complete encoding on the same volume.
func savePrivateData(_ data: Data, to destination: URL) throws {
  let temporary = destination.deletingLastPathComponent()
    .appendingPathComponent(".snapshot-" + UUID().uuidString)
  let fd = Darwin.open(temporary.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
  guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  do {
    try handle.write(contentsOf: data)
    try handle.close()
    guard Darwin.rename(temporary.path, destination.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  } catch {
    try? handle.close()
    try? FileManager.default.removeItem(at: temporary)
    throw error
  }
}

public enum SharedUsageStoreError: LocalizedError, Equatable {
  case appGroupUnavailable(String)

  public var errorDescription: String? {
    switch self {
    case .appGroupUnavailable(let identifier):
      return "无法访问 App Group：\(identifier)"
    }
  }
}

public struct SharedUsageStore {
  private static let fileName = "usage-snapshot.json"

  private let fileURL: URL?
  private let appGroupIdentifier: String?

  public init(
    appGroupIdentifier: String =
      SharedUsageConfiguration.appGroupIdentifier()
  ) {
    self.appGroupIdentifier = appGroupIdentifier
    fileURL = FileManager.default
      .containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
      )?
      .appendingPathComponent(Self.fileName, isDirectory: false)
  }

  public init(directoryURL: URL) {
    appGroupIdentifier = nil
    fileURL = directoryURL.appendingPathComponent(
      Self.fileName,
      isDirectory: false
    )
  }

  public func load() -> SharedUsageSnapshot? {
    guard let fileURL else {
      return nil
    }
    guard let data = try? Data(contentsOf: fileURL) else {
      return nil
    }
    return try? JSONDecoder().decode(SharedUsageSnapshot.self, from: data)
  }

  public func save(_ snapshot: SharedUsageSnapshot) throws {
    guard let fileURL else {
      throw SharedUsageStoreError.appGroupUnavailable(
        appGroupIdentifier
          ?? SharedUsageConfiguration.fallbackAppGroupIdentifier
      )
    }

    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try savePrivateData(JSONEncoder().encode(snapshot), to: fileURL)
  }

  public func clear() throws {
    guard let fileURL else { return }
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
    try FileManager.default.removeItem(at: fileURL)
  }

  /// A widget may miss the invalidation that follows an account switch.
  /// Only the app-owned shared snapshot can authorize offline history. A
  /// missing or inaccessible group must never resurrect a private copy.
  public func widgetSnapshot(
    after payload: LocalUsageSnapshotPayload?, shared: SharedUsageStore? = nil
  ) -> SharedUsageSnapshot? {
    // Retire the redundant pre-1.8 cache. Only preferences are cached privately.
    if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) { try? clear() }
    if let payload { return payload.snapshot?.withoutQuotaMetadata() }
    return shared?.load()?.withoutQuotaMetadata(cached: true)
  }
}

public struct SharedWidgetPreferences: Codable, Equatable, Sendable {
  public let languageCode: String
  public let subscriptionID: String?

  public let clock: MonitorClock?
  public let monitorID: UUID?

  public init(
    languageCode: String, subscriptionID: String? = nil, clock: MonitorClock? = nil,
    monitorID: UUID? = nil
  ) {
    self.monitorID = monitorID
    self.clock = clock
    self.languageCode = languageCode
    self.subscriptionID = subscriptionID
  }
}

public struct SharedWidgetPreferencesStore {
  private static let fileName = "widget-preferences.json"

  private let fileURL: URL?
  private let appGroupIdentifier: String?

  public init(
    appGroupIdentifier: String =
      SharedUsageConfiguration.appGroupIdentifier()
  ) {
    self.appGroupIdentifier = appGroupIdentifier
    fileURL = FileManager.default
      .containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
      )?
      .appendingPathComponent(Self.fileName, isDirectory: false)
  }

  public init(directoryURL: URL) {
    appGroupIdentifier = nil
    fileURL = directoryURL.appendingPathComponent(
      Self.fileName,
      isDirectory: false
    )
  }

  public func load() -> SharedWidgetPreferences? {
    guard
      let fileURL,
      let data = try? Data(contentsOf: fileURL)
    else {
      return nil
    }
    return try? JSONDecoder().decode(
      SharedWidgetPreferences.self,
      from: data
    )
  }

  public func save(_ preferences: SharedWidgetPreferences) throws {
    guard let fileURL else {
      throw SharedUsageStoreError.appGroupUnavailable(
        appGroupIdentifier
          ?? SharedUsageConfiguration.fallbackAppGroupIdentifier
      )
    }

    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try savePrivateData(JSONEncoder().encode(preferences), to: fileURL)
  }
}
