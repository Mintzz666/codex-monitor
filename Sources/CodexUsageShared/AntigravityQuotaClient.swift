import Darwin
import Foundation

public struct GeminiQuotaWindow: Codable, Equatable, Sendable {
  public let remainingPercent: Double
  public let resetsAt: Date?

  public init(remainingPercent: Double, resetsAt: Date?) {
    self.remainingPercent = remainingPercent
    self.resetsAt = resetsAt
  }
}

public struct GeminiQuotaSnapshot: Codable, Equatable, Sendable {
  public let weekly: GeminiQuotaWindow?
  public let fiveHour: GeminiQuotaWindow?
  public let fetchedAt: Date

  public init(weekly: GeminiQuotaWindow?, fiveHour: GeminiQuotaWindow?, fetchedAt: Date) {
    self.weekly = weekly
    self.fiveHour = fiveHour
    self.fetchedAt = fetchedAt
  }

  public func isStale(relativeTo now: Date = Date()) -> Bool {
    let age = now.timeIntervalSince(fetchedAt)
    return !(-5..<150).contains(age)
  }

  public var isPartial: Bool { weekly == nil || fiveHour == nil }

  public func freshWindows(relativeTo now: Date = Date()) -> GeminiQuotaSnapshot? {
    guard !isStale(relativeTo: now) else { return nil }
    func fresh(_ window: GeminiQuotaWindow?) -> GeminiQuotaWindow? {
      guard let window, window.resetsAt.map({ $0 > now }) ?? true else { return nil }
      return window
    }
    let weekly = fresh(weekly)
    let fiveHour = fresh(fiveHour)
    guard weekly != nil || fiveHour != nil else { return nil }
    return GeminiQuotaSnapshot(weekly: weekly, fiveHour: fiveHour, fetchedAt: fetchedAt)
  }
}

public struct AntigravityQuotaClient: Sendable {
  private struct Hub: Decodable {
    let pid: Int32
    let httpPort: Int
    let csrfToken: String
  }

  private struct Summary: Decodable {
    struct Payload: Decodable {
      let groups: [Tolerant<Group>]?
    }
    struct Group: Decodable {
      let displayName: String?
      let buckets: [Bucket]

      private enum CodingKeys: String, CodingKey {
        case displayName, name, buckets
      }

      init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        displayName =
          (try? fields.decode(String.self, forKey: .displayName))
          ?? (try? fields.decode(String.self, forKey: .name))
        buckets = try fields.decode([Tolerant<Bucket>].self, forKey: .buckets).compactMap(\.value)
      }
    }
    struct Bucket: Decodable {
      let bucketId: Field<String>
      let window: Field<String>
      let remainingFraction: Field<Double>
      let resetTime: Field<String>
      let hasUnknownFields: Bool
      let hasConflictingID: Bool

      private static let knownKeys: Set = [
        "bucketId", "id", "window", "remainingFraction", "resetTime",
      ]

      init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: AnyKey.self)
        let canonicalID = Field<String>(fields, "bucketId")
        let alternateID = Field<String>(fields, "id")
        bucketId = canonicalID.isMissing ? alternateID : canonicalID
        window = Field(fields, "window")
        remainingFraction = Field(fields, "remainingFraction")
        resetTime = Field(fields, "resetTime")
        hasUnknownFields = fields.allKeys.contains { !Self.knownKeys.contains($0.stringValue) }
        hasConflictingID =
          !canonicalID.isMissing && !alternateID.isMissing
          && canonicalID.value != alternateID.value
      }
    }
    let response: Payload?
    let groups: [Tolerant<Group>]?
  }

  private struct Tolerant<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) {
      value = try? Value(from: decoder)
    }
  }

  private struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }

  private enum Field<Value: Decodable> {
    case missing, invalid
    case present(Value)

    init(_ fields: KeyedDecodingContainer<AnyKey>, _ name: String) {
      let key = AnyKey(stringValue: name)
      if !fields.contains(key) {
        self = .missing
      } else if let value = try? fields.decode(Value.self, forKey: key) {
        self = .present(value)
      } else {
        self = .invalid
      }
    }

    var isMissing: Bool {
      if case .missing = self { return true }
      return false
    }

    var value: Value? {
      if case .present(let value) = self { return value }
      return nil
    }
  }

  private struct CLIResult: Decodable {
    struct Command: Decodable {
      let name: String
      let data: Summary.Payload
    }
    let status: String
    let numTurns: Int
    let command: Command
  }

  public enum Failure: Error {
    case noLocalHub, unreadableQuota
  }

  private final class LoopbackSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [:]
    configuration.httpShouldSetCookies = false
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 5
    configuration.timeoutIntervalForResource = 6
    return URLSession(
      configuration: configuration, delegate: LoopbackSessionDelegate(), delegateQueue: nil)
  }()

  private let hubTimeout: TimeInterval
  private let cliTimeout: TimeInterval
  private let cliState = CLIState()

  public init() {
    self.init(hubTimeout: 6, cliTimeout: 23)
  }

  public init(hubTimeout: TimeInterval, cliTimeout: TimeInterval) {
    self.hubTimeout = hubTimeout
    self.cliTimeout = cliTimeout
  }

  public func fetch(antigravityBundle: URL) async throws
    -> (quota: GeminiQuotaSnapshot, hubGeneration: String?)
  {
    try Task.checkCancellation()
    guard hubTimeout > 0, hubTimeout.isFinite else { throw Failure.unreadableQuota }
    let deadline = ProcessInfo.processInfo.systemUptime + hubTimeout
    let directory = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".gemini/antigravity/daemon", isDirectory: true)
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey],
        options: [.skipsHiddenFiles]
      )) ?? []
    let executableDirectory = antigravityBundle.resolvingSymlinksInPath().path + "/Contents/"
    let hubs = try files.compactMap { file -> (hub: Hub, generation: String?, modified: Date)? in
      try Task.checkCancellation()
      guard ProcessInfo.processInfo.systemUptime < deadline else {
        throw Failure.unreadableQuota
      }
      guard
        file.lastPathComponent.range(of: #"^hub_[0-9]+\.json$"#, options: .regularExpression)
          != nil,
        let attributes = try? file.resourceValues(forKeys: [
          .contentModificationDateKey, .isRegularFileKey, .fileSizeKey,
        ]),
        attributes.isRegularFile == true,
        let bytes = attributes.fileSize, bytes <= 16_384,
        let data = try? Data(contentsOf: file),
        let hub = try? JSONDecoder().decode(Hub.self, from: data),
        (1...65535).contains(hub.httpPort),
        file.lastPathComponent == "hub_\(hub.httpPort).json",
        hub.pid > 0, !hub.csrfToken.isEmpty,
        hub.csrfToken.unicodeScalars.allSatisfy({ (33...126).contains($0.value) })
      else { return nil }

      let generation = Self.processGeneration(for: hub.pid)
      var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
      guard proc_pidpath(hub.pid, &path, UInt32(path.count)) > 0,
        String(cString: path).hasPrefix(executableDirectory)
      else { return nil }
      return (hub, generation, attributes.contentModificationDate ?? .distantPast)
    }.sorted { $0.modified > $1.modified }

    guard !hubs.isEmpty else { throw Failure.noLocalHub }
    for (index, candidate) in hubs.enumerated() {
      try Task.checkCancellation()
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { break }
      let attemptTimeout = min(5, remaining / Double(hubs.count - index))
      do {
        let quota = try await read(candidate.hub, timeout: attemptTimeout)
        try Task.checkCancellation()
        // A hub can exit or its PID can be reused while trying candidates.
        guard let generation = candidate.generation,
          let currentGeneration = Self.processGeneration(for: candidate.hub.pid)
        else { return (quota, nil) }
        guard generation == currentGeneration else { continue }
        return (quota, generation)
      } catch {
        try Task.checkCancellation()
      }
    }
    throw Failure.unreadableQuota
  }

  private static func processGeneration(for pid: Int32) -> String? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
      info.pbi_pid == UInt32(pid), info.pbi_start_tvsec > 0
    else { return nil }
    return "\(pid)-\(info.pbi_start_tvsec)-\(info.pbi_start_tvusec)"
  }

  public func fetchFromCLI(executable: URL) async throws -> GeminiQuotaSnapshot {
    try Task.checkCancellation()
    guard cliTimeout > 0, cliTimeout.isFinite else { throw Failure.unreadableQuota }
    let deadline = ProcessInfo.processInfo.systemUptime + cliTimeout
    let identity = try CLIIdentity(executable: executable)
    let cachedVersion = try await cliState.begin(identity)
    do {
      try Task.checkCancellation()
      let scratch = FileManager.default.temporaryDirectory
        .appendingPathComponent("codex-monitor-agy-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: scratch) }

      let supported: Bool
      if let cachedVersion {
        supported = cachedVersion
      } else {
        let version = try await Self.runCLI(
          identity.executable, arguments: ["--version"], directory: scratch, output: "version.txt",
          deadline: min(deadline, ProcessInfo.processInfo.systemUptime + 5))
        supported = try Self.supportsUsage(version.data)
        await cliState.recordVersion(supported)
      }

      // Older versions could send an unrecognized slash command to an agent.
      guard supported, try CLIIdentity(executable: executable) == identity else {
        throw Failure.unreadableQuota
      }

      let output = try await Self.runCLI(
        identity.executable,
        arguments: [
          "-p", "/usage", "--output-format", "json", "--print-timeout", "16s",
          "--log-file", scratch.appendingPathComponent("agy.log").path,
        ], directory: scratch, output: "usage.json", deadline: deadline)
      let quota = try Self.decodeCLI(output.data, fetchedAt: output.writtenAt)
      try Task.checkCancellation()
      await cliState.finish(succeeded: true)
      return quota
    } catch {
      let cancelled = Task.isCancelled || error is CancellationError
      await cliState.finish(succeeded: cancelled ? nil : false)
      if cancelled { throw CancellationError() }
      throw error
    }
  }

  private struct CLIIdentity: Equatable, Sendable {
    let executable: URL
    let device: UInt64
    let inode: UInt64
    let size: UInt64
    let modificationDate: Date

    init(executable: URL) throws {
      self.executable = executable.resolvingSymlinksInPath()
      let attributes = try FileManager.default.attributesOfItem(atPath: self.executable.path)
      guard attributes[.type] as? FileAttributeType == .typeRegular,
        let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
        let size = (attributes[.size] as? NSNumber)?.uint64Value,
        let modificationDate = attributes[.modificationDate] as? Date
      else { throw Failure.unreadableQuota }
      self.device = device
      self.inode = inode
      self.size = size
      self.modificationDate = modificationDate
    }
  }

  private actor CLIState {
    private var identity: CLIIdentity?
    private var running = false
    private var version: (supported: Bool, expiresAt: TimeInterval)?
    private var failures = 0
    private var retryAt: TimeInterval = 0

    func begin(_ executable: CLIIdentity) throws -> Bool? {
      guard !running else { throw Failure.unreadableQuota }
      if identity != executable {
        identity = executable
        version = nil
        failures = 0
        retryAt = 0
      }
      let now = ProcessInfo.processInfo.systemUptime
      guard now >= retryAt else { throw Failure.unreadableQuota }
      running = true
      return version.flatMap { now < $0.expiresAt ? $0.supported : nil }
    }

    func recordVersion(_ supported: Bool) {
      version = (supported, ProcessInfo.processInfo.systemUptime + 600)
    }

    func finish(succeeded: Bool?) {
      running = false
      guard let succeeded else { return }
      failures = succeeded ? 0 : min(failures + 1, 4)
      let delays: [TimeInterval] = [0, 15, 30, 60, 120]
      retryAt = ProcessInfo.processInfo.systemUptime + delays[failures]
    }
  }

  private static func supportsUsage(_ data: Data) throws -> Bool {
    let version = String(decoding: data, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      version.range(
        of: #"^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$"#,
        options: .regularExpression
      ) != nil
    else { throw Failure.unreadableQuota }
    let withoutBuild = version.split(separator: "+", maxSplits: 1)[0]
    let parts = withoutBuild.split(separator: "-", maxSplits: 1)
    let components = parts[0].split(separator: ".").compactMap { Int($0) }
    let minimum = [1, 1, 11]
    guard components.count == 3 else { throw Failure.unreadableQuota }
    return minimum.lexicographicallyPrecedes(components)
      || (components == minimum && parts.count == 1)
  }

  private struct CLIOutput: Sendable {
    let data: Data
    let writtenAt: Date
  }

  private static func runCLI(
    _ executable: URL,
    arguments: [String],
    directory: URL,
    output: String,
    deadline: TimeInterval
  ) async throws -> CLIOutput {
    let worker = Task.detached(priority: .utility) {
      try runCLIProcess(
        executable, arguments: arguments, directory: directory, output: output, deadline: deadline)
    }
    return try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
  }

  private static func runCLIProcess(
    _ executable: URL,
    arguments: [String],
    directory: URL,
    output: String,
    deadline: TimeInterval
  ) throws -> CLIOutput {
    try Task.checkCancellation()
    guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.unreadableQuota }
    let outputURL = directory.appendingPathComponent(output)
    guard FileManager.default.createFile(atPath: outputURL.path, contents: nil)
    else { throw Failure.unreadableQuota }
    let outputHandle = try FileHandle(forWritingTo: outputURL)
    defer { try? outputHandle.close() }

    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.currentDirectoryURL = directory
    process.environment = ProcessInfo.processInfo.environment.merging(
      ["NO_COLOR": "1", "TERM": "dumb"]
    ) { _, value in value }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = outputHandle
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer {
      if process.isRunning {
        process.terminate()
        let stopDeadline = min(deadline, ProcessInfo.processInfo.systemUptime + 0.15)
        while process.isRunning, ProcessInfo.processInfo.systemUptime < stopDeadline {
          usleep(10_000)
        }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
      }
    }
    while process.isRunning {
      try Task.checkCancellation()
      let attributes = try FileManager.default.attributesOfItem(atPath: outputURL.path)
      let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
      guard ProcessInfo.processInfo.systemUptime < deadline, size <= 65_536
      else { throw Failure.unreadableQuota }
      usleep(20_000)
    }

    try Task.checkCancellation()
    let attributes = try FileManager.default.attributesOfItem(atPath: outputURL.path)
    guard process.terminationStatus == 0,
      let size = (attributes[.size] as? NSNumber)?.intValue, (1...65_536).contains(size),
      let writtenAt = attributes[.modificationDate] as? Date
    else { throw Failure.unreadableQuota }
    return try CLIOutput(data: Data(contentsOf: outputURL), writtenAt: writtenAt)
  }

  private func read(_ hub: Hub, timeout: TimeInterval) async throws -> GeminiQuotaSnapshot {
    let url = URL(
      string:
        "http://127.0.0.1:\(hub.httpPort)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
    )!
    var request = URLRequest(url: url)
    request.timeoutInterval = timeout
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
    request.setValue(hub.csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
    request.httpBody = Data(
      #"{"metadata":{"ideName":"antigravity","extensionName":"antigravity"}}"#.utf8)
    let quotaRequest = request
    return try await withThrowingTaskGroup(of: GeminiQuotaSnapshot.self) { group in
      group.addTask {
        let (data, response) = try await Self.session.data(for: quotaRequest)
        let fetchedAt = Date()
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 256_000
        else { throw Failure.unreadableQuota }
        return try Self.decode(data, fetchedAt: fetchedAt)
      }
      group.addTask {
        try await Task.sleep(for: .seconds(timeout))
        throw Failure.unreadableQuota
      }
      defer { group.cancelAll() }
      guard let quota = try await group.next() else { throw Failure.unreadableQuota }
      return quota
    }
  }

  public static func decode(_ data: Data, fetchedAt: Date = Date()) throws -> GeminiQuotaSnapshot {
    let summary = try JSONDecoder().decode(Summary.self, from: data)
    let groups = summary.response?.groups ?? summary.groups ?? []
    return try quota(from: groups.compactMap(\.value), fetchedAt: fetchedAt)
  }

  public static func decodeCLI(_ data: Data, fetchedAt: Date = Date()) throws -> GeminiQuotaSnapshot
  {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let result = try decoder.decode(CLIResult.self, from: data)
    guard result.status == "SUCCESS", result.numTurns == 0, result.command.name == "usage"
    else { throw Failure.unreadableQuota }
    return try quota(
      from: (result.command.data.groups ?? []).compactMap(\.value), fetchedAt: fetchedAt)
  }

  private static func quota(from groups: [Summary.Group], fetchedAt: Date) throws
    -> GeminiQuotaSnapshot
  {
    let buckets = groups.flatMap(\.buckets)
    let sharedBuckets = groups.filter {
      $0.displayName?.caseInsensitiveCompare("Gemini Models") == .orderedSame
    }.flatMap(\.buckets)
    func select(id: String, window: String) -> GeminiQuotaWindow? {
      let exact = buckets.filter { $0.bucketId.value == id }
      let candidates =
        exact.isEmpty
        ? sharedBuckets.filter { bucket in
          let id = bucket.bucketId.value
          return id != "gemini-weekly" && id != "gemini-5h"
            && bucket.window.value?.lowercased() == window
        } : exact

      let readings = candidates.map { reading($0, window: window, allowOmission: !exact.isEmpty) }
      guard let first = readings.first ?? nil, readings.allSatisfy({ $0 == first }) else {
        return nil
      }
      return first
    }
    let quota = GeminiQuotaSnapshot(
      weekly: select(id: "gemini-weekly", window: "weekly"),
      fiveHour: select(id: "gemini-5h", window: "5h"),
      fetchedAt: fetchedAt)
    guard quota.weekly != nil || quota.fiveHour != nil else { throw Failure.unreadableQuota }
    return quota
  }

  private static func reading(
    _ bucket: Summary.Bucket, window: String, allowOmission: Bool
  ) -> GeminiQuotaWindow? {
    guard !bucket.hasConflictingID else { return nil }
    if let type = bucket.window.value?.lowercased(),
      ["weekly", "5h"].contains(type), type != window
    {
      return nil
    }
    if case .invalid = bucket.bucketId { return nil }
    if case .invalid = bucket.window { return nil }
    let reset: Date?
    switch bucket.resetTime {
    case .missing:
      reset = nil
    case .invalid:
      return nil
    case .present(let rawReset):
      let text = rawReset.trimmingCharacters(in: .whitespacesAndNewlines)
      if text.isEmpty {
        reset = nil
      } else {
        let formatter = ISO8601DateFormatter()
        var date = formatter.date(from: text)
        if date == nil {
          formatter.formatOptions.insert(.withFractionalSeconds)
          date = formatter.date(from: text)
        }
        guard let date, (0...253_402_300_799).contains(date.timeIntervalSince1970) else {
          return nil
        }
        reset = date.timeIntervalSince1970 == 0 ? nil : date
      }
    }
    switch bucket.remainingFraction {
    case .present(let remaining):
      guard (0...1).contains(remaining) else { return nil }
      return GeminiQuotaWindow(remainingPercent: remaining * 100, resetsAt: reset)
    case .invalid:
      return nil
    case .missing:
      // Exact protobuf buckets omit zero fractions. A reset distinguishes
      // exhaustion from an untouched window. An unknown field could carry
      // a quota value in a newer response, so omission is ambiguous there.
      guard allowOmission, !bucket.hasUnknownFields,
        bucket.window.isMissing || bucket.window.value?.lowercased() == window
      else { return nil }
      return GeminiQuotaWindow(remainingPercent: reset == nil ? 100 : 0, resetsAt: reset)
    }
  }
}
