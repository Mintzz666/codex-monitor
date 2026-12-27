import CodexUsageShared
import Foundation

/// Dual mode has two fixed slots. Never let another duration stand in for a missing week.
struct WeeklyMenuValues: Equatable {
  let codex: String
  let gemini: String

  init(codex: [QuotaMeter], gemini: [QuotaMeter], at now: Date) {
    func remaining(_ meters: [QuotaMeter]) -> String {
      QuotaFormat.percent(meters.first(where: \.isWeekly)?.current(at: now))
    }
    self.codex = remaining(codex)
    self.gemini = remaining(gemini)
  }

  func accessibilityText(_ language: AppLanguage) -> String {
    let weekly = language.choose("周剩余", "weekly remaining")
    return "Codex \(weekly) \(codex) · Gemini \(weekly) \(gemini)"
  }
}

extension UsageViewModel {
  func weeklyMenuValues(at now: Date) -> WeeklyMenuValues {
    WeeklyMenuValues(codex: codexMeters, gemini: geminiMeters, at: now)
  }

  var menuBarText: String { menuBarText(at: now) }

  func menuBarText(at now: Date) -> String {
    func item(_ label: String, _ list: [QuotaMeter], busy: Bool) -> String {
      guard let meter = ProviderPolicy.salient(list, at: now) else {
        return label + (busy ? " …" : " —")
      }
      let partial =
        (list.contains { $0.current(at: now) == nil }
          || (meter.provider == .codex && codexHasMissingWindow)) && meter.current(at: now) != nil
      let window = meter.isWeekly && list.count == 1 ? "" : meter.compactLabel
      let percent = QuotaFormat.percent(meter.current(at: now))
      return label + window + " " + percent + (partial ? "·" : "")
    }
    if menuStyle == .minimal {
      let value = ProviderPolicy.salient(codexMeters, at: now)
      return value == nil && isRefreshing
        ? "…"
        : QuotaFormat.percent(value?.current(at: now))
          + (value?.isWeekly == false ? " " + (value?.compactLabel ?? "") : "")
    }
    if menuStyle == .monitor {
      let selected = allMeters.first {
        ledger.key(for: $0) == ledger.plan?.key && ledger.plan != nil
      }
      if let plan = ledger.plan, selected == nil {
        return String(plan.key.service.prefix(1)) + " —"
      }
      if let meter = selected ?? selectedMeter {
        let value = item(String(meter.provider.rawValue.prefix(1)), [meter], busy: false)
        let report = ledger.report(for: meter, at: now)
        if let status = report?.plan?.status, status.terminal {
          return value + " · " + displayLanguage.choose("结束", "End")
        }
        if meter.current(at: now) != nil,
          let rate = report?.trends.first(where: { $0.ratePerHour != nil })?.ratePerHour
        {
          return value + " ↓" + paceNumber(rate) + "/h"
        }
        return value + " · —/h"
      }
    }
    return menuStyle == .dual ? weeklyMenuValues(at: now).accessibilityText(displayLanguage) : "—"
  }

  func paceNumber(_ value: Double) -> String {
    guard value.isFinite else { return "—" }
    if value > 0 && value < 0.01 { return "<0.01" }
    if value > 999 { return ">999" }
    return String(format: abs(value) < 1 && value != 0 ? "%.2f" : "%.1f", value)
  }

  func handoffText(at now: Date) -> String {
    let l = displayLanguage
    var lines = [
      "Codex Monitor · " + clock.format(now, "yyyy-MM-dd HH:mm:ss") + " " + clock.label(l),
      l.choose(
        "本机观测 · 账号共享额度，无法按设备或任务归因",
        "Local observation · account totals, no device or task attribution"),
    ]
    for provider in QuotaProvider.allCases {
      let values = allMeters.filter { $0.provider == provider }
      if values.isEmpty {
        lines.append(provider.rawValue + " · " + QuotaState.unavailable.label(l))
      }
      for meter in values {
        let state = meter.state(at: now)
        let verified =
          provider != .codex
          || (snapshot?.accountFingerprint != nil && snapshot?.rateLimitsJSON != nil)
        let status =
          !verified && state == .current
          ? l.choose("账号待核实", "Account unverified")
          : state == .current ? QuotaFormat.percent(meter.remaining) : state.label(l)
        var parts = [meter.name(l), status]
        if let date = meter.observedAt {
          parts.append(l.choose("观测 ", "Seen ") + clock.stamp(date, relativeTo: now, seconds: true))
        }
        if state == .current, verified, let reset = meter.resetsAt, reset > now {
          parts.append(l.choose("重置 ", "Reset ") + clock.format(reset, "M/d HH:mm"))
        }
        if state == .current, verified, let report = ledger.report(for: meter, at: now),
          report.latest?.observedAt == meter.observedAt,
          let rate = report.trends.first(where: { $0.period == 3600 })?.ratePerHour
        {
          parts.append(
            l.choose("近 1h ", "Last 1h ") + paceNumber(rate) + l.choose(" 个百分点/时", " pp/h"))
        }
        lines.append(parts.joined(separator: " · "))
      }
    }
    if let source = geminiSource { lines.append("Gemini · " + source.name) }
    if let cards { lines.append(l.choose("重置卡 ", "Reset cards ") + String(cards.count)) }
    if let plan = ledger.plan, let progress = ledger.planReport(at: now)?.plan {
      let title = plan.meterLabel(l) + " · " + progress.status.title(l)
      let reserve = l.choose("保留 ", "Reserve ") + QuotaFormat.percent(plan.reservePercent)
      var details = [title, reserve, clock.format(progress.targetAt, "M/d HH:mm")]
      if let pace = progress.suggestedRatePerHour {
        details.append(l.choose("建议 ", "Target ") + paceNumber(pace) + l.choose(" 个百分点/时", " pp/h"))
      }
      if progress.risk == .pacingTooFast { details.append(l.choose("消耗偏快", "Above budget pace")) }
      lines.append(details.joined(separator: " · "))
    }
    return lines.joined(separator: "\n")
  }
}
