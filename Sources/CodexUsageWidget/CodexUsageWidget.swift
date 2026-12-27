import Charts
import CodexUsageShared
import SwiftUI
import WidgetKit

struct UsageTimelineEntry: TimelineEntry {
  let date: Date
  let snapshot: SharedUsageSnapshot?
  let gemini: GeminiQuotaSnapshot?
  let languageCode: String?
  let clock: MonitorClock

  func entries() -> [Self] {
    let codexMeters = QuotaMeter.codex(snapshot)
    let meters = codexMeters + QuotaMeter.gemini(gemini)
    var deadlines = Set(meters.flatMap { $0.deadlines(after: date) })
    if let midnight = clock.calendar.dateInterval(of: .day, for: date)?.end,
      midnight > date, codexMeters.contains(where: { $0.current(at: midnight) != nil })
    {
      deadlines.insert(midnight)
    }
    return [self]
      + deadlines.sorted().map {
        Self(date: $0, snapshot: snapshot, gemini: gemini, languageCode: languageCode, clock: clock)
      }
  }
}

struct DailyTokenChartData {
  struct Point: Identifiable {
    let index: Int
    let tokens: Int64
    let segment: Int
    var id: Int { index }
  }

  let dates: [String]
  let points: [Point]
  let todayTokens: Int64?

  init(snapshot: SharedUsageSnapshot, date: Date, clock: MonitorClock) {
    let calendar = clock.calendar
    let today = calendar.startOfDay(for: date)
    dates = (-6...0).compactMap { offset in
      calendar.date(byAdding: .day, value: offset, to: today).map {
        clock.format($0, "yyyy-MM-dd")
      }
    }
    let buckets = Dictionary(
      (snapshot.reportedDailyTokenUsage ?? []).map { ($0.startDate, $0.tokens) },
      uniquingKeysWith: max)
    todayTokens = dates.last.flatMap { buckets[$0] }

    var segment = 0
    var plotted: [Point] = []
    for (index, day) in dates.enumerated() {
      if let tokens = buckets[day] {
        plotted.append(Point(index: index, tokens: tokens, segment: segment))
      } else {
        segment += 1
      }
    }
    points = plotted
  }
}

private struct UsageTimelineProvider: TimelineProvider {
  private let appGroupStore = SharedUsageStore()
  private let widgetCacheStore = SharedUsageStore(directoryURL: Self.widgetCacheDirectory)
  private let appGroupPreferencesStore = SharedWidgetPreferencesStore()
  private let widgetPreferencesCacheStore = SharedWidgetPreferencesStore(
    directoryURL: Self.widgetCacheDirectory)
  private let localClient = LocalUsageSnapshotClient()

  func placeholder(in context: Context) -> UsageTimelineEntry {
    let now = Date()
    return UsageTimelineEntry(
      date: now, snapshot: .placeholder,
      gemini: GeminiQuotaSnapshot(
        weekly: GeminiQuotaWindow(remainingPercent: 56, resetsAt: now.addingTimeInterval(130000)),
        fiveHour: GeminiQuotaWindow(remainingPercent: 89, resetsAt: now.addingTimeInterval(8000)),
        fetchedAt: now), languageCode: nil, clock: .singapore)
  }

  func getSnapshot(in context: Context, completion: @escaping (UsageTimelineEntry) -> Void) {
    if context.isPreview {
      completion(placeholder(in: context))
    } else {
      loadSnapshot(completion: completion)
    }
  }

  func getTimeline(
    in context: Context, completion: @escaping (Timeline<UsageTimelineEntry>) -> Void
  ) {
    loadSnapshot { entry in
      completion(
        Timeline(entries: entry.entries(), policy: .after(entry.date.addingTimeInterval(60))))
    }
  }

  private func loadSnapshot(completion: @escaping (UsageTimelineEntry) -> Void) {
    // An App Group hit is not proof that a live provider still owns this account.
    // A reachable bridge is authoritative even when one or both quotas are absent.
    let shared = appGroupPreferencesStore.load()
    localClient.loadPayload(monitorID: shared?.monitorID) { payload in
      let cached = widgetPreferencesCacheStore.load()
      let snapshot = widgetCacheStore.widgetSnapshot(after: payload, shared: appGroupStore)
      let language =
        payload?.languageCode ?? shared?.languageCode ?? cached?.languageCode
        ?? snapshot?.languageCode
      let clock =
        payload.map { $0.usesLocalTime ? MonitorClock.local : .singapore }
        ?? shared?.clock ?? cached?.clock ?? .singapore
      if let language {
        let preferences = SharedWidgetPreferences(languageCode: language, clock: clock)
        if preferences != cached { try? widgetPreferencesCacheStore.save(preferences) }
      }
      completion(
        UsageTimelineEntry(
          date: Date(), snapshot: snapshot, gemini: payload?.geminiQuota,
          languageCode: language, clock: clock))
    }
  }

  private static let widgetCacheDirectory =
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("CodexUsageWidget", isDirectory: true)
}

struct UsageWidgetView: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var colorScheme
  let entry: UsageTimelineEntry
  #if MONITOR_NATIVE_TEST
    var previewLarge: Bool? = nil
  #endif

  private var language: AppLanguage {
    AppLanguage.resolve(entry.languageCode ?? entry.snapshot?.languageCode)
  }

  var body: some View {
    #if MONITOR_NATIVE_TEST
      contents(large: previewLarge ?? (family == .systemLarge))
    #else
      contents(large: family == .systemLarge)
        .modifier(WidgetBackgroundModifier())
        .environment(\.locale, language.locale)
        .accessibilityElement(children: .combine)
    #endif
  }

  func contents(large: Bool) -> some View {
    let l = language
    return VStack(alignment: .leading, spacing: large ? 10 : 5) {
      HStack {
        Text("Codex Monitor").font(.system(size: 13, weight: .semibold))
        Spacer()
        Text(l.choose("剩余 · 重置  ", "Left · Reset  ") + entry.clock.label(l)).font(.system(size: 10))
          .foregroundStyle(.secondary)
      }
      if entry.snapshot == nil && entry.gemini == nil {
        Spacer()
        Label(l.widgetWaitingTitle, systemImage: "chart.bar").font(.headline)
        Text(l.widgetWaitingBody).font(.caption).foregroundStyle(.secondary)
        Spacer()
      } else {
        service(.codex, meters: QuotaMeter.codex(entry.snapshot), large: large)
        Divider()
        service(.gemini, meters: QuotaMeter.gemini(entry.gemini), large: large)
        if large, let snapshot = entry.snapshot,
          QuotaMeter.codex(snapshot).contains(where: { $0.current(at: entry.date) != nil })
        {
          let chart = DailyTokenChartData(snapshot: snapshot, date: entry.date, clock: entry.clock)
          Divider()
          HStack {
            Text(l.choose("Codex · 近 7 天 Token", "Codex · 7-day tokens")).font(
              .system(size: 11, weight: .semibold))
            Spacer()
            Text(todayTokenText(chart)).font(.caption.weight(.medium)).monospacedDigit()
          }
          tokenChart(chart).frame(minHeight: 42)
          HStack {
            Text(planDisplayName(snapshot))
            Spacer()
            Text(l.choose("历史累计  ", "Lifetime  ") + (snapshot.lifetimeTokens.map(tokenText) ?? "—"))
          }.foregroundStyle(.secondary).font(.system(size: 10))
        }
        Spacer(minLength: 0)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func service(_ provider: QuotaProvider, meters: [QuotaMeter], large: Bool) -> some View {
    HStack(alignment: .center, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(provider.rawValue).font(.system(size: 12, weight: .semibold))
        if let date = meters.first?.observedAt {
          Text(entry.clock.stamp(date, relativeTo: entry.date))
            .font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.75)
        }
      }.frame(width: 55, alignment: .leading)
      if meters.isEmpty {
        Text(QuotaState.unavailable.label(language)).font(.caption).foregroundStyle(.secondary)
        Spacer()
      } else {
        VStack(spacing: large ? 7 : 3) {
          ForEach(meters.prefix(2)) { meter in
            row(meter, large: large)
          }
        }
      }
    }.frame(minHeight: large ? 34 : 27)
  }

  private func row(_ meter: QuotaMeter, large: Bool) -> some View {
    let value = meter.current(at: entry.date)
    let state = meter.state(at: entry.date)
    let dark = colorScheme == .dark
    let codex =
      dark ? Color(red: 0.33, green: 0.85, blue: 0.72) : Color(red: 0.025, green: 0.465, blue: 0.39)
    let gemini =
      dark ? Color(red: 0.66, green: 0.70, blue: 1) : Color(red: 0.32, green: 0.35, blue: 0.79)
    let accent: Color = (value ?? 101) <= 10 ? .red : (meter.provider == .codex ? codex : gemini)
    return HStack(spacing: 5) {
      Text(meter.label(language)).frame(width: 47, alignment: .leading)
      if let value {
        if large {
          GeometryReader { geometry in
            Capsule().fill(accent.opacity(0.13))
              .overlay(alignment: .leading) {
                Capsule().fill(accent).frame(
                  width: value == 0 ? 0 : max(2, geometry.size.width * value / 100))
              }
          }.frame(minWidth: 18, maxWidth: .infinity, minHeight: 5, maxHeight: 5)
        }
        Text(QuotaFormat.percent(value))
          .font(.system(size: large ? 16 : 14, weight: .semibold, design: .rounded))
          .foregroundStyle(value <= 10 ? Color.red : accent)
          .frame(minWidth: 44, alignment: .trailing)
        if !large { Spacer(minLength: 0) }
        Text(meter.resetsAt.map { entry.clock.stamp($0, relativeTo: entry.date) } ?? "—")
          .foregroundStyle(.secondary).frame(width: 71, alignment: .trailing)
      } else {
        Spacer(minLength: 0)
        Text(state.label(language)).foregroundStyle(
          state == .unavailable ? Color.secondary : .orange)
      }
    }
    .font(.system(size: 11).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
  }
  private func planDisplayName(_ snapshot: SharedUsageSnapshot) -> String {
    guard let planType = snapshot.planType, !planType.isEmpty else {
      return "Codex"
    }
    if planType.lowercased() == "prolite" {
      return "Pro"
    }
    return planType.prefix(1).uppercased() + planType.dropFirst()
  }

  private func tokenChart(_ chart: DailyTokenChartData) -> some View {
    let maximum = Double(max(1, chart.points.map(\.tokens).max() ?? 1))

    return Group {
      if chart.points.isEmpty {
        Text(language == .simplifiedChinese ? "暂无每日 Token 数据" : "No daily token data yet")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        Chart(chart.points) { point in
          AreaMark(
            x: .value("Day", point.index),
            y: .value("Tokens", Double(point.tokens)),
            series: .value("Segment", point.segment)
          )
          .foregroundStyle(
            LinearGradient(
              colors: [Color.accentColor.opacity(0.3), Color.accentColor.opacity(0.02)],
              startPoint: .top,
              endPoint: .bottom
            )
          )

          LineMark(
            x: .value("Day", point.index),
            y: .value("Tokens", Double(point.tokens)),
            series: .value("Segment", point.segment)
          )
          .foregroundStyle(Color.accentColor)
          .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

          PointMark(
            x: .value("Day", point.index),
            y: .value("Tokens", Double(point.tokens))
          )
          .foregroundStyle(Color.accentColor)
          .symbolSize(18)
        }
        .chartXScale(domain: -0.38...(Double(chart.dates.count) - 0.62))
        .chartYScale(domain: 0...(maximum * 1.15))
        .chartYAxis {
          AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
            AxisGridLine()
              .foregroundStyle(.secondary.opacity(0.12))
            AxisValueLabel {
              if let number = value.as(Double.self), let ticks = Int64(exactly: number) {
                Text(tokenText(ticks))
                  .font(.system(size: 7))
              }
            }
          }
        }
        .chartXAxis {
          AxisMarks(preset: .aligned, position: .bottom, values: Array(chart.dates.indices)) {
            value in
            AxisValueLabel(centered: false, anchor: .top, collisionResolution: .disabled) {
              if let index = value.as(Int.self), chart.dates.indices.contains(index) {
                Text(shortDate(chart.dates[index]))
                  .font(.system(size: 8))
              }
            }
          }
        }
      }
    }
  }

  func todayTokenText(_ chart: DailyTokenChartData) -> String {
    language.choose("今日", "Today") + "  "
      + (chart.todayTokens.map(tokenText) ?? language.choose("待更新", "Pending"))
  }

  private func tokenText(_ tokens: Int64) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.maximumFractionDigits = 1
    if tokens >= 1_000_000 {
      return "\(String(format: "%.1f", Double(tokens) / 1_000_000))M"
    }
    if tokens >= 1_000 {
      return "\(String(format: "%.1f", Double(tokens) / 1_000))K"
    }
    return formatter.string(from: NSNumber(value: tokens)) ?? "\(tokens)"
  }

  private func shortDate(_ value: String) -> String {
    let pieces = value.split(separator: "-")
    guard pieces.count == 3 else { return value }
    return "\(pieces[1])/\(pieces[2])"
  }

}
private struct WidgetBackgroundModifier: ViewModifier {
  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(macOS 14.0, *) {
      content.containerBackground(for: .widget) {
        LinearGradient(
          colors: [
            Color.accentColor.opacity(0.12),
            Color.primary.opacity(0.035),
          ],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )
      }
    } else {
      content.background(
        LinearGradient(
          colors: [
            Color.accentColor.opacity(0.12),
            Color.primary.opacity(0.035),
          ],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )
      )
    }
  }
}

extension SharedUsageSnapshot {
  fileprivate static let placeholder = SharedUsageSnapshot(
    usedPercent: 64,
    resetsAt: Date().addingTimeInterval(3 * 24 * 60 * 60),
    planType: "pro",
    limitName: "Codex",
    updatedAt: Date(),
    languageCode: AppLanguage.systemDefault.rawValue
  )
}

struct CodexUsageWidget: Widget {
  private let language = AppLanguage.resolve(
    SharedWidgetPreferencesStore().load()?.languageCode
  )

  var body: some WidgetConfiguration {
    StaticConfiguration(
      kind: SharedUsageConfiguration.widgetKind,
      provider: UsageTimelineProvider()
    ) { entry in
      UsageWidgetView(entry: entry)
    }
    .configurationDisplayName(language.widgetDisplayName)
    .description(language.widgetDescription)
    .supportedFamilies([.systemMedium, .systemLarge])
  }
}

#if !MONITOR_NATIVE_TEST
  @main
  struct CodexUsageWidgetBundle: WidgetBundle {
    var body: some Widget {
      CodexUsageWidget()
    }
  }
#endif
