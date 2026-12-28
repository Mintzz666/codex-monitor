import AppKit
import CodexUsageCore
import CodexUsageShared
import SwiftUI

// Only exercises fixture models and in-process AppKit objects. No AX calls
// to another app, real status item, application group, or user interface.
@main
@MainActor
struct MonitorAppChecks {
  static let base = Date(timeIntervalSince1970: 1_799_815_200)
  static let output = URL(
    fileURLWithPath: ProcessInfo.processInfo.environment["MONITOR_TEST_OUTPUT"]!, isDirectory: true)
  static let dir = output.appendingPathComponent("monitor-native-fixture")
  static let language = AppLanguage.simplifiedChinese

  static func fixture(_ scenario: String = "overview", lang: AppLanguage = .simplifiedChinese)
    -> UsageViewModel
  {
    let model = UsageViewModel(
      sharedUsageStore: SharedUsageStore(directoryURL: dir),
      sharedWidgetPreferencesStore: SharedWidgetPreferencesStore(directoryURL: dir),
      localUsageServer: LocalUsageSnapshotServer(ports: []),
      displayLanguage: lang,
      languageDefaults: UserDefaults(suiteName: "com.example.monitor-test-\(UUID())")!,
      ledgerURL: dir.appendingPathComponent("history"), fixture: true)
    check(
      model.clock == .singapore && model.menuStyle == .dual && !model.notificationsEnabled,
      "default settings")
    model.loadPreview(at: base, scenario: scenario, language: lang)
    return model
  }

  static func check(_ success: Bool, _ label: String) {
    if !success {
      fputs("FAIL \(label)\n", stderr)
      exit(1)
    }
    print("PASS \(label)")
  }

  static func exerciseWeeklyMenu() {
    let short = QuotaMeter(.codex, minutes: 300, remaining: 1, observedAt: base, resetsAt: nil)
    let week = QuotaMeter(
      .codex, minutes: 10080, remaining: 81, observedAt: base, resetsAt: base.addingTimeInterval(8))
    let other = QuotaMeter(.gemini, minutes: 300, remaining: 0, observedAt: base, resetsAt: nil)
    let low = QuotaMeter(.gemini, minutes: 10080, remaining: 7.33, observedAt: base, resetsAt: nil)
    let pair = WeeklyMenuValues(codex: [short, week], gemini: [low, other], at: base)
    check(pair.codex == "81%" && pair.gemini == "7.3%", "lower short quotas never displace weeks")
    check(
      pair.accessibilityText(.english)
        == "Codex weekly remaining 81% · Gemini weekly remaining 7.3%",
      "English VoiceOver has both names and durations")
    let missing = WeeklyMenuValues(codex: [short], gemini: [other], at: base)
    check(missing.codex == "—" && missing.gemini == "—", "short-only quotas leave two dashes")
    let due = WeeklyMenuValues(codex: [week, short], gemini: [low], at: base.addingTimeInterval(8))
    check(due.codex == "—" && due.gemini == "7.3%", "weekly reset clears only that slot")
    let cached = QuotaMeter(
      .codex, minutes: 10080, remaining: 75, observedAt: base, resetsAt: nil, cached: true)
    let zero = QuotaMeter(.gemini, minutes: 10080, remaining: 0, observedAt: base, resetsAt: nil)
    let stale = WeeklyMenuValues(codex: [cached], gemini: [zero], at: base)
    check(stale.codex == "—" && stale.gemini == "0%", "unknown and real zero remain distinct")
    let expired = WeeklyMenuValues(
      codex: [week], gemini: [low], at: base.addingTimeInterval(QuotaState.lifetime + 1))
    check(expired == missing, "expired readings clear both slots")
  }

  static func exerciseModel() {
    let m = fixture()
    check(m.codexMeters.count == 1 && m.geminiMeters.count == 2, "independent windows")
    check(
      m.menuBarText == "Codex 周剩余 62% · Gemini 周剩余 8.6%",
      "dual status names the weekly slots for VoiceOver")
    exerciseWeeklyMenu()
    let text = m.handoffText(at: base)
    check(
      text.contains("SGT") && text.contains("16.0") && !text.contains("preview")
        && !text.contains("rateLimit") && !text.contains("12_485"), "sanitized handoff")
    m.setMenuStyle(.monitor)
    check(m.menuBarText.contains("/h") && m.menuBarText.contains("16.0"), "monitor style")
    m.setMenuStyle(.minimal)
    check(m.menuBarText == "62%", "minimal style")
    m.setDisplayLanguage(.english)
    check(
      m.displayLanguage == .english && m.handoffText(at: base).contains("Local observation"),
      "English handoff")
    m.setClock(.local)
    check(m.handoffText(at: base).contains("Local"), "system clock selectable")
    let recovery = m.snapshot!
    m.failCodex(CocoaError(.fileReadUnknown))
    check(
      m.cards == nil && m.codexMeters.first?.current(at: base) == nil
        && m.geminiMeters.first?.current(at: base) == 8.6,
      "Codex fails alone and card count becomes unknown")
    m.previewNow = base.addingTimeInterval(1)
    m.receiveCodex(recovery, at: base)
    check(m.codexMeters.first?.current(at: m.now) == 62 && m.cards?.count == 2, "Codex recovered")
    m.receiveGemini(nil)
    check(
      m.geminiMeters.first?.current(at: m.now) == nil
        && m.codexMeters.first?.current(at: m.now) == 62,
      "Gemini fails alone")
    let source = GeminiSource(name: "Gemini Mac", generation: "new-fixture", usesCLI: false)
    let result = GeminiObservation(
      source: source,
      quota: GeminiQuotaSnapshot(
        weekly: nil,
        fiveHour: GeminiQuotaWindow(remainingPercent: 17, resetsAt: base.addingTimeInterval(5000)),
        fetchedAt: m.now))
    m.receiveGemini(result)
    check(
      m.geminiMeters.first?.state(at: m.now) == .unavailable
        && m.geminiMeters.last?.current(at: m.now) == 17,
      "partial response does not reuse another client's weekly reading")
    let oldGemini = m.geminiMeters.last!
    check(!m.ledger.history(for: oldGemini, range: .sixHours, at: m.now).isEmpty, "Gemini history")
    m.resetGeminiSession()
    check(
      m.ledger.history(for: oldGemini, range: .sevenDays, at: m.now).isEmpty && m.geminiQuota == nil
        && !m.codexMeters.isEmpty,
      "session reset isolation")
    let empty = fixture("empty")
    check(
      empty.allMeters.isEmpty && !empty.menuBarText.contains("%") && empty.cards == nil,
      "both providers absent")
    let collecting = fixture("collecting")
    check(
      collecting.page == .trends
        && collecting.ledger.report(for: collecting.codexMeters[0], at: base)?.points.count == 1,
      "collecting has one reading")
    let data = fixture("reset")
    check(
      data.codexMeters.first?.state(at: base) == .pendingReset
        && data.geminiMeters.last?.state(at: base) == .pendingReset
        && data.geminiMeters.first?.state(at: base) == .current, "per-window reset")
    let partial = fixture("partial")
    check(
      partial.weeklyMenuValues(at: base).gemini == "8.6%" && !partial.menuBarText.contains("%·"),
      "missing five-hour window does not annotate a known week")
    let none = fixture("offline")
    check(
      !none.menuBarText.contains("%") && !none.handoffText(at: base).contains("%"),
      "no stale summary percentages")
    let history = fixture()
    let meter = history.codexMeters[0]
    check(
      !history.ledger.history(for: meter, range: .sixHours, at: base).isEmpty, "history recorded")
    history.clearQuotaHistory()
    check(
      history.ledger.history(for: meter, range: .sevenDays, at: base).isEmpty
        && meter.current(at: base) == 62, "history cleared without removing live readings")
    check(
      ProviderPolicy.delay(failures: 0, resets: [base], normal: 60, now: base) == 15
        && ProviderPolicy.delay(failures: 1, resets: [], normal: 60, now: base) == 15
        && ProviderPolicy.delay(failures: 3, resets: [], normal: 105, now: base) == 90,
      "bounded retries")
    check(!FileManager.default.fileExists(atPath: dir.path), "fixture wrote no production data")
  }

  static func exerciseAlertMessages() {
    let key = BudgetKey(service: "Codex", identity: "fixture", window: "weekly")
    let settings = BudgetAlertSettings(enabled: [.verifiedReset, .planEnded])
    let reset = base.addingTimeInterval(600)
    let nearDeadline = base.addingTimeInterval(510)
    let afterReset = base.addingTimeInterval(610)
    for verified in [true, false] {
      var monitor = BudgetMonitor(key: key)
      _ = monitor.observe(
        BudgetReading(observedAt: base, remainingPercent: 80, resetsAt: reset), at: base,
        settings: settings)
      let target = verified ? reset : base.addingTimeInterval(540)
      let plan = monitor.makePlan(at: base, targetAt: target, reservePercent: 25, mode: .reserve)
      _ = monitor.observe(
        BudgetReading(observedAt: nearDeadline, remainingPercent: 7.4, resetsAt: reset),
        at: nearDeadline, plan: plan, settings: settings)
      let update = monitor.observe(
        BudgetReading(
          observedAt: afterReset, remainingPercent: 100, resetsAt: reset.addingTimeInterval(600)),
        at: afterReset, plan: plan, settings: settings)
      for lang in [AppLanguage.simplifiedChinese, .english] {
        let restored = lang.choose("已确认额度恢复", "Allowance restored")
        for events in [update.events, Array(update.events.reversed())] {
          let messages = AlertMessage.make(events: events, language: lang, clock: .singapore)
          check(
            messages.count == 1 && messages.first?.headline.contains(restored) == true
              && messages.first?.detail == lang.choose("剩余 100%", "Remaining 100%"),
            "reset notification ignores archived plans in \(lang.rawValue)")
        }
      }
    }
  }

  static func exerciseGeminiHubGeneration() {
    let model = fixture("empty")
    let first = "47101-1799815000-125413"
    let replacement = "47101-1799815000-822641"
    let reset = base.addingTimeInterval(10_000)
    func source(_ hubGeneration: String?) -> GeminiSource {
      GeminiReader.hubSource(
        bundleIdentifier: GeminiReader.antigravity, appPID: 47000,
        appLaunchDate: base.addingTimeInterval(-1000), hubGeneration: hubGeneration)
    }
    func receive(_ hubGeneration: String?, remaining: Double, after seconds: TimeInterval)
      -> QuotaMeter
    {
      let observedAt = base.addingTimeInterval(seconds)
      model.previewNow = observedAt
      model.receiveGemini(
        GeminiObservation(
          source: source(hubGeneration),
          quota: GeminiQuotaSnapshot(
            weekly: GeminiQuotaWindow(remainingPercent: remaining, resetsAt: reset),
            fiveHour: nil, fetchedAt: observedAt)))
      return model.geminiMeters.first!
    }
    _ = receive(first, remaining: 80, after: 0)
    _ = receive(first, remaining: 79, after: 600)
    _ = receive(first, remaining: 77, after: 1200)
    let sameHub = receive(first, remaining: 75, after: 1800)
    let sameReport = model.ledger.report(for: sameHub, at: model.now)
    check(
      model.ledger.history(for: sameHub, range: .sevenDays, at: model.now).flatMap { $0 }.count == 4
        && sameReport?.points.count == 4 && sameReport?.trends.first?.ratePerHour == 10,
      "Gemini hub continuity retains trend and history")
    let newHub = receive(replacement, remaining: 74, after: 1980)
    let newReport = model.ledger.report(for: newHub, at: model.now)
    check(
      model.ledger.history(for: newHub, range: .sixHours, at: model.now).flatMap { $0 }.count == 1
        && newHub.current(at: model.now) == 74
        && newReport?.points.count == 1
        && newReport?.trends.allSatisfy { $0.ratePerHour == nil } == true,
      "Gemini hub restart with the same PID and GUI process clears trend history")
    check(
      source(first) != source("47102-1799815000-125413"),
      "different Gemini hub PIDs have distinct source generations")
    let handoff = model.handoffText(at: model.now)
    check(
      handoff.contains("Antigravity") && !handoff.contains("47101") && !handoff.contains("822641"),
      "Gemini handoff omits hub process identity")

    model.setNotifications(true)
    let unverified = receive(nil, remaining: 7, after: 2160)
    let unverifiedSource = model.geminiSource
    check(
      model.ledger.history(for: unverified, range: .sevenDays, at: model.now).isEmpty
        && unverified.current(at: model.now) == 7,
      "unverified hub quota is visible without history")
    let nextUnverified = receive(nil, remaining: 6, after: 2340)
    check(
      model.geminiSource != unverifiedSource
        && model.ledger.report(for: nextUnverified, at: model.now) == nil
        && model.alertHistory.isEmpty,
      "unverified hubs have no trend or repeated low quota alerts")
  }

  static func exerciseHistoryCurve() {
    func sample(_ second: Int, _ value: Double, _ reset: Double? = 9000) -> BudgetReading {
      BudgetReading(
        observedAt: base.addingTimeInterval(Double(second)), remainingPercent: value,
        resetsAt: reset.map { base.addingTimeInterval($0) })
    }
    let imported = (0..<32).map { i in
      [sample(i * 195, Double(90 - i / 6), i.isMultiple(of: 2) ? 9000 : 9001)]
    }
    let recent = [sample(6200, 84), sample(6400, 84)]
    let merged = HistoryCurve.displaySegments(imported + [recent])
    check(
      merged == [imported.flatMap { $0 } + recent],
      "legacy singleton readings and nearby live samples form one trace without changing values")
    let separate = [
      [sample(0, 90)], [sample(241, 89)], [sample(300, 90)], [sample(400, 86, 10000)],
      [sample(500, 85, nil)], [sample(600, 84, nil)],
    ]
    check(
      HistoryCurve.displaySegments(separate) == separate,
      "gaps, increases and changed or unknown reset cycles stay disconnected")
    let window = [[sample(600, 88), sample(1200, 85), sample(1800, 80)]]
    let axis = HistoryAxis(segments: window, reset: nil)!
    check(
      window[0].map(axis.fraction) == [0, 0.5, 1] && !axis.hasReset,
      "a short history fills both edges of a rolling view")
    let cycle = HistoryAxis(segments: window, reset: base)!
    check(
      cycle.start == base && cycle.hasReset && cycle.estimatedPrefix
        && cycle.fraction(window[0][0]) == 1.0 / 3 && cycle.fraction(window[0][2]) == 1,
      "the reset baseline takes no place among measured samples")
    let single = HistoryAxis(segments: [[window[0][0]]], reset: nil)!
    check(
      single.fraction(window[0][0]) == 1 && HistoryAxis(segments: [], reset: base) == nil,
      "a single reading is right aligned and empty history draws no estimate")
    let samples: [CGPoint] = [
      .init(x: 0, y: 1), .init(x: 3, y: 1), .init(x: 4, y: 30),
      .init(x: 6, y: 31), .init(x: 18, y: 60), .init(x: 19, y: 60),
    ]
    let fit = HistoryCurve.fitted(samples)
    check(
      fit.first == samples.first && fit.last == samples.last
        && zip(fit, fit.dropFirst()).allSatisfy { $0.y <= $1.y }
        && zip(fit, samples).allSatisfy { $0.x == $1.x && abs($0.y - $1.y) <= 3 }
        && fit != samples, "bounded fit preserves timestamps, endpoints and direction")
    var index = 0
    var valid = true
    HistoryCurve.path(samples).forEach { element in
      switch element {
      case .move(let start): valid = valid && start == samples[0]
      case .curve(let point, let c1, let c2):
        let a = samples[index]
        index += 1
        valid = valid && point == samples[index] && a.x < c1.x && c1.x < c2.x && c2.x < point.x
        for i in 0...50 {
          let t = CGFloat(i) / 50
          let u = 1 - t
          let start = u * u * u * a.y + 3 * u * u * t * c1.y
          let y = start + 3 * u * t * t * c2.y + t * t * t * point.y
          valid = valid && y >= a.y - 1e-9 && y <= point.y + 1e-9
        }
      default: valid = false
      }
    }
    check(
      valid && index == samples.count - 1, "smooth curve preserves samples and does not overshoot")
  }

  static func exerciseWeekChart() throws {
    let model = fixture("empty")
    let reset = base.addingTimeInterval(-3 * 86400)
    // Synthetic samples with an outage and a verified reset.
    for step in stride(from: 1007, through: 0, by: -1) where !(240...270).contains(step) {
      let time = base.addingTimeInterval(-Double(step * 600) - 12)
      let used = time < reset ? 94 - Double(step - 432) / 9 : 58 - Double(step) / 8
      model.previewNow = time
      model.receiveCodex(
        UsageSnapshot(
          usedPercent: used.rounded(), windowDurationMinutes: 10080,
          resetsAt: time < reset ? reset : reset.addingTimeInterval(7 * 86400),
          planType: "pro", limitName: "Codex",
          reachedLimitType: nil, additionalWindows: [], tokenUsage: nil,
          accountFingerprint: "preview", rateLimitsJSON: "{}", observedAt: time), at: time)
    }
    model.previewNow = base
    model.page = .trends
    model.historyRange = .sevenDays
    let meter = model.codexMeters[0]
    check(
      model.ledger.history(for: meter, range: .sevenDays, at: base).count == 3,
      "weekly chart separates reset and missing readings")
    check(
      model.ledger.history(for: meter, range: .sixHours, at: base).count == 1,
      "six-hour chart excludes old interruptions")
    let current = model.ledger.history(for: meter, range: .sinceReset, at: base)
    check(
      current.count == 2 && meter.cycleStart == reset
        && current.flatMap { $0 }.allSatisfy { $0.observedAt >= reset },
      "current cycle skips previous window and preserves the outage")
    for (range, name) in [(QuotaHistoryRange.sevenDays, "week"), (.sixHours, "hours"),
      (.sinceReset, "cycle")]
    {
      model.historyRange = range
      let root = UsageMenuView(
        viewModel: model, badgeIntegrationModel: BadgeIntegrationViewModel(),
        language: .constant(language)
      ).background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .dark).fixedSize(horizontal: false, vertical: true)
      try DocumentationSnapshot.capture(root, dark: true).write(
        to: output.appendingPathComponent(name + ".png"))
    }
  }

  static func exerciseViewport() {
    UserDefaults.standard.set("Always", forKey: "AppleShowScrollBars")
    defer { UserDefaults.standard.removeObject(forKey: "AppleShowScrollBars") }
    for language in [AppLanguage.simplifiedChinese, .english] {
      let model = fixture("four", lang: language)
      let menu = UsageMenuView(
        viewModel: model, badgeIntegrationModel: BadgeIntegrationViewModel(),
        language: .constant(language))
      var measured: CGFloat = 0
      let root = MenuViewport(menuContent: menu) { measured = $0 }
      let view = NSHostingView(rootView: root)
      view.sizingOptions = []
      let window = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: UsageMenuView.width, height: 600),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = view
      window.alphaValue = 0
      window.ignoresMouseEvents = true
      window.setFrameOrigin(NSPoint(x: -8000, y: -8000))
      window.orderBack(nil)
      func descendants(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(descendants) }
      func layout(_ height: CGFloat) {
        window.setContentSize(NSSize(width: UsageMenuView.width, height: height))
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.07))
      }
      layout(600)
      check(measured > 300 && measured < 600, "four meters fit a standard display")
      layout(ceil(measured) + 1)
      check(
        descendants(view).compactMap { $0 as? NSScrollView }.allSatisfy { !$0.hasVerticalScroller },
        "no reserved scrollbar gutter when content fits")
      let original = measured
      layout(280)
      let scroll = descendants(view).compactMap { $0 as? NSScrollView }.first {
        $0.documentView?.frame.height ?? 0 > 280
      }
      check(
        scroll != nil && abs((scroll?.contentSize.width ?? 0) - UsageMenuView.width) < 1,
        "short screen scrolls at full width")
      model.page = .trends
      layout(280)
      check(measured != original && measured > 280, "trend page updates viewport height")
      layout(ceil(measured) + 1)
      check(
        descendants(view).compactMap { $0 as? NSScrollView }.allSatisfy { !$0.hasVerticalScroller },
        "gutter disappears after resize")
      window.orderOut(nil)
      window.contentView = nil
    }
  }

  static func exerciseControls() {
    let model = fixture()
    let root = UsageMenuView(
      viewModel: model, badgeIntegrationModel: BadgeIntegrationViewModel(),
      language: Binding(get: { model.displayLanguage }, set: { model.setDisplayLanguage($0) })
    )
    .fixedSize(horizontal: false, vertical: true)
    let view = NSHostingView(rootView: root)
    let window = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 372, height: 512),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.collectionBehavior = [.ignoresCycle, .transient]
    window.contentView = view
    window.setFrameOrigin(NSPoint(x: -8000, y: -8000))
    window.orderBack(nil)
    window.isReleasedWhenClosed = false
    func tick() {
      RunLoop.current.run(until: Date().addingTimeInterval(0.045))
      window.setContentSize(view.fittingSize)
      view.layoutSubtreeIfNeeded()
      view.displayIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.025))
    }
    func click(_ id: String, x: CGFloat, top: CGFloat) {
      let location = NSPoint(x: x, y: view.bounds.height - top)
      let number = window.windowNumber
      let t = ProcessInfo.processInfo.systemUptime
      func event(_ kind: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(
          with: kind, location: location, modifierFlags: [], timestamp: t,
          windowNumber: number, context: nil, eventNumber: 1,
          clickCount: 1, pressure: 1)!
      }
      guard let hit = view.hitTest(location) else {
        check(false, "hit test " + id)
        return
      }
      print("TEST", id, view.bounds.height, location, String(describing: type(of: hit)))
      let up = event(.leftMouseUp)
      NSApp.postEvent(up, atStart: true)
      window.sendEvent(event(.leftMouseDown))
      if let waiting = NSApp.nextEvent(
        matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true)
      {
        window.sendEvent(waiting)
      }
      tick()
    }
    func press(_ id: String) {
      let height = view.bounds.height
      switch id {
      case "page-trends": click(id, x: 94, top: 26)
      case "page-overview": click(id, x: 41, top: 26)
      case "week": click(id, x: 322, top: 96)
      case "hours": click(id, x: 244, top: 96)
      case "since-reset": click(id, x: 165, top: 96)
      case "show-radar": click(id, x: 300, top: height - 61)
      case "radar-enabled": click(id, x: 327, top: 156)
      case "show-settings": click(id, x: 346, top: 25)
      case "show-alerts": click(id, x: 316, top: 25)
      case "notify": click(id, x: 327, top: 70)
      default: check(false, "invalid fixture ID")
      }
    }

    tick()
    check(window.alphaValue == 0 && !window.isKeyWindow, "hidden hosted menu")
    let height = view.fittingSize.height
    press("page-trends")
    check(model.page == .trends && view.fittingSize.height != height, "switch, relayout and resize")
    check(model.historyRange == .sinceReset, "default since reset")
    press("week")
    check(model.historyRange == .sevenDays, "seven-day switch")
    press("hours")
    check(model.historyRange == .sixHours, "six-hour switch")
    press("since-reset")
    check(model.historyRange == .sinceReset, "return to current cycle")
    press("page-overview")
    press("show-radar")
    check(model.page == .radar, "radar displayed")
    press("radar-enabled")
    check(!model.radarEnabled, "disable radar")
    press("show-settings")
    check(model.page == .preferences, "open preferences")
    press("show-alerts")
    press("notify")
    check(model.notificationsEnabled, "notification opt-in with mock permission")
    press("notify")
    check(!model.notificationsEnabled, "opt out")
    check(window.alphaValue == 0 && !window.isKeyWindow, "never shown or activated")
    window.orderOut(nil)
    window.contentView = nil
  }

  @MainActor final class Scripts {
    var codex = 0
    var gemini = 0
    var identity = "A"
    var failCodex = false
    var failGemini = false
    var blockCodex = true
    var blockGemini = false
    var time = base
    var sources: QuotaSources {
      QuotaSources(
        readCodex: {
          self.codex += 1
          let identity = self.identity
          let time = self.time
          while self.blockCodex { try await Task.sleep(nanoseconds: 2_000_000) }
          if self.failCodex { throw CocoaError(.fileReadUnknown) }
          return UsageSnapshot(
            usedPercent: identity == "A" ? 21 : 50, windowDurationMinutes: 10080,
            resetsAt: base.addingTimeInterval(5000), planType: "pro", limitName: "codex",
            reachedLimitType: nil, accountFingerprint: identity,
            rateLimitsJSON: "{}", observedAt: time)
        },
        readGemini: {
          self.gemini += 1
          while self.blockGemini && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000)
          }
          if self.failGemini { return nil }
          return GeminiObservation(
            source: GeminiSource(name: "Fixture", generation: "A", usesCLI: false),
            quota: GeminiQuotaSnapshot(
              weekly: GeminiQuotaWindow(
                remainingPercent: 32, resetsAt: base.addingTimeInterval(3000)),
              fiveHour: nil, fetchedAt: self.time))
        }, fingerprint: { self.identity })
    }
  }

  static func exerciseRefresh() async {
    let scripts = Scripts()
    let m = UsageViewModel(
      sharedUsageStore: SharedUsageStore(directoryURL: dir),
      sharedWidgetPreferencesStore: SharedWidgetPreferencesStore(directoryURL: dir),
      localUsageServer: LocalUsageSnapshotServer(ports: []),
      displayLanguage: language,
      languageDefaults: UserDefaults(suiteName: "com.example.refresh-\\(UUID())")!,
      ledgerURL: dir.appendingPathComponent("history"), fixture: true, sources: scripts.sources)
    m.previewNow = base
    func until(_ condition: () -> Bool) async {
      for _ in 0..<300 {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 3_000_000)
      }
      check(false, "fixture condition timed out")
    }
    let job = Task { await m.refresh() }
    await until { m.isRefreshing && m.geminiQuota != nil }
    check(
      m.geminiMeters.first?.current(at: base) == 32 && m.codexMeters.isEmpty,
      "Gemini publishes while Codex is stalled")
    m.setDisplayLanguage(.english)
    for _ in 0..<12 { Task { await m.refreshCodex() } }
    try? await Task.sleep(nanoseconds: 30_000_000)
    check(scripts.codex == 1, "12 overlapping refreshes use one Codex request")
    scripts.blockCodex = false
    await job.value
    check(
      m.displayLanguage == .english && m.lastUpdated == base,
      "queued language and original receipt time")
    let former = m.codexMeters[0]
    check(
      !m.ledger.history(for: former, range: .sixHours, at: base).isEmpty, "verified fixture history"
    )
    scripts.time = base.addingTimeInterval(60)
    m.previewNow = scripts.time
    scripts.blockCodex = true
    scripts.blockGemini = true
    let switching = Task { await m.refresh() }
    await until { m.isGeminiRefreshing && scripts.codex == 2 && scripts.gemini == 2 }
    for _ in 0..<6 { await m.refreshIfStale(maxAge: 0) }
    try? await Task.sleep(nanoseconds: 20_000_000)
    check(
      scripts.codex == 2 && scripts.gemini == 2,
      "network recovery and wake coalesce in-flight requests")
    scripts.identity = "B"
    scripts.blockCodex = false
    await until { !m.isRefreshing }
    check(
      m.snapshot == nil && m.ledger.history(for: former, range: .sevenDays, at: m.now).isEmpty
        && m.isGeminiRefreshing,
      "in-flight account switch invalidates old reading and history")
    scripts.blockGemini = false
    await switching.value
    scripts.time = base.addingTimeInterval(62)
    m.previewNow = scripts.time
    scripts.failGemini = true
    await m.refresh()
    check(
      m.codexMeters.first?.current(at: m.now) == 50
        && m.geminiMeters.first?.current(at: m.now) == nil,
      "new account recovers independently")
    scripts.time = base.addingTimeInterval(240)
    m.previewNow = scripts.time
    check(
      m.codexMeters.first?.current(at: m.now) == nil, "wake after sleep never shows old percentage")
    scripts.failGemini = false
    scripts.failCodex = true
    await m.refreshIfStale()
    await until { m.lastUpdated != nil && m.errorMessage != nil && !m.geminiQuotaIsStale }
    check(
      m.geminiMeters.first?.current(at: m.now) == 32 && m.isShowingCachedQuota,
      "network loss leaves Gemini online")
    scripts.time = base.addingTimeInterval(243)
    m.previewNow = scripts.time
    scripts.failCodex = false
    await m.refreshIfStale(maxAge: 0)
    await until { m.lastUpdated == scripts.time && !m.isGeminiRefreshing }
    check(
      !m.isShowingCachedQuota && m.codexMeters.first?.current(at: m.now) == 50,
      "both restored after reconnect")
    scripts.blockGemini = true
    scripts.blockCodex = true
    let lastJob = Task { await m.refresh() }
    await until { m.isRefreshing && m.isGeminiRefreshing }
    let prior = m.lastUpdated
    m.shutdown()
    await lastJob.value
    check(
      m.lastUpdated == prior && !m.isRefreshing && !m.isGeminiRefreshing,
      "shutdown cancels both active readers")
  }

  private struct TestWidget: View {
    let entry: UsageTimelineEntry
    let large: Bool
    var body: some View {
      UsageWidgetView(entry: entry, previewLarge: large)
    }
  }

  static func exerciseDailyTokenWidget() {
    let clock = MonitorClock.singapore
    let midnight = clock.calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!
    let before = midnight.addingTimeInterval(-20)
    let history: [DailyTokenUsage] = [
      .init(startDate: "2026-12-26", tokens: 28),
      .init(startDate: "2026-12-27", tokens: 54),
      .init(startDate: "2026-12-29", tokens: 33),
    ]
    let explicitZero = DailyTokenUsage(startDate: "2026-12-31", tokens: 0)
    let future = DailyTokenUsage(startDate: "2027-01-02", tokens: 200)
    let dailyDir = output.appendingPathComponent("daily-token-fixture")
    let store = SharedUsageStore(directoryURL: dailyDir)
    let model = UsageViewModel(
      sharedUsageStore: store,
      sharedWidgetPreferencesStore: SharedWidgetPreferencesStore(directoryURL: dailyDir),
      localUsageServer: LocalUsageSnapshotServer(ports: []),
      displayLanguage: .english,
      languageDefaults: UserDefaults(suiteName: "com.example.daily-token-test-\(UUID())")!,
      ledgerURL: dailyDir.appendingPathComponent("ledger"))

    func publish(_ dailyBuckets: [DailyTokenUsage]?) -> SharedUsageSnapshot {
      let usage = UsageSnapshot(
        usedPercent: 37, windowDurationMinutes: 10080,
        resetsAt: midnight.addingTimeInterval(3600), planType: "pro", limitName: "codex",
        reachedLimitType: nil,
        tokenUsage: TokenUsage(
          lifetimeTokens: 115, peakDailyTokens: nil, currentStreakDays: nil,
          dailyBuckets: dailyBuckets),
        accountFingerprint: "daily-fixture", rateLimitsJSON: "{}", observedAt: before)
      model.receiveCodex(usage, at: before)
      guard let published = store.load() else {
        check(false, "model publishes its fixture to the shared snapshot")
        fatalError("missing fixture snapshot")
      }
      return published
    }

    func entry(_ shared: SharedUsageSnapshot, at date: Date = before, language: String = "en")
      -> UsageTimelineEntry
    {
      UsageTimelineEntry(
        date: date, snapshot: shared, gemini: nil, languageCode: language, clock: clock)
    }

    func chart(_ shared: SharedUsageSnapshot, at date: Date = before) -> DailyTokenChartData {
      DailyTokenChartData(snapshot: shared, date: date, clock: clock)
    }

    let partial = publish(history + [future])
    let partialChart = chart(partial)
    check(
      partial.dailyTokenUsage?.map(\.tokens) == [28, 54, 33]
        && partial.dailyTokenUsageVersion == SharedUsageSnapshot.reportedDailyTokenUsageVersion
        && partialChart.dates == (25...31).map { "2026-12-\($0)" }
        && partialChart.points.map(\.index) == [1, 2, 4]
        && partialChart.points[0].segment == partialChart.points[1].segment
        && partialChart.points[1].segment != partialChart.points[2].segment
        && partialChart.todayTokens == nil
        && UsageWidgetView(entry: entry(partial)).todayTokenText(partialChart) == "Today  Pending"
        && UsageWidgetView(entry: entry(partial, language: "zh-Hans")).todayTokenText(partialChart)
          == "今日  待更新",
      "missing days keep seven calendar ticks and split the widget chart into segments")

    let zero = publish(history + [explicitZero])
    let zeroChart = chart(zero)
    check(
      zeroChart.points.last?.index == 6 && zeroChart.points.last?.tokens == 0
        && UsageWidgetView(entry: entry(zero)).todayTokenText(zeroChart) == "Today  0",
      "an explicit zero survives publication and appears at the true date")

    let legacy = SharedUsageSnapshot(
      usedPercent: 37, resetsAt: zero.resetsAt, planType: "pro", limitName: "codex",
      updatedAt: before, dailyTokenUsage: zero.dailyTokenUsage)
    check(
      chart(legacy).points.map(\.index) == [1, 2, 4] && chart(legacy).todayTokens == nil,
      "an unversioned cache keeps known history and hides ambiguous zero")

    let midnightEntry = entry(zero).entries().first(where: { $0.date == midnight })
    let afterChart = chart(zero, at: midnight)
    check(
      midnightEntry != nil && afterChart.dates.first == "2026-12-26"
        && afterChart.dates.last == "2027-01-01" && afterChart.points.last?.index == 5
        && afterChart.todayTokens == nil
        && UsageWidgetView(entry: entry(zero, at: midnight)).todayTokenText(afterChart)
          == "Today  Pending",
      "midnight widget entry moves an existing zero to yesterday and waits for today")

    let empty = publish([])
    let absent = publish(nil)
    check(
      empty.dailyTokenUsage?.isEmpty == true && absent.dailyTokenUsage == nil
        && [empty, absent].allSatisfy { snapshot in
          let data = chart(snapshot)
          return data.dates.count == 7 && data.points.isEmpty
            && UsageWidgetView(entry: entry(snapshot)).todayTokenText(data) == "Today  Pending"
        },
      "both an empty and an absent bucket response render today's value as pending")
  }

  static func exerciseWidget() throws {
    let reset = base.addingTimeInterval(42)
    let snapshot = SharedUsageSnapshot(
      usedPercent: 38, resetsAt: base.addingTimeInterval(260000), planType: "pro",
      limitName: "codex",
      updatedAt: base.addingTimeInterval(-12), windowDurationMinutes: 10080,
      additionalWindows: [
        SharedUsageWindow(
          id: "q", label: nil, usedPercent: 21, windowDurationMinutes: 300, resetsAt: reset)
      ],
      dailyTokenUsage: [420000, 760000, 510000, 1_240_000, 930000, 1_520_000, 680000].enumerated()
        .map {
          SharedDailyTokenUsage(
            startDate: String(format: "2027-01-%02d", $0.offset + 7), tokens: Int64($0.element))
        }, lifetimeTokens: 12_485_920)
    let gemini = GeminiQuotaSnapshot(
      weekly: .init(remainingPercent: 8.6, resetsAt: base.addingTimeInterval(84600)),
      fiveHour: .init(remainingPercent: 86, resetsAt: base.addingTimeInterval(13360)),
      fetchedAt: base.addingTimeInterval(-16))
    let entry = UsageTimelineEntry(
      date: base, snapshot: snapshot, gemini: gemini,
      languageCode: "zh-Hans", clock: .singapore)
    let entries = entry.entries()
    check(
      entries.count == 7 && entries[1].date == reset
        && entries[2].date == base.addingTimeInterval(134)
        && entries[3].date == base.addingTimeInterval(138),
      "WidgetKit timeline includes reset and both independent freshness boundaries")
    let views = [entry, entries[1], entries[2], entries[3]]
    let counts = views.map { value in
      (QuotaMeter.codex(value.snapshot) + QuotaMeter.gemini(value.gemini))
        .filter { $0.current(at: value.date) != nil }.count
    }
    check(counts == [4, 3, 1, 0], "widget expires individual windows without a new live reading")
    // Stress the 42-second boundary above. The presentation samples use
    // the exact same instants and balances as the four-window menu.
    let menu = fixture("four")
    let display = SharedUsageSnapshot(
      usedPercent: snapshot.usedPercent,
      resetsAt: base.addingTimeInterval(3 * 86400 + 4400), planType: snapshot.planType,
      limitName: snapshot.limitName, updatedAt: snapshot.updatedAt, windowDurationMinutes: 10080,
      additionalWindows: [
        .init(
          id: "q", label: nil, usedPercent: 21, windowDurationMinutes: 300,
          resetsAt: base.addingTimeInterval(7400))
      ], dailyTokenUsage: snapshot.dailyTokenUsage,
      lifetimeTokens: snapshot.lifetimeTokens)
    check(
      QuotaMeter.codex(display) == menu.codexMeters
        && QuotaMeter.gemini(gemini) == menu.geminiMeters,
      "menu and widget agree on all four balances, timestamps and SGT resets")
    let aligned = UsageTimelineEntry(
      date: base, snapshot: display, gemini: gemini, languageCode: "zh-Hans", clock: .singapore)
    func dailyExample(today: Int64?, language: String) -> UsageTimelineEntry {
      let clock = MonitorClock.singapore
      var history = Array((display.dailyTokenUsage ?? []).dropLast())
      if let today {
        history.append(.init(startDate: clock.format(base, "yyyy-MM-dd"), tokens: today))
      }
      let example = SharedUsageSnapshot(
        usedPercent: display.usedPercent, resetsAt: display.resetsAt, planType: display.planType,
        limitName: "codex", updatedAt: display.updatedAt, windowDurationMinutes: 10080,
        additionalWindows: display.additionalWindows, dailyTokenUsage: history,
        dailyTokenUsageVersion: SharedUsageSnapshot.reportedDailyTokenUsageVersion,
        lifetimeTokens: display.lifetimeTokens)
      return UsageTimelineEntry(
        date: base, snapshot: example, gemini: gemini, languageCode: language, clock: clock)
    }
    let cases: [(String, UsageTimelineEntry, Bool, Bool)] = [
      ("widget-large", aligned, true, false),
      ("widget-pending", dailyExample(today: nil, language: "zh-Hans"), true, false),
      ("widget-zero", dailyExample(today: 0, language: "zh-Hans"), true, false),
      ("widget-pending-en", dailyExample(today: nil, language: "en"), true, true),
      ("widget-medium", aligned, false, false),
      ("widget-reset", entries[1], false, true),
      ("widget-expired", entries[3], false, false),
      (
        "widget-gemini",
        UsageTimelineEntry(
          date: base, snapshot: nil, gemini: gemini, languageCode: "en", clock: .singapore), false,
        true
      ),
    ]
    for (id, value, large, dark) in cases {
      let frame = TestWidget(entry: value, large: large)
        .padding(14)
        .frame(width: 329, height: large ? 345 : 155)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.locale, AppLanguage.resolve(value.languageCode).locale)
        .environment(\.colorScheme, dark ? .dark : .light)
      let path = output.appendingPathComponent(id + ".png")
      try DocumentationSnapshot.capture(frame, dark: dark).write(to: path)
      check((try Data(contentsOf: path)).count > 4000, "native rendering " + id)
    }
  }

  static func main() {
    guard ProcessInfo.processInfo.environment["MONITOR_TEST_OUTPUT"] != nil else {
      print("Missing isolated test output directory")
      exit(1)
    }
    if CommandLine.arguments.contains("--daily-token-checks") {
      exerciseDailyTokenWidget()
      return
    }
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    NSApp.finishLaunching()
    alarm(12)
    exerciseModel()
    exerciseResetBoundaries()
    exerciseAlertMessages()
    exerciseGeminiHubGeneration()
    exerciseControls()
    exerciseViewport()
    exerciseHistoryCurve()
    exerciseDailyTokenWidget()
    do {
      try exerciseWeekChart()
      try exerciseWidget()
    } catch {
      fputs("FAIL native capture \(error)\n", stderr)
      exit(1)
    }
    Task {
      await exerciseRefresh()
      print("PASS native checks complete")
      exit(0)
    }
    RunLoop.main.run()
  }
}

extension MonitorAppChecks {
  static func exerciseResetBoundaries() {
    let model = fixture("empty")
    let reset = base.addingTimeInterval(10)
    let week = base.addingTimeInterval(40000)
    func push(
      _ offset: Double, boundary: Date?, identity: String = "A",
      includeWeek: Bool = true, includeShort: Bool = true
    ) {
      let t = base.addingTimeInterval(offset)
      model.previewNow = t
      let short = UsageWindow(
        id: "test", label: "codex", usedPercent: 91,
        windowDurationMinutes: 300, resetsAt: boundary)
      let json =
        #"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":38,"windowDurationMins":10080},"secondary":{"usedPercent":91,"windowDurationMins":300}}}"#
      model.receiveCodex(
        UsageSnapshot(
          usedPercent: includeWeek ? 38 : 91,
          windowDurationMinutes: includeWeek ? 10080 : 300,
          resetsAt: includeWeek ? week : boundary, planType: "plus", limitName: "codex",
          reachedLimitType: nil, additionalWindows: includeShort && includeWeek ? [short] : [],
          accountFingerprint: identity, rateLimitsJSON: json, observedAt: t), at: t)
      let source = GeminiSource(name: "Mock", generation: identity, usesCLI: false)
      model.receiveGemini(
        .init(
          source: source,
          quota: .init(
            weekly: includeWeek ? .init(remainingPercent: 8.6, resetsAt: week) : nil,
            fiveHour: includeShort ? .init(remainingPercent: 9, resetsAt: boundary) : nil,
            fetchedAt: t)))
    }
    push(0, boundary: reset)
    push(1, boundary: nil)
    let short = model.allMeters.filter { $0.minutes == 300 }
    check(
      short.count == 2
        && short.allSatisfy {
          $0.current(at: model.now) == 9 && $0.state(at: reset) == .pendingReset
            && model.ledger.report(for: $0, at: model.now)?.isCurrent == false
        }, "missing reset retains both expiry cutoffs without projecting from them")
    let data = model.snapshot?.rateLimitsJSON?.data(using: .utf8)
    let fields = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    let group = fields?["rateLimits"] as? [String: Any]
    let secondary = group?["secondary"] as? [String: Any]
    check(
      secondary?["resetsAt"] as? Double == reset.timeIntervalSince1970,
      "normalized Badge payload shares the prior cutoff")
    push(2, boundary: nil, includeShort: false)
    check(
      model.weeklyMenuValues(at: model.now).codex == "62%" && model.codexHasMissingWindow,
      "dual to single preserves partial state without decorating the weekly value")
    push(11, boundary: nil)
    let later = model.allMeters.filter { $0.minutes == 300 }
    check(
      later.count == 2 && later.allSatisfy { $0.state(at: model.now) == .pendingReset }
        && model.allMeters.filter { $0.current(at: model.now) != nil }.count == 2,
      "omitted windows cannot resurrect elapsed short quotas while both weekly quotas remain available"
    )
    push(12, boundary: reset)
    check(
      model.allMeters.filter { $0.current(at: model.now) != nil }.count == 2,
      "late old cycle ignored")
    push(13, boundary: base.addingTimeInterval(1000))
    check(
      model.allMeters.allSatisfy { $0.current(at: model.now) != nil },
      "explicit new cycles recover independently")
    push(14, boundary: nil, identity: "B", includeWeek: false)
    check(
      model.codexMeters.first?.resetsAt == nil && model.geminiMeters.last?.resetsAt == nil
        && !model.codexHasMissingWindow, "other account and hub inherit no cutoff or missing window"
    )
    model.resetGeminiSession()
    check(model.geminiMeters.isEmpty, "manual Gemini clear drops session data")
  }
}
