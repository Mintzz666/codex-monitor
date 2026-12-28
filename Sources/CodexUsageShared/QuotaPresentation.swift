import Foundation

/// All provider instants are absolute. SGT is a display preference, never an offset
/// to apply to the provider's calendar-day token bucket identifiers.
public enum MonitorClock: String, Codable, CaseIterable, Sendable {
  case singapore, local

  public var zone: TimeZone {
    switch self {
    case .singapore:
      return TimeZone(identifier: "Asia/Singapore") ?? TimeZone(secondsFromGMT: 28_800)!
    case .local: return .autoupdatingCurrent
    }
  }

  public var calendar: Calendar {
    var result = Calendar(identifier: .gregorian)
    result.timeZone = zone
    return result
  }

  public func label(_ language: AppLanguage) -> String {
    self == .singapore ? "SGT" : language.choose("本地", "Local")
  }

  // Menu, tooltip and chart labels repeat the same handful of formats. A
  // published formatter is read-only. The cache bounds even custom patterns.
  private static let formatters: NSCache<NSString, DateFormatter> = {
    let cache = NSCache<NSString, DateFormatter>()
    cache.countLimit = 24
    return cache
  }()

  public func format(_ date: Date, _ pattern: String, language: AppLanguage = .english) -> String {
    let key = "\(rawValue)/\(zone.identifier)/\(language.rawValue)/\(pattern)" as NSString
    if let cached = Self.formatters.object(forKey: key) {
      return cached.string(from: date)
    }
    let formatter = DateFormatter()
    formatter.locale = language.locale
    formatter.calendar = calendar
    formatter.timeZone = zone
    formatter.dateFormat = pattern
    Self.formatters.setObject(formatter, forKey: key)
    return formatter.string(from: date)
  }

  public func stamp(_ date: Date, relativeTo now: Date, seconds: Bool = false) -> String {
    let today = calendar.isDate(date, inSameDayAs: now)
    return format(date, today ? (seconds ? "HH:mm:ss" : "HH:mm") : "M/d HH:mm")
  }
}

extension AppLanguage {
  public func choose(_ zh: String, _ en: String) -> String {
    self == .simplifiedChinese ? zh : en
  }
}

public enum QuotaProvider: String, CaseIterable, Sendable, Identifiable {
  case codex = "Codex"
  case gemini = "Gemini"
  public var id: String { rawValue }
}

public enum QuotaState: Equatable, Sendable {
  case current, cached, pendingReset, unavailable

  public static let lifetime: TimeInterval = 150

  public static func resolve(
    observedAt: Date?, resetsAt: Date?, cached: Bool = false, now: Date
  ) -> Self {
    guard let observedAt, observedAt.timeIntervalSinceReferenceDate.isFinite else {
      return .unavailable
    }
    if let resetsAt, resetsAt <= now { return .pendingReset }
    let age = now.timeIntervalSince(observedAt)
    if cached || !(-5..<lifetime).contains(age) { return .cached }
    return .current
  }

  public func label(_ language: AppLanguage) -> String {
    switch self {
    case .current: return language.choose("已更新", "Updated")
    case .cached: return language.choose("上次记录", "Cached")
    case .pendingReset: return language.choose("重置待确认", "Awaiting reset")
    case .unavailable: return language.choose("暂不可用", "Unavailable")
    }
  }
}

/// A decimal must never round a nonempty bucket to zero. Keep high quotas
/// compact and reserve the fractional digit for an actionable low reading.
public enum QuotaFormat {
  public static func percent(_ remaining: Double?) -> String {
    guard let remaining, remaining.isFinite, (0...100).contains(remaining) else { return "—" }
    if remaining > 0 && remaining < 0.1 { return "<0.1%" }
    if remaining > 99 && remaining < 100 { return ">99%" }
    if remaining < 10, remaining.rounded() != remaining {
      return String(format: "%.1f%%", min(9.9, remaining))
    }
    return "\(Int(remaining.rounded()))%"
  }

  public static func span(_ interval: TimeInterval, language: AppLanguage) -> String {
    guard interval.isFinite, interval > 0 else { return "—" }
    let minutes = max(1, Int(ceil(min(interval, 31_536_000_000) / 60)))
    let d = minutes / 1440
    let h = minutes / 60 % 24
    let m = minutes % 60
    if d > 0 { return language.choose("\(d) 天 \(h) 小时", "\(d)d \(h)h") }
    if h > 0 { return language.choose("\(h) 小时 \(m) 分", "\(h)h \(m)m") }
    return language.choose("\(m) 分钟", "\(m)m")
  }
}

public struct QuotaMeter: Equatable, Identifiable, Sendable {
  public let provider: QuotaProvider
  public let minutes: Int
  public let remaining: Double?
  public let observedAt: Date?
  public let resetsAt: Date?
  public let cached: Bool

  public init(
    _ provider: QuotaProvider, minutes: Int, remaining: Double?,
    observedAt: Date?, resetsAt: Date?, cached: Bool = false
  ) {
    self.provider = provider
    self.minutes = minutes
    if let remaining, remaining.isFinite, (0...100).contains(remaining), minutes > 0 {
      self.remaining = remaining
    } else {
      self.remaining = nil
    }
    self.observedAt = observedAt
    self.resetsAt = resetsAt
    self.cached = cached
  }

  /// Inferred start of this allowance window, not an observed sample.
  public var cycleStart: Date? {
    guard let resetsAt, minutes > 0 else { return nil }
    return resetsAt.addingTimeInterval(-Double(minutes) * 60)
  }

  public var isWeekly: Bool { (8640...11520).contains(minutes) }
  public var slot: String { isWeekly ? "weekly" : "\(minutes)m" }
  public var id: String { provider.rawValue + "/" + slot }
  public func label(_ language: AppLanguage) -> String {
    if isWeekly { return language.choose("周额度", "Weekly") }
    if minutes <= 0 { return language.choose("额度", "Quota") }
    if minutes % 1440 == 0 {
      return language.choose("\(minutes / 1440) 天", "\(minutes / 1440) days")
    }
    if minutes % 60 == 0 { return language.choose("\(minutes / 60) 小时", "\(minutes / 60) hours") }
    return language.choose("\(minutes) 分钟", "\(minutes) min")
  }

  public func state(at now: Date) -> QuotaState {
    guard remaining != nil else { return .unavailable }
    return .resolve(observedAt: observedAt, resetsAt: resetsAt, cached: cached, now: now)
  }

  public func current(at now: Date) -> Double? {
    state(at: now) == .current ? remaining : nil
  }

  public func deadlines(after now: Date) -> [Date] {
    guard remaining != nil else { return [] }
    return [observedAt?.addingTimeInterval(QuotaState.lifetime), resetsAt].compactMap { $0 }
      .filter { $0 > now }
  }

  public static func codex(_ snapshot: SharedUsageSnapshot?, offline: Bool = false) -> [Self] {
    guard let s = snapshot else { return [] }
    let cached = offline || s.isCached == true
    var result = [
      Self(
        .codex, minutes: s.windowDurationMinutes ?? 10_080, remaining: s.remainingPercent,
        observedAt: s.updatedAt, resetsAt: s.resetsAt, cached: cached)
    ]
    for w in s.additionalWindows ?? [] {
      let other = Self(
        .codex, minutes: w.windowDurationMinutes, remaining: w.remainingPercent,
        observedAt: s.updatedAt, resetsAt: w.resetsAt, cached: cached)
      if !result.contains(where: { $0.id == other.id }) { result.append(other) }
    }
    return result
  }

  public static func gemini(_ snapshot: GeminiQuotaSnapshot?, cached: Bool = false) -> [Self] {
    guard let s = snapshot else { return [] }
    return [(10_080, s.weekly), (300, s.fiveHour)].map { duration, window in
      Self(
        .gemini, minutes: duration, remaining: window?.remainingPercent,
        observedAt: s.fetchedAt, resetsAt: window?.resetsAt, cached: cached)
    }
  }
}
