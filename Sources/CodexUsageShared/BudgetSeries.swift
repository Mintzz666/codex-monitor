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
