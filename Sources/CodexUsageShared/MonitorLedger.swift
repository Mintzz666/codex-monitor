import Foundation

/// The ledger deliberately receives only percentages and times. No messages,
/// tokens, plan names or account identifiers are part of a reading.
public struct MonitorLedger {
  public private(set) var plan: BudgetPlan?
  private var identities: [QuotaProvider: String] = [:]
  private var meters: [BudgetKey: BudgetMonitor] = [:]
  private var histories: [BudgetKey: QuotaHistory] = [:]

  public init() {}

  public func identity(_ service: QuotaProvider) -> String? { identities[service] }

  /// Don't splice observations from different users or Gemini sources.
  /// Return true if the UI needs to explain why monitoring stopped.
  @discardableResult
  public mutating func bind(_ service: QuotaProvider, to identity: String?) -> Bool {
    guard identities[service] != identity else { return false }
    identities[service] = identity
    meters = meters.filter { $0.key.service != service.rawValue }
    histories = histories.filter { $0.key.service != service.rawValue }
    if plan?.key.service == service.rawValue {
      plan = nil
      return true
    }
    return false
  }

  public func key(for meter: QuotaMeter) -> BudgetKey? {
    guard let identity = identities[meter.provider] else { return nil }
    return BudgetKey(service: meter.provider.rawValue, identity: identity, window: meter.slot)
  }

  public func report(for meter: QuotaMeter, at now: Date) -> BudgetReport? {
    guard let key = key(for: meter) else { return nil }
    return meters[key]?.report(at: now, plan: key == plan?.key ? plan : nil)
  }

  /// Each segment contains actual readings, in chronological order.
  public func history(
    for meter: QuotaMeter, range: QuotaHistoryRange, at now: Date
  ) -> [[BudgetReading]] {
    guard let key = key(for: meter) else { return [] }
    return histories[key]?.segments(for: meter, range: range, at: now) ?? []
  }

  public mutating func clearHistory() { histories.removeAll() }

  public func planReport(at now: Date) -> BudgetReport? {
    guard let plan else { return nil }
    return meters[plan.key]?.report(at: now, plan: plan)
  }

  public func proposal(
    for meter: QuotaMeter, at now: Date, target: Date, reserve: Double, mode: BudgetPlanMode
  ) -> BudgetPlan? {
    guard meter.state(at: now) == .current, let key = key(for: meter),
      let monitor = meters[key], let reading = monitor.report(at: now).latest,
      reading.observedAt == meter.observedAt, reading.remainingPercent == meter.remaining,
      BudgetSeries.sameReset(reading.resetsAt, meter.resetsAt)
    else { return nil }
    return monitor.makePlan(at: now, targetAt: target, reservePercent: reserve, mode: mode)
  }

  @discardableResult
  public mutating func start(
    for meter: QuotaMeter, at now: Date, target: Date, reserve: Double, mode: BudgetPlanMode
  ) -> Bool {
    guard plan == nil,
      let candidate = proposal(
        for: meter, at: now, target: target, reserve: reserve, mode: mode
      )
    else { return false }
    plan = candidate
    return true
  }

  public mutating func stop() { plan = nil }

  /// A failed provider must also advance its existing windows, including an
  /// active plan whose window was omitted from a partial response.
  public mutating func ingest(
    _ service: QuotaProvider, values: [QuotaMeter], at now: Date,
    settings: BudgetAlertSettings, cardExpiry: Date? = nil
  ) -> (events: [BudgetAlertEvent], changed: Bool) {
    guard let identity = identities[service] else { return ([], false) }
    var byKey: [BudgetKey: QuotaMeter] = [:]
    for value in values where value.provider == service && value.remaining != nil {
      if let key = key(for: value), byKey[key] == nil { byKey[key] = value }
    }
    let existing = meters.keys.filter { $0.service == service.rawValue && $0.identity == identity }
    var keys = Set(existing).union(byKey.keys)
    // Retain one active plan through partial reads. A provider cannot grow the
    // history indefinitely by advertising a series of new duration keys.
    if keys.count > 4 {
      for key in existing where byKey[key] == nil && plan?.key != key && keys.count > 4 {
        meters[key] = nil
        keys.remove(key)
      }
    }
    var events: [BudgetAlertEvent] = []
    var changed = false
    for key in keys.sorted(by: { $0.window < $1.window }) {
      let value = byKey[key]
      var reading: BudgetReading?
      if let value, let date = value.observedAt, let remaining = value.current(at: now) {
        reading = BudgetReading(
          observedAt: date, remainingPercent: remaining, resetsAt: value.resetsAt,
          resolution: service == .gemini ? 0.1 : 1
        )
      }
      var monitor = meters[key] ?? BudgetMonitor(key: key)
      let update = monitor.observe(
        reading, at: now, plan: key == plan?.key ? plan : nil, settings: settings,
        cardExpiresAt: value?.id == values.first?.id && service == .codex ? cardExpiry : nil
      )
      meters[key] = monitor
      events.append(contentsOf: update.events)
      changed = changed || update.shouldPersist
      if observeHistory(key, reading: reading, at: now) { changed = true }
    }
    let inactive = histories.keys.filter { $0.service == service.rawValue && !keys.contains($0) }
    for key in inactive {
      if observeHistory(key, reading: nil, at: now) { changed = true }
    }
    let historyKeys = histories.keys.filter { $0.service == service.rawValue }.sorted {
      let first = histories[$0]?.newest ?? .distantPast
      let second = histories[$1]?.newest ?? .distantPast
      return first == second ? $0.window < $1.window : first > second
    }
    for discarded in historyKeys.dropFirst(4) {
      histories[discarded] = nil
      changed = true
    }
    return (events, changed)
  }

  private mutating func observeHistory(_ key: BudgetKey, reading: BudgetReading?, at now: Date) -> Bool {
    let existing = histories.removeValue(forKey: key)
    guard existing != nil || reading != nil else { return false }
    var history = existing ?? QuotaHistory()
    let changed = history.observe(reading, at: now)
    if !history.isEmpty { histories[key] = history }
    return changed
  }

  // Gemini has no verified stable account key. Only Codex records with a
  // local fingerprint may survive a restart. One file, one current identity.
  private struct Archive: Codable {
    let version: Int
    let monitors: [BudgetMonitor]
    let plan: BudgetPlan?
    let histories: [SavedHistory]?
  }

  private struct SavedHistory: Codable {
    let key: BudgetKey
    let points: [QuotaHistory.Point]
  }

  private static let maximumArchiveBytes = 3 * 1024 * 1024

  public mutating func restore(from url: URL, fingerprint: String, at now: Date = Date()) throws {
    guard !fingerprint.isEmpty && identities[.codex] == fingerprint,
      FileManager.default.fileExists(atPath: url.path)
    else { return }
    let info = try url.resourceValues(forKeys: [
      .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
    ])
    guard info.isRegularFile == true, info.isSymbolicLink != true,
      (info.fileSize ?? Int.max) <= Self.maximumArchiveBytes
    else { throw CocoaError(.fileReadCorruptFile) }
    let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
    guard archive.version == 1, archive.monitors.count <= 4,
      archive.monitors.allSatisfy({
        $0.key.service == QuotaProvider.codex.rawValue
          && $0.key.identity == fingerprint
      })
    else { return }
    for var monitor in archive.monitors {
      monitor.suspendUntilLiveReading(at: now)
      meters[monitor.key] = monitor
    }
    if let stored = archive.histories, stored.count <= 4,
      Set(stored.map(\.key)).count == stored.count,
      stored.allSatisfy({
        $0.key.service == QuotaProvider.codex.rawValue && $0.key.identity == fingerprint
      })
    {
      for item in stored {
        histories[item.key] = QuotaHistory(restoring: item.points, at: now)
      }
    } else if archive.histories == nil {
      for monitor in archive.monitors {
        // Old files contain observed points but no record of short interruptions.
        let lastObservation = monitor.report(at: now).latest?.observedAt ?? now
        let points = monitor.report(at: min(now, lastObservation)).points.map {
          QuotaHistory.Point(reading: $0, startsSegment: true)
        }
        histories[monitor.key] = QuotaHistory(restoring: points, at: now)
      }
    }
    if let saved = archive.plan, saved.key.service == QuotaProvider.codex.rawValue,
      saved.key.identity == fingerprint, meters[saved.key] != nil, plan == nil
    {
      plan = saved
    }
  }

  public func save(to url: URL) throws {
    let records = meters.values.filter {
      $0.key.service == QuotaProvider.codex.rawValue && $0.key.identity == identities[.codex]
    }.sorted { $0.key.window < $1.key.window }
    let saved = plan?.key.service == QuotaProvider.codex.rawValue ? plan : nil
    let chart = histories.compactMap { key, history -> SavedHistory? in
      guard key.service == QuotaProvider.codex.rawValue, key.identity == identities[.codex] else {
        return nil
      }
      let points = history.archivedPoints
      return points.isEmpty ? nil : SavedHistory(key: key, points: points)
    }.sorted { $0.key.window < $1.key.window }
    if records.isEmpty && saved == nil && chart.isEmpty {
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
      return
    }
    let data = try JSONEncoder().encode(
      Archive(version: 1, monitors: records, plan: saved, histories: chart))
    guard data.count <= Self.maximumArchiveBytes else { throw CocoaError(.fileWriteOutOfSpace) }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    try savePrivateData(data, to: url)
  }
}
