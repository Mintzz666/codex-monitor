import CodexUsageShared
import SwiftUI

struct MeterSelector: View {
  @ObservedObject var model: UsageViewModel

  var body: some View {
    let l = model.displayLanguage
    HStack(spacing: 6) {
      Picker(
        l.choose("额度窗口", "Window"),
        selection: Binding(
          get: { model.selectedMeter?.id ?? "" },
          set: { model.selectedMeterID = $0 }
        )
      ) {
        if model.selectedMeter == nil {
          Text(l.choose("请选择可用窗口", "Select a window")).tag("")
        }
        ForEach(model.allMeters) { meter in
          Text(meter.name(l)).tag(meter.id)
        }
      }.labelsHidden()
        .disabled(model.allMeters.isEmpty)
        .accessibilityIdentifier("select-meter")
      Spacer(minLength: 4)
      if let meter = model.selectedMeter {
        let value = meter.current(at: model.now)
        Text(
          value == nil
            ? meter.state(at: model.now).label(l)
            : l.choose("剩余 ", "Left ") + QuotaFormat.percent(value)
        )
        .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
        .foregroundStyle(MonitorPalette.color(meter, at: model.now))
      }
    }
  }
}

struct TrendsPane: View {
  @ObservedObject var model: UsageViewModel
  private var l: AppLanguage { model.displayLanguage }

  var body: some View {
    let now = model.now
    VStack(alignment: .leading, spacing: 11) {
      MeterSelector(model: model)
      if let meter = model.selectedMeter, let report = model.ledger.report(for: meter, at: now) {
        let live =
          report.isCurrent && meter.current(at: now) != nil
          && report.latest?.observedAt == meter.observedAt
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text(l.choose("剩余额度", "Remaining quota")).font(.headline)
            Spacer()
            Text(l.choose("近 3 小时", "Last 3 hours")).noteText()
          }
          if report.points.count >= 2 {
            HistoryPlot(
              points: report.points, clock: model.clock, now: now,
              color: live ? MonitorPalette.color(meter, at: now) : .secondary,
              language: l)
          } else {
            Label(
              l.choose("已开始观测，等待下一个样本", "Waiting for the next sample"),
              systemImage: "chart.xyaxis.line"
            )
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 66)
          }
          Divider()
          HStack(alignment: .top, spacing: 0) {
            ForEach(report.trends, id: \.period) { trend in
              VStack(alignment: .leading, spacing: 4) {
                Text(period(trend.period)).noteText()
                Text(live ? trend.ratePerHour.map(model.paceNumber) ?? "—" : "—")
                  .font(.system(size: 19, weight: .semibold, design: .rounded))
                  .monospacedDigit()
                let delta = live ? trend.dropPercent : nil
                Text(
                  delta.map { l.choose("下降 ", "Drop ") + model.paceNumber($0) }
                    ?? l.choose("待观测", "Waiting")
                ).noteText()
              }.frame(maxWidth: .infinity, alignment: .leading)
                .help(detail(trend, live: live))
            }
          }
          Text(
            l.choose(
              "上行为每小时消耗，下行为时段降幅，单位均为百分点。",
              "Hourly rate above, period drop below. Both in percentage points.")
          ).noteText()
        }.monitorPanel()
        if live, let drop = report.trends.first?.dropPercent, drop >= 5 {
          Text(
            l.choose(
              "近半小时账号共下降 " + model.paceNumber(drop) + " 个百分点，无法判断来自哪台设备。",
              "Account down " + model.paceNumber(drop) + " pp in 30 min. Device unknown.")
          )
          .noteText()
        }
        forecast(meter, report, live: live, now: now)
        if meter.provider == .gemini {
          Text(
            l.choose(
              "Gemini 只统计本次来源会话，切换账号后请在设置中清空记录。",
              "Gemini is session-only. Clear history in Settings after switching accounts.")
          ).noteText()
        }
      } else {
        Text(
          l.choose(
            "等待可核实的账号和额度窗口。可在概览中分别重试。",
            "Waiting for a verified account and window. Retry in Overview.")
        )
        .noteText().monitorPanel()
      }
    }
  }

  private func period(_ seconds: Double) -> String {
    switch seconds {
    case 1800: return l.choose("近 30 分钟", "30 min")
    case 3600: return l.choose("近 1 小时", "1 hour")
    default: return l.choose("近 3 小时", "3 hours")
    }
  }

  private func detail(_ trend: BudgetTrend, live: Bool) -> String {
    guard live, let drop = trend.dropPercent, let elapsed = trend.elapsed else {
      return l.choose("尚无可靠对照", "No reliable comparison yet")
    }
    return QuotaFormat.span(elapsed, language: l) + l.choose(" 下降 ", " drop ")
      + model.paceNumber(drop) + l.choose(" 个百分点", " pp")
  }

  private func forecast(_ meter: QuotaMeter, _ report: BudgetReport, live: Bool, now: Date)
    -> some View
  {
    VStack(alignment: .leading, spacing: 7) {
      Label(l.choose("预计耗尽", "Estimated depletion"), systemImage: "hourglass").font(.headline)
      if !live {
        Text(l.choose("读数待核实，估算已暂停。", "Waiting for a verified reading. Estimates paused."))
          .noteText()
      } else if meter.remaining == 0 {
        Text(l.choose("当前窗口已用尽", "No quota left in this window")).font(.headline)
      } else if let eta = report.exhaustion {
        let start = model.clock.stamp(eta.earliest, relativeTo: now)
        let finish =
          eta.mayReachReset
          ? l.choose("可能撑到重置", "possibly until reset")
          : model.clock.stamp(eta.latest, relativeTo: now)
        Text(start + " – " + finish)
          .font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
          .lineLimit(1).minimumScaleFactor(0.73)
        Text(
          l.choose(
            "区间反映近期不同消耗速度和读数精度。其他设备也会影响结果。",
            "Range based on recent rates and reading precision. Other devices affect the result.")
        ).noteText()
      } else {
        Text(estimateReason(meter, report)).noteText()
      }
      if live, let reset = meter.resetsAt {
        Text(l.choose("本窗口重置  ", "Resets  ") + model.clock.format(reset, "M/d HH:mm"))
          .font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }
    }.monitorPanel()
  }

  private func estimateReason(_ meter: QuotaMeter, _ report: BudgetReport) -> String {
    if meter.resetsAt == nil {
      return l.choose("窗口结束时间未知，暂不估算。", "Reset time unknown. No estimate available.")
    }
    let rates = report.trends.compactMap(\.ratePerHour)
    if rates.isEmpty {
      return l.choose(
        "通常需约 30 分钟的连续观测。变化小于读数精度时不作推算。",
        "Usually needs 30 minutes of readings. Changes below reading precision are excluded.")
    }
    if rates.contains(0) {
      return l.choose("部分时段余额没有明显变化，暂无可靠区间。", "Flat readings prevent a reliable range.")
    }
    return l.choose("按近期速度，预计可用到本次重置。", "At recent rates, quota is likely to last until reset.")
  }
}

private struct HistoryPlot: View {
  let points: [BudgetReading]
  let clock: MonitorClock
  let now: Date
  let color: Color
  let language: AppLanguage

  var body: some View {
    let first = points.first!
    let last = points.last!
    let low = max(0, floor((points.map(\.remainingPercent).min() ?? 0) - 1))
    let high = min(100, ceil((points.map(\.remainingPercent).max() ?? 100) + 1))
    let start = max(
      now.addingTimeInterval(-10800), min(first.observedAt, now.addingTimeInterval(-1800)))
    let duration = max(1, now.timeIntervalSince(start))
    return HStack(spacing: 6) {
      VStack(alignment: .trailing, spacing: 1) {
        Text(QuotaFormat.percent(high))
        Spacer()
        Text(QuotaFormat.percent(low))
      }.frame(height: 87).padding(.bottom, 19)
      VStack(spacing: 7) {
        Canvas { context, size in
          func point(_ item: BudgetReading) -> CGPoint {
            let x = max(0, min(1, item.observedAt.timeIntervalSince(start) / duration))
            let y = (high - item.remainingPercent) / max(high - low, 1)
            return CGPoint(x: 3 + x * (size.width - 6), y: 3 + y * (size.height - 6))
          }
          var axis = Path()
          for height in [3.0, size.height / 2, size.height - 3] {
            axis.move(to: .init(x: 0, y: height))
            axis.addLine(to: .init(x: size.width, y: height))
          }
          context.stroke(
            axis, with: .color(.secondary.opacity(0.23)),
            style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
          var line = Path()
          line.move(to: point(first))
          for (a, b) in zip(points, points.dropFirst()) {
            if b.observedAt.timeIntervalSince(a.observedAt) > 900 {
              line.move(to: point(b))
            } else {
              line.addLine(to: point(b))
            }
          }
          context.stroke(
            line, with: .color(color),
            style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
          let end = point(last)
          context.fill(
            Path(ellipseIn: CGRect(x: end.x - 3, y: end.y - 3, width: 6, height: 6)),
            with: .color(color))
        }.frame(height: 87)
        HStack {
          Text(clock.format(start, "HH:mm"))
          Spacer()
          Text(clock.format(start.addingTimeInterval(duration / 2), "HH:mm"))
          Spacer()
          Text(clock.format(now, "HH:mm"))
        }
      }
    }
    .font(.system(size: 10).monospacedDigit())
    .foregroundStyle(.secondary)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(language.choose("余额变化", "Balance history"))
    .accessibilityValue(
      QuotaFormat.percent(first.remainingPercent) + " → "
        + QuotaFormat.percent(last.remainingPercent))
  }
}
