import CodexUsageShared
import Foundation

enum BudgetChecks {
  private static let key = BudgetKey(
    service: "codex", identity: "fixture-account", window: "weekly")
  private static let epoch = Date(timeIntervalSince1970: 1_900_000_000)
  private static let quiet = BudgetAlertSettings(enabled: [])

  static func run() throws {
    try trendAndRetention()
    try discontinuitiesAndFreshness()
    try resetIdentityAndJitter()
    try individualAlerts()
    try planning()
    try planDeadlineEvidence()
    try persistenceReplay()
  }

  private static func trendAndRetention() throws {
    var monitor = BudgetMonitor(key: key)
    var report = monitor.report(at: time(0))
    for minute in stride(from: 0, through: 180, by: 3) {
      report =
        monitor.observe(
          reading(Double(minute), 100 - Double(minute) * 0.3), at: time(Double(minute)),
          settings: quiet
        ).report
    }
    try require(report.trends.map(\.period) == [1800, 3600, 10_800], "趋势使用三种周期")
    try require(report.trends.map(\.dropPercent) == [9, 18, 54], "三段净降幅各取实际锚点")
    try require(report.trends.map(\.ratePerHour) == [18, 18, 18], "速率按实测跨度换算")
    let forecast = try requireValue(report.exhaustion, "稳定消耗提供估算时间范围")
    let nominal = time(180 + 46 / 0.3)
    try require(forecast.earliest < nominal && forecast.latest > nominal, "范围纳入测量误差")
    try require(!forecast.mayReachReset, "耗尽范围完全位于当前窗口")

    var coarse = BudgetMonitor(key: key)
    for minute in stride(from: 0, through: 60, by: 3) {
      let balance = minute < 30 ? 100.0 : (minute < 60 ? 75.0 : 50.0)
      report =
        coarse.observe(
          reading(Double(minute), balance, resolution: 25), at: time(Double(minute)),
          settings: quiet
        ).report
      if minute == 30 {
        try require(report.trends[0].ratePerHour == nil, "一个粗分辨率台阶不足以估算")
        try require(report.exhaustion == nil, "粗分辨率不可产生耗尽时间")
      }
    }
    try require(report.trends[0].dropPercent == nil, "30 分钟仍只有一个粗分辨率台阶")
    try require(report.trends[1].dropPercent == 50, "长周期幅度足以超过量化误差")

    var bounded = BudgetMonitor(key: key)
    var writes = 0
    for minute in 0...1440 {
      let update = bounded.observe(
        reading(Double(minute), 100, reset: 2880), at: time(Double(minute)), settings: quiet)
      writes += update.shouldPersist ? 1 : 0
    }
    try require(writes == 481, "每分钟轮询只每三分钟持久化样本")
    try require(bounded.report(at: time(1440)).points.count <= 62, "可视点限定近三小时")
    let encoded = try JSONEncoder().encode(bounded)
    try require(encoded.count < 16_000, "持久化大小受限")
  }

  private static func discontinuitiesAndFreshness() throws {
    var monitor = BudgetMonitor(key: key)
    for minute in stride(from: 0, through: 30, by: 3) {
      _ = monitor.observe(reading(Double(minute), 90 - Double(minute)), at: time(Double(minute)))
    }
    try require(monitor.report(at: time(32.49)).isCurrent, "新鲜度保留到 150 秒前")
    try require(!monitor.report(at: time(32.5)).isCurrent, "150 秒整开始过期")
    try require(!monitor.report(at: time(29.9)).isCurrent, "超过五秒的未来读数无效")
    try require(monitor.report(at: time(30).addingTimeInterval(-5)).isCurrent, "容忍五秒时钟偏差")
    _ = monitor.observe(nil, at: time(31), settings: quiet)
    let replay = monitor.observe(reading(30, 60), at: time(32), settings: quiet)
    try require(!replay.report.isCurrent, "缓存重复读数不能恢复断读状态")
    let recovered = monitor.observe(reading(50, 50), at: time(50), settings: quiet)
    try require(recovered.report.isCurrent && recovered.report.points.count == 1, "长断读断开采样线")
    try require(recovered.report.trends.allSatisfy { $0.ratePerHour == nil }, "断读不可给出跨段速率")

    let returned = monitor.observe(
      reading(53, 40), at: time(53), settings: quiet, discontinuous: true)
    try require(returned.report.points.count == 1, "切号或来源切换后断开采样线")
    let increase = monitor.observe(reading(56, 45), at: time(56), settings: quiet)
    try require(increase.report.points.count == 1 && increase.events.isEmpty, "同窗口意外上涨切段")
    let rollback = monitor.observe(reading(40, 8), at: time(40))
    try require(rollback.report.points.count == 1 && rollback.events.isEmpty, "时钟回拨不沿用旧趋势或发提醒")
    let invalid = monitor.observe(reading(41, .nan), at: time(41))
    try require(!invalid.report.isCurrent && invalid.events.isEmpty, "无效余额走断读路径")

    var unknown = BudgetMonitor(key: key)
    for minute in stride(from: 0, through: 30, by: 3) {
      _ = unknown.observe(
        reading(Double(minute), 90 - Double(minute), reset: nil), at: time(Double(minute)))
    }
    let noCycle = unknown.report(at: time(30))
    try require(noCycle.isCurrent && noCycle.points.count > 1, "无重置时间仍可展示有效余额")
    try require(noCycle.trends[0].dropPercent == nil, "无可辨认窗口周期时不计算速率")
    try require(
      unknown.makePlan(at: time(30), targetAt: time(60), reservePercent: 5, mode: .reserve) == nil,
      "无已知重置上界时拒绝计划")
  }

  private static func resetIdentityAndJitter() throws {
    let settings = BudgetAlertSettings(enabled: [.verifiedReset])
    var monitor = BudgetMonitor(key: key)
    for minute in stride(from: 0, through: 30, by: 3) {
      let jitter = minute.isMultiple(of: 2) ? 0.0 : -0.015
      _ = monitor.observe(
        reading(Double(minute), 80 - Double(minute), reset: 50 + jitter), at: time(Double(minute)),
        settings: settings)
    }
    let report = monitor.report(at: time(30))
    try require(report.trends[0].dropPercent == 30, "不到一秒的重置抖动不清空趋势")
    try require(report.latest?.resetsAt == time(49.985), "计划以本窗口最早已知重置为上界")
    try require(!monitor.report(at: time(49.985)).isCurrent, "重置时间点的旧读数失效")
    _ = monitor.observe(reading(48, 15, reset: 50), at: time(48), settings: settings)
    let reset = monitor.observe(reading(50, 98, reset: 450), at: time(50), settings: settings)
    try require(reset.events.map(\.kind) == [.verifiedReset], "重置时刻跨越和余额回升共同验证重置")
    try require(reset.report.points.count == 1, "验证重置后切断历史")
    let duplicate = monitor.observe(reading(51, 98, reset: 450), at: time(51), settings: settings)
    try require(duplicate.events.isEmpty, "同一重置只提醒一次")

    var unverified = BudgetMonitor(key: key)
    _ = unverified.observe(reading(10, 10, reset: 50), at: time(10), settings: settings)
    let advanced = unverified.observe(reading(11, 95, reset: 200), at: time(11), settings: settings)
    try require(advanced.events.isEmpty, "未过原窗口重置时间不能判定重置")
    let afterGap = unverified.observe(
      reading(210, 100, reset: 400), at: time(210), settings: settings)
    try require(afterGap.events.isEmpty, "长断读后的过期重置事件不补发")
  }

  private static func individualAlerts() throws {
    var monitor = BudgetMonitor(key: key)
    let settings = BudgetAlertSettings(
      enabled: [.lowQuota, .unavailable, .cardExpiry], lowQuotaThreshold: 12)
    let low = monitor.observe(reading(0, 12), at: time(0), settings: settings)
    try require(low.events.map(\.kind) == [.lowQuota] && low.events.first?.key == key, "低额阈值可配置")
    try require(
      monitor.observe(reading(1, 11), at: time(1), settings: settings).events.isEmpty,
      "窗口内低额提醒去重")
    let card = monitor.observe(nil, at: time(2), settings: settings, cardExpiresAt: time(122))
    try require(card.events.map(\.kind) == [.cardExpiry], "卡到期可在余额无法读取时独立提醒")
    let transient = monitor.observe(
      nil, at: time(6.99), settings: settings, cardExpiresAt: time(122))
    try require(transient.events.isEmpty, "卡去重且短断读静默")
    let sustained = monitor.observe(nil, at: time(7), settings: settings)
    try require(sustained.events.map(\.kind) == [.unavailable], "连续五分钟断读触发提醒")
    try require(monitor.observe(nil, at: time(17), settings: settings).events.isEmpty, "持续断读无重复提醒")
    _ = monitor.observe(reading(18, 11), at: time(18), settings: settings)
    _ = monitor.observe(nil, at: time(20), settings: settings)
    try require(
      monitor.observe(nil, at: time(30), settings: settings).events.isEmpty, "短时间内重复断读受节流")
    try require(
      monitor.observe(nil, at: time(42), settings: settings).events.map(\.kind) == [.unavailable],
      "恢复后下一次持续断读可提醒")

    func paceEvents(_ kind: BudgetAlertKind) -> [BudgetAlertKind] {
      var monitored = BudgetMonitor(key: key)
      let onlyKind = BudgetAlertSettings(enabled: [kind])
      return stride(from: 0, through: 63, by: 3).flatMap { minute in
        monitored.observe(
          reading(Double(minute), max(0, 100 - Double(max(0, minute - 30)) * 2.5), reset: 150),
          at: time(Double(minute)), settings: onlyKind
        ).events.map(\.kind)
      }
    }
    try require(paceEvents(.acceleratedUse) == [.acceleratedUse], "加速提醒与早耗尽开关独立且各周期去重")
    try require(paceEvents(.earlyExhaustion) == [.earlyExhaustion], "可信估算在窗口前耗尽时只提醒一次")
  }

  private static func planning() throws {
    var monitor = BudgetMonitor(key: key)
    _ = monitor.observe(reading(0, 80, reset: 150), at: time(0), settings: quiet)
    let plan = try requireValue(
      monitor.makePlan(at: time(0), targetAt: time(120), reservePercent: 25, mode: .reserve),
      "有效同窗口读取支持用户手选计划")
    try require(
      monitor.makePlan(at: time(0), targetAt: time(151), reservePercent: 25, mode: .reserve) == nil,
      "目标不越过已知重置")
    let resetPlan = monitor.makePlan(
      at: time(0), targetAt: time(120), reservePercent: 3, mode: .useUntilReset)
    try require(resetPlan?.targetAt == time(150), "充分利用模式以重置为实际截止")
    for otherKey in [
      BudgetKey(service: "gemini", identity: key.identity, window: key.window),
      BudgetKey(service: key.service, identity: "another-fixture-account", window: key.window),
      BudgetKey(service: key.service, identity: key.identity, window: "5h"),
    ] {
      try require(
        BudgetMonitor(key: otherKey).report(at: time(0), plan: plan).plan == nil, "隔离服务、身份和窗口")
    }
    for minute in stride(from: 3, through: 30, by: 3) {
      _ = monitor.observe(
        reading(Double(minute), 80 - Double(minute) / 2, reset: 150), at: time(Double(minute)),
        plan: plan, settings: quiet)
    }
    let progress = try requireValue(monitor.report(at: time(30), plan: plan).plan, "计划状态可回读")
    try require(progress.consumedPercent == 15, "用同周期的起始值计算期间账户净降幅")
    try require(progress.budgetRemainingPercent == 40, "剩余预算扣除用户预留")
    try require(
      abs((progress.suggestedRatePerHour ?? 0) - (40 / 1.5)) < 0.0001,
      "建议速率按剩余预算和期限计算")
    try require(progress.risk == .pacingTooFast, "可确认实际消耗快于建议速率")
    let settings = BudgetAlertSettings(enabled: [.planReserve, .planEnded])
    let reserve = monitor.observe(
      reading(40, 25, reset: 150), at: time(40), plan: plan, settings: settings)
    try require(
      reserve.events.map(\.kind) == [.planReserve] && reserve.report.plan?.status == .atReserve,
      "触及保留线及时提醒")
    let below = monitor.observe(
      reading(119, 23, reset: 150), at: time(119), plan: plan, settings: settings)
    try require(below.events.isEmpty, "越过已提醒保留线不重复提醒")
    let end = monitor.observe(
      reading(120, 23, reset: 150), at: time(120), plan: plan, settings: settings)
    try require(end.events.map(\.kind) == [.planEnded], "期限结束仅发送一种结束事件")
    try require(end.events.first?.planStatus == .completedBelowReserve, "可核对低于保留目标的实际结果")
    try require(end.report.plan?.consumedPercent == 57, "结束后冻结计划统计")

    var offline = BudgetMonitor(key: key)
    _ = offline.observe(reading(0, 80, reset: 10), at: time(0), settings: quiet)
    let offlinePlan = try requireValue(
      offline.makePlan(at: time(0), targetAt: time(10), reservePercent: 25, mode: .reserve),
      "断线测试计划")
    _ = offline.observe(
      reading(9, 76, reset: 10), at: time(9), plan: offlinePlan, settings: settings)
    let ending = offline.observe(nil, at: time(10), plan: offlinePlan, settings: settings)
    try require(ending.events.first?.planStatus == .endedUnverified, "离线截止不能声称达标或低于保留线")
    try require(ending.report.plan?.consumedPercent == nil, "离线截止不填入计划统计")

    var onReset = BudgetMonitor(key: key)
    _ = onReset.observe(reading(0, 80, reset: 10), at: time(0), settings: quiet)
    let onResetPlan = try requireValue(
      onReset.makePlan(at: time(0), targetAt: time(10), reservePercent: 25, mode: .reserve),
      "重置截止计划")
    _ = onReset.observe(
      reading(9, 40, reset: 10), at: time(9), plan: onResetPlan, settings: settings)
    let met = onReset.observe(
      reading(10, 100, reset: 60), at: time(10), plan: onResetPlan, settings: settings)
    try require(
      met.events.first?.planStatus == .completed && met.report.plan?.consumedPercent == 40,
      "用重置前最后有效读数确认期限目标")

    var correctedReset = BudgetMonitor(key: key)
    _ = correctedReset.observe(reading(0, 80, reset: 10), at: time(0), settings: quiet)
    let correctedPlan = try requireValue(
      correctedReset.makePlan(
        at: time(0), targetAt: time(10), reservePercent: 25, mode: .useUntilReset),
      "重置时间微调测试计划")
    let omitted = correctedReset.observe(
      reading(8, 100, reset: nil), at: time(8), plan: correctedPlan, settings: settings)
    try require(
      omitted.report.plan?.status == .unavailable && omitted.events.isEmpty,
      "缺失重置值时计划等待，不能声称已换窗口")
    let corrected = correctedReset.observe(
      reading(9, 65, reset: 9.99), at: time(9), plan: correctedPlan, settings: settings)
    try require(
      corrected.report.plan?.status == .active && corrected.report.plan?.targetAt == time(9.99),
      "同一周期恢复后收紧有效截止")
    let correctedEnd = correctedReset.observe(
      reading(9.99, 100, reset: 60), at: time(9.99), plan: correctedPlan, settings: settings)
    try require(
      correctedEnd.events.first?.planStatus == .completed
        && correctedEnd.report.plan?.consumedPercent == 15,
      "期限不跨过先到的同周期重置")

    var changed = BudgetMonitor(key: key)
    _ = changed.observe(reading(0, 70, reset: 50), at: time(0), settings: quiet)
    let changedPlan = try requireValue(
      changed.makePlan(at: time(0), targetAt: time(30), reservePercent: 25, mode: .reserve),
      "异常读数测试计划")
    let rise = changed.observe(
      reading(3, 90, reset: 50), at: time(3), plan: changedPlan, settings: settings)
    try require(rise.report.plan?.status == .unavailable, "同周期异常上涨使旧计划的基线失效")
    let moved = changed.observe(
      reading(5, 95, reset: 55), at: time(5), plan: changedPlan, settings: settings)
    try require(moved.events.first?.planStatus == .windowChanged, "计划不会读入已变化的窗口周期")
  }

  private static func planDeadlineEvidence() throws {
    let settings = BudgetAlertSettings(enabled: [.verifiedReset, .planEnded])
    var monitor = BudgetMonitor(key: key)
    _ = monitor.observe(reading(0, 80, reset: 70), at: time(0), settings: quiet)
    let plan = try requireValue(
      monitor.makePlan(at: time(0), targetAt: time(10), reservePercent: 25, mode: .reserve),
      "手选截止早于原定重置")
    _ = monitor.observe(reading(9, 51, reset: 70), at: time(9), plan: plan, settings: settings)
    for next in [
      reading(11, 100, reset: 500), reading(9.5, 100, reset: 500), reading(11, 100, reset: nil),
      reading(9.5, 51, reset: 70),
    ] {
      var uncertain = monitor
      let end = uncertain.observe(next, at: time(11), plan: plan, settings: settings)
      try require(
        end.report.plan?.status == .endedUnverified && end.report.plan?.consumedPercent == nil,
        "新窗切换时刻不明、重置信息缺失或读数未覆盖截止时，计划结果待核实")
      try require(
        end.events.map(\.kind) == [.planEnded] && end.events[0].remainingPercent == nil,
        "结果待核实的结束提醒无余额")
    }
    let sameCycle = monitor.observe(
      reading(11, 50, reset: 70), at: time(11), plan: plan, settings: settings)
    try require(
      sameCycle.events.first?.planStatus == .completed
        && sameCycle.events.first?.remainingPercent == 51,
      "同窗口覆盖手选截止时可以采用截止前读数")

    var resetting = BudgetMonitor(key: key)
    _ = resetting.observe(reading(0, 80, reset: 10), at: time(0), settings: quiet)
    let resetPlan = try requireValue(
      resetting.makePlan(at: time(0), targetAt: time(5), reservePercent: 25, mode: .useUntilReset),
      "按已知重置边界截止")
    _ = resetting.observe(
      reading(9, 7.4, reset: 10), at: time(9), plan: resetPlan, settings: settings)
    var missingReset = resetting
    _ = missingReset.observe(
      reading(9.5, 7, reset: nil), at: time(9.5), plan: resetPlan, settings: settings)
    let nextCycle = reading(11, 100, reset: 500)
    let resetEnd = resetting.observe(nextCycle, at: time(11), plan: resetPlan, settings: settings)
    try require(
      resetEnd.events.map(\.kind) == [.verifiedReset, .planEnded]
        && resetEnd.events.map(\.remainingPercent) == [100, 7.4]
        && resetEnd.events.last?.planStatus == .completedBelowReserve,
      "已知重置边界截止时，新窗恢复与低于保留线分别携带各自余额")
    let missingEnd = missingReset.observe(
      nextCycle, at: time(11), plan: resetPlan, settings: settings)
    try require(
      missingEnd.events.map(\.kind) == [.planEnded]
        && missingEnd.events.first?.planStatus == .endedUnverified
        && missingEnd.events.first?.remainingPercent == nil,
      "换窗前的读数缺失重置信息时，旧窗余额无法核实")
  }

  private static func persistenceReplay() throws {
    var continuous = BudgetMonitor(key: key)
    let settings = BudgetAlertSettings(enabled: [.lowQuota, .cardExpiry, .planReserve, .planEnded])
    _ = continuous.observe(reading(0, 17), at: time(0), settings: quiet)
    let plan = try requireValue(
      continuous.makePlan(
        at: time(0), targetAt: time(40), reservePercent: 10, mode: .reserve,
        id: UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!), "固定 ID 回放计划")
    let triggered = continuous.observe(
      reading(10, 8), at: time(10), plan: plan, settings: settings, cardExpiresAt: time(120))
    try require(
      triggered.events.map(\.kind) == [.lowQuota, .cardExpiry, .planReserve], "保存各提醒去重状态")
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    var restored = try decoder.decode(BudgetMonitor.self, from: encoder.encode(continuous))
    let restoredPlan = try decoder.decode(BudgetPlan.self, from: encoder.encode(plan))
    try require(restoredPlan == plan, "本地计划无损编码恢复")
    for minute in [11.0, 18, 30, 39, 40, 41] {
      let item = reading(minute, 8 - (minute - 10) / 10)
      let expected = continuous.observe(
        item, at: time(minute), plan: plan, settings: settings,
        cardExpiresAt: time(120))
      let actual = restored.observe(
        item, at: time(minute), plan: restoredPlan, settings: settings,
        cardExpiresAt: time(120))
      try require(actual == expected, "重启后的计划和提醒与连续回放一致")
      try require(actual.events.map(\.kind) == (minute == 40 ? [.planEnded] : []), "恢复后无重复提醒")
    }
  }

  private static func time(_ minutes: Double) -> Date {
    epoch.addingTimeInterval(minutes * 60)
  }

  private static func reading(
    _ minute: Double, _ balance: Double, reset: Double? = 480, resolution: Double = 1
  ) -> BudgetReading {
    BudgetReading(
      observedAt: time(minute), remainingPercent: balance, resetsAt: reset.map(time),
      resolution: resolution)
  }

  private static func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message: message) }
  }

  private static func requireValue<Value>(_ value: Value?, _ message: String) throws -> Value {
    guard let value else { throw Failure(message: message) }
    return value
  }

  private struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }
}
