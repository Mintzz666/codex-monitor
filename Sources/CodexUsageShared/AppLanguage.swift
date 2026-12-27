import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
  case simplifiedChinese = "zh-Hans"
  case english = "en"

  public static let storageKey = "codex-usage-language"

  public static var systemDefault: AppLanguage {
    guard
      let preferredLanguage = Locale.preferredLanguages.first?.lowercased()
    else {
      return .english
    }
    return preferredLanguage.hasPrefix("zh") ? .simplifiedChinese : .english
  }

  public static func resolve(_ storedValue: String?) -> AppLanguage {
    guard let storedValue, let language = AppLanguage(rawValue: storedValue) else {
      return systemDefault
    }
    return language
  }

  public var id: String {
    rawValue
  }

  public var locale: Locale {
    Locale(identifier: rawValue)
  }

  public var toggled: AppLanguage {
    self == .simplifiedChinese ? .english : .simplifiedChinese
  }

  public func text(_ key: AppText) -> String {
    switch (self, key) {
    case (.simplifiedChinese, .subtitle):
      return "周限额使用情况"
    case (.english, .subtitle):
      return "Weekly limit usage"
    case (.simplifiedChinese, .refreshing):
      return "正在刷新"
    case (.english, .refreshing):
      return "Refreshing"
    case (.simplifiedChinese, .switchingLanguage):
      return "正在切换"
    case (.english, .switchingLanguage):
      return "Switching"
    case (.simplifiedChinese, .weeklyUsed):
      return "本周已用"
    case (.english, .weeklyUsed):
      return "Used this week"
    case (.simplifiedChinese, .remainingQuota):
      return "剩余额度"
    case (.english, .remainingQuota):
      return "Remaining"
    case (.simplifiedChinese, .resetTime):
      return "重置时间"
    case (.english, .resetTime):
      return "Reset time"
    case (.simplifiedChinese, .currentPlan):
      return "当前套餐"
    case (.english, .currentPlan):
      return "Current plan"
    case (.simplifiedChinese, .refreshTime):
      return "刷新时间"
    case (.english, .refreshTime):
      return "Updated"
    case (.simplifiedChinese, .limitType):
      return "限额类型"
    case (.english, .limitType):
      return "Limit type"
    case (.simplifiedChinese, .refreshNow):
      return "立即刷新"
    case (.english, .refreshNow):
      return "Refresh now"
    case (.simplifiedChinese, .checkForUpdates):
      return "检查更新"
    case (.english, .checkForUpdates):
      return "Check for updates"
    case (.simplifiedChinese, .checkingForUpdates):
      return "正在检查"
    case (.english, .checkingForUpdates):
      return "Checking"
    case (.simplifiedChinese, .updateNow):
      return "立即更新"
    case (.english, .updateNow):
      return "Update now"
    case (.simplifiedChinese, .updateAvailable):
      return "新版本"
    case (.english, .updateAvailable):
      return "New version"
    case (.simplifiedChinese, .upToDate):
      return "已是最新版本"
    case (.english, .upToDate):
      return "Up to date"
    case (.simplifiedChinese, .updateCheckFailed):
      return "检查更新失败"
    case (.english, .updateCheckFailed):
      return "Update check failed"
    case (.simplifiedChinese, .quit):
      return "退出"
    case (.english, .quit):
      return "Quit"
    case (.simplifiedChinese, .launchAtLogin):
      return "登录时启动"
    case (.english, .launchAtLogin):
      return "Launch at login"
    case (.simplifiedChinese, .unknown):
      return "未知"
    case (.english, .unknown):
      return "Unknown"
    case (.simplifiedChinese, .notRefreshed):
      return "尚未刷新"
    case (.english, .notRefreshed):
      return "Not refreshed"
    case (.simplifiedChinese, .languagePicker):
      return "显示语言"
    case (.english, .languagePicker):
      return "Display language"
    case (.simplifiedChinese, .menuBarAccessibility):
      return "Codex 周限额"
    case (.english, .menuBarAccessibility):
      return "Codex weekly limit"
    case (.simplifiedChinese, .launchAtLoginUpdateFailed):
      return "更新登录启动设置失败"
    case (.english, .launchAtLoginUpdateFailed):
      return "Failed to update launch at login"
    }
  }

  public func resetDisplayText(_ date: Date?) -> String {
    guard let date else {
      return text(.unknown)
    }
    return format(
      date,
      dateFormat: self == .simplifiedChinese
        ? "M月d日 HH:mm"
        : "MMM d, HH:mm"
    )
  }

  public func resetCountdownText(_ date: Date?, now: Date = .now) -> String? {
    guard let date else { return nil }
    let remaining = date.timeIntervalSince(now)
    guard remaining > 0 else {
      return self == .simplifiedChinese ? "等待重置" : "Awaiting reset"
    }
    if remaining < 60 {
      return self == .simplifiedChinese ? "还剩不到 1 分钟" : "Less than 1m remaining"
    }
    if remaining < 3_600 {
      let minutes = Int(remaining / 60)
      return self == .simplifiedChinese ? "还剩 \(minutes) 分钟" : "\(minutes)m remaining"
    }

    let totalHours = Int(remaining / 3_600)
    let days = totalHours / 24
    let hours = totalHours % 24
    if days == 0 {
      return self == .simplifiedChinese ? "还剩 \(hours) 小时" : "\(hours)h remaining"
    }
    return self == .simplifiedChinese
      ? "还剩 \(days) 天 \(hours) 小时"
      : "\(days)d \(hours)h remaining"
  }

  public func lastUpdatedDisplayText(_ date: Date?, relativeTo now: Date = Date()) -> String {
    guard let date else {
      return text(.notRefreshed)
    }
    if MonitorClock.singapore.calendar.isDate(date, inSameDayAs: now) {
      return format(date, dateFormat: "HH:mm:ss")
    }
    return format(date, dateFormat: self == .simplifiedChinese ? "M月d日 HH:mm" : "MMM d, HH:mm")
  }

  public func menuDateText(_ date: Date) -> String {
    format(date, dateFormat: self == .simplifiedChinese ? "M月d日 EEEE" : "EEE, MMM d")
  }

  public func tokenDateLabel(_ day: String) -> String {
    formatTokenDay(day, dateFormat: "M/d")
  }

  public func tokenWeekdayLabel(_ day: String) -> String {
    formatTokenDay(day, dateFormat: "EEE")
  }

  public func tokenFullDateLabel(_ day: String) -> String {
    formatTokenDay(
      day,
      dateFormat: self == .simplifiedChinese ? "M月d日 EEEE" : "EEEE, MMMM d"
    )
  }

  private func formatTokenDay(_ day: String, dateFormat: String) -> String {
    // A bucket key represents a calendar day, not an instant to shift between
    // time zones. Parse and display it in the same fixed Gregorian calendar.
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.isLenient = false
    guard let date = formatter.date(from: day), formatter.string(from: date) == day else {
      return day
    }
    formatter.locale = locale
    formatter.dateFormat = dateFormat
    return formatter.string(from: date)
  }

  public func localizedErrorMessage(_ message: String) -> String {
    guard self == .english else {
      return message
    }

    let exactTranslations = [
      "Codex 返回了限额数据，但缺少有效的限额周期": "Codex returned quota data without a valid window duration",
      "Codex 限额窗口缺少有效的使用百分比": "The Codex quota window is missing a valid usage percentage",
      "读取 Codex 限额超时": "Timed out while reading the Codex limit",
      "Codex 当前未登录 ChatGPT": "Codex is not signed in to ChatGPT",
      "Codex 账号在读取期间发生变化，额度数据已丢弃并可重试":
        "The Codex account changed during refresh. Refresh again to read the current account.",
      "Codex app-server 返回了无法解析的数据":
        "Codex app-server returned data that could not be parsed",
      "Codex 没有返回限额数据": "Codex did not return limit data",
      "Codex 返回了限额数据，但没有找到周限额窗口":
        "Codex returned limit data, but no weekly window was found",
      "周限额数据缺少使用百分比":
        "The weekly limit data is missing its usage percentage",
      "未找到 Codex CLI。请安装 Codex，或通过 CODEX_BINARY_PATH 指定可执行文件。":
        "Codex CLI was not found. Install Codex or set CODEX_BINARY_PATH.",
    ]
    if let translated = exactTranslations[message] {
      return translated
    }

    let prefixTranslations = [
      "启动 Codex app-server 失败：": "Failed to start Codex app-server: ",
      "Codex app-server 已退出，状态码：":
        "Codex app-server exited with status: ",
      "Codex app-server 未返回 ": "Codex app-server did not return ",
      "Codex app-server 的 ": "Codex app-server response for ",
      "Codex app-server 错误 ": "Codex app-server error ",
    ]
    for (prefix, translatedPrefix) in prefixTranslations
    where message.hasPrefix(prefix) {
      var suffix = String(message.dropFirst(prefix.count))
      if prefix == "Codex app-server 的 ",
        suffix.hasSuffix(" 响应缺少结果")
      {
        suffix.removeLast(" 响应缺少结果".count)
        return "\(translatedPrefix)\(suffix) is missing a result"
      }
      return translatedPrefix + suffix.replacingOccurrences(of: "：", with: ": ")
    }

    return message
  }

  private func format(_ date: Date, dateFormat: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = MonitorClock.singapore.zone
    formatter.dateFormat = dateFormat
    return formatter.string(from: date)
  }
}

public enum AppText: Sendable {
  case subtitle
  case refreshing
  case switchingLanguage
  case weeklyUsed
  case remainingQuota
  case resetTime
  case currentPlan
  case refreshTime
  case limitType
  case refreshNow
  case checkForUpdates
  case checkingForUpdates
  case updateNow
  case updateAvailable
  case upToDate
  case updateCheckFailed
  case quit
  case launchAtLogin
  case unknown
  case notRefreshed
  case languagePicker
  case menuBarAccessibility
  case launchAtLoginUpdateFailed
}

public enum LanguageSwitchResult: Equatable, Sendable {
  case unchanged
  case ignored
  case queued
  case applied(AppLanguage)
}

/// Keeps language changes atomic while a usage refresh is in flight.
public struct LanguageTransitionState: Equatable, Sendable {
  public private(set) var current: AppLanguage
  public private(set) var pending: AppLanguage?
  public private(set) var isWaitingForRefresh: Bool

  public init(current: AppLanguage) {
    self.current = current
    pending = nil
    isWaitingForRefresh = false
  }

  @discardableResult
  public mutating func request(
    _ language: AppLanguage,
    whileRefreshing: Bool
  ) -> LanguageSwitchResult {
    guard !isWaitingForRefresh else {
      // Once a request has been accepted, the UI locks the switcher until the
      // refresh transaction completes. Ignore stale or duplicate taps rather
      // than cancelling the pending request.
      return .ignored
    }

    guard language != current else {
      pending = nil
      isWaitingForRefresh = false
      return .unchanged
    }

    guard whileRefreshing else {
      current = language
      pending = nil
      isWaitingForRefresh = false
      return .applied(language)
    }

    pending = language
    isWaitingForRefresh = true
    return .queued
  }

  @discardableResult
  public mutating func finishRefreshing() -> LanguageSwitchResult {
    guard let pending else {
      isWaitingForRefresh = false
      return .unchanged
    }

    self.pending = nil
    isWaitingForRefresh = false
    guard pending != current else {
      return .unchanged
    }

    current = pending
    return .applied(pending)
  }
}
