import Foundation

struct RPCEnvelope<Result: Decodable & Sendable>: Decodable, Sendable {
  let id: Int?
  let result: Result?
  let error: RPCErrorPayload?
}

struct RPCErrorPayload: Decodable, Sendable, LocalizedError {
  let code: Int
  let message: String

  var errorDescription: String? {
    "Codex app-server 错误 \(code)：\(message)"
  }
}

struct AccountReadResult: Decodable, Sendable {
  let account: CodexAccount?
  let requiresOpenaiAuth: Bool?
}

struct CodexAccount: Decodable, Sendable {
  let type: String?
  let planType: String?
}

public struct RateLimitsReadResult: Decodable, Sendable {
  let codex: CodexRateLimitSnapshot?

  private enum Keys: String, CodingKey { case rateLimitsByLimitId, rateLimits, codex }

  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Keys.self)
    // Match the Badge. A present Codex entry is authoritative, even if it
    // is empty. Never borrow windows from a stale mirror or another product.
    if fields.contains(.rateLimitsByLimitId), try !fields.decodeNil(forKey: .rateLimitsByLimitId) {
      let groups = try fields.nestedContainer(keyedBy: Keys.self, forKey: .rateLimitsByLimitId)
      if groups.contains(.codex) {
        codex = try groups.decodeIfPresent(CodexRateLimitSnapshot.self, forKey: .codex)
        return
      }
    }
    codex = try fields.decodeIfPresent(CodexRateLimitSnapshot.self, forKey: .rateLimits)
  }
}

struct AccountUsageReadResult: Decodable, Sendable {
  let summary: AccountUsageSummary?
  let dailyUsageBuckets: [AccountDailyUsageBucket]?
}

struct AccountUsageSummary: Decodable, Sendable {
  let lifetimeTokens: Int64?
  let peakDailyTokens: Int64?
  let longestRunningTurnSec: Int64?
  let currentStreakDays: Int?
  let longestStreakDays: Int?
}

struct AccountDailyUsageBucket: Decodable, Sendable {
  let startDate: String
  let tokens: Int64
}

struct CodexRateLimitSnapshot: Decodable, Sendable {
  let limitId: String?
  let limitName: String?
  let planType: String?
  let primary: CodexRateLimitWindow?
  let secondary: CodexRateLimitWindow?
  let rateLimitReachedType: String?

  private enum CodingKeys: String, CodingKey {
    case limitId, limitName, planType, primary, secondary, rateLimitReachedType
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    limitId = try fields.decodeIfPresent(String.self, forKey: .limitId)
    limitName = try? fields.decode(String.self, forKey: .limitName)
    planType = try? fields.decode(String.self, forKey: .planType)
    primary = try? fields.decode(CodexRateLimitWindow.self, forKey: .primary)
    secondary = try? fields.decode(CodexRateLimitWindow.self, forKey: .secondary)
    rateLimitReachedType = try? fields.decode(String.self, forKey: .rateLimitReachedType)
  }
}

struct CodexRateLimitWindow: Decodable, Sendable {
  let usedPercent: Double?
  let windowDurationMins: Int?
  let resetsAt: Int64?

  private enum CodingKeys: String, CodingKey {
    case usedPercent
    case windowDurationMins
    case windowDurationSeconds
    case resetsAt
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    // Overages exhaust a window, but a negative value must never imply
    // that a malformed response restored all of the user's allowance.
    usedPercent = container.decodeFlexibleDouble(forKey: .usedPercent).flatMap {
      $0 >= 0 ? $0 : nil
    }

    if let minutes = container.decodeFlexibleInt(
      forKey: .windowDurationMins
    ), minutes > 0 {
      windowDurationMins = minutes
    } else if let seconds = container.decodeFlexibleInt(
      forKey: .windowDurationSeconds
    ), seconds > 0 {
      windowDurationMins = 1 + (seconds - 1) / 60
    } else {
      windowDurationMins = nil
    }

    // The protocol uses Unix seconds. Reject missing sentinels and values
    // outside the calendar range instead of displaying a reset in 1970.
    resetsAt = container.decodeFlexibleInt64(forKey: .resetsAt).flatMap {
      (1...253_402_300_799).contains($0) ? $0 : nil
    }
  }
}

extension KeyedDecodingContainer {
  fileprivate func decodeFlexibleDouble(forKey key: Key) -> Double? {
    let value =
      (try? decode(Double.self, forKey: key))
      ?? (try? decode(String.self, forKey: key)).flatMap(Double.init)
    guard let value, value.isFinite else { return nil }
    return value
  }

  fileprivate func decodeFlexibleInt(forKey key: Key) -> Int? {
    if let value = try? decode(Int.self, forKey: key) { return value }
    if let string = try? decode(String.self, forKey: key) { return Int(string) }
    return (try? decode(Double.self, forKey: key)).flatMap(Int.init(exactly:))
  }

  fileprivate func decodeFlexibleInt64(forKey key: Key) -> Int64? {
    if let value = try? decode(Int64.self, forKey: key) { return value }
    if let string = try? decode(String.self, forKey: key) {
      if let value = Int64(string) { return value }
      let formatter = ISO8601DateFormatter()
      if let date = formatter.date(from: string) { return Int64(date.timeIntervalSince1970) }
      formatter.formatOptions.insert(.withFractionalSeconds)
      return formatter.date(from: string).map { Int64($0.timeIntervalSince1970) }
    }
    return (try? decode(Double.self, forKey: key)).flatMap(Int64.init(exactly:))
  }
}

public struct UsageWindow: Sendable, Equatable, Identifiable {
  public let id: String
  public let label: String?
  public let usedPercent: Double
  public let windowDurationMinutes: Int
  public let resetsAt: Date?

  public init(
    id: String,
    label: String?,
    usedPercent: Double,
    windowDurationMinutes: Int,
    resetsAt: Date?
  ) {
    self.id = id
    self.label = label
    self.usedPercent = min(100, max(0, usedPercent))
    self.windowDurationMinutes = windowDurationMinutes
    self.resetsAt = resetsAt
  }

  public var remainingPercent: Double { max(0, 100 - usedPercent) }
}

public struct DailyTokenUsage: Sendable, Equatable, Identifiable {
  public let startDate: String
  public let tokens: Int64

  public init(startDate: String, tokens: Int64) {
    self.startDate = startDate
    self.tokens = tokens
  }

  public var id: String { startDate }
}

public enum DailyTokenSeries {
  public static func sevenDaysEnding(
    on date: Date,
    buckets: [DailyTokenUsage],
    timeZone: TimeZone = .current
  ) -> [DailyTokenUsage] {
    var valuesByDate: [String: Int64] = [:]
    for bucket in buckets where bucket.tokens >= 0 {
      let current = valuesByDate[bucket.startDate, default: 0]
      let (sum, overflow) = current.addingReportingOverflow(bucket.tokens)
      valuesByDate[bucket.startDate] = overflow ? .max : sum
    }

    return sevenDayKeys(endingOn: date, timeZone: timeZone).compactMap { key in
      valuesByDate[key].map { DailyTokenUsage(startDate: key, tokens: $0) }
    }
  }

  public static func sevenDayKeys(endingOn date: Date, timeZone: TimeZone) -> [String] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone

    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd"

    let today = calendar.startOfDay(for: date)
    return (-6...0).compactMap { offset in
      calendar.date(byAdding: .day, value: offset, to: today).map(formatter.string(from:))
    }
  }
}

public struct TokenUsage: Sendable, Equatable {
  public let lifetimeTokens: Int64?
  public let peakDailyTokens: Int64?
  public let currentStreakDays: Int?
  public let reportedDailyBuckets: [DailyTokenUsage]?
  public var dailyBuckets: [DailyTokenUsage] { reportedDailyBuckets ?? [] }

  public init(
    lifetimeTokens: Int64?,
    peakDailyTokens: Int64?,
    currentStreakDays: Int?,
    dailyBuckets: [DailyTokenUsage]?
  ) {
    self.lifetimeTokens = lifetimeTokens
    self.peakDailyTokens = peakDailyTokens
    self.currentStreakDays = currentStreakDays
    self.reportedDailyBuckets = dailyBuckets
  }
}

public struct UsageSnapshot: Sendable, Equatable {
  public let usedPercent: Double
  public let windowDurationMinutes: Int
  public let resetsAt: Date?
  public let planType: String?
  public let limitName: String?
  public let reachedLimitType: String?
  public let additionalWindows: [UsageWindow]
  public let tokenUsage: TokenUsage?
  public let accountFingerprint: String?
  public let rateLimitsJSON: String?
  public let observedAt: Date?

  public init(
    usedPercent: Double,
    windowDurationMinutes: Int,
    resetsAt: Date?,
    planType: String?,
    limitName: String?,
    reachedLimitType: String?,
    additionalWindows: [UsageWindow] = [],
    tokenUsage: TokenUsage? = nil,
    accountFingerprint: String? = nil,
    rateLimitsJSON: String? = nil,
    observedAt: Date? = nil
  ) {
    self.usedPercent = usedPercent
    self.windowDurationMinutes = windowDurationMinutes
    self.resetsAt = resetsAt
    self.planType = planType
    self.limitName = limitName
    self.reachedLimitType = reachedLimitType
    self.additionalWindows = additionalWindows
    self.tokenUsage = tokenUsage
    self.accountFingerprint = accountFingerprint
    self.rateLimitsJSON = rateLimitsJSON
    self.observedAt = observedAt
  }

  public var remainingPercent: Double {
    max(0, 100 - usedPercent)
  }

  /// Only known product tiers can cross the local sharing boundary.
  public var sharedPlanType: String? {
    guard let plan = planType?.lowercased() else { return nil }
    switch plan {
    case "free", "go", "plus", "pro", "prolite", "team", "business", "enterprise", "edu":
      return plan
    default:
      return nil
    }
  }

  public func attaching(tokenUsage: TokenUsage?) -> UsageSnapshot {
    UsageSnapshot(
      usedPercent: usedPercent,
      windowDurationMinutes: windowDurationMinutes,
      resetsAt: resetsAt,
      planType: planType,
      limitName: limitName,
      reachedLimitType: reachedLimitType,
      additionalWindows: additionalWindows,
      tokenUsage: tokenUsage,
      accountFingerprint: accountFingerprint,
      rateLimitsJSON: rateLimitsJSON,
      observedAt: observedAt
    )
  }

  public func attaching(
    accountFingerprint: String?,
    rateLimitsJSON: String?
  ) -> UsageSnapshot {
    UsageSnapshot(
      usedPercent: usedPercent,
      windowDurationMinutes: windowDurationMinutes,
      resetsAt: resetsAt,
      planType: planType,
      limitName: limitName,
      reachedLimitType: reachedLimitType,
      additionalWindows: additionalWindows,
      tokenUsage: tokenUsage,
      accountFingerprint: accountFingerprint,
      rateLimitsJSON: rateLimitsJSON,
      observedAt: observedAt
    )
  }
}

/// A background deadline is measured from the most recent completed read.
/// The server remains authoritative when a window rolls over.
public enum UsageRefreshPolicy {
  public static func delay(
    failures: Int, resets: [Date], now: Date = Date()
  ) -> TimeInterval {
    if failures > 0 { return failures == 1 ? 15 : failures == 2 ? 30 : 60 }
    let remaining = resets.map { $0.timeIntervalSince(now) }.filter { $0 > 0 }.min()
    return min(60, (remaining ?? 60) + 1)
  }

  public static func isFresh(
    updatedAt: Date, resets: [Date], maxAge: TimeInterval, now: Date = Date()
  ) -> Bool {
    isWindowFresh(observedAt: updatedAt, resetsAt: resets.min(), maxAge: maxAge, now: now)
  }

  public static func isWindowFresh(
    observedAt: Date?, resetsAt: Date?, maxAge: TimeInterval = 150, now: Date = Date()
  ) -> Bool {
    guard let observedAt else { return false }
    let age = now.timeIntervalSince(observedAt)
    return age >= -5 && age < maxAge && (resetsAt.map { $0 > now } ?? true)
  }
}

public enum UsageSelectionError: LocalizedError, Equatable {
  case noRateLimits
  case noWeeklyWindow
  case missingUsagePercent

  public var errorDescription: String? {
    switch self {
    case .noRateLimits:
      return "Codex 没有返回限额数据"
    case .noWeeklyWindow:
      return "Codex 返回了限额数据，但缺少有效的限额周期"
    case .missingUsagePercent:
      return "Codex 限额窗口缺少有效的使用百分比"
    }
  }
}

public enum WeeklyUsageSelector {
  private static let weeklyWindowMinutes = 7 * 24 * 60
  private static let acceptedWindowRange = (6 * 24 * 60)...(8 * 24 * 60)

  public static func select(
    from result: RateLimitsReadResult,
    accountPlanType: String?
  ) throws -> UsageSnapshot {
    try select(from: result, accountPlanType: accountPlanType, observedAt: nil)
  }

  public static func select(
    from result: RateLimitsReadResult,
    accountPlanType: String?,
    observedAt: Date?
  ) throws -> UsageSnapshot {
    guard let group = result.codex, group.limitId == nil || group.limitId == "codex" else {
      throw UsageSelectionError.noRateLimits
    }

    let windows = [group.primary, group.secondary].compactMap { $0 }
    guard !windows.isEmpty else { throw UsageSelectionError.noRateLimits }
    let timed = windows.enumerated().filter { $0.element.windowDurationMins != nil }
    guard !timed.isEmpty else { throw UsageSelectionError.noWeeklyWindow }
    let usable = timed.filter { $0.element.usedPercent != nil }
    let weekly = usable.filter { acceptedWindowRange.contains($0.element.windowDurationMins ?? 0) }
    let closestWeek = weekly.min {
      abs(($0.element.windowDurationMins ?? 0) - weeklyWindowMinutes)
        < abs(($1.element.windowDurationMins ?? 0) - weeklyWindowMinutes)
    }
    guard
      let chosen = closestWeek
        ?? usable.first(where: { $0.element.windowDurationMins == 300 })
        ?? usable.first,
      let percent = chosen.element.usedPercent, let minutes = chosen.element.windowDurationMins
    else {
      throw UsageSelectionError.missingUsagePercent
    }

    let name = group.limitName ?? group.limitId ?? "codex"
    let additional = usable.compactMap { index, window -> UsageWindow? in
      guard index != chosen.offset, let duration = window.windowDurationMins,
        !acceptedWindowRange.contains(duration),
        let used = window.usedPercent
      else { return nil }
      let reset = window.resetsAt.map(String.init) ?? "unknown"
      return UsageWindow(
        id: "codex-\(duration)-\(reset)",
        label: name,
        usedPercent: used,
        windowDurationMinutes: duration,
        resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
      )
    }
    return UsageSnapshot(
      usedPercent: min(100, max(0, percent)),
      windowDurationMinutes: minutes,
      resetsAt: chosen.element.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
      planType: accountPlanType ?? group.planType,
      limitName: name,
      reachedLimitType: group.rateLimitReachedType,
      additionalWindows: additional,
      observedAt: observedAt
    )
  }
}
