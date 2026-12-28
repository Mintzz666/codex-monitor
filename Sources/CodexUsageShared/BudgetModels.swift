import Foundation

public enum QuotaHistoryRange: String, CaseIterable, Identifiable, Sendable {
  case sinceReset, sixHours, sevenDays

  public var id: Self { self }

  public var maximumLookback: TimeInterval {
    switch self {
    case .sixHours: return 6 * 3600
    case .sinceReset, .sevenDays: return 7 * 24 * 3600
    }
  }
}

public struct BudgetKey: Codable, Hashable, Sendable {
  public let service: String
  public let identity: String
  public let window: String

  public init(service: String, identity: String, window: String) {
    self.service = service
    self.identity = identity
    self.window = window
  }
}

public struct BudgetReading: Codable, Equatable, Sendable {
  public let observedAt: Date
  public let remainingPercent: Double
  public let resetsAt: Date?
  public let resolution: Double

  /// Resolution is the smallest distinguishable balance change in percentage points.
  public init(
    observedAt: Date, remainingPercent: Double, resetsAt: Date?, resolution: Double = 1
  ) {
    self.observedAt = observedAt
    self.remainingPercent = remainingPercent
    self.resetsAt = resetsAt
    self.resolution = resolution
  }
}

public struct BudgetTrend: Equatable, Sendable {
  public let period: TimeInterval
  public let elapsed: TimeInterval?
  public let dropPercent: Double?
  public let ratePerHour: Double?
}

public struct BudgetExhaustion: Equatable, Sendable {
  public let earliest: Date
  public let latest: Date
  public let mayReachReset: Bool
}

public enum BudgetPlanMode: String, Codable, Hashable, Sendable {
  case reserve
  case useUntilReset
}

public struct BudgetPlan: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public let key: BudgetKey
  public let startedAt: Date
  public let targetAt: Date
  public let reservePercent: Double
  public let mode: BudgetPlanMode
  public let baseline: BudgetReading
  let generation: UInt64
  let resetAnchor: Date
}

public enum BudgetPlanStatus: String, Codable, Sendable {
  case active
  case atReserve
  case unavailable
  case completed
  case completedBelowReserve
  case endedUnverified
  case windowChanged

  var isVerifiedOutcome: Bool { self == .completed || self == .completedBelowReserve }
}

public enum BudgetPlanRisk: String, Sendable {
  case onTrack
  case pacingTooFast
  case reserveReached
  case unknown
  case ended
}

public struct BudgetPlanProgress: Equatable, Sendable {
  public let status: BudgetPlanStatus
  public let targetAt: Date
  public let consumedPercent: Double?
  public let budgetRemainingPercent: Double?
  public let suggestedRatePerHour: Double?
  public let projectedRemaining: ClosedRange<Double>?
  public let risk: BudgetPlanRisk
}

public enum BudgetAlertKind: String, CaseIterable, Codable, Sendable {
  case lowQuota
  case acceleratedUse
  case earlyExhaustion
  case verifiedReset
  case unavailable
  case cardExpiry
  case planPace
  case planReserve
  case planEnded
}

public struct BudgetAlertSettings: Codable, Equatable, Sendable {
  public var enabled: Set<BudgetAlertKind>
  public var lowQuotaThreshold: Double

  public init(
    enabled: Set<BudgetAlertKind> = Set(BudgetAlertKind.allCases), lowQuotaThreshold: Double = 10
  ) {
    self.enabled = enabled
    self.lowQuotaThreshold = lowQuotaThreshold
  }
}

public struct BudgetAlertEvent: Equatable, Sendable {
  public let kind: BudgetAlertKind
  public let key: BudgetKey
  public let occurredAt: Date
  /// For plan endings, the verified closing balance. Other events carry the current balance.
  public let remainingPercent: Double?
  public let relatedAt: Date?
  public let planStatus: BudgetPlanStatus?
}

public struct BudgetReport: Equatable, Sendable {
  public let latest: BudgetReading?
  public let isCurrent: Bool
  public let trends: [BudgetTrend]
  public let points: [BudgetReading]
  public let exhaustion: BudgetExhaustion?
  public let plan: BudgetPlanProgress?
}

public struct BudgetUpdate: Equatable, Sendable {
  public let report: BudgetReport
  public let events: [BudgetAlertEvent]
  public let shouldPersist: Bool
}
