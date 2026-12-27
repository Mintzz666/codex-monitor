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
  private var displayedWeeks: WeeklyMenuValues?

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
    let time = viewModel.now
    let text: String
    if viewModel.menuStyle == .dual {
      let values = viewModel.weeklyMenuValues(at: time)
      if displayedWeeks != values {
        button.title = ""
        button.imagePosition = .imageOnly
        button.image = WeeklyStatusArtwork.image(
          codex: values.codex, gemini: values.gemini, codexMark: Self.statusImage)
        displayedWeeks = values
      }
      text = values.accessibilityText(viewModel.displayLanguage)
    } else {
      if displayedWeeks != nil {
        button.imagePosition = .imageLeading
        button.image = Self.statusImage
        displayedWeeks = nil
      }
      text = viewModel.menuBarText(at: time)
      button.title = " \(text)"
    }
    let status = viewModel.handoffText(at: time)
    button.toolTip = status
    button.appearsDisabled = !viewModel.allMeters.contains { $0.current(at: time) != nil }
    button.setAccessibilityLabel(
      viewModel.displayLanguage.text(.menuBarAccessibility)
    )
    button.setAccessibilityValue("\(text) · \(status)")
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

@MainActor
enum WeeklyStatusArtwork {
  static func image(codex: String, gemini: String, codexMark: NSImage) -> NSImage {
    let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    let first = NSAttributedString(string: codex, attributes: attributes)
    let second = NSAttributedString(string: gemini, attributes: attributes)
    let firstX: CGFloat = 20
    let starX = firstX + ceil(first.size().width) + 10
    let secondX = starX + 18
    let size = NSSize(width: secondX + ceil(second.size().width), height: 18)
    let image = NSImage(size: size, flipped: false) { _ in
      codexMark.draw(in: NSRect(x: 0, y: 1, width: 16, height: 16))
      let x = starX
      let y: CGFloat = 2
      let side: CGFloat = 14
      let mid = side / 2
      let path = NSBezierPath()
      func point(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint { NSPoint(x: x + dx, y: y + dy) }
      path.move(to: point(mid, side))
      path.curve(
        to: point(side, mid), controlPoint1: point(7.8, 9.8), controlPoint2: point(9.8, 7.8))
      path.curve(to: point(mid, 0), controlPoint1: point(9.8, 6.2), controlPoint2: point(7.8, 4.2))
      path.curve(to: point(0, mid), controlPoint1: point(6.2, 4.2), controlPoint2: point(4.2, 6.2))
      path.curve(
        to: point(mid, side), controlPoint1: point(4.2, 7.8), controlPoint2: point(6.2, 9.8))
      path.close()
      NSColor.black.setFill()
      path.fill()
      let yText = floor((size.height - first.size().height) / 2)
      first.draw(at: NSPoint(x: firstX, y: yText))
      second.draw(at: NSPoint(x: secondX, y: yText))
      return true
    }
    image.isTemplate = true
    return image
  }
}

private struct PopoverHeightKey: PreferenceKey {
  static var defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
