import CodexUsageShared
import Foundation

enum MonitorChecks {
  private struct Failure: LocalizedError {
    let errorDescription: String?
  }

  static func run() throws {
    func expect(_ ok: Bool, _ label: String) throws {
      if !ok { throw Failure(errorDescription: label) }
      print("PASS " + label)
    }
    let end = Date(timeIntervalSince1970: 1_799_815_200)
    let clock = MonitorClock.singapore
    try expect(clock.format(end, "yyyy-MM-dd HH:mm:ss") == "2027-01-13 12:40:00", "SGT 跨系统时区时间戳一致")
    try expect(
      clock.stamp(end.addingTimeInterval(12 * 3600), relativeTo: end) == "1/14 00:40",
      "SGT 跨午夜显示日期")
    try expect(
      QuotaFormat.percent(9.86) == "9.9%" && QuotaFormat.percent(0.01) == "<0.1%"
        && QuotaFormat.percent(99.8) == ">99%", "低余量不误报零或十，高余量不误报满额")
    try expect(
      QuotaFormat.percent(nil) == "—" && QuotaFormat.percent(0) == "0%"
        && QuotaFormat.percent(.nan) == "—", "零、未知与异常读数")
    let reset = end.addingTimeInterval(30000)
    let item = SharedUsageSnapshot(
      usedPercent: 70, resetsAt: end, planType: "pro", limitName: "codex",
      updatedAt: end.addingTimeInterval(-5), windowDurationMinutes: 10079,
      additionalWindows: [
        SharedUsageWindow(
          id: "fixture", label: nil, usedPercent: 13,
          windowDurationMinutes: 300, resetsAt: reset)
      ],
      accountFingerprint: "fixture", rateLimitsJSON: "{}", quotaSourceVersion: 1)
    let meters = QuotaMeter.codex(item)
    try expect(meters.map(\.slot) == ["weekly", "300m"], "10079 分钟与周额度统一")
    try expect(
      meters.first?.state(at: end) == .pendingReset && meters.last?.current(at: end) == 87,
      "Codex 两窗口互不误伤")
    try expect(
      meters.last?.current(at: end.addingTimeInterval(144.999)) == 87
        && meters.last?.state(at: end.addingTimeInterval(145)) == .cached,
      "恰好满 150 秒起为缓存")
    try expect(
      QuotaState.resolve(observedAt: end.addingTimeInterval(6), resetsAt: nil, now: end) == .cached,
      "系统回拨后不采信未来时间戳")
    let gemini = GeminiQuotaSnapshot(
      weekly: nil, fiveHour: .init(remainingPercent: 48, resetsAt: reset), fetchedAt: end)
    let duo = LocalUsageSnapshotPayload(
      snapshot: item, languageCode: "zh-Hans", geminiQuota: gemini, usesLocalTime: true)
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let bytes = try encoder.encode(duo)
    var record = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
    try expect(record["bridgeVersion"] as? Int == 2, "回环独立协议版本")
    let roundtrip = try decoder.decode(LocalUsageSnapshotPayload.self, from: bytes)
    try expect(roundtrip == duo, "回环双订阅与时区编码往返")
    func decode(_ fields: [String: Any]) -> LocalUsageSnapshotPayload? {
      guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
      return try? decoder.decode(LocalUsageSnapshotPayload.self, from: data)
    }
    let snapshot = record["snapshot"]
    record["snapshot"] = ["usedPercent": "invalid"]
    try expect(
      decode(record)?.geminiQuota == gemini && decode(record)?.snapshot == nil,
      "Codex 畸形时保留 Gemini")
    record["snapshot"] = snapshot
    record["geminiQuota"] = ["weekly": "invalid"]
    try expect(
      decode(record)?.snapshot == item && decode(record)?.geminiQuota == nil,
      "Gemini 畸形时保留 Codex")
    record["bridgeVersion"] = 99
    try expect(
      decode(record) == nil
        && decode(["snapshot": ["unexpected": true], "languageCode": "en"]) == nil,
      "未知协议和整包损坏不触发误清除")
    let legacy = try decoder.decode(LocalUsageSnapshotPayload.self, from: encoder.encode(item))
    try expect(legacy.snapshot == item && !legacy.usesLocalTime, "旧版直传向后兼容并默认 SGT")

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SharedUsageStore(directoryURL: directory)
    let redacted = store.widgetSnapshot(after: duo)
    try expect(
      redacted == item.withoutQuotaMetadata() && store.load() == nil,
      "小组件实时读数不含私有元数据且不留第二份副本")
    let group = SharedUsageStore(directoryURL: directory.appendingPathComponent("shared"))
    try group.save(item)
    let historic = store.widgetSnapshot(after: nil, shared: group)
    try expect(
      historic == item.withoutQuotaMetadata(cached: true)
        && QuotaMeter.codex(historic).allSatisfy { $0.current(at: end) == nil },
      "离线共享记录仍可读，但所有窗口都不能作为当前余额")
    try store.save(item.withoutQuotaMetadata())
    try group.clear()
    try expect(
      store.widgetSnapshot(after: nil, shared: group) == nil && store.load() == nil,
      "切号期间失联时，移除旧版私有副本且不恢复旧账号")
    let onlyGemini = LocalUsageSnapshotPayload(
      snapshot: nil, languageCode: "en", geminiQuota: gemini)
    try expect(
      store.widgetSnapshot(after: onlyGemini) == nil && store.load() == nil,
      "仅 Gemini 不继承小组件旧 Codex")
    var ledger = MonitorLedger()
    ledger.bind(.codex, to: "fake-codex")
    ledger.bind(.gemini, to: "gemini-session-should-not-persist")
    let alert = BudgetAlertSettings(enabled: [.planPace, .planReserve, .planEnded])
    func weekly(_ index: Int, _ amount: Double, offset: Double = 0) -> QuotaMeter {
      QuotaMeter(
        .codex, minutes: 10_080, remaining: amount,
        observedAt: end.addingTimeInterval(Double(index) * 60),
        resetsAt: reset.addingTimeInterval(offset))
    }
    let first = weekly(0, 80)
    _ = ledger.ingest(.codex, values: [first], at: end, settings: alert)
    _ = ledger.ingest(.gemini, values: QuotaMeter.gemini(gemini), at: end, settings: alert)
    try expect(
      !ledger.start(for: first, at: end, target: reset, reserve: 80, mode: .reserve),
      "拒绝已无可用预算的计划")
    let target = end.addingTimeInterval(3 * 3600)
    try expect(
      ledger.start(for: first, at: end, target: target, reserve: 40, mode: .reserve),
      "同身份可信读数允许建立计划")
    var fired = 0
    for minute in stride(from: 3, through: 36, by: 3) {
      let point = weekly(minute, 80 - Double(minute) / 2)
      let update = ledger.ingest(.codex, values: [point], at: point.observedAt!, settings: alert)
      fired += update.events.filter { $0.kind == .planPace }.count
    }
    let latest = weekly(36, 62)
    let now = latest.observedAt!
    let plan = ledger.planReport(at: now)?.plan
    try expect(
      plan?.projectedRemaining == 0...0 && plan?.risk == .pacingTooFast && fired == 1,
      "按读数精度推算目标余额，每个计划超速只提醒一次")
    let file = directory.appendingPathComponent("ledger.json")
    try ledger.save(to: file)
    let content = try String(contentsOf: file, encoding: .utf8)
    let info = try FileManager.default.attributesOfItem(atPath: file.path)
    try expect(
      (info[.posixPermissions] as? NSNumber)?.intValue == 0o600
        && !content.contains("gemini-session") && !content.contains("rateLimitsJSON")
        && !content.contains("Gemini"), "趋势文件 0600 且不落地 Gemini 会话及原始限额数据")
    var recovered = MonitorLedger()
    recovered.bind(.codex, to: "fake-codex")
    try recovered.restore(from: file, fingerprint: "fake-codex", at: now)
    try expect(
      recovered.plan == ledger.plan && recovered.planReport(at: now)?.plan?.status == .unavailable,
      "重启后保留 Codex 计划，实时核实前暂停推算")
    let fresh = weekly(37, 61.5, offset: 0.5)
    let resumed = recovered.ingest(.codex, values: [fresh], at: fresh.observedAt!, settings: alert)
    try expect(
      resumed.events.isEmpty
        && recovered.planReport(at: fresh.observedAt!)?.plan?.status == .active,
      "同账号重启恢复后不重发超速通知")
    recovered.stop()
    try expect(
      recovered.start(
        for: fresh, at: fresh.observedAt!, target: reset, reserve: 10, mode: .useUntilReset),
      "同一重置时间亚秒抖动允许创建有效计划")
    try expect(
      recovered.bind(.codex, to: "other") && recovered.plan == nil
        && recovered.report(for: fresh, at: now) == nil, "切号立即结束原计划并清除历史")
    try recovered.restore(from: file, fingerprint: "other", at: now)
    try expect(recovered.plan == nil && recovered.report(for: fresh, at: now) == nil, "拒绝其他账号落盘记录")
    try Data("broken".utf8).write(to: file)
    do {
      try recovered.restore(from: file, fingerprint: "other", at: now)
      throw Failure(errorDescription: "损坏的趋势存档未被拒绝")
    } catch is DecodingError { print("PASS 安全拒绝损坏存档") }

    let key = BudgetKey(service: "Codex", identity: "A", window: "weekly")
    var monitor = BudgetMonitor(key: key)
    func reading(_ seconds: Double, _ value: Double) -> BudgetReading {
      BudgetReading(
        observedAt: end.addingTimeInterval(seconds), remainingPercent: value, resetsAt: reset)
    }
    _ = monitor.observe(reading(0, 70), at: end)
    let closing = monitor.makePlan(
      at: end, targetAt: end.addingTimeInterval(60), reservePercent: 50, mode: .reserve)
    _ = monitor.observe(reading(54, 51), at: end.addingTimeInterval(54), plan: closing)
    let result = monitor.observe(reading(62, 49), at: end.addingTimeInterval(62), plan: closing)
    try expect(result.report.plan?.status == .endedUnverified, "临界采样跨越保留线无法判定时不声称达标")
    try checkQuotaHistory(in: directory, start: end)
  }

  private static func checkQuotaHistory(in directory: URL, start: Date) throws {
    func expect(_ condition: Bool, _ label: String) throws {
      guard condition else { throw Failure(errorDescription: label) }
      print("PASS " + label)
    }
    func meter(
      _ minute: Int, _ balance: Double, provider: QuotaProvider = .codex, minutes: Int = 10_080,
      reset: Int = 19_000, cached: Bool = false
    ) -> QuotaMeter {
      QuotaMeter(
        provider, minutes: minutes, remaining: balance, observedAt: at(minute),
        resetsAt: at(reset), cached: cached)
    }
    func at(_ minute: Int) -> Date { start.addingTimeInterval(Double(minute) * 60) }
    var ledger = MonitorLedger()
    let settings = BudgetAlertSettings(enabled: [])
    ledger.bind(.codex, to: "history-fixture")
    ledger.bind(.gemini, to: "other-source-history")
    let weekly = meter(0, 90)
    let short = meter(0, 75, minutes: 300)
    _ = ledger.ingest(.codex, values: [weekly, short], at: at(0), settings: settings)
    _ = ledger.ingest(.codex, values: [meter(3, 89)], at: at(3), settings: settings)
    _ = ledger.ingest(
      .codex, values: [meter(6, 87, cached: true), meter(6, 73, minutes: 300)],
      at: at(6), settings: settings)
    _ = ledger.ingest(.codex, values: [meter(9, 86)], at: at(9), settings: settings)
    _ = ledger.ingest(.codex, values: [meter(12, 100, reset: 20_000)], at: at(12), settings: settings)
    _ = ledger.ingest(.codex, values: [meter(27, 99, reset: 20_000)], at: at(27), settings: settings)
    _ = ledger.ingest(.codex, values: [meter(43, 98, reset: 20_000)], at: at(43), settings: settings)
    try expect(
      ledger.history(for: weekly, range: .sixHours, at: at(43)).map { $0.map(\.remainingPercent) }
        == [[90, 89], [86], [100, 99], [98]],
      "额度历史以实测点分段，缓存、缺读、重置和超过十五分钟的间隔不连线")
    try expect(
      ledger.history(for: short, range: .sixHours, at: at(43)).map { $0.map(\.remainingPercent) }
        == [[75], [73]], "部分窗口缺读只中断对应窗口")

    var cycleLedger = MonitorLedger()
    cycleLedger.bind(.codex, to: "cycle-fixture")
    let previousCycle = meter(0, 10, minutes: 300, reset: 5)
    let currentCycle = meter(8, 90, minutes: 300, reset: 305)
    for value in [previousCycle, currentCycle] {
      _ = cycleLedger.ingest(.codex, values: [value], at: value.observedAt!, settings: settings)
    }
    try expect(
      currentCycle.cycleStart == at(5)
        && cycleLedger.history(for: currentCycle, range: .sinceReset, at: at(8))
          .flatMap { $0 }.map(\.observedAt) == [at(8)]
        && cycleLedger.history(for: currentCycle, range: .sixHours, at: at(8)).count == 2,
      "五小时窗口按本次重置筛选，滚动视图仍含前一周期")
    let unknownCycle = QuotaMeter(.codex, minutes: 300, remaining: 90, observedAt: at(8), resetsAt: nil)
    try expect(
      cycleLedger.history(for: unknownCycle, range: .sinceReset, at: at(8)).isEmpty
        && cycleLedger.history(for: currentCycle, range: .sinceReset, at: at(305)).isEmpty,
      "未知或过期周期不生成重置基线")

    let gemini = meter(43, 80, provider: .gemini)
    _ = ledger.ingest(.gemini, values: [gemini], at: at(43), settings: settings)
    try expect(
      ledger.history(for: gemini, range: .sevenDays, at: at(43)).count == 1,
      "来源会话内可以读取 Gemini 额度历史")
    ledger.bind(.gemini, to: "new-source-history")
    try expect(
      ledger.history(for: gemini, range: .sevenDays, at: at(43)).isEmpty,
      "Gemini 来源变化后清空旧会话历史")
    _ = ledger.ingest(.gemini, values: [gemini], at: at(43), settings: settings)

    _ = ledger.ingest(.codex, values: [meter(360, 97, reset: 20_000)], at: at(360), settings: settings)
    _ = ledger.ingest(.codex, values: [meter(10_080, 96, reset: 20_000)], at: at(10_080), settings: settings)
    try expect(
      ledger.history(for: weekly, range: .sixHours, at: at(10_080)).flatMap { $0 }.map(\.observedAt)
        == [at(10_080)]
        && ledger.history(for: weekly, range: .sevenDays, at: at(10_080)).first?.first?.observedAt == at(0)
        && ledger.history(for: weekly, range: .sevenDays, at: at(10_081)).first?.first?.observedAt == at(3),
      "六小时和七天各按时间查询，七天整点边界后不显示过期记录")

    let file = directory.appendingPathComponent("quota-history.json")
    try ledger.save(to: file)
    let encoded = try String(contentsOf: file, encoding: .utf8)
    try expect(!encoded.contains("new-source-history"), "Gemini 历史仅保存在会话内存")
    var restored = MonitorLedger()
    restored.bind(.codex, to: "different-account")
    try restored.restore(from: file, fingerprint: "different-account", at: at(10_080))
    try expect(restored.history(for: weekly, range: .sevenDays, at: at(10_080)).isEmpty,
      "切换 Codex 账号后不能回读前一账号的额度图")
    restored.bind(.codex, to: "history-fixture")
    try restored.restore(from: file, fingerprint: "history-fixture", at: at(10_080))
    _ = restored.ingest(.codex, values: [meter(10_081, 95, reset: 20_000)], at: at(10_081), settings: settings)
    try expect(
      restored.history(for: weekly, range: .sixHours, at: at(10_081)).map { $0[0].remainingPercent }
        == [96, 95], "同账号重启后回读真实样本，重启间隔断线")
    restored.clearHistory()
    try restored.save(to: file)
    let previousReport = restored.report(for: weekly, at: at(10_081))
    var cleared = MonitorLedger()
    cleared.bind(.codex, to: "history-fixture")
    try cleared.restore(from: file, fingerprint: "history-fixture", at: at(10_081))
    try expect(
      cleared.history(for: weekly, range: .sevenDays, at: at(10_081)).isEmpty
        && previousReport?.latest?.remainingPercent == 95,
      "清空长图可跨重启且保留短期报告")

    let legacyFile = directory.appendingPathComponent("legacy-1.8.2-ledger.json")
    var legacyArchive = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
    legacyArchive.removeValue(forKey: "histories")
    try JSONSerialization.data(withJSONObject: legacyArchive).write(to: legacyFile)
    var migrated = MonitorLedger()
    migrated.bind(.codex, to: "history-fixture")
    try migrated.restore(from: legacyFile, fingerprint: "history-fixture", at: at(10_800))
    try expect(
      migrated.history(for: weekly, range: .sevenDays, at: at(10_800)).map { $0.map(\.remainingPercent) }
        == [[96], [95]], "旧版存档的实测点可迁移，未知的连接保持断开")

    var dense = MonitorLedger()
    dense.bind(.codex, to: "dense-fixture")
    for minute in stride(from: 0, through: 10_083, by: 3) {
      let samples = [10_080, 300, 1_440, 60].map { meter(minute, 65, minutes: $0) }
      _ = dense.ingest(.codex, values: samples, at: at(minute), settings: settings)
    }
    let denseFile = directory.appendingPathComponent("dense-ledger.json")
    try dense.save(to: denseFile)
    var recoveredDense = MonitorLedger()
    recoveredDense.bind(.codex, to: "dense-fixture")
    try recoveredDense.restore(from: denseFile, fingerprint: "dense-fixture", at: at(10_083))
    let week = recoveredDense.history(for: weekly, range: .sevenDays, at: at(10_083))
    let size = try denseFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
    try expect(
      week.count == 1 && week.first?.count == 3_361
        && week.first?.first?.observedAt == at(3) && size < 3 * 1024 * 1024,
      "四窗口满七天记录可落盘并回读，限制存档大小（\(size) 字节）")
  }
}
