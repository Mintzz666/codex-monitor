import AppKit
import CodexUsageShared
import Combine
import SwiftUI

@MainActor
final class StatusBarController: NSObject {
  private let viewModel: UsageViewModel
  private let badgeIntegrationModel: BadgeIntegrationViewModel
  private let statusItem: NSStatusItem
  private let popover = NSPopover()
  private var measuredHeight: CGFloat = 0
  private var cancellables = Set<AnyCancellable>()

  init(viewModel: UsageViewModel, badgeIntegrationModel: BadgeIntegrationViewModel) {
    self.viewModel = viewModel
    self.badgeIntegrationModel = badgeIntegrationModel
    statusItem = NSStatusBar.system.statusItem(
      withLength: NSStatusItem.variableLength
    )
    super.init()

    configurePopover()
    configureStatusButton()
    observeUsage()
    updateStatusButton()
  }

  deinit {
    NSStatusBar.system.removeStatusItem(statusItem)
  }

  private func configurePopover() {
    let scrollableContent = ScrollView(.vertical) {
      menuContent.fixedSize(horizontal: false, vertical: true)
        .background(
          GeometryReader { proxy in
            Color.clear.preference(key: PopoverHeightKey.self, value: proxy.size.height)
          })
    }
    .onPreferenceChange(PopoverHeightKey.self) { [weak self] height in
      Task { @MainActor in
        guard let self, height > 0 else { return }
        self.measuredHeight = height
        if self.popover.isShown { self.resizePopoverToFitContent() }
      }
    }
    .frame(width: UsageMenuView.width)
    let controller = NSHostingController(rootView: scrollableContent)
    controller.sizingOptions = []
    popover.contentViewController = controller
    popover.behavior = .transient
    popover.animates = true
  }

  private var menuContent: some View {
    UsageMenuView(
      viewModel: viewModel,
      badgeIntegrationModel: badgeIntegrationModel,
      language: Binding(
        get: { self.viewModel.displayLanguage },
        set: { self.viewModel.setDisplayLanguage($0) }
      )
    )
  }

  private func resizePopoverToFitContent() {
    if measuredHeight <= 0 {
      let measurement = NSHostingView(
        rootView: menuContent.fixedSize(horizontal: false, vertical: true))
      measuredHeight = measurement.fittingSize.height
    }
    let availableHeight =
      statusItem.button?.window?.screen?.visibleFrame.height
      ?? NSScreen.main?.visibleFrame.height ?? 900
    let contentHeight = ceil(measuredHeight)
    let height = min(contentHeight, max(240, availableHeight - 40))
    let size = NSSize(width: UsageMenuView.width, height: height)
    if size != popover.contentSize { popover.contentSize = size }
  }

  private func configureStatusButton() {
    guard let button = statusItem.button else { return }
    button.target = self
    button.action = #selector(togglePopover)
    button.sendAction(on: [.leftMouseUp])
    button.image = Self.statusImage
    button.imagePosition = .imageLeading
    button.imageScaling = .scaleNone
    button.font = .monospacedDigitSystemFont(
      ofSize: NSFont.systemFontSize,
      weight: .regular
    )
  }

  private func observeUsage() {
    viewModel.objectWillChange
      .merge(with: badgeIntegrationModel.objectWillChange)
      .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
      .sink { [weak self] in
        guard let self else { return }
        self.updateStatusButton()
      }
      .store(in: &cancellables)
  }

  private func updateStatusButton() {
    guard let button = statusItem.button else { return }
    button.title = " \(viewModel.menuBarText)"
    let status = viewModel.handoffText(at: viewModel.now)
    button.toolTip = status
    button.appearsDisabled = !viewModel.allMeters.contains { $0.current(at: viewModel.now) != nil }
    button.setAccessibilityLabel(
      viewModel.displayLanguage.text(.menuBarAccessibility)
    )
    button.setAccessibilityValue("\(viewModel.menuBarText) · \(status)")
  }

  @objc private func togglePopover() {
    guard let button = statusItem.button else { return }
    if popover.isShown {
      popover.performClose(nil)
    } else {
      viewModel.notice = nil
      viewModel.refreshLaunchAtLoginStatus()
      if viewModel.page == .preferences { badgeIntegrationModel.refresh() }
      Task { await viewModel.refreshIfStale() }
      resizePopoverToFitContent()
      popover.show(
        relativeTo: button.bounds,
        of: button,
        preferredEdge: .minY
      )
      popover.contentViewController?.view.window?.makeKey()
    }
  }

  private static let statusImage: NSImage = {
    let image =
      Bundle.main.url(
        forResource: "OfficialCodexMenuTemplate",
        withExtension: "png"
      ).flatMap(NSImage.init(contentsOf:))
      ?? NSImage(
        systemSymbolName: "terminal",
        accessibilityDescription: nil
      )
      ?? NSImage()
    image.size = NSSize(width: 16, height: 16)
    image.isTemplate = true
    return image
  }()
}

private struct PopoverHeightKey: PreferenceKey {
  static var defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
