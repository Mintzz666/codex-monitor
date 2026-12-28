import AppKit
import CodexUsageShared
import UserNotifications

extension BudgetAlertKind {
  func title(_ language: AppLanguage) -> String? {
    switch self {
    case .lowQuota: return language.choose("余额偏低", "Low quota")
    case .acceleratedUse: return language.choose("消耗加快", "Usage accelerated")
    case .earlyExhaustion: return language.choose("可能提前耗尽", "May run out early")
    case .verifiedReset: return language.choose("已确认额度恢复", "Allowance restored")
    case .unavailable: return language.choose("连续 5 分钟无法核实额度", "No reading for 5 minutes")
    case .cardExpiry: return language.choose("重置卡即将到期", "Reset card expiring")
    case .planPace, .planReserve, .planEnded: return nil
    }
  }
}

struct AlertMessage: Identifiable, Equatable {
  let id: String
  let headline: String
  let detail: String
  let date: Date

  static func make(
    events: [BudgetAlertEvent], language: AppLanguage, clock: MonitorClock
  ) -> [Self] {
    let visible = events.filter { $0.kind.title(language) != nil }
    let groups = Dictionary(grouping: visible, by: \.key)
    return groups.keys.sorted(by: { $0.window < $1.window }).compactMap { key in
      guard let batch = groups[key], let first = batch.first else { return nil }
      var titles: [String] = []
      var details: [String] = []
      for event in batch {
        if let title = event.kind.title(language), !titles.contains(title) { titles.append(title) }
        if event.kind == .cardExpiry, let expiry = event.relatedAt {
          details.append(clock.format(expiry, "M/d HH:mm") + " " + clock.label(language))
        }
      }
      let balance = batch.first { $0.kind != .unavailable && $0.remainingPercent != nil }
      if let remaining = balance?.remainingPercent {
        details.append(language.choose("剩余 ", "Remaining ") + QuotaFormat.percent(remaining))
      }
      let slot =
        key.window == "weekly"
        ? language.choose("周额度", "weekly")
        : key.window == "300m" ? "5h" : key.window
      let headline = key.service + " " + slot + " · " + titles.joined(separator: " · ")
      let suffix =
        details.isEmpty
        ? language.choose("打开 Monitor 查看记录", "Open Monitor for details")
        : details.joined(separator: " · ")
      return Self(
        id: "quota-" + key.service + "-" + key.window,
        headline: headline, detail: suffix, date: first.occurredAt)
    }
  }
}

/// No permission prompt during activation, and no side effects in previews.
@MainActor
final class MonitorAlerts: NSObject, UNUserNotificationCenterDelegate {
  func enable(ask: Bool) async -> Bool {
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    if ask { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
    let state = await center.notificationSettings()
    return [.authorized, .provisional].contains(state.authorizationStatus)
  }

  func post(_ messages: [AlertMessage], onError: @escaping @MainActor () -> Void) {
    for message in messages {
      let content = UNMutableNotificationContent()
      content.title = message.headline
      content.body = message.detail
      content.sound = .default
      UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: message.id, content: content, trigger: nil)
      ) { error in
        if error != nil { Task { @MainActor in onError() } }
      }
    }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .sound])
  }
}
