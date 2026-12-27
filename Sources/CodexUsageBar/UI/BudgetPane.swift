import CodexUsageShared
import SwiftUI

struct BudgetPane: View {
  @ObservedObject var model: UsageViewModel
  @ViewState private var ending = false
  private var l: AppLanguage { model.displayLanguage }

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      if let plan = model.ledger.plan, let report = model.ledger.planReport(at: model.now),
        let progress = report.plan
      {
        running(plan, report, progress)
      } else {
        MeterSelector(model: model)
        if let meter = model.selectedMeter, let remaining = meter.current(at: model.now),
          let reading = model.ledger.report(for: meter, at: model.now)?.latest,
          let reset = reading.resetsAt, reset > model.now, reading.observedAt == meter.observedAt,
          model.ledger.report(for: meter, at: model.now)?.isCurrent == true
        {
          BudgetForm(model: model, meter: meter, remaining: remaining, reset: reset)
            .id(meter.id)
        } else {
          Text(
            l.choose("请先选择已核实额度和重置时间的窗口。", "Select a window with verified quota and reset time.")
          )
          .noteText().monitorPanel()
        }
      }
      if model.storageIssue {
        Text(l.choose("本机写入失败，退出后记录可能丢失。", "Local save failed. History may be lost on quit."))
          .font(.caption).foregroundStyle(.orange)
      }
      if model.ledger.plan?.key.service == "Gemini"
        || (model.ledger.plan == nil && model.selectedMeter?.provider == .gemini)
      {
        Text(
          l.choose(
            "Gemini 计划仅保留在本次来源会话中。切换账号前请先结束监测。",
            "Gemini plans last for this source session only. Stop before switching accounts.")
        ).noteText()
      }
      Text(
        l.choose(
          "Persistent 预算按整个账号计算，包含其他设备。只监测和提醒，不会启停任务或使用重置卡。",
          "Persistent budgets include all devices on this account. Monitoring never starts or stops tasks or uses reset cards."
        )
      ).noteText()
    }
  }

  @ViewBuilder
  private func running(_ plan: BudgetPlan, _ report: BudgetReport, _ p: BudgetPlanProgress)
    -> some View
  {
    let finish = model.clock.format(p.targetAt, "M/d HH:mm")
    VStack(alignment: .leading, spacing: 11) {
      HStack {
        Text(plan.meterLabel(l)).font(.headline)
        Spacer(minLength: 1)
        Text(p.status.title(l)).font(.caption.weight(.semibold))
          .foregroundStyle(
            p.risk == .reserveReached || p.status == .unavailable ? Color.orange : .secondary
          )
          .minimumScaleFactor(0.8)
      }
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(p.budgetRemainingPercent.map(model.paceNumber) ?? "—")
          .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
        Text(l.choose("可用预算 · 百分点", "budget left · pp")).noteText()
      }
      if let budget = p.budgetRemainingPercent {
        ProgressView(
          value: max(
            0, min(1, budget / max(0.0001, plan.baseline.remainingPercent - plan.reservePercent)))
        )
        .tint(plan.key.service == "Codex" ? MonitorPalette.codex : MonitorPalette.gemini)
        .accessibilityLabel(l.choose("预算余量", "Budget left"))
      }
      dataRow(
        l.choose("起始余额", "Initial balance"), QuotaFormat.percent(plan.baseline.remainingPercent))
      dataRow(
        l.choose("共享消耗", "Account usage"),
        p.consumedPercent.map { model.paceNumber($0) + l.choose(" 个百分点", " pp") } ?? "—")
      dataRow(l.choose("保留额度", "Reserve"), QuotaFormat.percent(plan.reservePercent))
      dataRow(
        plan.mode == .useUntilReset
          ? l.choose("监测到重置", "Until reset") : l.choose("目标时间", "Target time"), finish)
      if !p.status.terminal {
        let remaining = p.targetAt.timeIntervalSince(model.now)
        if remaining > 0 {
          dataRow(l.choose("距离目标", "Time left"), QuotaFormat.span(remaining, language: l))
        }
        dataRow(l.choose("预计届时余额", "Projected balance"), projectedRange(p.projectedRemaining))
      }
    }.monitorPanel()

    if !p.status.terminal {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text(l.choose("每小时消耗", "Consumption per hour")).font(.headline)
          Spacer()
          Text(l.choose("百分点", "Percentage points")).noteText()
        }
        let rate = report.trends.first { $0.ratePerHour != nil }
        let recent = rate?.period == 1800 ? "30m" : rate?.period == 3600 ? "1h" : "3h"
        dataRow(
          plan.mode == .useUntilReset
            ? l.choose("均匀使用建议", "Even pace") : l.choose("建议上限", "Suggested ceiling"),
          p.suggestedRatePerHour.map(model.paceNumber) ?? "—")
        dataRow(
          l.choose("近期速度", "Recent pace") + (rate == nil ? "" : " · \(recent)"),
          rate?.ratePerHour.map(model.paceNumber) ?? "—")
        Text(riskHint(p)).font(.caption.weight(.medium))
          .foregroundStyle(
            p.risk == .pacingTooFast || p.risk == .reserveReached ? Color.orange : .secondary
          )
          .fixedSize(horizontal: false, vertical: true)
      }.monitorPanel()
    }
    HStack {
      if !model.notificationsEnabled {
        Button(l.choose("设置提醒", "Set alerts")) { model.page = .alerts }.controlSize(.small)
      }
      Spacer()
      if p.status.terminal {
        Button(l.choose("结束并新建", "New budget")) {
          model.stopPlan()
          ending = false
        }
      } else if ending {
        Button(l.choose("继续监测", "Keep monitoring")) { ending = false }
        Button(l.choose("确认结束", "Confirm stop"), role: .destructive) {
          model.stopPlan()
          ending = false
        }.accessibilityIdentifier("confirm-stop")
      } else {
        Button(l.choose("结束监测", "Stop monitoring")) { ending = true }.accessibilityIdentifier(
          "stop-plan")
      }
    }.controlSize(.small)
  }

  private func projectedRange(_ range: ClosedRange<Double>?) -> String {
    guard let range else { return l.choose("暂无法估算", "Not enough data") }
    if range.upperBound == 0 { return l.choose("可能提前耗尽", "May run out early") }
    let low = QuotaFormat.percent(floor(range.lowerBound * 10) / 10)
    let high = QuotaFormat.percent(ceil(range.upperBound * 10) / 10)
    return low == high ? "≈ " + low : low + " – " + high
  }

  private func dataRow(_ key: String, _ value: String) -> some View {
    HStack {
      Text(key).foregroundStyle(.secondary)
      Spacer(minLength: 4)
      Text(value).fontWeight(.medium).monospacedDigit()
    }.font(.system(size: 12))
  }

  private func riskHint(_ p: BudgetPlanProgress) -> String {
    switch p.risk {
    case .onTrack: return l.choose("按近期速度，预计可以保留目标额度。", "Recent use is within the suggested pace.")
    case .pacingTooFast:
      return l.choose("消耗偏快，建议减少并行任务或提前收尾。", "High pace. Reduce concurrency or finish earlier.")
    case .reserveReached:
      return l.choose("已用到保留线，建议暂停新增任务。", "Reserve reached. Consider pausing new tasks.")
    case .unknown:
      return p.status == .unavailable
        ? l.choose("正在等待核实，暂不推算。", "Estimates paused pending verification.")
        : l.choose("近期速度尚不明确，建议按上限安排。", "Pace uncertain. Plan around the suggested ceiling.")
    case .ended: return ""
    }
  }
}

private struct BudgetForm: View {
  @ObservedObject var model: UsageViewModel
  let meter: QuotaMeter
  let remaining: Double
  let reset: Date

  @ViewState private var mode: BudgetPlanMode = .reserve
  @ViewState private var reserve: Double = 10
  @ViewState private var customTarget: Date?

  private var l: AppLanguage { model.displayLanguage }
  private var target: Date {
    if mode == .useUntilReset { return reset }
    return customTarget ?? preset(3)
  }

  private func preset(_ hours: Int) -> Date {
    let raw = model.now.addingTimeInterval(Double(hours) * 3600)
    return min(reset, model.clock.calendar.dateInterval(of: .minute, for: raw)?.start ?? raw)
  }

  var body: some View {
    let now = model.now
    let target = self.target
    let valid = target > now && target <= reset && reserve < remaining
    VStack(alignment: .leading, spacing: 13) {
      Picker(l.choose("预算目标", "Budget goal"), selection: $mode) {
        Text(l.choose("到点保留", "Reserve until")).tag(BudgetPlanMode.reserve)
        Text(l.choose("用到重置", "Until reset")).tag(BudgetPlanMode.useUntilReset)
      }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("budget-mode")
      if mode == .reserve {
        DatePicker(
          l.choose("目标时间", "Target"),
          selection: Binding(
            get: { self.target }, set: { customTarget = $0 }),
          displayedComponents: [.date, .hourAndMinute]
        )
        .datePickerStyle(.field).controlSize(.small)
        .environment(\.timeZone, model.clock.zone)
        .accessibilityIdentifier("budget-target")
        HStack(spacing: 6) {
          ForEach([1, 3, 8], id: \.self) { hours in
            Button(l.choose("\(hours) 小时后", "In \(hours)h")) {
              customTarget = preset(hours)
            }.disabled(now.addingTimeInterval(Double(hours) * 3600) > reset)
          }
          Spacer(minLength: 1)
          Button(l.choose("重置时", "At reset")) { customTarget = reset }
        }.controlSize(.small)
      } else {
        let stamp = model.clock.format(reset, "M/d HH:mm")
        Text(
          l.choose(
            "在 \(stamp) 重置前，按剩余时间均匀使用可用额度。",
            "Spread available quota evenly until reset at \(stamp).")
        ).noteText()
      }

      Divider()
      HStack {
        Text(l.choose("保留额度", "Reserve"))
        Spacer()
        Text(QuotaFormat.percent(reserve)).font(
          .system(size: 17, weight: .semibold, design: .rounded)
        ).monospacedDigit()
        Stepper(l.choose("保留额度", "Reserve"), value: $reserve, in: 0...99, step: 1)
          .labelsHidden().controlSize(.small).accessibilityIdentifier("budget-reserve")
      }
      HStack {
        ForEach([0, 5, 10, 15, 20], id: \.self) { amount in
          Button("\(amount)%") { reserve = Double(amount) }
            .tint(reserve == Double(amount) ? Color.accentColor : nil)
            .frame(maxWidth: .infinity)
        }
      }.controlSize(.small)
    }.monitorPanel()
    VStack(alignment: .leading, spacing: 9) {
      if valid {
        let pace = (remaining - reserve) * 3600 / target.timeIntervalSince(now)
        let n = model.paceNumber(pace)
        Text(l.choose("建议每小时使用 \(n) 个百分点以内", "Suggested pace up to \(n) pp/h"))
          .font(.system(size: 13, weight: .semibold))
        Text(
          model.clock.format(target, "M/d HH:mm") + l.choose(" 前可用 ", " · Available ")
            + model.paceNumber(remaining - reserve) + l.choose(" 个百分点", " pp")
        ).noteText()
      } else if remaining <= reserve {
        Text(l.choose("保留额度需低于当前余额。", "Reserve must be below the current balance.")).noteText()
      } else {
        Text(l.choose("目标需要晚于当前时间，且不能超过本次重置。", "Pick a future time no later than reset."))
          .noteText()
      }
      Button {
        model.startPlan(meter: meter, target: target, reserve: reserve, mode: mode)
      } label: {
        Text(l.choose("开始预算监测", "Start monitoring")).frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent).disabled(!valid)
      .accessibilityIdentifier("start-plan")
    }.monitorPanel()
      .onAppear {
        if customTarget == nil {
          customTarget = preset(3)
          reserve = remaining > 10 ? 10 : max(0, (remaining / 2).rounded(.down))
          model.selectedMeterID = meter.id
        }
      }
  }
}
