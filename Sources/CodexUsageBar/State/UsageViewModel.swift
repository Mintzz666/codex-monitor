import AppKit
import CodexUsageCore
import CodexUsageShared
import Combine
import Foundation
import ServiceManagement
import WidgetKit

@MainActor
final class UsageViewModel: ObservableObject {
  @Published private(set) var snapshot: UsageSnapshot?
  @Published private(set) var isRefreshing = false
  @Published private(set) var errorMessage: String?
  @Published private(set) var lastUpdated: Date?
  @Published private(set) var launchAtLoginEnabled = false
  @Published private(set) var launchAtLoginRequiresApproval = false
  @Published private(set) var launchAtLoginErrorDetails: String?
  @Published private(set) var selectedSubscription: UsageSubscription
  @Published private(set) var displayLanguage: AppLanguage
  @Published private(set) var isLanguageSwitching = false
  @Published private(set) var resetRadar: ResetRadarSnapshot?
  @Published private(set) var resetRadarError: String?
  @Published private(set) var geminiQuota: GeminiQuotaSnapshot?
  @Published private(set) var geminiQuotaIsStale = false

  private let client: CodexAppServerClient
  private let resetRadarClient = ResetRadarClient()
  private let antigravityQuotaClient = AntigravityQuotaClient()
  private let sharedUsageStore: SharedUsageStore
  private let sharedWidgetPreferencesStore: SharedWidgetPreferencesStore
  private let localUsageServer: LocalUsageSnapshotServer
  private let languageDefaults: UserDefaults
  private var languageTransition: LanguageTransitionState
  private var activated = false
  private var nextRefresh: Task<Void, Never>?
  private var recoveryRequested = false
  private var isResetRadarRefreshing = false
  private var lastResetRadarAttempt: Date?
  private var lastGeminiQuotaAttempt: Date?
  private var geminiTargetPID: pid_t?
  private var isGeminiQuotaRefreshing = false
  private var consecutiveRefreshFailures = 0
  private var observedAccountFingerprint: String?
  private static let resetRadarStorageKey = "codex-reset-radar-v1"
  private static let antigravityAppID = "com.google.antigravity"
  private static let geminiAppID = "com.google.GeminiMacOS"

  init(
    client: CodexAppServerClient = CodexAppServerClient(),
    sharedUsageStore: SharedUsageStore = SharedUsageStore(),
    sharedWidgetPreferencesStore: SharedWidgetPreferencesStore =
      SharedWidgetPreferencesStore(),
    localUsageServer: LocalUsageSnapshotServer = LocalUsageSnapshotServer(),
    displayLanguage: AppLanguage? = nil,
    languageDefaults: UserDefaults = .standard
  ) {
    self.client = client
    self.sharedUsageStore = sharedUsageStore
    self.sharedWidgetPreferencesStore = sharedWidgetPreferencesStore
    self.localUsageServer = localUsageServer
    self.languageDefaults = languageDefaults
    let initialLanguage =
      displayLanguage
      ?? AppLanguage.resolve(
        languageDefaults.string(forKey: AppLanguage.storageKey)
      )
    self.displayLanguage = initialLanguage
    languageTransition = LanguageTransitionState(current: initialLanguage)
    selectedSubscription = UsageSubscription.resolve(
      sharedWidgetPreferencesStore.load()?.subscriptionID
    )
  }

  deinit {
    nextRefresh?.cancel()
    localUsageServer.stop()
  }

  var menuBarText: String {
    if let snapshot {
      return "\(Int(snapshot.remainingPercent.rounded()))%"
    }
    return isRefreshing ? "…" : "--%"
  }

  /// The language that will be applied after the in-flight refresh finishes.
  /// The current display language remains unchanged until then.
  var pendingDisplayLanguage: AppLanguage? {
    languageTransition.pending
  }

  func selectSubscription(_ subscription: UsageSubscription) {
    guard subscription != selectedSubscription else {
      return
    }
    selectedSubscription = subscription
    snapshot = nil
    lastUpdated = nil
    errorMessage = nil
    restoreCachedSnapshot()
    persistWidgetPreferences()
    Task {
      await refresh()
    }
  }

  func planDisplayName(for language: AppLanguage) -> String {
    guard let plan = snapshot?.planType, !plan.isEmpty else {
      return language.text(.unknown)
    }
    if plan.lowercased() == "prolite" {
      return "Pro"
    }
    return plan.prefix(1).uppercased() + plan.dropFirst()
  }

  func resetDisplayText(for language: AppLanguage) -> String {
    language.resetDisplayText(snapshot?.resetsAt)
  }

  func lastUpdatedDisplayText(for language: AppLanguage) -> String {
    let updated = language.lastUpdatedDisplayText(lastUpdated)
    guard isShowingCachedQuota else { return updated }
    return language == .simplifiedChinese ? "缓存 · \(updated)" : "Cached · \(updated)"
  }

  var isShowingCachedQuota: Bool {
    guard let lastUpdated else { return false }
    return errorMessage != nil
      || !UsageRefreshPolicy.isFresh(updatedAt: lastUpdated, resets: resetDates, maxAge: 150)
  }

  func errorDisplayText(for language: AppLanguage) -> String? {
    errorMessage.map(language.localizedErrorMessage)
  }

  func launchAtLoginErrorText(for language: AppLanguage) -> String? {
    guard let launchAtLoginErrorDetails else {
      return nil
    }
    return
      "\(language.text(.launchAtLoginUpdateFailed)): "
      + launchAtLoginErrorDetails
  }

  func setDisplayLanguage(_ language: AppLanguage) {
    let result = languageTransition.request(
      language,
      whileRefreshing: isRefreshing
    )

    switch result {
    case .unchanged, .ignored:
      isLanguageSwitching = languageTransition.isWaitingForRefresh
    case .queued:
      isLanguageSwitching = true
    case .applied(let language):
      commitDisplayLanguage(language)
      isLanguageSwitching = false
    }
  }

  func activate() async {
    guard !activated else {
      return
    }
    activated = true
    observedAccountFingerprint = CredentialIdentity.currentFingerprint()
    restoreCachedSnapshot()
    if let data = languageDefaults.data(forKey: Self.resetRadarStorageKey) {
      resetRadar = try? JSONDecoder().decode(ResetRadarSnapshot.self, from: data)
    }
    localUsageServer.updateLanguage(displayLanguage.rawValue)
    if let snapshot, let lastUpdated {
      publishWidgetSnapshot(snapshot, updatedAt: lastUpdated)
    }
    localUsageServer.start()
    ensureLaunchAtLoginEnabled()
    await refresh()
  }

  func refreshIfStale(maxAge: TimeInterval = 60) async {
    let accountChanged = invalidateForAccountChangeIfNeeded()
    if !accountChanged, maxAge > 0, let lastUpdated,
      UsageRefreshPolicy.isFresh(updatedAt: lastUpdated, resets: resetDates, maxAge: maxAge)
    {
      scheduleSupplementaryRefreshes()
      return
    }
    if isRefreshing, maxAge <= 0 || accountChanged {
      recoveryRequested = true
      return
    }
    await refresh()
  }

  func refresh(forceRadar: Bool = false) async {
    _ = invalidateForAccountChangeIfNeeded()
    scheduleSupplementaryRefreshes(force: forceRadar)
    guard !isRefreshing else {
      return
    }

    nextRefresh?.cancel()
    nextRefresh = nil
    isRefreshing = true
    defer {
      isRefreshing = false
      applyPendingDisplayLanguageIfNeeded()
      if activated { scheduleNextRefresh() }
      recoveryRequested = false
    }

    do {
      let startingFingerprint = observedAccountFingerprint
      let fetchedSnapshot = try await client.fetchUsage()
      let fetchedFingerprint = CredentialIdentity.currentFingerprint()
      if (fetchedSnapshot.accountFingerprint ?? startingFingerprint) != fetchedFingerprint {
        throw CredentialIdentityError.accountChanged
      }
      observedAccountFingerprint = fetchedFingerprint
      let updatedAt = Date()
      snapshot = fetchedSnapshot
      lastUpdated = updatedAt
      errorMessage = nil
      consecutiveRefreshFailures = 0
      if let pendingLanguage = takePendingDisplayLanguage() {
        updateDisplayLanguageState(pendingLanguage)
      }
      publishWidgetSnapshot(fetchedSnapshot, updatedAt: updatedAt)
    } catch {
      consecutiveRefreshFailures = min(consecutiveRefreshFailures + 1, 3)
      if invalidateForAccountChangeIfNeeded() {
        recoveryRequested = true
      } else {
        errorMessage =
          (error as? LocalizedError)?.errorDescription
          ?? error.localizedDescription
      }
    }
  }

  private func scheduleSupplementaryRefreshes(force: Bool = false) {
    Task { [weak self] in
      await self?.refreshGeminiQuotaIfStale(force: force)
    }
    Task { [weak self] in
      await self?.refreshResetRadarIfStale(force: force)
    }
  }

  private func refreshGeminiQuotaIfStale(force: Bool = false) async {
    let applications = [Self.antigravityAppID, Self.geminiAppID].compactMap { identifier in
      NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        .first { !$0.isTerminated }
    }
    let application = applications.first
    if geminiTargetPID != application?.processIdentifier {
      geminiTargetPID = application?.processIdentifier
      lastGeminiQuotaAttempt = nil
      geminiQuota = nil
      geminiQuotaIsStale = false
      localUsageServer.updateGeminiQuota(nil)
    }
    guard !isGeminiQuotaRefreshing else {
      return
    }
    let now = Date()
    let interval: TimeInterval = application?.bundleIdentifier == Self.antigravityAppID ? 45 : 115
    if !force, let lastGeminiQuotaAttempt,
      (0..<interval).contains(now.timeIntervalSince(lastGeminiQuotaAttempt))
    {
      return
    }
    isGeminiQuotaRefreshing = true
    lastGeminiQuotaAttempt = now
    defer { isGeminiQuotaRefreshing = false }
    var result: GeminiQuotaSnapshot?
    for candidate in applications {
      if let bundle = candidate.bundleURL,
        let quota = try? await antigravityQuotaClient.fetch(antigravityBundle: bundle),
        !candidate.isTerminated
      {
        result = quota
        break
      }
    }
    if result == nil,
      let executable = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.geminiAppID)?
        .appendingPathComponent("Contents/Helpers/agy"),
      FileManager.default.isExecutableFile(atPath: executable.path)
    {
      result = try? await antigravityQuotaClient.fetchFromCLI(executable: executable)
    }
    guard application?.isTerminated != true, geminiTargetPID == application?.processIdentifier
    else {
      return
    }
    if let result {
      geminiQuota = result
      geminiQuotaIsStale = false
      localUsageServer.updateGeminiQuota(result)
    } else {
      geminiQuotaIsStale = geminiQuota != nil
      localUsageServer.updateGeminiQuota(nil)
    }
  }

  func refreshResetRadarIfStale(force: Bool = false) async {
    guard !isResetRadarRefreshing else { return }
    if !force, let lastResetRadarAttempt,
      (0..<300).contains(Date().timeIntervalSince(lastResetRadarAttempt))
    {
      return
    }
    isResetRadarRefreshing = true
    lastResetRadarAttempt = Date()
    defer { isResetRadarRefreshing = false }
    do {
      let radar = try await resetRadarClient.fetch()
      resetRadar = radar
      resetRadarError = nil
      if let data = try? JSONEncoder().encode(radar) {
        languageDefaults.set(data, forKey: Self.resetRadarStorageKey)
      }
    } catch {
      // Keep historical evidence. The UI hides forecast percentages when the
      // source cannot be checked, independently of the account's usage refresh.
      resetRadarError = error.localizedDescription
    }
  }

  func setLaunchAtLogin(_ enabled: Bool) {
    launchAtLoginErrorDetails = nil

    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
      languageDefaults.set(true, forKey: Self.launchAtLoginConfiguredKey)
    } catch {
      launchAtLoginErrorDetails = error.localizedDescription
    }

    refreshLaunchAtLoginStatus()
  }

  private func restoreCachedSnapshot() {
    guard let cached = sharedUsageStore.load(),
      UsageSubscription.resolve(cached.subscriptionID) == selectedSubscription
    else {
      return
    }
    guard let currentFingerprint = CredentialIdentity.currentFingerprint(),
      cached.accountFingerprint == currentFingerprint
    else {
      clearSharedQuotaCaches()
      return
    }

    snapshot = UsageSnapshot(
      usedPercent: cached.usedPercent,
      windowDurationMinutes: cached.windowDurationMinutes
        ?? (selectedSubscription.usesWeeklyWindow ? 7 * 24 * 60 : 0),
      resetsAt: cached.resetsAt,
      planType: cached.planType,
      limitName: cached.limitName,
      reachedLimitType: nil,
      additionalWindows: (cached.additionalWindows ?? []).map {
        UsageWindow(
          id: $0.id,
          label: $0.label,
          usedPercent: $0.usedPercent,
          windowDurationMinutes: $0.windowDurationMinutes,
          resetsAt: $0.resetsAt
        )
      },
      tokenUsage: TokenUsage(
        lifetimeTokens: cached.lifetimeTokens,
        peakDailyTokens: nil,
        currentStreakDays: nil,
        dailyBuckets: cached.dailyTokenUsage?.map {
          DailyTokenUsage(startDate: $0.startDate, tokens: $0.tokens)
        }
      ),
      accountFingerprint: cached.accountFingerprint,
      // Older disk caches may contain fields now excluded from the bridge.
      // A new, identity-checked response is required before sharing metadata.
      rateLimitsJSON: nil
    )
    lastUpdated = cached.updatedAt
  }

  @discardableResult
  private func invalidateForAccountChangeIfNeeded() -> Bool {
    let currentFingerprint = CredentialIdentity.currentFingerprint()
    guard currentFingerprint != observedAccountFingerprint else {
      return false
    }

    observedAccountFingerprint = currentFingerprint
    snapshot = nil
    lastUpdated = nil
    errorMessage = nil
    clearSharedQuotaCaches()
    return true
  }

  private func clearSharedQuotaCaches() {
    do {
      try sharedUsageStore.clear()
    } catch {
      fputs("Shared quota cache invalidation failed\n", stderr)
    }
    localUsageServer.invalidateSnapshot()
    WidgetCenter.shared.reloadTimelines(
      ofKind: SharedUsageConfiguration.widgetKind
    )
  }

  func loadDocumentationPreview(
    subscription: UsageSubscription = .codex
  ) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let previewDate = Date()
    let previewValues: [Int64] = [
      420_000, 760_000, 510_000, 1_240_000, 900_000, 1_520_000, 680_000,
    ]
    let dateFormatter = DateFormatter()
    dateFormatter.calendar = calendar
    dateFormatter.locale = Locale(identifier: "en_US_POSIX")
    dateFormatter.timeZone = calendar.timeZone
    dateFormatter.dateFormat = "yyyy-MM-dd"
    let previewBuckets = zip(-6...0, previewValues).compactMap {
      offset, tokens -> DailyTokenUsage? in
      guard
        let day = calendar.date(
          byAdding: .day,
          value: offset,
          to: previewDate
        )
      else { return nil }
      return DailyTokenUsage(
        startDate: dateFormatter.string(from: day),
        tokens: tokens
      )
    }

    selectedSubscription = subscription
    snapshot = UsageSnapshot(
      usedPercent: 64,
      windowDurationMinutes: 10_080,
      resetsAt: calendar.date(byAdding: .day, value: 3, to: previewDate),
      planType: "pro",
      limitName: "Codex",
      reachedLimitType: nil,
      tokenUsage: TokenUsage(
        lifetimeTokens: 12_485_920,
        peakDailyTokens: 1_840_000,
        currentStreakDays: 8,
        dailyBuckets: previewBuckets
      )
    )
    lastUpdated = previewDate
    resetRadar = ResetRadarSnapshot(
      events: [],
      forecast: GlobalResetForecast(
        updatedAt: previewDate, percent24h: 18, percent48h: 31, confidence: "low"),
      historyUpdatedAt: previewDate, fetchedAt: previewDate)
    geminiQuota = GeminiQuotaSnapshot(
      weekly: GeminiQuotaWindow(
        remainingPercent: 62, resetsAt: previewDate.addingTimeInterval(5 * 86_400)),
      fiveHour: GeminiQuotaWindow(
        remainingPercent: 91, resetsAt: previewDate.addingTimeInterval(102 * 60)),
      fetchedAt: previewDate
    )
    errorMessage = nil
    isRefreshing = false
  }

  private var resetDates: [Date] {
    guard let snapshot else { return [] }
    return ([snapshot.resetsAt] + snapshot.additionalWindows.map(\.resetsAt)).compactMap { $0 }
  }

  private func scheduleNextRefresh() {
    // Manual reads, wake and network recovery all replace the previous timer.
    // Coalesce recovery events during a failing request into a single retry.
    let delay =
      recoveryRequested && consecutiveRefreshFailures > 0
      ? 1 : UsageRefreshPolicy.delay(failures: consecutiveRefreshFailures, resets: resetDates)
    nextRefresh = Task { [weak self] in
      do {
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      } catch {
        return
      }
      guard !Task.isCancelled, let self else { return }
      self.nextRefresh = nil
      await self.refresh()
    }
  }

  private static let launchAtLoginConfiguredKey = "launch-at-login-configured-v1"

  func refreshLaunchAtLoginStatus() {
    let status = SMAppService.mainApp.status
    launchAtLoginRequiresApproval = status == .requiresApproval
    launchAtLoginEnabled = status == .enabled || status == .requiresApproval
  }

  func openLoginSettings() {
    SMAppService.openSystemSettingsLoginItems()
  }

  private func ensureLaunchAtLoginEnabled() {
    refreshLaunchAtLoginStatus()
    guard !languageDefaults.bool(forKey: Self.launchAtLoginConfiguredKey) else {
      return
    }
    // Register by default once. Later launches respect both the in-app toggle
    // and changes made in System Settings.
    if SMAppService.mainApp.status != .notRegistered {
      languageDefaults.set(true, forKey: Self.launchAtLoginConfiguredKey)
      return
    }

    do {
      try SMAppService.mainApp.register()
      languageDefaults.set(true, forKey: Self.launchAtLoginConfiguredKey)
      launchAtLoginErrorDetails = nil
    } catch {
      launchAtLoginErrorDetails = error.localizedDescription
    }
    refreshLaunchAtLoginStatus()
  }

  private func persistWidgetPreferences() {
    do {
      try sharedWidgetPreferencesStore.save(
        SharedWidgetPreferences(
          languageCode: displayLanguage.rawValue,
          subscriptionID: selectedSubscription.rawValue
        )
      )
    } catch {
      fputs("Widget preferences update failed: \(error)\n", stderr)
    }
  }

  private func applyPendingDisplayLanguageIfNeeded() {
    if let language = takePendingDisplayLanguage() {
      commitDisplayLanguage(language)
    }
  }

  private func takePendingDisplayLanguage() -> AppLanguage? {
    guard languageTransition.isWaitingForRefresh else {
      return nil
    }

    let result = languageTransition.finishRefreshing()
    isLanguageSwitching = languageTransition.isWaitingForRefresh
    if case .applied(let language) = result {
      return language
    }
    return nil
  }

  private func updateDisplayLanguageState(_ language: AppLanguage) {
    displayLanguage = language
    languageDefaults.set(language.rawValue, forKey: AppLanguage.storageKey)
    localUsageServer.updateLanguage(language.rawValue)
    persistWidgetPreferences()
  }

  private func commitDisplayLanguage(_ language: AppLanguage) {
    updateDisplayLanguageState(language)

    if let snapshot {
      publishWidgetSnapshot(
        snapshot,
        updatedAt: lastUpdated ?? Date()
      )
    } else {
      WidgetCenter.shared.reloadTimelines(
        ofKind: SharedUsageConfiguration.widgetKind
      )
    }
  }

  private func publishWidgetSnapshot(
    _ snapshot: UsageSnapshot,
    updatedAt: Date
  ) {
    let hasTrustedQuotaMetadata =
      snapshot.accountFingerprint != nil && snapshot.rateLimitsJSON != nil
    var sharedSnapshot = SharedUsageSnapshot(
      usedPercent: snapshot.usedPercent,
      resetsAt: snapshot.resetsAt,
      planType: snapshot.sharedPlanType,
      limitName: "codex",
      updatedAt: updatedAt,
      windowDurationMinutes: snapshot.windowDurationMinutes,
      languageCode: displayLanguage.rawValue,
      subscriptionID: selectedSubscription.rawValue,
      additionalWindows: snapshot.additionalWindows.map {
        SharedUsageWindow(
          id: "codex-\($0.windowDurationMinutes)-\($0.resetsAt?.timeIntervalSince1970 ?? 0)",
          label: "codex",
          usedPercent: $0.usedPercent,
          windowDurationMinutes: $0.windowDurationMinutes,
          resetsAt: $0.resetsAt
        )
      },
      dailyTokenUsage: snapshot.tokenUsage?.reportedDailyBuckets.map {
        recentDailyTokenUsage(from: $0, relativeTo: updatedAt)
      },
      lifetimeTokens: snapshot.tokenUsage?.lifetimeTokens,
      accountFingerprint: hasTrustedQuotaMetadata
        ? snapshot.accountFingerprint : nil,
      rateLimitsJSON: hasTrustedQuotaMetadata
        ? snapshot.rateLimitsJSON : nil,
      quotaSourceVersion: hasTrustedQuotaMetadata ? 1 : nil
    )

    if let encoded = try? JSONEncoder().encode(sharedSnapshot) {
      if encoded.count > LocalUsageSnapshotBridgeConfiguration.maximumPayloadSize {
        sharedSnapshot = sharedSnapshot.withoutQuotaMetadata()
      }
    } else {
      sharedSnapshot = sharedSnapshot.withoutQuotaMetadata()
    }

    localUsageServer.update(sharedSnapshot)
    // Display a verified cached reading without overwriting the last good
    // account binding while the app-server is offline.
    if snapshot.accountFingerprint != nil && snapshot.rateLimitsJSON == nil { return }
    do {
      try sharedUsageStore.save(sharedSnapshot)
    } catch {
      fputs("Widget snapshot update failed: \(error)\n", stderr)
    }
    WidgetCenter.shared.reloadTimelines(
      ofKind: SharedUsageConfiguration.widgetKind
    )
  }

  private func recentDailyTokenUsage(
    from buckets: [DailyTokenUsage],
    relativeTo date: Date
  ) -> [SharedDailyTokenUsage] {
    DailyTokenSeries.sevenDaysEnding(on: date, buckets: buckets).map { bucket in
      return SharedDailyTokenUsage(
        startDate: bucket.startDate,
        tokens: bucket.tokens
      )
    }
  }

}
