import Foundation

public struct SharedUsageWindow: Codable, Equatable, Sendable, Identifiable {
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

public struct SharedDailyTokenUsage: Codable, Equatable, Sendable, Identifiable {
  public let startDate: String
  public let tokens: Int64

  public init(startDate: String, tokens: Int64) {
    self.startDate = startDate
    self.tokens = tokens
  }

  public var id: String { startDate }
}

public struct SharedUsageSnapshot: Codable, Equatable, Sendable {
  public static let reportedDailyTokenUsageVersion = 1

  public let usedPercent: Double
  public let resetsAt: Date?
  public let planType: String?
  public let limitName: String?
  public let updatedAt: Date
  public let windowDurationMinutes: Int?
  public let languageCode: String?
  public let subscriptionID: String?
  public let additionalWindows: [SharedUsageWindow]?
  public let dailyTokenUsage: [SharedDailyTokenUsage]?
  public let dailyTokenUsageVersion: Int?
  public let lifetimeTokens: Int64?
  public let accountFingerprint: String?
  public let rateLimitsJSON: String?
  public let quotaSourceVersion: Int?
  public let isCached: Bool?

  public init(
    usedPercent: Double,
    resetsAt: Date?,
    planType: String?,
    limitName: String?,
    updatedAt: Date,
    windowDurationMinutes: Int? = nil,
    languageCode: String? = nil,
    subscriptionID: String? = nil,
    additionalWindows: [SharedUsageWindow]? = nil,
    dailyTokenUsage: [SharedDailyTokenUsage]? = nil,
    dailyTokenUsageVersion: Int? = nil,
    lifetimeTokens: Int64? = nil,
    accountFingerprint: String? = nil,
    rateLimitsJSON: String? = nil,
    quotaSourceVersion: Int? = nil,
    isCached: Bool? = nil
  ) {
    self.usedPercent = min(100, max(0, usedPercent))
    self.resetsAt = resetsAt
    self.planType = planType
    self.limitName = limitName
    self.updatedAt = updatedAt
    self.windowDurationMinutes = windowDurationMinutes
    self.languageCode = languageCode
    self.subscriptionID = subscriptionID
    self.additionalWindows = additionalWindows
    self.dailyTokenUsage = dailyTokenUsage
    self.dailyTokenUsageVersion = dailyTokenUsageVersion
    self.lifetimeTokens = lifetimeTokens
    self.accountFingerprint = accountFingerprint
    self.rateLimitsJSON = rateLimitsJSON
    self.quotaSourceVersion = quotaSourceVersion
    self.isCached = isCached
  }

  public var remainingPercent: Double {
    max(0, 100 - usedPercent)
  }

  public var reportedDailyTokenUsage: [SharedDailyTokenUsage]? {
    // Older writers padded every missing day with a zero indistinguishable
    // from a reported zero. Retain known positive counts from those caches.
    let minimum: Int64 = dailyTokenUsageVersion == Self.reportedDailyTokenUsageVersion ? 0 : 1
    return dailyTokenUsage?.filter { $0.tokens >= minimum }
  }

  public func isStale(
    relativeTo date: Date = Date(),
    maxAge: TimeInterval = QuotaState.lifetime
  ) -> Bool {
    if isCached == true || Self.isStale(updatedAt: updatedAt, relativeTo: date, maxAge: maxAge) {
      return true
    }
    let resets = [resetsAt] + (additionalWindows ?? []).map(\.resetsAt)
    return resets.compactMap { $0 }.contains { $0 <= date }
  }

  public static func isStale(
    updatedAt: Date, relativeTo date: Date = Date(), maxAge: TimeInterval = QuotaState.lifetime
  ) -> Bool {
    let age = date.timeIntervalSince(updatedAt)
    return age < -5 || age >= maxAge
  }

  public func withoutQuotaMetadata(cached: Bool? = nil) -> SharedUsageSnapshot {
    SharedUsageSnapshot(
      usedPercent: usedPercent,
      resetsAt: resetsAt,
      planType: planType,
      limitName: limitName,
      updatedAt: updatedAt,
      windowDurationMinutes: windowDurationMinutes,
      languageCode: languageCode,
      subscriptionID: subscriptionID,
      additionalWindows: additionalWindows,
      dailyTokenUsage: dailyTokenUsage,
      dailyTokenUsageVersion: dailyTokenUsageVersion,
      lifetimeTokens: lifetimeTokens,
      isCached: cached ?? isCached
    )
  }
}

public enum SharedUsageConfiguration {
  public static let widgetKind = "com.example.codexmonitor.usage-widget"
  public static let fallbackAppGroupIdentifier =
    "group.com.example.codexmonitor"

  public static func appGroupIdentifier(
    bundle: Bundle = .main
  ) -> String {
    guard
      let value = bundle.object(
        forInfoDictionaryKey: "CodexUsageAppGroupIdentifier"
      ) as? String,
      !value.isEmpty,
      !value.contains("$(")
    else {
      return fallbackAppGroupIdentifier
    }
    return value
  }
}
