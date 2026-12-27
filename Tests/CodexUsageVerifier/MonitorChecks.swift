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
  }
}
