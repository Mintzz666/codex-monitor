import Foundation

/// A bounded local history for a single service, identity, and allowance window.
public struct BudgetMonitor: Codable, Equatable, Sendable {
  public let key: BudgetKey
  private var samples: [BudgetReading] = []
  private var latest: BudgetReading?
  private var lastAttemptAt: Date?
  private var unavailableSince: Date?
  private var generation: UInt64 = 0
  private var resetAnchor: Date?
  private var earliestReset: Date?
  private var alertCycle: Date?
  private var cycleAlerts: Set<BudgetAlertKind> = []
  private var lastOutageAlert: Date?
  private var outageAlerted = false
  private var cardAlerts: [Date] = []
  private var planTracking: PlanTracking?

  private struct PlanTracking: Codable, Equatable, Sendable {
    let id: UUID
    var deadline: Date
    var endpoint: BudgetReading
    var outcome: BudgetPlanStatus?
    var reserveAlerted = false
    var paceAlerted: Bool?
  }

  public init(key: BudgetKey) {
    self.key = key
  }

  // Recovered records are history, even when the app was relaunched quickly.
  mutating func suspendUntilLiveReading(at now: Date) {
    if unavailableSince == nil { unavailableSince = now }
  }

  public func makePlan(
    at now: Date, targetAt: Date, reservePercent: Double, mode: BudgetPlanMode, id: UUID = UUID()
  ) -> BudgetPlan? {
    guard let latest = current(at: now), let reset = latest.resetsAt, let resetAnchor,
      targetAt > max(now, latest.observedAt), targetAt <= reset,
      (0..<latest.remainingPercent).contains(reservePercent)
    else { return nil }
    return BudgetPlan(
      id: id, key: key, startedAt: now, targetAt: mode == .useUntilReset ? reset : targetAt,
      reservePercent: reservePercent, mode: mode, baseline: latest, generation: generation,
      resetAnchor: resetAnchor)
  }

  /// Pass nil for a failed read of this key and discontinuous after leaving its source or account.
  /// An unchanged cached reading cannot recover an outage.
  public mutating func observe(
    _ reading: BudgetReading?, at now: Date, plan: BudgetPlan? = nil,
    settings: BudgetAlertSettings = .init(), cardExpiresAt: Date? = nil, discontinuous: Bool = false
  ) -> BudgetUpdate {
    guard now.timeIntervalSinceReferenceDate.isFinite else {
      return BudgetUpdate(report: report(at: now, plan: plan), events: [], shouldPersist: false)
    }
    let rolledBack = lastAttemptAt.map { now.timeIntervalSince($0) < -5 } ?? false
    let priorGeneration = generation
    let priorResetAnchor = resetAnchor
    let priorKnownReset = latest?.resetsAt == nil ? nil : earliestReset
    if rolledBack {
      generation &+= 1
      latest = nil
      samples.removeAll()
      resetAnchor = nil
      earliestReset = nil
      unavailableSince = nil
      outageAlerted = false
    }
    lastAttemptAt = rolledBack ? now : max(lastAttemptAt ?? now, now)
    var shouldPersist = rolledBack
    let previous = latest
    let priorOutage = unavailableSince
    let accepted = reading.flatMap { candidate -> BudgetReading? in
      guard BudgetSeries.isCurrent(candidate, at: now) else { return nil }
      guard let previous else { return candidate }
      if candidate.observedAt > previous.observedAt { return candidate }
      if candidate == previous && priorOutage == nil && !discontinuous { return candidate }
      return nil
    }

    if discontinuous && !samples.isEmpty {
      samples.removeAll()
      shouldPersist = true
    }

    var verifiedReset: Date?
    if let accepted {
      if priorOutage != nil {
        unavailableSince = nil
        outageAlerted = false
        shouldPersist = true
      }
      let differentCycle =
        accepted.resetsAt != nil
        && !BudgetSeries.sameReset(accepted.resetsAt, resetAnchor)
      if let previous, accepted != previous {
        let elapsed = accepted.observedAt.timeIntervalSince(previous.observedAt)
        let rise = accepted.remainingPercent - previous.remainingPercent
        let comparable = previous.resetsAt != nil && accepted.resetsAt != nil
        let missingCycleChanged = (previous.resetsAt == nil) != (accepted.resetsAt == nil)
        if differentCycle || (comparable && rise > 0.000_001) {
          generation &+= 1
          samples.removeAll()
          shouldPersist = true
        } else if missingCycleChanged || elapsed > BudgetSeries.maximumGap {
          samples.removeAll()
          shouldPersist = true
        }
        if differentCycle, let oldReset = earliestReset, let newReset = accepted.resetsAt,
          newReset > oldReset, accepted.observedAt >= oldReset,
          alertCycle.map({ newReset > $0 }) ?? true
        {
          cycleAlerts.removeAll()
          alertCycle = newReset
          shouldPersist = true
          if comparable, !discontinuous, elapsed <= BudgetSeries.maximumGap,
            rise > max(previous.resolution, accepted.resolution)
          {
            verifiedReset = oldReset
          }
        }
      }
      if previous == nil || differentCycle {
        resetAnchor = accepted.resetsAt
        earliestReset = resetAnchor
      } else if let reset = accepted.resetsAt, earliestReset.map({ reset < $0 }) ?? true {
        // The fixed anchor prevents successive timestamp adjustments from accumulating.
        earliestReset = reset
      }
      latest = accepted
      if alertCycle == nil, let reset = accepted.resetsAt {
        alertCycle = reset
        shouldPersist = true
      }
      if samples.last.map({
        accepted.observedAt.timeIntervalSince($0.observedAt) >= BudgetSeries.sampleInterval
      }) ?? true {
        samples.append(accepted)
        let cutoff = accepted.observedAt.addingTimeInterval(
          -BudgetSeries.periods[2] - BudgetSeries.anchorTolerance)
        samples.removeAll { $0.observedAt < cutoff }
        if samples.count > BudgetSeries.maximumSamples {
          samples.removeFirst(samples.count - BudgetSeries.maximumSamples)
        }
        shouldPersist = true
      }
    } else if unavailableSince == nil {
      unavailableSince = now
      shouldPersist = true
    }

    let trackingBefore = planTracking
    let planEnded = updatePlan(
      plan, at: now, accepted: accepted, priorGeneration: priorGeneration,
      priorResetAnchor: priorResetAnchor, priorKnownReset: priorKnownReset,
      interruptedAt: priorOutage,
      discontinuous: discontinuous, rolledBack: rolledBack)
    if planEnded != nil || trackingBefore?.id != planTracking?.id
      || trackingBefore?.deadline != planTracking?.deadline
    {
      shouldPersist = true
    } else if let before = trackingBefore, let after = planTracking {
      let closingInterval = after.deadline.addingTimeInterval(-BudgetSeries.freshness)
      if before.endpoint.observedAt <= closingInterval, after.endpoint.observedAt > closingInterval
      {
        shouldPersist = true
      }
    }
    let output = report(at: now, plan: plan)
    let events =
      rolledBack
      ? []
      : alerts(
        output, at: now, settings: settings, cardExpiresAt: cardExpiresAt,
        verifiedReset: verifiedReset, planEnded: planEnded)
    return BudgetUpdate(
      report: output, events: events, shouldPersist: shouldPersist || !events.isEmpty)
  }

  public func report(at now: Date, plan: BudgetPlan? = nil) -> BudgetReport {
    let valid = current(at: now)
    let rates = BudgetSeries.periods.map { period in
      valid.flatMap { BudgetSeries.measurement(endingAt: $0, period: period, samples: samples) }
    }
    var points = samples
    if let latest, points.last != latest { points.append(latest) }
    points.removeAll {
      !(-5...BudgetSeries.periods[2]).contains(now.timeIntervalSince($0.observedAt))
    }
    return BudgetReport(
      latest: latest.map(withEarliestReset), isCurrent: valid != nil,
      trends: zip(BudgetSeries.periods, rates).map { period, rate in
        BudgetTrend(
          period: period, elapsed: rate?.elapsed, dropPercent: rate?.drop, ratePerHour: rate?.rate)
      }, points: points,
      exhaustion: valid.flatMap {
        BudgetSeries.forecast(reading: $0, rates: rates.compactMap { $0 }, at: now)
      }, plan: planProgress(plan, at: now, reading: valid, rates: rates.compactMap { $0 }))
  }

  private func current(at now: Date) -> BudgetReading? {
    guard unavailableSince == nil, let latest, BudgetSeries.isCurrent(latest, at: now)
    else { return nil }
    let bounded = withEarliestReset(latest)
    return BudgetSeries.isCurrent(bounded, at: now) ? bounded : nil
  }

  private func withEarliestReset(_ reading: BudgetReading) -> BudgetReading {
    BudgetReading(
      observedAt: reading.observedAt, remainingPercent: reading.remainingPercent,
      resetsAt: reading.resetsAt == nil ? nil : earliestReset, resolution: reading.resolution)
  }

  private mutating func updatePlan(
    _ plan: BudgetPlan?, at now: Date, accepted: BudgetReading?, priorGeneration: UInt64,
    priorResetAnchor: Date?, priorKnownReset: Date?, interruptedAt: Date?, discontinuous: Bool,
    rolledBack: Bool
  ) -> BudgetPlanStatus? {
    guard let plan, plan.key == key else { return nil }
    if planTracking?.id != plan.id {
      planTracking = PlanTracking(id: plan.id, deadline: plan.targetAt, endpoint: plan.baseline)
    }
    guard var tracking = planTracking, tracking.outcome == nil else { return nil }
    if resetAnchor == plan.resetAnchor, let earliestReset {
      tracking.deadline = min(tracking.deadline, earliestReset)
    }
    let matchesCycle = generation == plan.generation && resetAnchor == plan.resetAnchor
    let balanceMatches =
      accepted.map {
        $0.resetsAt != nil && $0.remainingPercent <= tracking.endpoint.remainingPercent
      } ?? false
    if let accepted, matchesCycle, balanceMatches,
      accepted.observedAt >= tracking.endpoint.observedAt, accepted.observedAt <= tracking.deadline
    {
      tracking.endpoint = accepted
    }

    if now >= tracking.deadline {
      let deadlineAge = now.timeIntervalSince(tracking.deadline)
      let endpointAge = tracking.deadline.timeIntervalSince(tracking.endpoint.observedAt)
      let readAtOrAfterDeadline = accepted.map { $0.observedAt >= tracking.deadline } ?? false
      let oldCycleCoversDeadline = matchesCycle && balanceMatches && readAtOrAfterDeadline
      // A new cycle read alone cannot place the transition on either side of a manual deadline.
      let resetAtDeadline =
        priorGeneration == plan.generation && priorResetAnchor == plan.resetAnchor
        && priorKnownReset == tracking.deadline && resetAnchor != priorResetAnchor
        && readAtOrAfterDeadline
      let resumedBeforeDeadline = accepted.map { $0.observedAt <= tracking.deadline } ?? false
      let hadInterruption =
        discontinuous || (interruptedAt.map { $0 <= tracking.deadline } ?? false)
      let offlineAtDeadline = hadInterruption && !resumedBeforeDeadline
      // A decline through the reserve between the two observations cannot
      // be placed on one side of the deadline. Do not report false success.
      let crossedBetweenReads =
        matchesCycle && tracking.endpoint.remainingPercent >= plan.reservePercent
        && (accepted.map {
          $0.observedAt > tracking.deadline && $0.remainingPercent < plan.reservePercent
        } ?? false)
      if !rolledBack, !offlineAtDeadline, !crossedBetweenReads,
        oldCycleCoversDeadline || resetAtDeadline,
        (0..<BudgetSeries.freshness).contains(deadlineAge),
        (0..<BudgetSeries.freshness).contains(endpointAge)
      {
        tracking.outcome =
          tracking.endpoint.remainingPercent >= plan.reservePercent
          ? .completed : .completedBelowReserve
      } else {
        tracking.outcome = .endedUnverified
      }
    } else if accepted?.resetsAt != nil, resetAnchor != plan.resetAnchor {
      tracking.outcome = .windowChanged
    }
    planTracking = tracking
    return tracking.outcome
  }

  private func planProgress(
    _ plan: BudgetPlan?, at now: Date, reading: BudgetReading?, rates: [BudgetSeries.Measurement]
  ) -> BudgetPlanProgress? {
    guard let plan, plan.key == key else { return nil }
    let tracking = planTracking.flatMap { $0.id == plan.id ? $0 : nil }
    let deadline = tracking?.deadline ?? plan.targetAt
    if let tracking, let outcome = tracking.outcome {
      return BudgetPlanProgress(
        status: outcome, targetAt: deadline,
        consumedPercent: outcome.isVerifiedOutcome ? planDrop(plan, from: tracking.endpoint) : nil,
        budgetRemainingPercent: outcome.isVerifiedOutcome
          ? remainingBudget(plan, from: tracking.endpoint) : nil,
        suggestedRatePerHour: nil, projectedRemaining: nil, risk: .ended)
    }
    let hours = deadline.timeIntervalSince(now) / 3600
    let lastBalance = tracking?.endpoint.remainingPercent ?? plan.baseline.remainingPercent
    guard let reading, reading.resetsAt != nil, now >= plan.startedAt, hours > 0,
      generation == plan.generation, resetAnchor == plan.resetAnchor,
      reading.remainingPercent <= lastBalance
    else {
      return BudgetPlanProgress(
        status: .unavailable, targetAt: deadline, consumedPercent: nil, budgetRemainingPercent: nil,
        suggestedRatePerHour: nil, projectedRemaining: nil, risk: .unknown)
    }
    let available = remainingBudget(plan, from: reading)
    let suggested = available / hours
    let risk: BudgetPlanRisk
    if available == 0 {
      risk = .reserveReached
    } else if let recent = rates.first, recent.slowRate > suggested {
      risk = .pacingTooFast
    } else if let recent = rates.first, recent.fastRate <= suggested {
      risk = .onTrack
    } else {
      risk = .unknown
    }
    let projection: ClosedRange<Double>?
    if let slow = rates.map(\.slowRate).min(), slow > 0,
      let fast = rates.map(\.fastRate).max(), fast.isFinite
    {
      let horizon = deadline.timeIntervalSince(reading.observedAt) / 3600
      let lower = max(0, reading.remainingPercent - reading.resolution / 2 - fast * horizon)
      let upper = min(
        100, max(0, reading.remainingPercent + reading.resolution / 2 - slow * horizon))
      projection = lower <= upper ? lower...upper : nil
    } else {
      projection = nil
    }
    return BudgetPlanProgress(
      status: available == 0 ? .atReserve : .active, targetAt: deadline,
      consumedPercent: planDrop(plan, from: reading),
      budgetRemainingPercent: available, suggestedRatePerHour: suggested,
      projectedRemaining: projection, risk: risk)
  }

  private func planDrop(_ plan: BudgetPlan, from reading: BudgetReading) -> Double? {
    let drop = plan.baseline.remainingPercent - reading.remainingPercent
    let uncertainty = (plan.baseline.resolution + reading.resolution) / 2
    if drop == 0, uncertainty <= 1 { return 0 }
    return drop > uncertainty ? drop : nil
  }

  private func remainingBudget(_ plan: BudgetPlan, from reading: BudgetReading) -> Double {
    max(0, reading.remainingPercent - plan.reservePercent)
  }

  private mutating func alerts(
    _ report: BudgetReport, at now: Date, settings: BudgetAlertSettings,
    cardExpiresAt: Date?, verifiedReset: Date?, planEnded: BudgetPlanStatus?
  ) -> [BudgetAlertEvent] {
    let enabled = settings.enabled
    let key = key
    let current = report.isCurrent ? report.latest : nil
    func event(
      _ kind: BudgetAlertKind, relatedAt: Date? = nil, status: BudgetPlanStatus? = nil
    ) -> BudgetAlertEvent {
      BudgetAlertEvent(
        kind: kind, key: key, occurredAt: now, remainingPercent: current?.remainingPercent,
        relatedAt: relatedAt, planStatus: status)
    }

    var events: [BudgetAlertEvent] = []
    if let verifiedReset, enabled.contains(.verifiedReset) {
      events.append(event(.verifiedReset, relatedAt: verifiedReset))
    }
    if let current {
      if enabled.contains(.lowQuota), (0...100).contains(settings.lowQuotaThreshold),
        current.remainingPercent <= settings.lowQuotaThreshold,
        cycleAlerts.insert(.lowQuota).inserted
      {
        events.append(event(.lowQuota))
      }
      let planIsActive = report.plan?.status == .active || report.plan?.status == .atReserve
      let horizon = planIsActive ? report.plan?.targetAt : current.resetsAt
      if enabled.contains(.earlyExhaustion), let exhaustion = report.exhaustion, let horizon,
        !exhaustion.mayReachReset, exhaustion.latest < horizon,
        cycleAlerts.insert(.earlyExhaustion).inserted
      {
        events.append(event(.earlyExhaustion, relatedAt: exhaustion.latest))
      }
      if enabled.contains(.acceleratedUse), !cycleAlerts.contains(.acceleratedUse),
        let recent = BudgetSeries.measurement(endingAt: current, period: 1800, samples: samples),
        let preceding = BudgetSeries.measurement(
          endingAt: recent.start, period: 1800, samples: samples),
        recent.slowRate >= preceding.fastRate * 1.8, recent.slowRate - preceding.fastRate >= 6
      {
        cycleAlerts.insert(.acceleratedUse)
        events.append(event(.acceleratedUse))
      }
    }
    if enabled.contains(.unavailable), let unavailableSince, !outageAlerted,
      now.timeIntervalSince(unavailableSince) >= 5 * 60,
      lastOutageAlert.map({ now.timeIntervalSince($0) >= 30 * 60 }) ?? true
    {
      outageAlerted = true
      lastOutageAlert = now
      events.append(event(.unavailable, relatedAt: unavailableSince))
    }
    if enabled.contains(.cardExpiry), let cardExpiresAt,
      !cardAlerts.contains(where: { abs(cardExpiresAt.timeIntervalSince($0)) <= 1 }),
      (0...(24 * 3600)).contains(cardExpiresAt.timeIntervalSince(now))
    {
      cardAlerts.append(cardExpiresAt)
      cardAlerts = Array(cardAlerts.suffix(4))
      events.append(event(.cardExpiry, relatedAt: cardExpiresAt))
    }
    if enabled.contains(.planPace), report.plan?.risk == .pacingTooFast,
      planTracking?.paceAlerted != true
    {
      planTracking?.paceAlerted = true
      events.append(event(.planPace, relatedAt: report.plan?.targetAt))
    }
    if enabled.contains(.planReserve), report.plan?.status == .atReserve,
      planTracking?.reserveAlerted == false
    {
      planTracking?.reserveAlerted = true
      events.append(event(.planReserve, relatedAt: report.plan?.targetAt, status: .atReserve))
    }
    if let planEnded, enabled.contains(.planEnded) {
      events.append(
        BudgetAlertEvent(
          kind: .planEnded, key: key, occurredAt: now,
          remainingPercent: planEnded.isVerifiedOutcome
            ? planTracking?.endpoint.remainingPercent : nil,
          relatedAt: report.plan?.targetAt, planStatus: planEnded))
    }
    return events
  }
}
