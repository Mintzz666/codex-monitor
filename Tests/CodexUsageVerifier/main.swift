import CodexUsageCore
import CodexUsageShared
import Darwin
import Foundation

@main
struct CodexUsageVerifier {
  static func main() async {
    do {
      if CommandLine.arguments.contains("--daily-token-checks") {
        try verifyDailyTokenSeries()
        try verifySharedDailyTokenUsage()
        return
      }
      try runUnitChecks()
      try verifyAntigravityQuotaDecoding()
      try await verifyAppServerCompatibility()
      try await SharedQuotaChecks.run()
      try await NetworkChecks.run()
      try BudgetChecks.run()
      print("PASS 预算监测引擎与周期边界")
      try MonitorChecks.run()
      try await verifyLocalSnapshotBridge()
      try await verifySegmentedWidgetResponse()
      try await verifyListenerRecovery()
      if CommandLine.arguments.contains("--integration") {
        try await runIntegrationCheck()
      }
      if CommandLine.arguments.contains("--radar-integration") {
        try await ResetRadarChecks.integration()
      }
      print("验证完成：全部通过")
    } catch {
      fputs("验证失败：\(error.localizedDescription)\n", stderr)
      exit(1)
    }
  }

  private static func runUnitChecks() throws {
    let primaryWeekly = try decodeRateLimits(
      """
      {
        "rateLimits": {
          "limitId": "codex",
          "limitName": "Codex",
          "planType": "pro",
          "primary": {
            "usedPercent": 33,
            "windowDurationMins": 10080,
            "resetsAt": 1785645051
          },
          "secondary": null,
          "rateLimitReachedType": null
        },
        "rateLimitsByLimitId": {}
      }
      """
    )
    let primaryUsage = try WeeklyUsageSelector.select(
      from: primaryWeekly,
      accountPlanType: nil
    )
    try expect(primaryUsage.usedPercent == 33, "选择 primary 周窗口")
    try expect(primaryUsage.remainingPercent == 67, "计算剩余额度")
    try expect(primaryUsage.windowDurationMinutes == 10_080, "保留周窗口长度")
    try expect(primaryUsage.planType == "pro", "读取套餐")
    try expect(primaryUsage.limitName == "Codex", "读取限额名称")
    try expect(
      primaryUsage.resetsAt == Date(timeIntervalSince1970: 1_785_645_051),
      "解析重置时间"
    )

    let secondaryWeekly = try decodeRateLimits(
      """
      {
        "rateLimits": {
          "limitId": "codex",
          "primary": {
            "usedPercent": 5,
            "windowDurationMins": 300,
            "resetsAt": 1000
          },
          "secondary": {
            "usedPercent": 61.5,
            "windowDurationMins": 10080,
            "resetsAt": 2000
          }
        }
      }
      """
    )
    let secondaryUsage = try WeeklyUsageSelector.select(
      from: secondaryWeekly,
      accountPlanType: "plus"
    )
    try expect(secondaryUsage.usedPercent == 61.5, "从 secondary 选择周窗口")
    try expect(secondaryUsage.planType == "plus", "优先使用账号套餐")
    try expect(
      secondaryUsage.additionalWindows.first?.windowDurationMinutes == 300,
      "把非周额度作为动态附加窗口"
    )

    let mappedWeekly = try decodeRateLimits(
      """
      {
        "rateLimits": null,
        "rateLimitsByLimitId": {
          "codex": {
            "limitId": "codex",
            "primary": {
              "usedPercent": 42,
              "windowDurationMins": 10080,
              "resetsAt": 3000
            }
          }
        }
      }
      """
    )
    let mappedUsage = try WeeklyUsageSelector.select(
      from: mappedWeekly,
      accountPlanType: "business"
    )
    try expect(mappedUsage.usedPercent == 42, "从 rateLimitsByLimitId 兜底")
    try expect(mappedUsage.limitName == "codex", "保留 limit ID")

    let partialLimits = try decodeRateLimits(
      """
      {
        "rateLimits":{"primary":{"windowDurationMins":10080},
          "secondary":{"windowDurationMins":300,"usedPercent":12,"resetsAt":1000}},
        "rateLimitsByLimitId":{
          "codex":{"primary":{"windowDurationMins":10080,"usedPercent":36},
            "secondary":{"windowDurationMins":300,"usedPercent":13,"resetsAt":1000}},
          "other":{"primary":{"windowDurationMins":60,"usedPercent":42},
            "secondary":{"windowDurationMins":10080,"usedPercent":88}}
        }
      }
      """)
    let partialUsage = try WeeklyUsageSelector.select(from: partialLimits, accountPlanType: nil)
    try expect(partialUsage.usedPercent == 36, "默认周窗口数据不完整时读取同组可用额度")
    try expect(
      partialUsage.additionalWindows.map(\.usedPercent) == [13],
      "周额度与附加窗口只使用同一个 Codex 分组，排除镜像和其他产品")
    let incompleteAccountWindow = try decodeRateLimits(
      """
      {"rateLimits":{"primary":{"windowDurationMins":10080,"usedPercent":"unknown"}},
       "rateLimitsByLimitId":{"other":{"primary":{"windowDurationMins":10080,"usedPercent":88}}}}
      """)
    do {
      _ = try WeeklyUsageSelector.select(from: incompleteAccountWindow, accountPlanType: nil)
      throw VerificationFailure("不可使用其他限额组替代缺失的账号周额度")
    } catch UsageSelectionError.missingUsagePercent {
      print("PASS 账号周额度缺失时不展示其他组的读数")
    }

    let clampedWeekly = try decodeRateLimits(
      """
      {
        "rateLimits": {
          "primary": {
            "usedPercent": 120,
            "windowDurationMins": 10080
          }
        }
      }
      """
    )
    let clampedUsage = try WeeklyUsageSelector.select(
      from: clampedWeekly,
      accountPlanType: nil
    )
    try expect(clampedUsage.usedPercent == 100, "限制异常百分比范围")

    let shortWindow = try decodeRateLimits(
      """
      {
        "rateLimits": {
          "primary": {
            "usedPercent": 10,
            "windowDurationMins": 300
          }
        }
      }
      """
    )
    let shortUsage = try WeeklyUsageSelector.select(from: shortWindow, accountPlanType: nil)
    try expect(
      shortUsage.windowDurationMinutes == 300 && shortUsage.usedPercent == 10
        && shortUsage.additionalWindows.isEmpty,
      "仅返回 5 小时时保留真实 300 分钟窗口")

    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let boundary = now.addingTimeInterval(9)
    let dates = [now.addingTimeInterval(-1), now.addingTimeInterval(500), boundary]
    try expect(
      (0...4).map { UsageRefreshPolicy.delay(failures: $0, resets: dates, now: now) }
        == [10, 15, 30, 60, 60],
      "靠近最近的额度重置时间时提前刷新，失败仍按阶梯退避")
    try expect(
      UsageRefreshPolicy.delay(failures: 0, resets: [now], now: now) == 60
        && UsageRefreshPolicy.delay(failures: 0, resets: [], now: now) == 60,
      "已过期或未知的重置时间不会造成刷新循环")
    try expect(
      !UsageRefreshPolicy.isFresh(updatedAt: now, resets: dates, maxAge: 60, now: now)
        && UsageRefreshPolicy.isFresh(updatedAt: now, resets: [boundary], maxAge: 60, now: now)
        && !UsageRefreshPolicy.isFresh(
          updatedAt: now, resets: [boundary], maxAge: 60, now: boundary)
        && !UsageRefreshPolicy.isFresh(updatedAt: boundary, resets: [], maxAge: 60, now: now),
      "任何已到重置时间的窗口待核实，包括采集时就已过期的重置")
    try expect(
      !UsageRefreshPolicy.isWindowFresh(observedAt: nil, resetsAt: nil, now: now)
        && UsageRefreshPolicy.isWindowFresh(
          observedAt: now.addingTimeInterval(5), resetsAt: nil, now: now)
        && !UsageRefreshPolicy.isWindowFresh(
          observedAt: now.addingTimeInterval(5.01), resetsAt: nil, now: now)
        && UsageRefreshPolicy.isWindowFresh(
          observedAt: now.addingTimeInterval(-149.99), resetsAt: nil, now: now)
        && !UsageRefreshPolicy.isWindowFresh(
          observedAt: now.addingTimeInterval(-150), resetsAt: nil, now: now),
      "单窗有效期包含负五秒容差，排除无观测时间和距今至少 150 秒的读数")
    try verifyCodexWindowPrecedence()
    try verifyExecutableOverride()
    try verifySharedUsageStore()
    try verifyAppLanguage()
    try verifyDailyTokenSeries()
    try verifySharedDailyTokenUsage()
    try ResetRadarChecks.run()
  }

  private static func verifyCodexWindowPrecedence() throws {
    let legacy = #"{"primary":{"usedPercent":8,"windowDurationMins":10080}}"#
    let keyed = #"""
      {"primary":{"usedPercent":93,"windowDurationMins":10080,"resetsAt":"2030-01-01T00:00:00.100Z"},
       "secondary":{"usedPercent":44,"windowDurationMins":300,"resetsAt":0}}
      """#
    let other = #"{"limitId":"other","primary":{"usedPercent":4,"windowDurationMins":10080}}"#
    let short = #"""
      {"primary":{"usedPercent":3,"windowDurationMins":60},
       "secondary":{"usedPercent":9,"windowDurationMins":300}}
      """#
    let milliseconds = try decodeRateLimits(
      #"{"rateLimits":{"primary":{"usedPercent":7,"windowDurationMins":10080,"resetsAt":1735000000000}}}"#
    )
    let unexpected = try WeeklyUsageSelector.select(
      from: milliseconds, accountPlanType: "private-field")
    try expect(
      unexpected.resetsAt == nil && unexpected.sharedPlanType == nil,
      "拒绝误作秒的毫秒时间戳及自由文本套餐名称")
    let conflicting = try decodeRateLimits(
      #"{"rateLimits":\#(legacy),"rateLimitsByLimitId":{"codex":\#(keyed),"other":false}}"#)
    let usage = try WeeklyUsageSelector.select(from: conflicting, accountPlanType: nil)
    try expect(
      usage.remainingPercent == 7 && usage.additionalWindows.map(\.usedPercent) == [44]
        && usage.resetsAt == Date(timeIntervalSince1970: 1_893_456_000)
        && usage.additionalWindows.first?.resetsAt == nil,
      "分组优先，忽略无关产品的格式变化，兼容小数秒并排除零时间戳")
    for json in [
      #"{"rateLimits":{"primary":{"usedPercent":-1,"windowDurationMins":10080}}}"#,
      #"{"rateLimitsByLimitId":{"other":\#(other)}}"#,
      #"{"rateLimits":\#(other)}"#,
      #"{"rateLimits":\#(legacy),"rateLimitsByLimitId":{"codex":null}}"#,
      #"{"rateLimits":\#(legacy),"rateLimitsByLimitId":{"codex":\#(other)}}"#,
    ] {
      let input = try decodeRateLimits(json)
      do {
        _ = try WeeklyUsageSelector.select(from: input, accountPlanType: nil)
        throw VerificationFailure("不可回退到陈旧镜像或其他产品的额度")
      } catch is UsageSelectionError {
        print("PASS 无有效 Codex 窗口时拒绝混用额度")
      }
    }
    let keyedShort = try decodeRateLimits(
      #"{"rateLimits":\#(legacy),"rateLimitsByLimitId":{"codex":\#(short),"other":\#(other)}}"#)
    let shortUsage = try WeeklyUsageSelector.select(from: keyedShort, accountPlanType: nil)
    try expect(
      shortUsage.usedPercent == 9 && shortUsage.windowDurationMinutes == 300
        && shortUsage.additionalWindows.map(\.windowDurationMinutes) == [60],
      "权威组缺周窗时首选 300 分钟，保留该组其余有效时长")
    let custom = try decodeRateLimits(
      #"{"rateLimitsByLimitId":{"codex":{"primary":false,"secondary":{"usedPercent":11,"windowDurationMins":90}}}}"#
    )
    let customUsage = try WeeklyUsageSelector.select(from: custom, accountPlanType: nil)
    try expect(
      customUsage.usedPercent == 11 && customUsage.windowDurationMinutes == 90,
      "损坏的窗口不阻断同组另一有效窗口")
  }

  private static func verifyDailyTokenSeries() throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    let today = calendar.date(
      from: DateComponents(year: 2026, month: 8, day: 30, hour: 12)
    )!
    let large = DailyTokenSeries.sevenDaysEnding(
      on: today,
      buckets: [
        .init(startDate: "2026-08-30", tokens: .max), .init(startDate: "2026-08-30", tokens: 1),
      ], timeZone: utc)
    try expect(large.last?.tokens == .max, "异常重复用量桶不会导致整数溢出")
    let buckets: [DailyTokenUsage] = [
      .init(startDate: "2026-08-23", tokens: 90),
      .init(startDate: "2026-08-27", tokens: -2),
      .init(startDate: "2026-08-28", tokens: 120),
      .init(startDate: "2026-08-29", tokens: 200),
      .init(startDate: "2026-08-29", tokens: 30),
      .init(startDate: "2026-08-31", tokens: 0),
    ]
    let series = DailyTokenSeries.sevenDaysEnding(on: today, buckets: buckets, timeZone: utc)
    try expect(
      series.map(\.startDate) == ["2026-08-28", "2026-08-29"]
        && series.map(\.tokens) == [120, 230]
        && DailyTokenSeries.sevenDaysEnding(on: today, buckets: [], timeZone: utc).isEmpty,
      "日用量合并重复桶，跳过缺失和异常日期，空响应没有数值"
    )

    let boundary = calendar.date(
      from: DateComponents(year: 2026, month: 8, day: 30, hour: 16)
    )!
    let singapore = TimeZone(identifier: "Asia/Singapore")!
    let before = DailyTokenSeries.sevenDaysEnding(
      on: boundary.addingTimeInterval(-1), buckets: buckets, timeZone: singapore)
    let after = DailyTokenSeries.sevenDaysEnding(
      on: boundary, buckets: buckets, timeZone: singapore)
    try expect(
      before.last?.startDate == "2026-08-29"
        && after.last == DailyTokenUsage(startDate: "2026-08-31", tokens: 0)
        && DailyTokenSeries.sevenDaysEnding(
          on: boundary, buckets: buckets, timeZone: utc) == before,
      "显式零值保留，SGT 与 UTC 跨日独立且不会偏移提供方日期"
    )

    let pacific = TimeZone(identifier: "America/Los_Angeles")!
    calendar.timeZone = pacific
    let spring = calendar.date(from: DateComponents(year: 2026, month: 3, day: 9))!
    try expect(
      DailyTokenSeries.sevenDayKeys(endingOn: spring, timeZone: pacific)
        == (3...9).map { "2026-03-0\($0)" },
      "本地时区跨夏令时仍保留七个自然日"
    )
  }

  private static func verifySharedDailyTokenUsage() throws {
    let legacyData = Data(
      #"""
      {"usedPercent":33,"updatedAt":0,"lifetimeTokens":99,"dailyTokenUsage":[
        {"startDate":"2026-08-28","tokens":99},{"startDate":"2026-08-29","tokens":0}]}
      """#.utf8)
    let legacy = try JSONDecoder().decode(SharedUsageSnapshot.self, from: legacyData)
    try expect(
      legacy.dailyTokenUsageVersion == nil && legacy.dailyTokenUsage?.map(\.tokens) == [99, 0]
        && legacy.reportedDailyTokenUsage?.map(\.tokens) == [99]
        && legacy.withoutQuotaMetadata(cached: true).reportedDailyTokenUsage?.map(\.tokens) == [99]
        && legacy.lifetimeTokens == 99,
      "旧缓存可读取额度和历史正值，来源不明的零无效"
    )

    let current = SharedUsageSnapshot(
      usedPercent: 33, resetsAt: nil, planType: nil, limitName: "codex",
      updatedAt: legacy.updatedAt,
      dailyTokenUsage: [
        .init(startDate: "2026-08-28", tokens: -2),
        .init(startDate: "2026-08-29", tokens: 0),
      ],
      dailyTokenUsageVersion: SharedUsageSnapshot.reportedDailyTokenUsageVersion)
    let encoded = try JSONEncoder().encode(current.withoutQuotaMetadata())
    let decoded = try JSONDecoder().decode(SharedUsageSnapshot.self, from: encoded)
    try expect(
      decoded.reportedDailyTokenUsage == [.init(startDate: "2026-08-29", tokens: 0)],
      "小组件共享快照编码往返保留显式零并忽略无效负值"
    )
  }

  private static func runIntegrationCheck() async throws {
    let started = ProcessInfo.processInfo.systemUptime
    let snapshot = try await CodexAppServerClient().fetchUsage()
    let currentFingerprint = CredentialIdentity.currentFingerprint()
    try expect(
      currentFingerprint != nil
        && snapshot.accountFingerprint == currentFingerprint,
      "实时共享 quota metadata 与当前 credential 指纹一致"
    )

    let quotaObject =
      snapshot.rateLimitsJSON.flatMap { json in
        try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
      } ?? [:]
    let rateLimitEntries: [(String, [String: Any])] = {
      var entries: [(String, [String: Any])] = []
      if let defaultLimit = quotaObject["rateLimits"] as? [String: Any] {
        entries.append((defaultLimit["limitId"] as? String ?? "", defaultLimit))
      }
      if let mappedLimits = quotaObject["rateLimitsByLimitId"] as? [String: Any] {
        for (key, value) in mappedLimits {
          if let limit = value as? [String: Any] {
            entries.append((limit["limitId"] as? String ?? key, limit))
          }
        }
      }
      return entries
    }()
    let hasSelectedCodexWindow = rateLimitEntries.contains { limitID, limit in
      guard limitID == "codex" else { return false }
      return ["primary", "secondary"].contains { key in
        guard let window = limit[key] as? [String: Any],
          window["usedPercent"] as? Double != nil
        else {
          return false
        }
        let duration =
          window["windowDurationMins"] as? Int
          ?? (window["windowDurationSeconds"] as? Int).map { ($0 + 59) / 60 }
        return duration == snapshot.windowDurationMinutes
      }
    }
    try expect(
      quotaObject["accountId"] == nil
        && quotaObject["account_id"] == nil
        && hasSelectedCodexWindow,
      "实时 rateLimitsJSON 可解析、已脱敏且包含所选 Codex 窗口"
    )

    let hasTokenUsage =
      snapshot.tokenUsage.map {
        $0.lifetimeTokens != nil || !$0.dailyBuckets.isEmpty
      } ?? false
    try expect((0...100).contains(snapshot.usedPercent), "实时使用率范围")
    try expect(snapshot.windowDurationMinutes > 0 && snapshot.observedAt != nil, "实时窗口和观测时间")
    print(
      "PASS 实时 Codex 额度已验证，"
        + String(format: "耗时 %.2f 秒", ProcessInfo.processInfo.systemUptime - started)
        + "，Token 数据\(hasTokenUsage ? "已读取" : "暂不可用")"
    )
  }

  private static func verifyAppServerCompatibility() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: temporaryDirectory,
      withIntermediateDirectories: true
    )
    defer {
      try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    let executable = temporaryDirectory.appendingPathComponent("codex")
    let script = """
      #!/bin/sh
      if [ "$2" = "--stdio" ]; then
        exit 64
      fi
      while IFS= read -r line; do
        case "$line" in
          *initialize*)
            printf '%s\\n' '{"id":0,"result":{}}'
            ;;
          *account/read*)
            printf '%s\\n' '{"id":1,"result":{"account":{"type":"chatgpt","planType":"pro"},"requiresOpenaiAuth":true}}'
            ;;
          *account/rateLimits/read*)
            printf '%s\\n' '{"id":2,"result":{"rate_limits":{"limit_id":"codex","primary":{"used_percent":"12.5","window_duration_seconds":604800,"resets_at":1788138263}}}}'
            ;;
          *account/usage/read*)
            printf '%s\\n' '{"id":3,"result":{"summary":{"lifetimeTokens":123456},"dailyUsageBuckets":[{"startDate":"2026-08-27","tokens":12000}]}}'
            ;;
        esac
      done
      """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: executable.path
    )

    let snapshot = try await CodexAppServerClient(
      executableURL: executable,
      timeout: 2
    ).fetchUsage()
    try expect(
      snapshot.usedPercent == 12.5
        && snapshot.windowDurationMinutes == 10_080
        && snapshot.planType == "pro",
      "兼容 CLI 参数回退、顺序握手、snake_case 和秒级窗口字段"
    )
    try expect(
      snapshot.tokenUsage?.lifetimeTokens == 123_456
        && snapshot.tokenUsage?.dailyBuckets.first?.tokens == 12_000,
      "读取官方 token 汇总与每日桶"
    )
  }

  private static func verifyExecutableOverride() throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: temporaryDirectory,
      withIntermediateDirectories: true
    )
    defer {
      try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    let executable = temporaryDirectory.appendingPathComponent("codex")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: executable.path
    )

    let resolved = try CodexExecutableLocator.resolve(
      environment: [
        "CODEX_BINARY_PATH": executable.path,
        "PATH": "",
      ],
      homeDirectory: temporaryDirectory.path
    )
    try expect(resolved.path == executable.path, "优先使用 CODEX_BINARY_PATH")
  }

  private static func verifySharedUsageStore() throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    let updatedAt = Date(timeIntervalSince1970: 1_785_645_051)
    let snapshot = SharedUsageSnapshot(
      usedPercent: 120,
      resetsAt: updatedAt.addingTimeInterval(3_600),
      planType: "pro",
      limitName: "Codex",
      updatedAt: updatedAt,
      languageCode: AppLanguage.english.rawValue
    )
    try expect(snapshot.usedPercent == 100, "共享快照限制使用率范围")
    try expect(snapshot.remainingPercent == 0, "共享快照计算剩余额度")
    try expect(
      snapshot.isStale(
        relativeTo: updatedAt.addingTimeInterval(901)
      ),
      "共享快照识别过期数据"
    )

    let store = SharedUsageStore(directoryURL: temporaryDirectory)
    try store.save(snapshot)
    try expect(store.load() == snapshot, "共享快照原子写入与读取")
    let file = temporaryDirectory.appendingPathComponent("usage-snapshot.json")
    let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
    try expect((permissions as? NSNumber)?.intValue == 0o600, "落盘快照仅限所有者读写")
    try expect(
      snapshot.isStale(relativeTo: updatedAt.addingTimeInterval(3_600), maxAge: 7_200),
      "小组件缓存跨越重置点时展示过期标记")
    try expect(
      store.load()?.languageCode == AppLanguage.english.rawValue,
      "共享快照保留 Widget 语言"
    )
    try store.clear()
    try expect(store.load() == nil, "切换账号时可清除 app-group quota 缓存")

    let preferencesStore = SharedWidgetPreferencesStore(
      directoryURL: temporaryDirectory
    )
    let preferences = SharedWidgetPreferences(
      languageCode: AppLanguage.english.rawValue
    )
    try preferencesStore.save(preferences)
    try expect(
      preferencesStore.load() == preferences,
      "独立持久化 Widget 语言设置"
    )

    let legacyPreferences = try JSONDecoder().decode(
      SharedWidgetPreferences.self,
      from: Data("{\"languageCode\":\"en\"}".utf8)
    )
    try expect(
      legacyPreferences.subscriptionID == nil,
      "兼容不含订阅字段的旧偏好"
    )

    let legacySnapshotData = try JSONSerialization.data(
      withJSONObject: [
        "usedPercent": 25,
        "updatedAt": updatedAt.timeIntervalSinceReferenceDate,
      ]
    )
    let legacySnapshot = try JSONDecoder().decode(
      SharedUsageSnapshot.self,
      from: legacySnapshotData
    )
    try expect(
      legacySnapshot.languageCode == nil,
      "兼容不含语言字段的旧 Widget 快照"
    )
    try expect(
      legacySnapshot.windowDurationMinutes == nil,
      "兼容不含窗口时长字段的旧 Widget 快照"
    )
  }

  private static func verifyAppLanguage() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let previousDay = now.addingTimeInterval(-86_400)
    for language in AppLanguage.allCases {
      try expect(
        language.lastUpdatedDisplayText(previousDay, relativeTo: now)
          != language.lastUpdatedDisplayText(previousDay, relativeTo: previousDay),
        "跨日缓存时间包含日期")
    }
    try expect(
      SharedUsageSnapshot.isStale(updatedAt: now.addingTimeInterval(6), relativeTo: now)
        && !SharedUsageSnapshot.isStale(updatedAt: now, relativeTo: now),
      "系统时钟回拨后把未来的快照标为缓存")
    let countdownCases: [(TimeInterval?, String?, String?)] = [
      (nil, nil, nil),
      (-1, "等待重置", "Awaiting reset"),
      (0, "等待重置", "Awaiting reset"),
      (59, "还剩不到 1 分钟", "Less than 1m remaining"),
      (60, "还剩 1 分钟", "1m remaining"),
      (3_599, "还剩 59 分钟", "59m remaining"),
      (3_600, "还剩 1 小时", "1h remaining"),
      (86_400, "还剩 1 天 0 小时", "1d 0h remaining"),
      (169_200, "还剩 1 天 23 小时", "1d 23h remaining"),
    ]
    for (index, item) in countdownCases.enumerated() {
      let date = item.0.map { now.addingTimeInterval($0) }
      try expect(
        AppLanguage.simplifiedChinese.resetCountdownText(date, now: now) == item.1
          && AppLanguage.english.resetCountdownText(date, now: now) == item.2,
        "重置倒计时中英文边界 \(index + 1)"
      )
    }

    let defaultsSuite = "CodexUsageVerifier.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: defaultsSuite) else {
      throw VerificationFailure("创建语言偏好测试存储")
    }
    defer {
      defaults.removePersistentDomain(forName: defaultsSuite)
    }
    defaults.set(AppLanguage.english.rawValue, forKey: AppLanguage.storageKey)

    try expect(
      AppLanguage.resolve("zh-Hans") == .simplifiedChinese,
      "恢复已保存的中文选择"
    )
    try expect(
      AppLanguage.resolve("en") == .english,
      "恢复已保存的英文选择"
    )
    try expect(
      AppLanguage.resolve(
        defaults.string(forKey: AppLanguage.storageKey)
      ) == .english,
      "持久化用户语言选择"
    )
    try expect(
      AppLanguage.simplifiedChinese.toggled == .english
        && AppLanguage.english.toggled == .simplifiedChinese,
      "中英文切换可逆"
    )
    try expect(
      AppLanguage.simplifiedChinese.text(.weeklyUsed) == "本周已用"
        && AppLanguage.english.text(.weeklyUsed) == "Used this week",
      "提供中英文界面文案"
    )
    try expect(
      AppLanguage.english.localizedErrorMessage("读取 Codex 限额超时")
        == "Timed out while reading the Codex limit",
      "切换英文错误提示"
    )
    try expect(
      AppLanguage.english.widgetWaitingTitle == "Waiting for usage data"
        && AppLanguage.simplifiedChinese.widgetWaitingTitle == "等待用量数据",
      "提供中英文 Widget 文案"
    )
    try expect(
      AppLanguage.simplifiedChinese.text(.checkForUpdates) == "检查更新"
        && AppLanguage.english.text(.checkForUpdates) == "Check for updates",
      "提供中英文更新按钮文案"
    )
    try expect(
      AppLanguage.simplifiedChinese.text(.updateAvailable) == "新版本"
        && AppLanguage.english.text(.updateAvailable) == "New version",
      "提供中英文新版本提示"
    )
    try expect(
      AppLanguage.simplifiedChinese.text(.switchingLanguage) == "正在切换"
        && AppLanguage.english.text(.switchingLanguage) == "Switching",
      "提供中英文切换状态文案"
    )
    try expect(
      AppLanguage.simplifiedChinese.tokenDateLabel("2026-10-21") == "10/21"
        && AppLanguage.simplifiedChinese.tokenWeekdayLabel("2026-10-21") == "周三"
        && AppLanguage.english.tokenWeekdayLabel("2026-10-21") == "Wed",
      "图表显示同一日的日期和中英文星期"
    )
    try expect(
      AppLanguage.english.tokenDateLabel("2027-01-01") == "1/1"
        && AppLanguage.english.tokenWeekdayLabel("2027-01-01") == "Fri"
        && AppLanguage.english.tokenWeekdayLabel("2028-02-29") == "Tue",
      "图表日期跨年和闰日保持正确星期"
    )
    try expect(
      AppLanguage.english.tokenDateLabel("2026-02-30") == "2026-02-30",
      "拒绝将无效日期静默归到下一月"
    )
    try verifyLanguageTransition()
  }

  private static func verifyLanguageTransition() throws {
    var transition = LanguageTransitionState(current: .simplifiedChinese)

    try expect(
      transition.request(.english, whileRefreshing: true) == .queued,
      "刷新期间暂存语言切换"
    )
    try expect(
      transition.current == .simplifiedChinese
        && transition.pending == .english
        && transition.isWaitingForRefresh,
      "暂存期间保持当前界面语言"
    )
    try expect(
      transition.finishRefreshing() == .applied(.english)
        && transition.current == .english
        && !transition.isWaitingForRefresh,
      "刷新完成后应用待切换语言"
    )
    try expect(
      transition.request(.simplifiedChinese, whileRefreshing: false)
        == .applied(.simplifiedChinese),
      "空闲状态立即应用语言切换"
    )
    try expect(
      transition.request(.english, whileRefreshing: true) == .queued
        && transition.request(.simplifiedChinese, whileRefreshing: true)
          == .ignored
        && transition.pending == .english
        && transition.isWaitingForRefresh,
      "切换期间忽略快速重复点击"
    )
    try expect(
      transition.finishRefreshing() == .applied(.english)
        && transition.current == .english
        && transition.pending == nil
        && !transition.isWaitingForRefresh,
      "快速点击后仍应用已确认语言"
    )
  }

  private static func verifyAntigravityQuotaDecoding() throws {
    let data = Data(
      """
      {"response":{"groups":[
        {"displayName":"Gemini 4 Argon","buckets":[
          {"bucketId":"gemini-argon-wtu-weekly","window":"weekly","remainingFraction":0.75}]},
        {"displayName":"Gemini Models","buckets":[
          {"bucketId":"gemini-5h","resetTime":"2026-12-01T02:00:00.000Z"},
          {"bucketId":"gemini-weekly","remainingFraction":0.625,"resetTime":"2026-12-06T02:00:00Z"}]}
      ]}}
      """.utf8)
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    let quota = try AntigravityQuotaClient.decode(data, fetchedAt: now)
    try expect(quota.weekly?.remainingPercent == 62.5, "Gemini 周额度来自共享模型分组")
    try expect(quota.fiveHour?.remainingPercent == 0, "有重置时间且 Protobuf 省略零值时识别为额度耗尽")
    try expect(quota.fiveHour?.resetsAt != nil, "Gemini 5 小时重置时间支持毫秒")
    try expect(!quota.isStale(relativeTo: now), "新 Gemini 数据可展示")
    try expect(
      !quota.isStale(relativeTo: now.addingTimeInterval(149.999))
        && quota.isStale(relativeTo: now.addingTimeInterval(150)),
      "Gemini 观测满 150 秒时过期")

    let cliOutput = """
      {"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[
        {"name":"Gemini Models","buckets":[
          {"id":"gemini-weekly","remaining_fraction":0.625,"reset_time":"2026-12-06T02:00:00Z"},
          {"id":"gemini-5h","remaining_fraction":0.91,"reset_time":"2026-12-01T02:00:00.000Z"}]}
      ]}}}
      """
    let cliQuota = try AntigravityQuotaClient.decodeCLI(Data(cliOutput.utf8), fetchedAt: now)
    try expect(cliQuota.weekly == quota.weekly, "无界面 CLI 周额度与桌面额度使用相同格式")
    try expect(
      cliQuota.fiveHour?.remainingPercent == 91
        && cliQuota.fiveHour?.resetsAt == quota.fiveHour?.resetsAt,
      "无界面 CLI 提供 5 小时额度与重置时间")
    let agentTurnOutput = Data(
      cliOutput.replacingOccurrences(of: "\"num_turns\":0", with: "\"num_turns\":1").utf8)
    try expect(
      (try? AntigravityQuotaClient.decodeCLI(agentTurnOutput)) == nil, "只接受零对话轮次的 CLI 用量命令")

    let split = try AntigravityQuotaClient.decode(
      Data(
        #"""
        {"groups":[false,{"displayName":"Other","buckets":[
          {"window":"weekly","remainingFraction":0.12}]},
          {"buckets":[null,{"bucketId":"gemini-5h"}]},
          {"buckets":[{"bucketId":"gemini-weekly","resetTime":"1970-01-01T00:00:00Z"}]}]}
        """#.utf8), fetchedAt: now)
    try expect(
      !split.isPartial && split.weekly?.remainingPercent == 100
        && split.fiveHour?.remainingPercent == 100 && split.fetchedAt == now,
      "分组查找两个精确 Gemini 窗口，保留 protobuf 省略值与零时间戳的满额语义")

    for malformed in [
      #""remainingFraction":null"#, #""remainingFraction":true"#,
      #""remainingFraction":"0.5""#, #""remainingFraction":1.25"#,
      #""remainingFraction":-0.25"#, #""remainingFractions":0.5"#,
      #""resetTime":null"#, #""resetTime":13"#,
      #""resetTime":"unknown""#, #""resetTime":"1969-01-01T00:00:00Z""#,
      #""window":23"#,
    ] {
      let partial = try AntigravityQuotaClient.decode(
        Data(
          #"""
          {"groups":[{"buckets":[{"bucketId":"gemini-weekly",\#(malformed)}]},
            {"displayName":"Gemini Models","buckets":[{"window":"weekly","remainingFraction":0.9},
              {"bucketId":"gemini-5h","remainingFraction":0.7}]}]}
          """#.utf8), fetchedAt: now)
      try expect(
        partial.isPartial && partial.weekly == nil && partial.fiveHour?.remainingPercent == 70,
        "Gemini 仍保留可读窗口，拒绝将畸形精确桶作省略值或从其他桶替代")
    }

    let alias = try AntigravityQuotaClient.decode(
      Data(
        #"""
        {"groups":[{"displayName":"Gemini Models","buckets":[{"window":"weekly"},
          {"window":"5h","remainingFraction":0.5}]}]}
        """#.utf8), fetchedAt: now)
    try expect(
      alias.isPartial && alias.weekly == nil && alias.fiveHour?.remainingPercent == 50,
      "Gemini Models 可按窗口别名读取明确数值，别名缺字段不推断为满额")
    let duplicate = try AntigravityQuotaClient.decode(
      Data(
        #"""
        {"groups":[{"buckets":[{"bucketId":"gemini-5h","remainingFraction":0.44},
          {"bucketId":"gemini-weekly","remainingFraction":0.1}]},
          {"buckets":[{"bucketId":"gemini-weekly","remainingFraction":0.9}]}]}
        """#.utf8), fetchedAt: now)
    try expect(
      duplicate.isPartial && duplicate.weekly == nil && duplicate.fiveHour?.remainingPercent == 44,
      "重复的精确 Gemini 周额度冲突时只接受可确认的 5 小时值")
    let fresh = GeminiQuotaSnapshot(
      weekly: .init(remainingPercent: 62, resetsAt: now.addingTimeInterval(30)),
      fiveHour: .init(remainingPercent: 51, resetsAt: now.addingTimeInterval(1)),
      fetchedAt: now)
    let afterShortReset = fresh.freshWindows(relativeTo: now.addingTimeInterval(1))
    try expect(
      afterShortReset?.weekly == fresh.weekly && afterShortReset?.fiveHour == nil
        && afterShortReset?.fetchedAt == now
        && fresh.freshWindows(relativeTo: now.addingTimeInterval(30)) == nil,
      "Gemini 两个窗口独立判断重置，移除过时读数时保留原观测时间")
  }

  private static func verifyLocalSnapshotBridge() async throws {
    let basePort = UInt16.random(in: 54_000...59_000)
    let ports = [basePort, basePort + 1, basePort + 2]
    let updatedAt = Date(timeIntervalSince1970: 1_785_645_051)
    let expected = SharedUsageSnapshot(
      usedPercent: 47,
      resetsAt: updatedAt.addingTimeInterval(3_600),
      planType: "pro",
      limitName: "Codex",
      updatedAt: updatedAt,
      languageCode: AppLanguage.english.rawValue
    )
    let server = LocalUsageSnapshotServer(ports: ports)
    server.update(expected)
    server.start()
    defer {
      server.stop()
    }

    try await Task.sleep(nanoseconds: 300_000_000)
    let client = LocalUsageSnapshotClient(ports: ports, timeout: 1.5)
    let received = await withCheckedContinuation { continuation in
      client.load { snapshot in
        continuation.resume(returning: snapshot)
      }
    }
    try expect(received == expected, "本机回环同步 Widget 快照")

    let quota = GeminiQuotaSnapshot(
      weekly: GeminiQuotaWindow(remainingPercent: 62, resetsAt: nil),
      fiveHour: GeminiQuotaWindow(remainingPercent: 91, resetsAt: Date().addingTimeInterval(600)),
      fetchedAt: Date()
    )
    server.updateGeminiQuota(quota)
    let combined = await withCheckedContinuation { continuation in
      client.loadPayload { payload in continuation.resume(returning: payload) }
    }
    try expect(
      combined?.snapshot == expected && combined?.geminiQuota == quota, "回环同步 Gemini 并保留完整 Codex 快照"
    )
    server.updateGeminiQuota(nil)
    let codexOnly = await withCheckedContinuation { continuation in
      client.loadPayload { payload in continuation.resume(returning: payload) }
    }
    try expect(
      codexOnly?.snapshot == expected && codexOnly?.geminiQuota == nil, "移除 Gemini 数据后原有回环数据仍可读取")

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let widgetCache = SharedUsageStore(directoryURL: directory)
    let withMetadata = SharedUsageSnapshot(
      usedPercent: 47, resetsAt: nil, planType: nil, limitName: nil, updatedAt: updatedAt,
      accountFingerprint: "fixture", rateLimitsJSON: "{}", quotaSourceVersion: 1)
    let clean = widgetCache.widgetSnapshot(after: .init(snapshot: withMetadata, languageCode: "en"))
    try expect(
      clean == withMetadata.withoutQuotaMetadata() && widgetCache.load() == nil,
      "小组件仅收展示字段，不重复写私有额度副本")
    let appStore = SharedUsageStore(directoryURL: directory.appendingPathComponent("group"))
    try appStore.save(withMetadata)
    let offline = widgetCache.widgetSnapshot(after: nil, shared: appStore)
    try expect(
      offline == withMetadata.withoutQuotaMetadata(cached: true),
      "Monitor 离线时仅使用共享区保留的历史读数")
    try widgetCache.save(withMetadata.withoutQuotaMetadata())
    try appStore.clear()
    try expect(
      widgetCache.widgetSnapshot(after: nil, shared: appStore) == nil && widgetCache.load() == nil,
      "错过切号清除通知后断线，不恢复小组件私有目录里的旧账号记录")
    try widgetCache.save(withMetadata.withoutQuotaMetadata())
    try expect(
      widgetCache.widgetSnapshot(after: nil) == nil && widgetCache.load() == nil,
      "共享区不可用时禁止使用无法核验的旧副本")
    try widgetCache.save(withMetadata.withoutQuotaMetadata())

    server.invalidateSnapshot()
    let invalidatedPayload = await withCheckedContinuation { continuation in
      client.loadPayload { payload in
        continuation.resume(returning: payload)
      }
    }
    try expect(
      invalidatedPayload?.snapshot == nil
        && invalidatedPayload?.languageCode == AppLanguage.english.rawValue,
      "账号切换后 loopback 不再返回旧额度并保留语言设置"
    )
    try expect(
      widgetCache.widgetSnapshot(after: invalidatedPayload) == nil && widgetCache.load() == nil,
      "收到账号失效通知后清除小组件磁盘缓存")
    try expect(widgetCache.widgetSnapshot(after: nil) == nil, "切号后再次离线不会恢复旧读数")

    let languagePorts = [basePort + 10, basePort + 11, basePort + 12]
    let languageServer = LocalUsageSnapshotServer(ports: languagePorts)
    languageServer.updateLanguage(AppLanguage.simplifiedChinese.rawValue)
    languageServer.start()
    defer {
      languageServer.stop()
    }

    try await Task.sleep(nanoseconds: 300_000_000)
    let languageClient = LocalUsageSnapshotClient(
      ports: languagePorts,
      timeout: 1.5
    )
    let languagePayload = await withCheckedContinuation { continuation in
      languageClient.loadPayload { payload in
        continuation.resume(returning: payload)
      }
    }
    try expect(
      languagePayload?.snapshot == nil
        && languagePayload?.languageCode
          == AppLanguage.simplifiedChinese.rawValue,
      "无用量快照时同步 Widget 语言设置"
    )
    server.update(expected)
    let both = LocalUsageSnapshotClient(ports: languagePorts + ports, timeout: 0.25)
    func load(_ client: LocalUsageSnapshotClient, _ id: UUID?) async -> LocalUsageSnapshotPayload? {
      await withCheckedContinuation { continuation in
        client.loadPayload(monitorID: id) { continuation.resume(returning: $0) }
      }
    }
    let selected = await load(both, nil)
    try expect(
      selected?.snapshot == expected && selected?.monitorID == server.monitorID,
      "无启动标识时首个空端口不遮住后续有读数的实例")
    languageServer.updateGeminiQuota(quota)
    let other = await load(both, server.monitorID)
    try expect(
      other?.snapshot == expected && other?.geminiQuota == nil,
      "按启动标识选择 Widget 数据，不混合两台本地实例的读数")
    server.invalidateSnapshot()
    let clear = await load(both, server.monitorID)
    try expect(
      clear?.monitorID == server.monitorID && clear?.snapshot == nil && clear?.geminiQuota == nil,
      "当前发布者的切号清除优先于另一实例的有值快照")
    let none = await load(both, UUID())
    try expect(none == nil, "已退出的发布者不回退到其他实例")
  }

  private static func verifyListenerRecovery() async throws {
    // Reserve a system-selected loopback port, then release it after the first bind.
    let holder = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard holder >= 0 else { throw VerificationFailure("无法创建测试套接字") }
    var held = true
    defer { if held { Darwin.close(holder) } }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let reserved = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(holder, $0, length) == 0 && Darwin.listen(holder, 1) == 0
          && getsockname(holder, $0, &length) == 0
      }
    }
    guard reserved else { throw VerificationFailure("无法保留临时回环端口") }
    let ports = [UInt16(bigEndian: address.sin_port)]
    let server = LocalUsageSnapshotServer(ports: ports)
    defer { server.stop() }
    server.updateLanguage("en")
    server.start()
    try await Task.sleep(nanoseconds: 350_000_000)
    Darwin.close(holder)
    held = false
    let client = LocalUsageSnapshotClient(ports: ports, timeout: 0.3)
    for _ in 0..<12 {
      try await Task.sleep(nanoseconds: 200_000_000)
      let reply = await withCheckedContinuation { continuation in
        client.loadPayload { continuation.resume(returning: $0) }
      }
      if reply?.languageCode == "en" {
        try expect(true, "本机端口冲突解除后无需重启即可恢复传输")
        try await verifyIdleClients(address: address, client: client)
        return
      }
    }
    throw VerificationFailure("端口释放后未恢复共享连接")
  }

  // Clients read one server-initiated response. Holding sockets without
  // sending or reading must not exhaust the connection budget permanently.
  private static func verifyIdleClients(
    address: sockaddr_in, client: LocalUsageSnapshotClient
  ) async throws {
    var address = address
    var sockets: [Int32] = []
    defer { for fd in sockets { Darwin.close(fd) } }
    for _ in 0..<LocalUsageSnapshotBridgeConfiguration.maximumConcurrentConnections {
      let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
      guard fd >= 0 else { throw VerificationFailure("无法建立闲置回环连接") }
      sockets.append(fd)
      let connected = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
      }
      guard connected else { throw VerificationFailure("回环连接失败") }
    }
    try await Task.sleep(nanoseconds: 2_250_000_000)
    let reply = await withCheckedContinuation { continuation in
      client.loadPayload { continuation.resume(returning: $0) }
    }
    try expect(reply?.languageCode == "en", "闲置客户端不会耗尽本机连接名额")
  }

  private static func verifySegmentedWidgetResponse() async throws {
    // A real loopback stream with two writes and an OS-assigned port.
    let server = Process()
    let portOutput = Pipe()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    server.arguments = [
      "-c",
      """
      import socket, time
      with socket.socket() as listener:
          listener.bind(("127.0.0.1", 0))
          listener.listen()
          listener.settimeout(5)
          print(listener.getsockname()[1], flush=True)
          connection, _ = listener.accept()
          with connection:
              connection.sendall(b'{"usedPercent":42,')
              time.sleep(0.12)
              connection.sendall(b'"updatedAt":1000}')
      """,
    ]
    server.standardOutput = portOutput
    try server.run()
    defer {
      if server.isRunning { server.terminate() }
      server.waitUntilExit()
    }
    let portText = String(decoding: portOutput.fileHandleForReading.availableData, as: UTF8.self)
    guard let port = UInt16(portText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
      throw VerificationFailure("分段传输测试端口")
    }
    let client = LocalUsageSnapshotClient(ports: [port], timeout: 2)
    let snapshot = await withCheckedContinuation { continuation in
      client.load { continuation.resume(returning: $0) }
    }
    try expect(snapshot?.usedPercent == 42, "分段到达的本机快照在完整接收后解码")
    for malformed in ["{}", #"{"usedPercent":42,"languageCode":"en"}"#] {
      let payload = try? JSONDecoder().decode(
        LocalUsageSnapshotPayload.self, from: Data(malformed.utf8))
      try expect(payload == nil, "无效快照不能被当作清空小组件缓存的通知")
    }
  }

  private static func decodeRateLimits(_ json: String) throws -> RateLimitsReadResult {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(
      RateLimitsReadResult.self,
      from: Data(json.utf8)
    )
  }

  private static func expect(
    _ condition: @autoclosure () -> Bool,
    _ name: String
  ) throws {
    guard condition() else {
      throw VerificationFailure(name)
    }
    print("PASS \(name)")
  }
}

private struct VerificationFailure: LocalizedError {
  let name: String

  init(_ name: String) {
    self.name = name
  }

  var errorDescription: String? {
    "检查未通过：\(name)"
  }
}

enum ResetRadarChecks {
  static func run() throws {
    let now = ISO8601DateFormatter().date(from: "2026-10-21T08:00:00Z")!
    let valid: [String: Any] = [
      "id": "2111492738025959922", "type": "reset", "group": "reset",
      "scope": "global", "confirmed": true, "preview": false,
      "banked_grant": false, "reset_kind": "hard", "announcement_state": "announced",
      "announced_at": "2026-10-17T20:41:01.000Z",
      "url": "https://x.com/thsottiaux/status/2111492738025959922",
    ]
    var records = [valid, valid]
    for changes: [String: Any] in [
      ["confirmed": false], ["confirmed": NSNull()], ["preview": true],
      ["banked_grant": true], ["reset_kind": "banked"], ["group": "credits"],
      ["scope": "personal"], ["announcement_state": "pending"],
      ["url": "https://x.com.evil.invalid/thsottiaux/status/2111492738025959922"],
      ["url": "https://x.com/another_author/status/2111492738025959922"],
      ["announced_at": "2026-10-22T00:00:00Z"],
    ] {
      records.append(valid.merging(changes) { _, new in new })
    }
    // Put invalid rows first so an implementation cannot pass by de-duplicating
    // them before checking whether each record is a real global confirmation.
    records = Array(records.dropFirst(2)) + [valid, valid]
    let timelineData = try JSONSerialization.data(withJSONObject: [
      "updated_at": "2026-10-21T07:59:00Z", "events": records,
    ])
    let timeline = try ResetRadarParser.parseTimeline(timelineData, now: now)
    try check(timeline.events.count == 1, "RESET 仅保留确认的全局重置，过滤 BANKED、预告、伪来源并去重")
    let event = timeline.events[0]
    try check(
      event.dateKey(timeZone: TimeZone(secondsFromGMT: 8 * 3_600)!) == "2026-10-18"
        && event.dateKey(timeZone: TimeZone(secondsFromGMT: 0)!) == "2026-10-17",
      "RESET 按本机时区归日，避免把 UTC 17 日错误标到北京时间 17 日"
    )

    func forecast(_ first: Double, _ second: Double, at: String = "2026-10-21T07:59:00.000Z") throws
      -> Data
    {
      try JSONSerialization.data(withJSONObject: [
        "updated_at": at, "confidence": "low",
        "probabilities": ["rounded_24h": first, "rounded_48h": second],
      ])
    }
    let fresh = try ResetRadarParser.parseForecast(forecast(22, 39), now: now)
    try check(
      fresh.percent24h == 22 && fresh.percent48h == 39 && fresh.isFresh(at: now),
      "展示源站 24h/48h 数值和源更新时间")
    let stale = try ResetRadarParser.parseForecast(
      forecast(22, 39, at: "2026-10-21T07:00:00Z"), now: now)
    try check(!stale.isFresh(at: now), "超过 30 分钟的预测不能作为当前预测")
    for data in [
      try forecast(101, 110), try forecast(60, 20),
      try forecast(22, 39, at: "2026-10-21T09:00:00Z"),
    ] {
      do {
        _ = try ResetRadarParser.parseForecast(data, now: now)
        throw NSError(
          domain: "ResetRadarChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: "接受了无效预测"])
      } catch ResetRadarError.invalidResponse {
        // Expected: malformed/future probabilities do not replace the cache.
      }
    }
    print("PASS 拒绝越界、非单调和异常未来时间的预测")
  }

  static func integration() async throws {
    let snapshot = try await ResetRadarClient().fetch()
    try check(snapshot.forecast.isFresh(), "实时社区预测来源新鲜")
    try check(!snapshot.events.isEmpty, "实时读取已确认历史并保留原帖链接")
    print(
      "PASS Reset source: 24h=\(snapshot.forecast.percent24h)%, 48h=\(snapshot.forecast.percent48h)%; dates=\(snapshot.events.prefix(3).map { $0.dateKey() })"
    )
  }

  private static func check(_ value: Bool, _ message: String) throws {
    guard value else {
      throw NSError(
        domain: "ResetRadarChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    print("PASS \(message)")
  }
}
