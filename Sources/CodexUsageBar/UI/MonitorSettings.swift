import CodexUsageCore
import CodexUsageShared
import SwiftUI

extension UsageMenuView {
  @ViewBuilder
  var appearanceSection: some View {
    if #available(macOS 14.0, *) {
      SettingsAppearanceSection(model: badgeIntegrationModel, language: $language)
    } else {
      WindowAppearanceSection(model: badgeIntegrationModel, language: $language)
    }
  }

  private func switchRow(_ title: String, binding: Binding<Bool>) -> some View {
    HStack {
      Text(title)
      Spacer()
      Text(binding.wrappedValue ? language.choose("开", "On") : language.choose("关", "Off"))
        .foregroundStyle(.secondary).font(.caption)
      Toggle(title, isOn: binding).labelsHidden().toggleStyle(.switch).controlSize(.small)
    }
  }

  var preferences: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 12) {
        preference(language.choose("菜单栏", "Menu bar")) {
          Picker("", selection: Binding(get: { viewModel.menuStyle }, set: viewModel.setMenuStyle))
          {
            ForEach(MenuStyle.allCases, id: \.self) { style in
              Text(style.title(language)).tag(style)
            }
          }.accessibilityIdentifier("menu-style")
        }
        Text(statusExplanation).noteText()
        preference(language.choose("时间", "Time")) {
          Picker("", selection: Binding(get: { viewModel.clock }, set: viewModel.setClock)) {
            Text(language.choose("新加坡", "Singapore")).tag(MonitorClock.singapore)
            Text(language.choose("跟随系统", "System")).tag(MonitorClock.local)
          }.accessibilityIdentifier("monitor-clock")
        }
        preference(language.choose("语言", "Language")) {
          Picker("", selection: $language) {
            Text("中文").tag(AppLanguage.simplifiedChinese)
            Text("English").tag(AppLanguage.english)
          }.disabled(viewModel.isLanguageSwitching)
        }
        Divider()
        switchRow(
          language.text(.launchAtLogin),
          binding: Binding(
            get: { viewModel.launchAtLoginEnabled }, set: viewModel.setLaunchAtLogin))
        if viewModel.launchAtLoginRequiresApproval {
          Button(language.choose("在系统设置中批准登录项", "Approve in System Settings")) {
            viewModel.openLoginSettings()
          }.controlSize(.small)
        }
        if let error = viewModel.launchAtLoginErrorDetails {
          Text(error).noteText().lineLimit(3)
        }
      }.monitorPanel()

      VStack(alignment: .leading, spacing: 10) {
        appearanceSection
        Divider()
        Button {
          viewModel.page = .alerts
        } label: {
          HStack {
            Text(MonitorPage.alerts.title(language))
            Spacer()
            Text(
              viewModel.notificationsEnabled
                ? language.choose("已开启", "On") : language.choose("关闭", "Off")
            )
            .foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
        Divider()
        GeminiSessionControl(model: viewModel)
      }.monitorPanel()
      if viewModel.storageIssue {
        Text(language.choose("本机记录暂时无法保存，退出后可能丢失。", "Local history may be lost on quit."))
          .noteText()
      }
      HStack {
        Text(language.choose("趋势只保留近 3 小时的本机观测。", "Trends use the last 3 hours on this Mac."))
          .noteText()
        Spacer()
        Link("v\(Self.version) ↗", destination: Self.releaseURL).font(.caption)
      }.padding(.horizontal, 3)
    }
  }

  private func preference<C: View>(_ title: String, @ViewBuilder controls: () -> C) -> some View {
    HStack {
      Text(title).frame(width: 76, alignment: .leading)
      controls().pickerStyle(.segmented).labelsHidden().controlSize(.small)
        .accessibilityLabel(title)
    }
  }

  private var statusExplanation: String {
    switch viewModel.menuStyle {
    case .minimal:
      return language.choose("仅显示 Codex 余量最低的窗口。", "Shows the lowest Codex balance.")
    case .dual:
      return language.choose(
        "依次显示 Codex 和 Gemini 的周剩余额度。缺少有效周数据时显示 —。",
        "Codex and Gemini show weekly balances, in that order. A dash means no current weekly reading."
      )
    case .monitor:
      return language.choose(
        "跟随预算窗口，显示余额及近期每小时消耗的百分点。", "Follows your budget with balance and recent pace in pp/h.")
    }
  }

  var alerts: some View {
    VStack(alignment: .leading, spacing: 11) {
      VStack(alignment: .leading, spacing: 9) {
        switchRow(
          language.choose("发送系统通知", "System notifications"),
          binding: Binding(
            get: { viewModel.notificationsEnabled }, set: viewModel.setNotifications)
        )
        .disabled(viewModel.permissionPending)
        .accessibilityIdentifier("notify")
        Text(
          language.choose(
            "同类提醒按窗口去重。只提醒，不会操作任务、切换账号或使用重置卡。",
            "Repeated events are suppressed. Alerts never change tasks, accounts or reset cards.")
        )
        .noteText()
        if viewModel.notificationIssue {
          Text(
            language.choose(
              "系统通知不可用，请在系统设置中允许通知后重新开启。",
              "Allow notifications in System Settings, then enable again.")
          )
          .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
      }.monitorPanel()
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Text(language.choose("低余额阈值", "Low quota threshold"))
          Spacer()
          Text(QuotaFormat.percent(viewModel.alertSettings.lowQuotaThreshold)).monospacedDigit()
          Stepper(
            language.choose("阈值", "Threshold"),
            value: Binding(
              get: { viewModel.alertSettings.lowQuotaThreshold },
              set: { value in
                var options = viewModel.alertSettings
                options.lowQuotaThreshold = value
                viewModel.setAlertSettings(options)
              }), in: 1...50, step: 1
          ).labelsHidden().controlSize(.small)
        }
        Divider()
        ForEach(BudgetAlertKind.allCases, id: \.self) { kind in
          Toggle(
            kind.title(language),
            isOn: Binding(
              get: { viewModel.alertSettings.enabled.contains(kind) },
              set: { enabled in
                var options = viewModel.alertSettings
                if enabled { options.enabled.insert(kind) } else { options.enabled.remove(kind) }
                viewModel.setAlertSettings(options)
              })
          ).toggleStyle(.checkbox).controlSize(.small)
        }
      }.monitorPanel()
      if !viewModel.alertHistory.isEmpty {
        Text(language.choose("本次运行的最近提醒", "Recent alerts this session")).font(.headline)
        ForEach(Array(viewModel.alertHistory.prefix(4).enumerated()), id: \.offset) { _, message in
          HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
              Text(message.headline).font(.caption.weight(.medium))
              Text(message.detail).noteText()
            }
            Spacer()
            Text(viewModel.clock.stamp(message.date, relativeTo: viewModel.now)).noteText()
          }
        }
      }
    }
  }

  var radar: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Label(language.choose("Codex 重置卡", "Codex reset cards"), systemImage: "ticket")
            .font(.headline)
          Spacer()
          Text(viewModel.cards.map { String($0.count) } ?? "—")
            .font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        if let cards = viewModel.cards {
          if let expiry = cards.expiry {
            let date = viewModel.clock.format(expiry, "M/d HH:mm")
            Text(language.choose("最近到期时间  \(date)", "Next expiry  \(date)")).noteText()
          } else if cards.count > 0 {
            Text(language.choose("暂未读到到期时间", "Expiry unavailable")).noteText()
          }
          if !cards.complete {
            Text(language.choose("卡片明细可能不全", "Card details may be incomplete")).noteText()
          }
        } else {
          Text(language.choose("当前没有可核实的重置卡信息", "No verified reset card information")).noteText()
        }
      }.monitorPanel()

      VStack(alignment: .leading, spacing: 12) {
        switchRow(
          language.choose("社区重置预测", "Community reset forecast"),
          binding: Binding(
            get: { viewModel.radarEnabled }, set: viewModel.setRadar)
        )
        .accessibilityIdentifier("radar-enabled")
        if viewModel.radarEnabled {
          let forecast = viewModel.resetRadar?.forecast
          let current =
            viewModel.resetRadarError == nil && forecast?.isFresh(at: viewModel.now) == true
          HStack(spacing: 14) {
            probability(24, current ? forecast?.percent24h : nil)
            Divider().frame(height: 40)
            probability(48, current ? forecast?.percent48h : nil)
          }
          HStack {
            if current, let forecast {
              Text(
                confidence(forecast.confidence) + " · "
                  + viewModel.clock.stamp(forecast.updatedAt, relativeTo: viewModel.now)
              )
              .noteText()
            } else {
              Text(language.choose("等待最新预测", "Awaiting update")).noteText()
            }
            Spacer(minLength: 1)
            Button(language.text(.refreshNow)) {
              Task { await viewModel.refreshResetRadarIfStale(force: true) }
            }.controlSize(.small).disabled(viewModel.isRadarRefreshing)
          }
          if let items = viewModel.resetRadar?.events, !items.isEmpty {
            Divider()
            Text(language.choose("近期公开记录", "Recent public reports")).font(
              .caption.weight(.semibold))
            ForEach(items.sorted(by: { $0.confirmedAt > $1.confirmedAt }).prefix(3)) { event in
              Link(
                viewModel.clock.format(event.confirmedAt, "yyyy/M/d HH:mm") + " ↗",
                destination: event.sourceURL
              ).font(.caption)
            }
          }
        }
        Text(
          language.choose(
            "来自社区的实验性预测，不代表账号重置，也不参与预算计算。",
            "Experimental estimates. Personal resets and budgets use only account readings.")
        ).noteText()
        Link("codex-reset.com ↗", destination: ResetRadarClient.sourceURL).font(.caption)
      }.monitorPanel()
    }
  }

  private func probability(_ hours: Int, _ value: Double?) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(language.choose("未来 \(hours) 小时", "Next \(hours) hours")).noteText()
      Text(QuotaFormat.percent(value)).font(.system(size: 22, weight: .semibold, design: .rounded))
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func confidence(_ raw: String) -> String {
    switch raw.lowercased() {
    case "high": return language.choose("高置信度", "High confidence")
    case "medium", "moderate": return language.choose("中等置信度", "Moderate confidence")
    default: return language.choose("低置信度", "Low confidence")
    }
  }
}

private struct GeminiSessionControl: View {
  @ObservedObject var model: UsageViewModel
  @ViewState private var confirming = false
  var body: some View {
    let l = model.displayLanguage
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(l.choose("Gemini 本次记录", "Gemini session"))
        Spacer()
        Button(l.choose("清空并重读", "Clear and retry")) { confirming = true }
          .disabled(model.isGeminiRefreshing)
          .controlSize(.small)
      }
      Text(
        l.choose(
          "同一客户端内切换 Google 账号后，请清空记录，避免混算。",
          "Clear readings after switching Google accounts in the same client.")
      ).noteText()
      if confirming {
        Text(l.choose("这也会结束当前 Gemini 预算。", "This also ends any active Gemini budget.")).font(
          .caption)
        HStack {
          Button(l.choose("取消", "Cancel")) { confirming = false }
          Button(l.choose("确认清空", "Confirm"), role: .destructive) {
            model.resetGeminiSession()
            confirming = false
          }.disabled(model.isGeminiRefreshing)
        }.controlSize(.small)
      }
    }
  }
}
private struct AppearanceIntegrationRow: View {
  @ObservedObject var model: BadgeIntegrationViewModel
  @Binding var language: AppLanguage
  let onOpen: () -> Void

  var body: some View {
    Button(action: onOpen) {
      HStack(spacing: 8) {
        Image(systemName: model.isHealthy ? "circle.fill" : "circle.dashed")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(model.isHealthy ? Color.green : Color.orange)
        Text(language == .simplifiedChinese ? "ChatGPT 外观增强" : "ChatGPT appearance")
          .font(.caption.weight(.medium))
        Spacer(minLength: 4)
        if model.isWorking {
          ProgressView().controlSize(.mini)
        } else {
          Text(model.summary(for: language))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Image(systemName: "chevron.right")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(.tertiary)
      }
      .contentShape(Rectangle())
      .padding(.vertical, 3)
    }
    .buttonStyle(.plain)
    .help(
      language == .simplifiedChinese
        ? "查看连接状态并管理外观增强" : "Check connection and manage the appearance add-on"
    )
    .accessibilityLabel(
      language == .simplifiedChinese
        ? "ChatGPT 外观增强，\(model.summary(for: language))"
        : "ChatGPT appearance, \(model.summary(for: language))")
  }
}

@available(macOS 14.0, *)
private struct SettingsAppearanceSection: View {
  @ObservedObject var model: BadgeIntegrationViewModel
  @Binding var language: AppLanguage
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    AppearanceIntegrationRow(model: model, language: $language) {
      openSettings()
    }
  }
}

private struct WindowAppearanceSection: View {
  @ObservedObject var model: BadgeIntegrationViewModel
  @Binding var language: AppLanguage
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    AppearanceIntegrationRow(model: model, language: $language) {
      openWindow(id: "badge-integration")
    }
  }
}
