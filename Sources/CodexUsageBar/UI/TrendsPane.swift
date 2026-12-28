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
      HStack {
        Text(l.choose("剩余额度", "Remaining")).font(.headline)
        Spacer()
        Picker(l.choose("时间范围", "Time range"), selection: $model.historyRange) {
          Text(l.choose("自上次重置", "Since reset")).tag(QuotaHistoryRange.sinceReset)
          Text(l.choose("近 6 小时", "6 hours")).tag(QuotaHistoryRange.sixHours)
          Text(l.choose("近 7 天", "7 days")).tag(QuotaHistoryRange.sevenDays)
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
        .accessibilityIdentifier("history-range")
      }
      if let meter = model.selectedMeter, let report = model.ledger.report(for: meter, at: now) {
        let live =
          report.isCurrent && meter.current(at: now) != nil
          && report.latest?.observedAt == meter.observedAt
        let history = model.ledger.history(for: meter, range: model.historyRange, at: now)
        let segments = HistoryCurve.displaySegments(history)
        let reset = model.historyRange == .sinceReset ? meter.cycleStart : nil
        if let axis = HistoryAxis(segments: segments, reset: reset) {
          HistoryPlot(
            segments: segments, axis: axis, clock: model.clock, live: live,
            color: live ? MonitorPalette.color(meter, at: now) : .secondary, language: l
          )
          .id(meter.id + model.historyRange.rawValue)
        } else {
          Text(
            model.historyRange == .sinceReset && reset == nil
              ? l.choose("重置时间未知，请切换时间范围。", "Reset unknown. Select another range.")
              : l.choose("等待新的额度读数", "Waiting for a new reading")
          ).noteText().frame(maxWidth: .infinity, minHeight: 112)
        }
        Divider()
        VStack(alignment: .leading, spacing: 6) {
          Text(l.choose("近期消耗速度（百分点 / 小时）", "Recent pace (pp per hour)"))
            .font(.subheadline.weight(.medium))
          HStack(spacing: 0) {
            ForEach(report.trends, id: \.period) { trend in
              VStack(alignment: .leading, spacing: 3) {
                Text(period(trend.period)).noteText()
                Text(live ? trend.ratePerHour.map(model.paceNumber) ?? "—" : "—")
                  .font(.system(size: 16, weight: .medium)).monospacedDigit()
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .help(detail(trend, live: live))
            }
          }
        }
        Divider()
        forecast(meter, report, live: live, now: now)
        if meter.provider == .gemini {
          Text(
            l.choose(
              "仅本次会话。切换 Gemini 账号后，请在设置中清空记录。",
              "Session only. Clear history in Settings after changing Gemini accounts.")
          ).noteText()
        }
      } else {
        Text(l.choose("等待账号和额度读数，可在概览中重试。", "Waiting for a verified reading. Retry in Overview."))
          .noteText().frame(maxWidth: .infinity, minHeight: 112)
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
      Text(l.choose("预计耗尽", "Estimated depletion")).font(.subheadline.weight(.medium))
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
            "按近期用量估算，包含其他设备的消耗。",
            "Based on recent usage across devices.")
        ).noteText()
      } else {
        Text(estimateReason(meter, report)).noteText()
      }
      if live, let reset = meter.resetsAt {
        Text(l.choose("本窗口重置  ", "Resets  ") + model.clock.format(reset, "M/d HH:mm"))
          .font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }
    }
  }

  private func estimateReason(_ meter: QuotaMeter, _ report: BudgetReport) -> String {
    if meter.resetsAt == nil {
      return l.choose("窗口结束时间未知，暂不估算。", "Reset time unknown. No estimate available.")
    }
    let rates = report.trends.compactMap(\.ratePerHour)
    if rates.isEmpty {
      return l.choose(
        "需连续观测约 30 分钟，且余额有可测变化。",
        "Usually needs 30 minutes of readings. Changes below reading precision are excluded.")
    }
    if rates.contains(0) {
      return l.choose("近期余额变化太小，暂时无法估算。", "Flat readings prevent a reliable range.")
    }
    return l.choose("按近期速度，预计可用到本次重置。", "At recent rates, quota is likely to last until reset.")
  }
}

// Filter by the requested range first, then use all available plot width.
struct HistoryAxis {
  let start: Date
  let end: Date
  let hasReset: Bool
  let estimatedPrefix: Bool

  init?(segments: [[BudgetReading]], reset: Date?) {
    guard let first = segments.first?.first, let last = segments.last?.last else { return nil }
    start = reset ?? first.observedAt
    end = last.observedAt
    hasReset = reset != nil
    estimatedPrefix = hasReset && first.observedAt.timeIntervalSince(start) > 240
  }

  var span: TimeInterval { end.timeIntervalSince(start) }
  var format: String { span >= 86400 ? "M/d HH:mm" : (span < 120 ? "HH:mm:ss" : "HH:mm") }

  func fraction(_ reading: BudgetReading) -> Double {
    guard span > 0 else { return 1 }
    return reading.observedAt.timeIntervalSince(start) / span
  }
}

private struct HistoryPlot: View {
  let segments: [[BudgetReading]]
  let axis: HistoryAxis
  let clock: MonitorClock
  let live: Bool
  let color: Color
  let language: AppLanguage
  @ViewState private var cursor: Double?

  var body: some View {
    let points = segments.flatMap { $0 }
    let low = max(0, floor(((points.map(\.remainingPercent).min() ?? 0) - 3) / 5) * 5)
    let high =
      axis.hasReset
      ? 100 : min(100, ceil(((points.map(\.remainingPercent).max() ?? 100) + 3) / 5) * 5)
    let sample: BudgetReading? = cursor.flatMap { x in
      guard let hit = points.min(by: { abs(axis.fraction($0) - x) < abs(axis.fraction($1) - x) }),
        abs(axis.fraction(hit) - x) <= 0.035
      else { return nil }
      return hit
    }
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        VStack(alignment: .trailing, spacing: 0) {
          Text(QuotaFormat.percent(high))
          Spacer()
          Text(QuotaFormat.percent((high + low) / 2))
          Spacer()
          Text(QuotaFormat.percent(low))
        }
        .frame(width: 36, height: 112, alignment: .trailing)
        GeometryReader { proxy in
          Canvas { context, size in
            func position(_ point: BudgetReading) -> CGPoint {
              let y = (high - point.remainingPercent) / max(high - low, 1)
              return CGPoint(
                x: 3 + axis.fraction(point) * (size.width - 6), y: 6 + y * (size.height - 12))
            }
            var grid = Path()
            for y in [6.0, size.height / 2, size.height - 6] {
              grid.move(to: .init(x: 0, y: y))
              grid.addLine(to: .init(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(.secondary.opacity(0.25)), lineWidth: 0.7)
            func dot(_ reading: BudgetReading, radius: CGFloat) {
              let p = position(reading)
              let rect = CGRect(
                x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
              context.fill(Path(ellipseIn: rect), with: .color(color))
            }
            for (index, segment) in segments.enumerated() {
              guard let first = segment.first else { continue }
              let step = first.resolution * (size.height - 12) / max(high - low, 1)
              var trace = HistoryCurve.fitted(segment.map(position), tolerance: max(3, 0.6 * step))
              var ink = GraphicsContext.Shading.color(color)
              if index == 0 && axis.hasReset {
                // The full allowance is a drawing anchor, never a measured reading.
                let origin = CGPoint(x: 3, y: 6)
                if trace.first != origin { trace.insert(origin, at: 0) }
                if axis.estimatedPrefix {
                  let join = position(first)
                  ink = .linearGradient(
                    Gradient(colors: [color.opacity(0.55), color]),
                    startPoint: CGPoint(x: max(3, join.x - 6), y: join.y), endPoint: join)
                }
              }
              context.stroke(
                HistoryCurve.path(trace), with: ink,
                style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
              if trace.count == 1 { dot(first, radius: 2.2) }
            }
            if let sample {
              let x = position(sample).x
              var guide = Path()
              guide.move(to: CGPoint(x: x, y: 0))
              guide.addLine(to: CGPoint(x: x, y: size.height))
              context.stroke(guide, with: .color(.secondary.opacity(0.65)), lineWidth: 1)
            }
            if let selected = sample ?? points.last { dot(selected, radius: 3) }
          }
          .contentShape(Rectangle())
          .help(language.choose("曲线已平滑，悬停查看实测值", "Smoothed trend. Hover for recorded values."))
          .onContinuousHover { phase in
            switch phase {
            case .active(let location): cursor = (location.x - 3) / max(1, proxy.size.width - 6)
            case .ended: cursor = nil
            }
          }
        }.frame(height: 112)
      }
      HStack {
        if axis.span > 0 { Text(clock.format(axis.start, axis.format)) }
        Spacer()
        Text(live ? language.choose("现在", "Now") : clock.format(axis.end, axis.format))
      }
      .overlay {
        if axis.span >= 2 {
          Text(clock.format(axis.start.addingTimeInterval(axis.span / 2), axis.format))
        }
      }
      .padding(.leading, 44)
      if let point = sample ?? points.last {
        HStack {
          Text(
            (sample == nil
              ? language.choose("最新实测  ", "Latest  ") : language.choose("实测  ", "Sample  "))
              + clock.format(point.observedAt, "M/d HH:mm") + " · "
              + QuotaFormat.percent(point.remainingPercent))
          Spacer(minLength: 2)
          if axis.estimatedPrefix {
            Text(language.choose("浅色为估算", "Faint line estimated"))
          } else if points.count == 1 {
            Text(language.choose("等待下个样本", "One sample"))
          } else if segments.count > 1 {
            Text(language.choose("重置或缺测处断开", "Gaps or resets"))
          }
        }
      }
    }
    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    .accessibilityElement(children: .combine)
  }
}

// Shape-preserving cubic Hermite interpolation in plot coordinates. Each control
// point stays between its neighbouring samples, even with uneven sample times.
enum HistoryCurve {
  // Legacy imports mark every reading as a segment start. For display only,
  // bridge a normal three-minute sample interval plus a minute of polling jitter.
  // The ledger keeps its original interruption flags for all other consumers.
  static func displaySegments(_ history: [[BudgetReading]]) -> [[BudgetReading]] {
    var runs: [[BudgetReading]] = []
    for segment in history {
      guard let first = segment.first else { continue }
      if let last = runs.last?.last, let reset = last.resetsAt, let nextReset = first.resetsAt,
        abs(nextReset.timeIntervalSince(reset)) <= 1, first.observedAt < reset,
        first.observedAt > last.observedAt,
        first.observedAt.timeIntervalSince(last.observedAt) <= 240,
        first.remainingPercent <= last.remainingPercent
      {
        runs[runs.count - 1].append(contentsOf: segment)
      } else {
        runs.append(segment)
      }
    }
    return runs
  }

  // One display-scale smoothing pass over each uninterrupted run. Weight by
  // actual horizontal separation, so sparse readings and gaps stay distinct.
  static func fitted(_ samples: [CGPoint], tolerance: CGFloat = 3) -> [CGPoint] {
    guard samples.count > 2 else { return samples }
    var result = samples
    for i in 1..<(samples.count - 1) {
      let center = samples[i]
      var weighted = center.y
      var total: CGFloat = 1
      for direction in [-1, 1] {
        for step in 1...24 {
          let j = i + direction * step
          // Reflect the trace about each endpoint so the fit approaches it smoothly.
          let neighbor: CGPoint
          if samples.indices.contains(j) {
            neighbor = samples[j]
          } else {
            let edge = j < 0 ? 0 : samples.count - 1
            let mirror = 2 * edge - j
            guard samples.indices.contains(mirror) else { break }
            neighbor = CGPoint(
              x: 2 * samples[edge].x - samples[mirror].x,
              y: 2 * samples[edge].y - samples[mirror].y)
          }
          let distance = abs(neighbor.x - center.x)
          if distance >= 24 { break }
          let weight = exp(-distance * distance / 128)
          total += weight
          weighted += weight * neighbor.y
        }
      }
      // Leave room for rounding of integer quota readings at high vertical zoom.
      let y = min(center.y + tolerance, max(center.y - tolerance, weighted / total))
      let end = samples[samples.count - 1].y
      result[i].y =
        samples[0].y <= end
        ? min(end, max(result[i - 1].y, y)) : max(end, min(result[i - 1].y, y))
    }
    return result
  }

  static func path(_ points: [CGPoint]) -> Path {
    var result = Path()
    guard let first = points.first else { return result }
    result.move(to: first)
    guard points.count > 1 else { return result }
    func slope(_ i: Int) -> CGFloat {
      let a = points[i]
      let b = points[i + 1]
      return b.x > a.x ? (b.y - a.y) / (b.x - a.x) : 0
    }
    func tangent(_ i: Int) -> CGFloat {
      if i == 0 { return slope(0) }
      if i == points.count - 1 { return slope(i - 1) }
      let left = slope(i - 1)
      let right = slope(i)
      guard left * right > 0 else { return 0 }
      return 2 * left * right / (left + right)
    }
    var previous = tangent(0)
    for i in 1..<points.count {
      let a = points[i - 1]
      let b = points[i]
      let next = tangent(i)
      let third = (b.x - a.x) / 3
      result.addCurve(
        to: b,
        control1: CGPoint(x: a.x + third, y: a.y + previous * third),
        control2: CGPoint(x: b.x - third, y: b.y - next * third))
      previous = next
    }
    return result
  }
}
