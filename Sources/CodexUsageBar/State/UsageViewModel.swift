import AppKit
import CodexUsageCore
import CodexUsageShared
import Combine
import ServiceManagement
import WidgetKit

@MainActor
final class UsageViewModel: ObservableObject {
  @Published private(set) var snapshot: UsageSnapshot?
  @Published private(set) var isRefreshing = false
  @Published private(set) var errorMessage: String?
  @Published private(set) var lastUpdated: Date?
  @Published private(set) var showingDiskCache = false
  @Published private(set) var launchAtLoginEnabled = false
  @Published private(set) var launchAtLoginRequiresApproval = false
  @Published private(set) var launchAtLoginErrorDetails: String?
  @Published private(set) var displayLanguage: AppLanguage
  @Published private(set) var isLanguageSwitching = false
  @Published private(set) var resetRadar: ResetRadarSnapshot?
  @Published private(set) var resetRadarError: String?
  @Published private(set) var geminiQuota: GeminiQuotaSnapshot?
  @Published private(set) var geminiSource: GeminiSource?
  @Published private(set) var geminiQuotaIsStale = false
  @Published private(set) var geminiAttempted = false
  @Published private(set) var isGeminiRefreshing = false
  @Published private(set) var isRadarRefreshing = false
  @Published private(set) var isCopying = false
  @Published private(set) var ledger = MonitorLedger()
  @Published private(set) var alertHistory: [AlertMessage] = []
  @Published private(set) var alertSettings: BudgetAlertSettings
  @Published private(set) var notificationsEnabled: Bool
  @Published private(set) var permissionPending = false
  @Published private(set) var notificationIssue = false
  @Published private(set) var storageIssue = false
  @Published private(set) var clock: MonitorClock
  @Published private(set) var menuStyle: MenuStyle
  @Published private(set) var radarEnabled: Bool
  @Published var page: MonitorPage = .overview
  @Published var selectedMeterID = ""
  @Published var notice: String?
  @Published var previewNow: Date?
  @Published private(set) var previewScenario = ""
  private let sources: QuotaSources
  private let simulatedSources: Bool
  private let resetRadarClient = ResetRadarClient()
  private let sharedUsageStore: SharedUsageStore
  private let sharedWidgetPreferencesStore: SharedWidgetPreferencesStore
  private let localUsageServer: LocalUsageSnapshotServer
  private let languageDefaults: UserDefaults
  private let alerts = MonitorAlerts()
  private var languageTransition: LanguageTransitionState
  private var activated = false
  private var isStopping = false
  private var codexTask: Task<Void, Never>?
  private var geminiTask: Task<Void, Never>?
  private var nextRefresh: Task<Void, Never>?
  private var nextGemini: Task<Void, Never>?
  private var nextRadar: Task<Void, Never>?
  private var nextBoundary: Task<Void, Never>?
  private var widgetReload: Task<Void, Never>?
  private var lastWidgetReload: Date?
  private var recoveryRequested = false
  private var geminiRecoveryRequested = false
  private var consecutiveRefreshFailures = 0
  private var geminiFailures = 0
  private var observedAccountFingerprint: String?
  private var codexLimits = ResetBoundaries()
  private var geminiLimits = ResetBoundaries()
  var codexHasMissingWindow: Bool { codexLimits.partial }
  private var radarGeneration = 0
  private var lastRadarAttempt: Date?
  private static let resetRadarStorageKey = "codex-reset-radar-v1"
  private static let launchAtLoginConfiguredKey = "launch-at-login-configured-v1"
  private let ledgerURL: URL?
  private let isFixture: Bool

  init(
    client: CodexAppServerClient = CodexAppServerClient(),
    sharedUsageStore: SharedUsageStore = SharedUsageStore(),
    sharedWidgetPreferencesStore: SharedWidgetPreferencesStore = SharedWidgetPreferencesStore(),
    localUsageServer: LocalUsageSnapshotServer = LocalUsageSnapshotServer(),
    displayLanguage: AppLanguage? = nil,
    languageDefaults: UserDefaults = .standard,
    ledgerURL: URL? = nil, fixture: Bool = false, sources: QuotaSources? = nil
  ) {
    self.sources = sources ?? .live(client: client)
    self.simulatedSources = sources != nil && fixture
    self.sharedUsageStore = sharedUsageStore
    self.sharedWidgetPreferencesStore = sharedWidgetPreferencesStore
    self.localUsageServer = localUsageServer
    self.languageDefaults = languageDefaults
    self.isFixture = fixture
    self.ledgerURL =
      ledgerURL
      ?? FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
      ).first?.appendingPathComponent("Codex Monitor/usage-ledger-v1.json")
    let initial =
      displayLanguage
      ?? AppLanguage.resolve(languageDefaults.string(forKey: AppLanguage.storageKey))
    self.displayLanguage = initial
    languageTransition = LanguageTransitionState(current: initial)
    clock =
      MonitorClock(rawValue: languageDefaults.string(forKey: "monitor-clock") ?? "") ?? .singapore
    menuStyle = MenuStyle(rawValue: languageDefaults.string(forKey: "status-style") ?? "") ?? .dual
    radarEnabled = languageDefaults.object(forKey: "radar-enabled") as? Bool ?? true
    notificationsEnabled = languageDefaults.bool(forKey: "notifications-enabled")
    alertSettings =
      languageDefaults.data(forKey: "budget-alerts")
      .flatMap { try? JSONDecoder().decode(BudgetAlertSettings.self, from: $0) } ?? .init()
    if !(1...50).contains(alertSettings.lowQuotaThreshold) { alertSettings.lowQuotaThreshold = 10 }
  }

  deinit {
    nextRefresh?.cancel()
    nextGemini?.cancel()
    nextRadar?.cancel()
    nextBoundary?.cancel()
    widgetReload?.cancel()
    localUsageServer.stop()
  }

  func shutdown() {
    isStopping = true
    for task in [
      nextRefresh, nextGemini, nextRadar, nextBoundary, widgetReload, codexTask, geminiTask,
    ] {
      task?.cancel()
    }
    localUsageServer.stop()
    if activated { persistLedger() }
  }

  var now: Date { previewNow ?? Date() }
  var isPreview: Bool { isFixture || previewNow != nil }
  var pendingDisplayLanguage: AppLanguage? { languageTransition.pending }
  var isShowingCachedQuota: Bool { showingDiskCache || errorMessage != nil }
  var cards: ResetCards? {
    ResetCards.parse(snapshot, updated: lastUpdated, cached: isShowingCachedQuota, now: now)
  }

  var codexMeters: [QuotaMeter] {
    guard let snapshot else { return [] }
    let cached = isShowingCachedQuota
    var result = [
      QuotaMeter(
        .codex, minutes: snapshot.windowDurationMinutes,
        remaining: snapshot.remainingPercent, observedAt: lastUpdated,
        resetsAt: snapshot.resetsAt, cached: cached)
    ]
    for w in snapshot.additionalWindows {
      let meter = QuotaMeter(
        .codex, minutes: w.windowDurationMinutes,
        remaining: w.remainingPercent, observedAt: lastUpdated,
        resetsAt: w.resetsAt, cached: cached)
      if !result.contains(where: { $0.id == meter.id }) { result.append(meter) }
    }
    return result
  }

  var geminiMeters: [QuotaMeter] { QuotaMeter.gemini(geminiQuota, cached: geminiQuotaIsStale) }
  var allMeters: [QuotaMeter] { codexMeters + geminiMeters }
  var selectedMeter: QuotaMeter? {
    if !selectedMeterID.isEmpty { return allMeters.first { $0.id == selectedMeterID } }
    return allMeters.first { $0.current(at: now) != nil } ?? allMeters.first
  }

  private static func after(
    _ seconds: TimeInterval, _ work: @escaping @MainActor () async -> Void
  ) -> Task<Void, Never> {
    Task {
      do { try await Task.sleep(nanoseconds: UInt64(max(0.05, min(seconds, 86_400)) * 1e9)) } catch
      { return }
      guard !Task.isCancelled else { return }
      await work()
    }
  }

  func activate() async {
    guard !activated, !isPreview, !isStopping else { return }
    activated = true
    observedAccountFingerprint = sources.fingerprint()
    ledger.bind(.codex, to: observedAccountFingerprint)
    if let ledgerURL, let fingerprint = observedAccountFingerprint {
      do { try ledger.restore(from: ledgerURL, fingerprint: fingerprint) } catch {
        storageIssue = true
      }
    }
    restoreCachedSnapshot()
    if let data = languageDefaults.data(forKey: Self.resetRadarStorageKey) {
      resetRadar = try? JSONDecoder().decode(ResetRadarSnapshot.self, from: data)
    }
    publishPreferences()
    if let snapshot, let lastUpdated { publish(snapshot, at: lastUpdated, cached: true) }
    localUsageServer.start()
    ensureLaunchAtLoginEnabled()
    if notificationsEnabled {
      Task { [weak self] in
        guard let self else { return }
        let available = await self.alerts.enable(ask: false)
        self.notificationIssue = !available
      }
    }
    Task { [weak self] in await self?.refreshResetRadarIfStale() }
    await refresh()
  }

  /// Wake/network/user refreshes join active work. Each service owns its timer,
  /// so a blocked CLI can never delay the other provider's next observation.
  func refreshIfStale(maxAge: TimeInterval = 60) async {
    guard activated || simulatedSources, !isStopping else { return }
    let changed = invalidateForAccountChangeIfNeeded()
    let current = now
    objectWillChange.send()
    let force = maxAge <= 0
    let readCodex =
      force || changed || isShowingCachedQuota || codexMeters.isEmpty
      || codexMeters.contains { $0.current(at: current) == nil }
      || (lastUpdated.map { current.timeIntervalSince($0) >= maxAge } ?? true)
    let readGemini =
      force || geminiQuotaIsStale || geminiQuota == nil
      || geminiMeters.contains { $0.remaining != nil && $0.current(at: current) == nil }
      || (geminiQuota.map {
        current.timeIntervalSince($0.fetchedAt) >= (geminiSource?.usesCLI == true ? 115 : maxAge)
      } ?? true)
    if (changed || force) && codexTask != nil { recoveryRequested = true }
    if force && geminiTask != nil { geminiRecoveryRequested = true }
    if readCodex { Task { [weak self] in await self?.refreshCodex() } }
    if readGemini { Task { [weak self] in await self?.refreshGemini() } }
    if force { Task { [weak self] in await self?.refreshResetRadarIfStale() } }
    scheduleBoundary()
  }

  func refresh(forceRadar: Bool = false) async {
    guard !isStopping, !isPreview || simulatedSources else { return }
    if forceRadar { Task { [weak self] in await self?.refreshResetRadarIfStale(force: true) } }
    async let gemini: Void = refreshGemini()
    await refreshCodex()
    await gemini
  }

  func refreshCodex() async {
    guard !isStopping, !isPreview || simulatedSources else { return }
    if let codexTask {
      await codexTask.value
      return
    }
    nextRefresh?.cancel()
    isRefreshing = true
    let task = Task { [weak self] in
      guard let self else { return }
      await self.readCodex()
      self.codexTask = nil
      self.isRefreshing = false
      self.applyPendingDisplayLanguageIfNeeded()
      self.scheduleCodex()
    }
    codexTask = task
    await task.value
  }

  private func readCodex() async {
    _ = invalidateForAccountChangeIfNeeded()
    do {
      let starting = observedAccountFingerprint
      let reading = try await sources.readCodex()
      guard !isStopping, !Task.isCancelled else { return }
      let current = sources.fingerprint()
      guard (reading.accountFingerprint ?? starting) == current else {
        throw CredentialIdentityError.accountChanged
      }
      if observedAccountFingerprint != current { _ = invalidateForAccountChangeIfNeeded() }
      guard observedAccountFingerprint == current else {
        throw CredentialIdentityError.accountChanged
      }
      receiveCodex(reading, at: reading.observedAt ?? Date())
    } catch {
      guard !isStopping, !Task.isCancelled else { return }
      if invalidateForAccountChangeIfNeeded() { recoveryRequested = true }
      failCodex(error)
    }
  }

  func receiveCodex(_ input: UsageSnapshot, at time: Date) {
    if let fingerprint = input.accountFingerprint, ledger.identity(.codex) != fingerprint {
      alertHistory.removeAll { $0.id.hasPrefix("quota-Codex-") }
      ledger.bind(.codex, to: fingerprint)
    }
    codexLimits.begin(input.accountFingerprint ?? observedAccountFingerprint)
    let reading = codexLimits.codex(input, ledger: ledger, at: time)
    snapshot = reading
    lastUpdated = time
    errorMessage = nil
    showingDiskCache = false
    consecutiveRefreshFailures = 0
    let verified = reading.accountFingerprint != nil && reading.rateLimitsJSON != nil
    ingest(
      .codex, meters: verified ? codexMeters.filter(codexLimits.confirmed) : [],
      cardExpiry: cards?.expiry)
    if !isPreview { publish(reading, at: time, cached: false) }
  }

  func failCodex(_ error: Error) {
    consecutiveRefreshFailures = min(3, consecutiveRefreshFailures + 1)
    errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    ingest(.codex, meters: [])
    if !isPreview, let snapshot, let lastUpdated {
      publish(snapshot, at: lastUpdated, cached: true)
    }
  }

  private func scheduleCodex() {
    guard activated, !isStopping else { return }
    let times = codexMeters.compactMap(\.resetsAt) + [cards?.expiry].compactMap { $0 }
    let delay =
      recoveryRequested && consecutiveRefreshFailures > 0
      ? 1
      : ProviderPolicy.delay(failures: consecutiveRefreshFailures, resets: times, normal: 60)
    recoveryRequested = false
    nextRefresh = Self.after(delay) { [weak self] in await self?.refreshCodex() }
    scheduleBoundary()
  }

  func refreshGemini() async {
    guard !isStopping, !isPreview || simulatedSources else { return }
    if let geminiTask {
      await geminiTask.value
      return
    }
    nextGemini?.cancel()
    isGeminiRefreshing = true
    let task = Task { [weak self] in
      guard let self else { return }
      let result = await self.sources.readGemini()
      self.geminiTask = nil
      self.isGeminiRefreshing = false
      guard !self.isStopping, !Task.isCancelled else { return }
      self.receiveGemini(result)
      self.scheduleGemini()
    }
    geminiTask = task
    await task.value
  }

  func receiveGemini(_ result: GeminiObservation?) {
    geminiAttempted = true
    if let result {
      // An unidentifiable hub is display-only. Giving it a new budget
      // monitor on every refresh would repeat one-time low quota alerts.
      let generation = result.source.supportsHistory ? result.source.generation : nil
      if generation != ledger.identity(.gemini) {
        alertHistory.removeAll { $0.id.hasPrefix("quota-Gemini-") }
      }
      if ledger.bind(.gemini, to: generation) {
        notice = displayLanguage.choose(
          "Gemini 来源已变化，原计划已结束", "Gemini source changed. Monitoring stopped.")
      }
      geminiSource = result.source
      geminiLimits.begin(result.source.generation)
      geminiQuota = geminiLimits.gemini(result.quota)
      geminiQuotaIsStale = false
      geminiFailures = 0
    } else {
      geminiFailures = min(3, geminiFailures + 1)
      geminiQuotaIsStale = true
    }
    ingest(.gemini, meters: geminiMeters.filter(geminiLimits.confirmed))
    guard !isPreview else { return }
    localUsageServer.updateGeminiQuota(result == nil ? nil : geminiQuota)
    requestWidgetRefresh()
  }

  private func scheduleGemini() {
    guard activated, !isStopping else { return }
    let interval: TimeInterval = geminiSource?.usesCLI == true ? 105 : 60
    let delay =
      geminiRecoveryRequested && geminiFailures > 0
      ? 1
      : ProviderPolicy.delay(
        failures: geminiFailures,
        resets: geminiMeters.compactMap(\.resetsAt), normal: interval)
    geminiRecoveryRequested = false
    nextGemini = Self.after(delay) { [weak self] in await self?.refreshGemini() }
    scheduleBoundary()
  }

  // Timer for data that ages without a model change (sleep, missing reply).
  // Re-evaluate the status item at the boundary rather than ticking every second.
  private func scheduleBoundary() {
    nextBoundary?.cancel()
    guard activated, !isStopping else { return }
    let time = Date()
    var deadlines = allMeters.flatMap { $0.deadlines(after: time) }
    let target = ledger.planReport(at: time)?.plan?.targetAt
    let radarExpiry = radarEnabled ? resetRadar?.forecast.updatedAt.addingTimeInterval(1800.1) : nil
    deadlines += [target, cards?.expiry, radarExpiry].compactMap { $0 }.filter { $0 > time }
    guard let nearest = deadlines.min() else { return }
    nextBoundary = Self.after(nearest.timeIntervalSince(time) + 0.04) { [weak self] in
      guard let self else { return }
      self.objectWillChange.send()
      self.scheduleBoundary()
    }
  }

  func setRadar(_ enabled: Bool) {
    radarGeneration &+= 1
    radarEnabled = enabled
    remember(enabled, for: "radar-enabled")
    nextRadar?.cancel()
    if enabled { Task { [weak self] in await self?.refreshResetRadarIfStale(force: true) } }
  }

  func refreshResetRadarIfStale(force: Bool = false) async {
    guard radarEnabled, !isRadarRefreshing, !isStopping, !isPreview else { return }
    if !force, let lastRadarAttempt, (0..<300).contains(Date().timeIntervalSince(lastRadarAttempt))
    {
      return
    }
    let generation = radarGeneration
    isRadarRefreshing = true
    lastRadarAttempt = Date()
    nextRadar?.cancel()
    defer {
      isRadarRefreshing = false
      if activated, radarEnabled, !isStopping {
        nextRadar = Self.after(generation == radarGeneration ? 300 : 1) { [weak self] in
          await self?.refreshResetRadarIfStale(force: true)
        }
      }
    }
    do {
      let radar = try await resetRadarClient.fetch()
      guard generation == radarGeneration, radarEnabled, !isStopping else { return }
      resetRadar = radar
      resetRadarError = nil
      scheduleBoundary()
      if let data = try? JSONEncoder().encode(radar) {
        remember(data, for: Self.resetRadarStorageKey)
      }
    } catch {
      if generation == radarGeneration { resetRadarError = "unavailable" }
    }
  }

  private func ingest(_ service: QuotaProvider, meters: [QuotaMeter], cardExpiry: Date? = nil) {
    var settings = alertSettings
    if !notificationsEnabled { settings.enabled = [] }
    let update = ledger.ingest(
      service, values: meters, at: now,
      settings: settings, cardExpiry: cardExpiry)
    if service == .codex, update.changed { persistLedger() }
    guard notificationsEnabled, !update.events.isEmpty else { return }
    let batch = AlertMessage.make(events: update.events, language: displayLanguage, clock: clock)
    alertHistory = Array((batch + alertHistory).prefix(12))
    if !isPreview, !notificationIssue, !batch.isEmpty {
      alerts.post(batch) { [weak self] in self?.notificationIssue = true }
    }
  }

  private func persistLedger() {
    guard !isPreview, let ledgerURL else { return }
    do {
      try ledger.save(to: ledgerURL)
      storageIssue = false
    } catch { storageIssue = true }
  }

  func startPlan(meter: QuotaMeter, target: Date, reserve: Double, mode: BudgetPlanMode) {
    guard allMeters.contains(meter),
      ledger.start(
        for: meter, at: now, target: target,
        reserve: reserve, mode: mode)
    else {
      notice = displayLanguage.choose("读数或截止时间已变化，请重新核对", "Recheck the reading and deadline.")
      return
    }
    notice = nil
    if meter.provider == .codex { persistLedger() }
    scheduleBoundary()
  }

  func stopPlan() {
    let save = ledger.plan?.key.service == QuotaProvider.codex.rawValue
    ledger.stop()
    if save { persistLedger() }
    notice = nil
    scheduleBoundary()
  }

  func resetGeminiSession() {
    guard !isGeminiRefreshing else { return }
    let ended = ledger.bind(.gemini, to: nil)
    geminiLimits = ResetBoundaries()
    alertHistory.removeAll { $0.id.hasPrefix("quota-Gemini-") }
    geminiQuota = nil
    geminiSource = nil
    geminiQuotaIsStale = false
    geminiAttempted = false
    if ended { notice = displayLanguage.choose("Gemini 原计划已结束", "Gemini plan ended") }
    guard !isPreview else { return }
    localUsageServer.updateGeminiQuota(nil)
    requestWidgetRefresh(immediate: true)
    Task { [weak self] in await self?.refreshGemini() }
  }

  func setNotifications(_ enabled: Bool) {
    guard !permissionPending else { return }
    if !enabled || isPreview {
      notificationsEnabled = enabled
      notificationIssue = false
      remember(enabled, for: "notifications-enabled")
      return
    }
    permissionPending = true
    Task {
      let allowed = await alerts.enable(ask: true)
      notificationIssue = !allowed
      notificationsEnabled = allowed
      remember(allowed, for: "notifications-enabled")
      permissionPending = false
    }
  }

  func setAlertSettings(_ settings: BudgetAlertSettings) {
    alertSettings = settings
    if let data = try? JSONEncoder().encode(settings) { remember(data, for: "budget-alerts") }
  }

  func setClock(_ value: MonitorClock) {
    clock = value
    remember(value.rawValue, for: "monitor-clock")
    publishPreferences()
    if let snapshot, let lastUpdated, !isPreview {
      publish(snapshot, at: lastUpdated, cached: isShowingCachedQuota)
    }
    requestWidgetRefresh(immediate: true)
  }

  func setMenuStyle(_ value: MenuStyle) {
    menuStyle = value
    remember(value.rawValue, for: "status-style")
  }

  private func remember(_ value: Any, for key: String) {
    if !isPreview { languageDefaults.set(value, forKey: key) }
  }

  func setDisplayLanguage(_ language: AppLanguage) {
    let result = languageTransition.request(language, whileRefreshing: isRefreshing)
    switch result {
    case .unchanged, .ignored, .queued:
      isLanguageSwitching = languageTransition.isWaitingForRefresh
    case .applied(let language):
      commitDisplayLanguage(language)
    }
  }

  private func applyPendingDisplayLanguageIfNeeded() {
    let result = languageTransition.finishRefreshing()
    isLanguageSwitching = languageTransition.isWaitingForRefresh
    if case .applied(let language) = result { commitDisplayLanguage(language) }
  }

  private func commitDisplayLanguage(_ language: AppLanguage) {
    displayLanguage = language
    isLanguageSwitching = false
    remember(language.rawValue, for: AppLanguage.storageKey)
    publishPreferences()
    if let snapshot, let lastUpdated, !isPreview {
      publish(snapshot, at: lastUpdated, cached: isShowingCachedQuota)
    }
    requestWidgetRefresh(immediate: true)
  }

  private func publishPreferences() {
    guard !isPreview else { return }
    localUsageServer.updateLanguage(displayLanguage.rawValue, usesLocalTime: clock == .local)
    let value = SharedWidgetPreferences(
      languageCode: displayLanguage.rawValue, subscriptionID: "codex", clock: clock,
      monitorID: localUsageServer.monitorID)
    if sharedWidgetPreferencesStore.load() != value {
      try? sharedWidgetPreferencesStore.save(value)
    }
  }

  private func restoreCachedSnapshot() {
    guard let cached = sharedUsageStore.load() else { return }
    guard let observedAccountFingerprint, cached.accountFingerprint == observedAccountFingerprint,
      cached.subscriptionID == nil || cached.subscriptionID == "codex",
      (0...100).contains(cached.usedPercent), cached.windowDurationMinutes ?? 1 > 0
    else {
      clearSharedQuotaCaches()
      return
    }
    snapshot = UsageSnapshot(
      usedPercent: cached.usedPercent,
      windowDurationMinutes: cached.windowDurationMinutes ?? 10_080,
      resetsAt: cached.resetsAt, planType: cached.planType, limitName: "codex",
      reachedLimitType: nil,
      additionalWindows: (cached.additionalWindows ?? []).map {
        UsageWindow(
          id: $0.id, label: "codex", usedPercent: $0.usedPercent,
          windowDurationMinutes: $0.windowDurationMinutes, resetsAt: $0.resetsAt)
      },
      tokenUsage: TokenUsage(
        lifetimeTokens: cached.lifetimeTokens, peakDailyTokens: nil, currentStreakDays: nil,
        dailyBuckets: cached.reportedDailyTokenUsage?.map {
          DailyTokenUsage(startDate: $0.startDate, tokens: $0.tokens)
        }
      ),
      accountFingerprint: observedAccountFingerprint, rateLimitsJSON: nil,
      observedAt: cached.updatedAt)
    codexLimits.begin(observedAccountFingerprint)
    if let snapshot { _ = codexLimits.codex(snapshot, ledger: ledger, at: cached.updatedAt) }
    lastUpdated = cached.updatedAt
    showingDiskCache = true
  }

  @discardableResult
  private func invalidateForAccountChangeIfNeeded() -> Bool {
    let current = sources.fingerprint()
    guard current != observedAccountFingerprint else { return false }
    observedAccountFingerprint = current
    codexLimits = ResetBoundaries()
    snapshot = nil
    lastUpdated = nil
    errorMessage = nil
    showingDiskCache = false
    consecutiveRefreshFailures = 0
    alertHistory.removeAll { $0.id.hasPrefix("quota-Codex-") }
    if ledger.bind(.codex, to: current) {
      notice = displayLanguage.choose("Codex 账号已变更，原计划已结束", "Account changed. Monitoring stopped.")
    }
    persistLedger()
    clearSharedQuotaCaches()
    return true
  }

  private func clearSharedQuotaCaches() {
    guard !isPreview else { return }
    try? sharedUsageStore.clear()
    localUsageServer.invalidateSnapshot()
    requestWidgetRefresh(immediate: true)
  }

  private func publish(_ snapshot: UsageSnapshot, at time: Date, cached: Bool) {
    guard !isPreview else { return }
    let type = snapshot.sharedPlanType
    let trusted = !cached && snapshot.accountFingerprint != nil && snapshot.rateLimitsJSON != nil
    let reportedDailyBuckets = snapshot.tokenUsage?.reportedDailyBuckets
    let shared = SharedUsageSnapshot(
      usedPercent: snapshot.usedPercent, resetsAt: snapshot.resetsAt, planType: type,
      limitName: "codex", updatedAt: time, windowDurationMinutes: snapshot.windowDurationMinutes,
      languageCode: displayLanguage.rawValue, subscriptionID: "codex",
      additionalWindows: snapshot.additionalWindows.map {
        SharedUsageWindow(
          id: "codex-\($0.windowDurationMinutes)-\($0.resetsAt?.timeIntervalSince1970 ?? 0)",
          label: "codex", usedPercent: $0.usedPercent,
          windowDurationMinutes: $0.windowDurationMinutes, resetsAt: $0.resetsAt)
      },
      dailyTokenUsage: reportedDailyBuckets.map {
        DailyTokenSeries.sevenDaysEnding(on: time, buckets: $0, timeZone: clock.zone).map {
          SharedDailyTokenUsage(startDate: $0.startDate, tokens: $0.tokens)
        }
      },
      dailyTokenUsageVersion: reportedDailyBuckets.map { _ in
        SharedUsageSnapshot.reportedDailyTokenUsageVersion
      },
      lifetimeTokens: snapshot.tokenUsage?.lifetimeTokens,
      accountFingerprint: trusted ? snapshot.accountFingerprint : nil,
      rateLimitsJSON: trusted ? snapshot.rateLimitsJSON : nil,
      quotaSourceVersion: trusted ? 1 : nil, isCached: trusted ? nil : true
    )
    // Display-only responses cannot displace a verified cache on disk.
    localUsageServer.update(shared)
    if trusted { try? sharedUsageStore.save(shared) }
    requestWidgetRefresh()
  }

  private func requestWidgetRefresh(immediate: Bool = false) {
    guard activated, !isStopping, !isPreview else { return }
    if immediate {
      widgetReload?.cancel()
      widgetReload = nil
    }
    guard widgetReload == nil else { return }
    let elapsed = lastWidgetReload.map { Date().timeIntervalSince($0) } ?? 60
    let delay = immediate || elapsed < 0 ? 0.05 : max(0.4, 45 - elapsed)
    widgetReload = Self.after(delay) { [weak self] in
      guard let self, !self.isStopping else { return }
      self.widgetReload = nil
      self.lastWidgetReload = Date()
      WidgetCenter.shared.reloadTimelines(ofKind: SharedUsageConfiguration.widgetKind)
    }
  }

  func copyHandoff() async {
    guard !isCopying, !isPreview else { return }
    isCopying = true
    defer { isCopying = false }
    await refresh()
    guard !isStopping else { return }
    _ = invalidateForAccountChangeIfNeeded()
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    let ok = pasteboard.setString(handoffText(at: Date()), forType: .string)
    notice =
      ok
      ? displayLanguage.choose("交接摘要已复制", "Handoff copied")
      : displayLanguage.choose("无法写入剪贴板", "Clipboard unavailable")
  }
  func setLaunchAtLogin(_ enabled: Bool) {
    guard !isPreview else { return }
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

  // Deterministic sample data used only by the offline documentation renderer.
  func loadDocumentationPreview(
    subscription: UsageSubscription = .codex, scenario: String = "overview",
    language: AppLanguage? = nil
  ) {
    let end = Date(timeIntervalSince1970: 1_799_815_200)
    return loadPreview(at: end, scenario: scenario, language: language)
  }

  func loadPreview(at end: Date, scenario: String, language: AppLanguage?) {
    previewNow = end
    previewScenario = scenario
    codexLimits = ResetBoundaries()
    geminiLimits = ResetBoundaries()
    displayLanguage = language ?? displayLanguage
    languageTransition = LanguageTransitionState(current: displayLanguage)
    ledger = MonitorLedger()
    clock = .singapore
    let weekly = end.addingTimeInterval(3 * 86400 + 4400)
    let card = end.addingTimeInterval(19 * 3600)
    let source = GeminiSource(name: "Antigravity", generation: "preview", usesCLI: false)
    let hasCodex = scenario != "gemini-only" && scenario != "empty"
    let hasGemini = scenario != "codex-only" && scenario != "empty"
    let shortOnly = scenario == "short-only"
    let daily = DailyTokenSeries.sevenDayKeys(endingOn: end, timeZone: clock.zone)
    let bucketSamples = zip(
      daily, [420_000, 760_000, 510_000, 1_240_000, 930_000, 1_520_000, 680_000]
    )
    .map { DailyTokenUsage(startDate: $0, tokens: Int64($1)) }
    let first = ["empty", "collecting"].contains(scenario) ? 0 : 60
    notificationsEnabled = false
    for step in stride(from: first, through: 0, by: -1) {
      let sample = end.addingTimeInterval(-Double(step * 180) - 12)
      previewNow = sample
      if hasCodex {
        let used = 38.0 - (step <= 20 ? Double(step) * 0.8 : 16 + Double(step - 20) * 0.4)
        let reset = scenario == "reset" ? end.addingTimeInterval(-3) : weekly
        let quarter = UsageWindow(
          id: "demo", label: "codex", usedPercent: 21,
          windowDurationMinutes: 300, resetsAt: end.addingTimeInterval(7400))
        let snapshot = UsageSnapshot(
          usedPercent: scenario == "zero" ? 100 : used.rounded(),
          windowDurationMinutes: shortOnly ? 300 : 10080,
          resetsAt: shortOnly ? quarter.resetsAt : reset, planType: "pro", limitName: "Codex",
          reachedLimitType: nil, additionalWindows: scenario == "four" ? [quarter] : [],
          tokenUsage: TokenUsage(
            lifetimeTokens: 12_485_920, peakDailyTokens: nil,
            currentStreakDays: nil, dailyBuckets: bucketSamples),
          accountFingerprint: "preview",
          rateLimitsJSON:
            "{\"rateLimitResetCredits\":{\"availableCount\":2,\"detailsComplete\":true,\"nextExpiresAt\":\(card.timeIntervalSince1970)}}",
          observedAt: sample)
        receiveCodex(snapshot, at: sample)
      }
      if hasGemini {
        let quota = GeminiQuotaSnapshot(
          weekly: GeminiQuotaWindow(
            remainingPercent: 8.6 + Double(step) / 7, resetsAt: end.addingTimeInterval(84600)),
          fiveHour: scenario == "partial"
            ? nil
            : GeminiQuotaWindow(
              remainingPercent: 86 + Double(step) / 8,
              resetsAt: end.addingTimeInterval(scenario == "reset" ? -3 : 13360)),
          fetchedAt: sample.addingTimeInterval(-4))
        receiveGemini(GeminiObservation(source: source, quota: quota))
      }
      if step == 12 && ["budget", "plan", "pace"].contains(scenario), let meter = codexMeters.first
      {
        startPlan(
          meter: meter, target: end.addingTimeInterval(8 * 3600), reserve: 15, mode: .reserve)
      }
    }
    previewNow = end
    if !hasCodex || scenario == "offline" { failCodex(CocoaError(.fileReadUnknown)) }
    if !hasGemini || scenario == "offline" { receiveGemini(nil) }
    resetRadar = ResetRadarSnapshot(
      events: [],
      forecast: GlobalResetForecast(
        updatedAt: end, percent24h: 18, percent48h: 31, confidence: "low"),
      historyUpdatedAt: end, fetchedAt: end)
    notificationsEnabled = scenario == "alerts"
    launchAtLoginEnabled = true
    page =
      MonitorPage(rawValue: scenario)
      ?? (scenario == "form" ? .budget : scenario == "collecting" ? .trends : .overview)
  }
}

// One provider identity at a time. A reply may omit a reset date, including
// just as the previous cycle ends. Retain the last explicit cutoff for display
// expiry only. Do not project a budget from an imputed cycle, or copy a balance.
private struct ResetBoundaries {
  private var identity: String?
  private var known: [Int: Date] = [:]
  private var present = Set<Int>()
  private var inferred = Set<Int>()
  private var expected = Set<Int>()

  private func slot(_ minutes: Int) -> Int { (8640...11520).contains(minutes) ? 10080 : minutes }

  mutating func begin(_ id: String?) {
    if identity != id {
      self = Self()
      identity = id
    }
    present.removeAll()
    inferred.removeAll()
  }

  var partial: Bool { !expected.isSubset(of: present) }

  mutating func resolve(_ minutes: Int, _ supplied: Date?, prior: @autoclosure () -> Date? = nil)
    -> Date?
  {
    let key = slot(minutes)
    present.insert(key)
    if key == 300 || key == 10080 { expected.insert(key) }
    if let supplied {
      if known.count >= 4, known[key] == nil,
        let other = known.keys.first(where: { !expected.contains($0) })
      {
        known[other] = nil
      }
      known[key] = supplied
      return supplied
    }
    guard let cutoff = known[key] ?? prior() else { return nil }
    inferred.insert(key)
    return cutoff
  }

  func confirmed(_ meter: QuotaMeter) -> Bool { !inferred.contains(slot(meter.minutes)) }

  mutating func codex(_ value: UsageSnapshot, ledger: MonitorLedger, at time: Date) -> UsageSnapshot
  {
    func previous(_ duration: Int) -> Date? {
      let sample = QuotaMeter(
        .codex, minutes: duration, remaining: nil, observedAt: nil, resetsAt: nil)
      return ledger.report(for: sample, at: time)?.latest?.resetsAt
    }
    let duration = value.windowDurationMinutes
    let primary = resolve(duration, value.resetsAt, prior: previous(duration))
    let additional = value.additionalWindows.map { item in
      let minutes = item.windowDurationMinutes
      return UsageWindow(
        id: item.id, label: item.label, usedPercent: item.usedPercent,
        windowDurationMinutes: minutes,
        resetsAt: resolve(minutes, item.resetsAt, prior: previous(minutes)))
    }
    guard !inferred.isEmpty else { return value }

    // The sidebar reads a second, normalized copy of these exact two windows.
    // Keep both encodings behind the same boundary; never forward an unbounded
    // raw value if a future producer changes its shape.
    var encoded: String?
    if let data = value.rateLimitsJSON?.data(using: .utf8),
      var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      var group = fields["rateLimits"] as? [String: Any]
    {
      var complete = true
      for (name, minutes, reset) in [
        ("primary", duration, primary),
        ("secondary", additional.first?.windowDurationMinutes ?? 0, additional.first?.resetsAt),
      ] {
        guard let reset, inferred.contains(slot(minutes)) else { continue }
        guard var window = group[name] as? [String: Any],
          window["windowDurationMins"] as? Int == minutes
        else {
          complete = false
          break
        }
        window["resetsAt"] = reset.timeIntervalSince1970
        group[name] = window
      }
      fields["rateLimits"] = group
      if complete,
        let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
      {
        encoded = String(data: data, encoding: .utf8)
      }
    }
    return UsageSnapshot(
      usedPercent: value.usedPercent, windowDurationMinutes: duration,
      resetsAt: primary, planType: value.planType, limitName: value.limitName,
      reachedLimitType: value.reachedLimitType, additionalWindows: additional,
      tokenUsage: value.tokenUsage, accountFingerprint: value.accountFingerprint,
      rateLimitsJSON: encoded, observedAt: value.observedAt)
  }

  mutating func gemini(_ value: GeminiQuotaSnapshot) -> GeminiQuotaSnapshot {
    let week = value.weekly.map {
      GeminiQuotaWindow(
        remainingPercent: $0.remainingPercent,
        resetsAt: resolve(10080, $0.resetsAt))
    }
    let short = value.fiveHour.map {
      GeminiQuotaWindow(
        remainingPercent: $0.remainingPercent,
        resetsAt: resolve(300, $0.resetsAt))
    }
    return GeminiQuotaSnapshot(weekly: week, fiveHour: short, fetchedAt: value.fetchedAt)
  }
}
