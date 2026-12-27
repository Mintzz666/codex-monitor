import AppKit
import CodexUsageCore
import CodexUsageShared

enum MonitorPage: String, CaseIterable {
  case overview, trends, budget, preferences, alerts, radar
  var primary: Bool { self == .overview || self == .trends || self == .budget }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .overview: return language.choose("概览", "Overview")
    case .trends: return language.choose("趋势", "Trends")
    case .budget: return language.choose("预算", "Budget")
    case .preferences: return language.choose("设置", "Settings")
    case .alerts: return language.choose("智能提醒", "Alerts")
    case .radar: return language.choose("重置雷达", "Reset radar")
    }
  }
}

enum MenuStyle: String, CaseIterable {
  case minimal, dual, monitor

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .minimal: return language.choose("极简", "Codex")
    case .dual: return language.choose("双订阅", "Both")
    case .monitor: return language.choose("长程", "Pace")
    }
  }
}

struct ResetCards {
  let count: Int
  let expiry: Date?
  let complete: Bool

  static func parse(_ snapshot: UsageSnapshot?, updated: Date?, cached: Bool, now: Date) -> Self? {
    guard let snapshot, snapshot.accountFingerprint != nil, !cached, let updated,
      !SharedUsageSnapshot.isStale(updatedAt: updated, relativeTo: now),
      let json = snapshot.rateLimitsJSON?.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
      let summary = object["rateLimitResetCredits"] as? [String: Any],
      let count = summary["availableCount"] as? Int, count >= 0
    else { return nil }
    let expiry = (summary["nextExpiresAt"] as? TimeInterval).map(Date.init(timeIntervalSince1970:))
    guard expiry.map({ $0 > now }) ?? true else { return nil }
    return Self(
      count: count, expiry: count > 0 ? expiry : nil,
      complete: summary["detailsComplete"] as? Bool ?? false)
  }
}

struct GeminiSource: Equatable {
  let name: String
  let generation: String
  let usesCLI: Bool
  var supportsHistory = true
}

struct GeminiObservation {
  let source: GeminiSource
  let quota: GeminiQuotaSnapshot
}

enum GeminiReader {
  static let antigravity = "com.google.antigravity"
  static let geminiMac = "com.google.GeminiMacOS"

  /// Each successful reply belongs to one provider process. A fallback
  /// result never fills missing fields from a different login.
  @MainActor
  static func fetch(using client: AntigravityQuotaClient) async -> GeminiObservation? {
    let deadline = ProcessInfo.processInfo.systemUptime + 36
    for id in [antigravity, geminiMac] {
      guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
      guard
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: id)
          .first(where: { !$0.isTerminated }), let bundle = app.bundleURL
      else { continue }
      if let reading = try? await client.fetch(antigravityBundle: bundle),
        !Task.isCancelled, !app.isTerminated
      {
        let source = hubSource(
          bundleIdentifier: id, appPID: app.processIdentifier, appLaunchDate: app.launchDate,
          hubGeneration: reading.hubGeneration)
        return GeminiObservation(source: source, quota: reading.quota)
      }
    }
    guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline,
      let executable = NSWorkspace.shared.urlForApplication(withBundleIdentifier: geminiMac)?
        .appendingPathComponent("Contents/Helpers/agy"),
      FileManager.default.isExecutableFile(atPath: executable.path),
      let quota = try? await client.fetchFromCLI(executable: executable), !Task.isCancelled
    else { return nil }
    return GeminiObservation(
      source: GeminiSource(name: "Gemini CLI", generation: "gemini-cli", usesCLI: true),
      quota: quota)
  }

  static func hubSource(
    bundleIdentifier: String, appPID: Int32, appLaunchDate: Date?, hubGeneration: String?
  ) -> GeminiSource {
    // A successful quota without a verified process generation is useful for
    // display, but cannot safely continue a previous observation or plan.
    let hub = hubGeneration.map { "hub-\($0)" } ?? "unverified-hub-\(UUID())"
    return GeminiSource(
      name: bundleIdentifier == antigravity ? "Antigravity" : "Gemini Mac",
      generation:
        "\(bundleIdentifier)-\(appPID)-\(appLaunchDate?.timeIntervalSince1970 ?? 0)-\(hub)",
      usesCLI: false, supportsHistory: hubGeneration != nil)
  }
}

@MainActor
struct QuotaSources {
  let readCodex: @MainActor () async throws -> UsageSnapshot
  let readGemini: @MainActor () async -> GeminiObservation?
  let fingerprint: @MainActor () -> String?

  static func live(client: CodexAppServerClient) -> Self {
    let gemini = AntigravityQuotaClient()
    return Self(
      readCodex: { try await client.fetchUsage() },
      readGemini: { await GeminiReader.fetch(using: gemini) },
      fingerprint: { CredentialIdentity.currentFingerprint() })
  }
}

enum ProviderPolicy {
  static func delay(
    failures: Int, resets: [Date], normal: TimeInterval, now: Date = Date()
  ) -> TimeInterval {
    if failures > 0 {
      return failures == 1 ? 15 : failures == 2 ? 30 : min(normal, 90)
    }
    // If the server still describes a window that has passed, retry without
    // a busy loop. Only the server can confirm a reset.
    let stale = resets.contains { $0 <= now }
    let next = resets.map { $0.timeIntervalSince(now) }.filter { $0 > 0 }.min()
    return min(stale ? min(15, normal) : normal, (next ?? normal) + 1)
  }

  static func salient(_ meters: [QuotaMeter], at now: Date) -> QuotaMeter? {
    // A missing or stale window isn't a healthy 100% window. Keep a visible
    // annotation in the status label when another window is unknown.
    let valid = meters.filter { $0.current(at: now) != nil }
    return valid.min { ($0.remaining ?? 101) < ($1.remaining ?? 101) } ?? meters.first
  }
}

extension QuotaMeter {
  var compactLabel: String {
    if isWeekly { return "w" }
    if minutes % 60 == 0 { return "\(minutes / 60)h" }
    return "\(minutes)m"
  }

  func name(_ language: AppLanguage) -> String {
    provider.rawValue + " · " + label(language)
  }
}

extension BudgetPlan {
  func meterLabel(_ language: AppLanguage) -> String {
    let minutes = key.window == "weekly" ? 10_080 : Int(key.window.dropLast()) ?? 0
    return QuotaMeter(
      QuotaProvider(rawValue: key.service) ?? .codex, minutes: minutes,
      remaining: nil, observedAt: nil, resetsAt: nil
    ).name(language)
  }
}
