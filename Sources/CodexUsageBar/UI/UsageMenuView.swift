import AppKit
import CodexUsageCore
import CodexUsageShared
import SwiftUI

struct UsageMenuView: View {
  static let width: CGFloat = 372
  static let releaseURL = URL(string: "https://github.com/Mintzz666/codex-monitor/releases/latest")!
  static let version =
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    ?? ProcessInfo.processInfo.environment["CODEX_USAGE_BAR_DOCUMENTATION_VERSION"] ?? "1.8.0"

  @ObservedObject var viewModel: UsageViewModel
  @ObservedObject var badgeIntegrationModel: BadgeIntegrationViewModel
  @Binding var language: AppLanguage
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      if viewModel.page.primary {
        segmented
      }
      if let notice = viewModel.notice {
        HStack {
          Text(notice).font(.caption).fixedSize(horizontal: false, vertical: true)
          Spacer()
          iconButton("xmark", language.choose("关闭", "Dismiss")) { viewModel.notice = nil }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
      }
      switch viewModel.page {
      case .overview: overview
      case .trends: TrendsPane(model: viewModel)
      case .budget: BudgetPane(model: viewModel)
      case .preferences: preferences
      case .alerts: alerts
      case .radar: radar
      }
      footer
    }
    .padding(.horizontal, 15)
    .padding(.vertical, 14)
    .frame(width: Self.width, alignment: .topLeading)
    .environment(\.locale, language.locale)
    .environment(\.timeZone, viewModel.clock.zone)
    .environment(\.calendar, viewModel.clock.calendar)
  }

  private var header: some View {
    HStack(spacing: 7) {
      if viewModel.page.primary {
        Text("Codex Monitor")
          .font(.system(size: 16, weight: .bold))
          .accessibilityAddTraits(.isHeader)
      } else {
        iconButton("chevron.left", language.choose("返回", "Back")) { viewModel.page = .overview }
        Text(viewModel.page.title(language)).font(.headline).accessibilityAddTraits(.isHeader)
      }
      Text(viewModel.clock.label(language))
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(.secondary.opacity(0.11), in: Capsule())
      Spacer(minLength: 2)
      if viewModel.isRefreshing || viewModel.isGeminiRefreshing {
        ProgressView().controlSize(.small).frame(width: 23, height: 22)
          .accessibilityLabel(language.text(.refreshing))
      } else {
        iconButton("arrow.clockwise", language.text(.refreshNow)) {
          Task { await viewModel.refresh() }
        }.keyboardShortcut("r").accessibilityIdentifier("refresh-quotas")
      }
      iconButton(
        viewModel.notificationsEnabled ? "bell.badge" : "bell", MonitorPage.alerts.title(language)
      ) {
        viewModel.page = viewModel.page == .alerts ? .overview : .alerts
      }
      .accessibilityIdentifier("show-alerts")
      iconButton("gearshape", MonitorPage.preferences.title(language)) {
        if viewModel.page == .preferences {
          viewModel.page = .overview
          return
        }
        viewModel.page = .preferences
        if !viewModel.isPreview { badgeIntegrationModel.refresh() }
      }
      .keyboardShortcut(",").accessibilityIdentifier("show-settings")
    }
  }

  private var segmented: some View {
    HStack(spacing: 2) {
      ForEach([MonitorPage.overview, .trends, .budget], id: \.self) { page in
        let active = viewModel.page == page
        Button {
          viewModel.page = page
          viewModel.notice = nil
        } label: {
          Text(page.title(language))
            .font(.system(size: 12, weight: active ? .semibold : .medium))
            .foregroundStyle(active ? Color.primary : .secondary)
            .frame(maxWidth: .infinity, minHeight: 25)
            .background {
              if active {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                  .fill(scheme == .light ? Color.white : Color.white.opacity(0.16))
                  .shadow(color: .black.opacity(0.09), radius: 1, y: 1)
              }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("page-" + page.rawValue)
      }
    }
    .padding(3)
    .background(
      .secondary.opacity(0.115), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
  }

  private var overview: some View {
    VStack(alignment: .leading, spacing: 10) {
      service(.codex, meters: viewModel.codexMeters)
      service(.gemini, meters: viewModel.geminiMeters)
      if let plan = viewModel.ledger.plan,
        let progress = viewModel.ledger.planReport(at: viewModel.now)?.plan
      {
        Button {
          viewModel.page = .budget
        } label: {
          HStack(spacing: 8) {
            Image(systemName: "timer").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
              Text(plan.meterLabel(language) + " · " + progress.status.title(language))
                .font(.system(size: 12, weight: .semibold))
              Text(planHint(plan, progress))
                .font(.caption).foregroundStyle(
                  progress.risk == .pacingTooFast ? Color.orange : Color.secondary)
            }
            Spacer()
            chevron
          }.monitorPanel()
        }.buttonStyle(.plain)
      }
      Button {
        viewModel.page = .radar
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "ticket").foregroundStyle(.secondary)
          Text(cardSummary).lineLimit(1).minimumScaleFactor(0.8)
          Spacer(minLength: 2)
          Text(MonitorPage.radar.title(language)).foregroundStyle(.secondary)
          chevron
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 4).padding(.top, 1)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityIdentifier("show-radar")
      if !viewModel.isPreview,
        badgeIntegrationModel.report != nil || badgeIntegrationModel.lastCommandError != nil,
        !badgeIntegrationModel.isHealthy, !badgeIntegrationModel.isWorking
      {
        appearanceSection
      }
    }
  }

  private var cardSummary: String {
    guard let cards = viewModel.cards else {
      return language.choose("重置卡 · 待核实", "Reset cards · unavailable")
    }
    let count = language.choose("重置卡  \(cards.count) 张", "Reset cards  \(cards.count)")
    if let expiry = cards.expiry, expiry.timeIntervalSince(viewModel.now) <= 86_400 {
      return count + language.choose(" · 即将到期", " · expiring")
    }
    return count
  }

  private func planHint(_ plan: BudgetPlan, _ progress: BudgetPlanProgress) -> String {
    let finish = viewModel.clock.stamp(progress.targetAt, relativeTo: viewModel.now)
    let reserve = QuotaFormat.percent(plan.reservePercent)
    if progress.risk == .pacingTooFast {
      return language.choose(
        "消耗偏快 · \(finish) 前保留 \(reserve)", "High pace · keep \(reserve) until \(finish)")
    }
    return language.choose("目标 \(finish) · 保留 \(reserve)", "Target \(finish) · reserve \(reserve)")
  }

  private func service(_ provider: QuotaProvider, meters: [QuotaMeter]) -> some View {
    let codex = provider == .codex
    let date = codex ? viewModel.lastUpdated : viewModel.geminiQuota?.fetchedAt
    let pending = codex ? viewModel.isRefreshing : viewModel.isGeminiRefreshing
    let cached = codex ? viewModel.isShowingCachedQuota : viewModel.geminiQuotaIsStale
    let source = codex ? "app-server" : viewModel.geminiSource?.name
    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: codex ? "terminal.fill" : "sparkles")
          .font(.system(size: codex ? 14 : 16, weight: .semibold))
          .foregroundStyle(codex ? Color.primary : MonitorPalette.gemini)
        Text(provider.rawValue).font(.system(size: 14, weight: .semibold))
        if let source {
          Text(source).font(.system(size: 10)).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        Spacer(minLength: 2)
        if let date {
          let old =
            cached || SharedUsageSnapshot.isStale(updatedAt: date, relativeTo: viewModel.now)
          Text(
            (old ? language.choose("上次 ", "Last ") : "")
              + viewModel.clock.stamp(date, relativeTo: viewModel.now, seconds: true)
          )
          .font(.system(size: 10, weight: .medium).monospacedDigit())
          .foregroundStyle(old ? Color.orange : .secondary)
          .help(language.choose("本机收到额度的时间", "Time observed on this Mac"))
        }
      }
      if meters.isEmpty {
        HStack {
          Text(emptyMessage(provider, pending: pending)).font(.caption)
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Spacer()
          retry(provider, disabled: pending)
        }
      } else {
        ForEach(meters) { meter in
          MeterLine(meter: meter, now: viewModel.now, clock: viewModel.clock, language: language)
        }
        if cached {
          HStack {
            Text(language.choose("本次读取失败，记录不参与估算", "Read failed. Estimates paused."))
              .foregroundStyle(.secondary).font(.caption)
            Spacer(minLength: 4)
            retry(provider, disabled: pending)
          }
        } else if codex && viewModel.snapshot?.accountFingerprint == nil {
          Text(language.choose("账号未核实，仅显示本次读数", "Account not verified. Display only."))
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }.monitorPanel()
  }

  private func emptyMessage(_ provider: QuotaProvider, pending: Bool) -> String {
    if pending { return language.choose("正在获取额度…", "Reading quota…") }
    if provider == .gemini {
      return language.choose(
        "未读到额度，请检查 Google 客户端登录状态", "Check your sign-in in Antigravity or Gemini.")
    }
    let error = viewModel.errorMessage ?? ""
    if error.contains("未登录") || error.contains("sign in") {
      return language.choose("请在 Codex 登录后重试", "Sign in to Codex and retry.")
    }
    return language.choose("暂未读到额度，请核对客户端与网络", "No reading. Check Codex and your connection.")
  }

  private func retry(_ provider: QuotaProvider, disabled: Bool) -> some View {
    Button(language.choose("重试", "Retry")) {
      Task {
        if provider == .codex {
          await viewModel.refreshCodex()
        } else {
          await viewModel.refreshGemini()
        }
      }
    }.controlSize(.small).disabled(disabled)
  }

  private var footer: some View {
    VStack(spacing: 10) {
      Divider()
      HStack(spacing: 10) {
        Text(language.choose("账号共享 · 本机观测", "Account totals · local readings"))
          .font(.system(size: 11))
          .lineLimit(1).minimumScaleFactor(0.8)
          .foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Button {
          Task { await viewModel.copyHandoff() }
        } label: {
          Label(
            viewModel.isCopying
              ? language.choose("正在核对", "Checking")
              : language.choose("交接摘要", "Handoff"), systemImage: "doc.on.doc")
        }
        .buttonStyle(.plain).disabled(viewModel.isCopying)
        .help(
          language.choose("重新读取两份额度并复制脱敏摘要", "Refresh both accounts and copy a sanitized summary")
        )
        .accessibilityIdentifier("copy-handoff")
        Button {
          NSApplication.shared.terminate(nil)
        } label: {
          Image(systemName: "power").frame(width: 18, height: 18)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .keyboardShortcut("q").help(language.text(.quit)).accessibilityLabel(language.text(.quit))
      }.font(.system(size: 11, weight: .medium))
    }
  }

  private var chevron: some View {
    Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(
      .tertiary)
  }

  private func iconButton(_ icon: String, _ label: String, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(width: 23, height: 22)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).help(label).accessibilityLabel(label)
  }
}
