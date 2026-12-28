import Foundation

enum BudgetSeries {
  static let periods: [TimeInterval] = [30 * 60, 60 * 60, 3 * 60 * 60]
  static let sampleInterval: TimeInterval = 3 * 60
  static let anchorTolerance: TimeInterval = 4 * 60
  static let maximumGap: TimeInterval = 15 * 60
  static let freshness: TimeInterval = 150
  static let maximumSamples = 72

  static func sameReset(_ left: Date?, _ right: Date?) -> Bool {
    switch (left, right) {
    case (nil, nil): return true
    case (let left?, let right?): return abs(left.timeIntervalSince(right)) <= 1
    default: return false
    }
  }

  struct Measurement {
    let start: BudgetReading
    let elapsed: TimeInterval
    let drop: Double
    let uncertainty: Double

    var rate: Double { drop * 3600 / elapsed }
    var slowRate: Double { max(0, drop - uncertainty) * 3600 / elapsed }
    var fastRate: Double { (drop + uncertainty) * 3600 / elapsed }
  }

  static func isCurrent(_ reading: BudgetReading, at now: Date) -> Bool {
    let age = now.timeIntervalSince(reading.observedAt)
    return (-5..<freshness).contains(age)
      && (0...100).contains(reading.remainingPercent)
      && reading.resolution > 0 && reading.resolution <= 100
      && (reading.resetsAt.map {
        $0.timeIntervalSinceReferenceDate.isFinite && $0 > now && $0 > reading.observedAt
      } ?? true)
  }

  static func measurement(
    endingAt end: BudgetReading, period: TimeInterval, samples: [BudgetReading]
  ) -> Measurement? {
    // A missing reset date cannot identify the allowance cycle for a rate calculation.
    guard end.resetsAt != nil else { return nil }
    let target = end.observedAt.addingTimeInterval(-period)
    guard
      let start = samples.min(by: {
        abs($0.observedAt.timeIntervalSince(target)) < abs($1.observedAt.timeIntervalSince(target))
      }), abs(start.observedAt.timeIntervalSince(target)) <= anchorTolerance
    else { return nil }
    let drop = start.remainingPercent - end.remainingPercent
    let uncertainty = (start.resolution + end.resolution) / 2
    guard drop > uncertainty || (drop == 0 && uncertainty <= 1) else { return nil }
    return Measurement(
      start: start, elapsed: end.observedAt.timeIntervalSince(start.observedAt),
      drop: drop, uncertainty: uncertainty)
  }

  static func forecast(
    reading: BudgetReading, rates: [Measurement], at now: Date
  ) -> BudgetExhaustion? {
    guard reading.remainingPercent > 0, let reset = reading.resetsAt,
      let slowRate = rates.map(\.slowRate).min(), slowRate > 0,
      let fastRate = rates.map(\.fastRate).max(), fastRate > slowRate
    else { return nil }
    let balanceUncertainty = reading.resolution / 2
    let soonest = max(0, reading.remainingPercent - balanceUncertainty) / fastRate * 3600
    let furthest = (reading.remainingPercent + balanceUncertainty) / slowRate * 3600
    let earliest = max(now, reading.observedAt.addingTimeInterval(soonest))
    guard earliest < reset else { return nil }
    let latest = max(earliest, reading.observedAt.addingTimeInterval(furthest))
    return BudgetExhaustion(
      earliest: earliest, latest: min(latest, reset), mayReachReset: latest >= reset)
  }
}

/// Chart samples are independent of the shorter series used for rates and forecasts.
struct QuotaHistory {
  static let maximumPoints =
    Int(QuotaHistoryRange.sevenDays.maximumLookback / BudgetSeries.sampleInterval) + 1

  struct Point: Codable, Equatable {
    let reading: BudgetReading
    let startsSegment: Bool
  }

  private var points: [Point] = []
  private var latest: Point?
  private var resetAnchor: Date?
  private var interrupted = false
  private var lastAttemptAt: Date?

  init() {}

  init?(restoring points: [Point], at now: Date) {
    guard points.count <= Self.maximumPoints,
      points.allSatisfy({ BudgetSeries.isCurrent($0.reading, at: $0.reading.observedAt) }),
      zip(points, points.dropFirst()).allSatisfy({ $0.reading.observedAt < $1.reading.observedAt })
    else { return nil }
    self.points = points.filter {
      (0...QuotaHistoryRange.sevenDays.maximumLookback).contains(
        now.timeIntervalSince($0.reading.observedAt))
    }
    latest = self.points.last
    // Even a quick relaunch interrupts observation.
    interrupted = true
    lastAttemptAt = now
  }

  var archivedPoints: [Point] {
    guard let latest, latest != points.last else { return points }
    return Array((points + [latest]).suffix(Self.maximumPoints))
  }

  var newest: Date { latest?.reading.observedAt ?? .distantPast }
  var isEmpty: Bool { latest == nil }

  mutating func observe(_ reading: BudgetReading?, at now: Date) -> Bool {
    guard now.timeIntervalSinceReferenceDate.isFinite else { return false }
    let cutoff = now.addingTimeInterval(-QuotaHistoryRange.sevenDays.maximumLookback)
    let rolledBack = lastAttemptAt.map { now.timeIntervalSince($0) < -5 } ?? false
    lastAttemptAt = rolledBack ? now : max(lastAttemptAt ?? now, now)
    let count = points.count
    points.removeAll {
      $0.reading.observedAt < cutoff || (rolledBack && $0.reading.observedAt >= now)
    }
    var changed = points.count != count
    if rolledBack || newest < cutoff {
      latest = points.last
      interrupted = true
    }
    guard let reading, BudgetSeries.isCurrent(reading, at: now) else {
      interrupted = true
      return changed
    }

    let prior = latest?.reading
    if let prior, reading.observedAt <= prior.observedAt {
      if reading != prior { interrupted = true }
      return changed
    }
    let crossedReset = resetAnchor.map { reading.observedAt >= $0 } ?? false
    let startsSegment =
      interrupted || crossedReset || !BudgetSeries.sameReset(resetAnchor, reading.resetsAt)
      || prior.map {
        reading.observedAt.timeIntervalSince($0.observedAt) > BudgetSeries.maximumGap
          || reading.remainingPercent > $0.remainingPercent + 0.000_001
          || ($0.resetsAt.map { reading.observedAt >= $0 } ?? false)
      } ?? true
    let point = Point(reading: reading, startsSegment: startsSegment)
    if startsSegment {
      if let latest, latest != points.last { points.append(latest) }
      resetAnchor = reading.resetsAt
    }
    if startsSegment
      || points.last.map({
        reading.observedAt.timeIntervalSince($0.reading.observedAt) >= BudgetSeries.sampleInterval
      }) ?? true
    {
      points.append(point)
      if points.count > Self.maximumPoints {
        points.removeFirst(points.count - Self.maximumPoints)
      }
      changed = true
    }
    latest = point
    interrupted = false
    return changed
  }

  func segments(for meter: QuotaMeter, range: QuotaHistoryRange, at now: Date) -> [[BudgetReading]]
  {
    var result: [[BudgetReading]] = []
    var cutoff = now.addingTimeInterval(-range.maximumLookback)
    if range == .sinceReset {
      guard let start = meter.cycleStart, let reset = meter.resetsAt, start <= now, now < reset
      else { return [] }
      cutoff = max(cutoff, start)
    }
    for point in archivedPoints where (cutoff...now).contains(point.reading.observedAt) {
      if range == .sinceReset && !BudgetSeries.sameReset(point.reading.resetsAt, meter.resetsAt) {
        continue
      }
      if result.isEmpty || point.startsSegment { result.append([]) }
      result[result.count - 1].append(point.reading)
    }
    return result
  }
}
