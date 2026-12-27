import AppKit
import CodexUsageShared
import SwiftUI

@MainActor
enum DocumentationSnapshot {
  static func render(
    viewModel: UsageViewModel,
    language: AppLanguage,
    to path: String
  ) throws {
    let dark = ProcessInfo.processInfo.environment["MONITOR_PREVIEW_SCHEME"] == "dark"
    let content = UsageMenuView(
      viewModel: viewModel,
      badgeIntegrationModel: BadgeIntegrationViewModel(),
      language: .constant(language)
    )
    .background(Color(nsColor: .windowBackgroundColor))
    .environment(\.colorScheme, dark ? .dark : .light)
    .fixedSize(horizontal: false, vertical: true)
    let pngData = try capture(content, dark: dark)
    let outputURL = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(
      at: outputURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try pngData.write(to: outputURL, options: .atomic)
  }

  /// Render real AppKit controls and SwiftUI in a window that is never shown
  /// or made key. ImageRenderer alone omits AppKit-backed segmented controls.
  static func capture<V: View>(_ content: V, dark: Bool) throws -> Data {
    let view = NSHostingView(rootView: content)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: UsageMenuView.width, height: 400),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.appearance = window.appearance
    window.contentView = view
    defer { window.contentView = nil }
    let size = view.fittingSize
    guard size.width > 0, size.width < 4096, size.height > 0, size.height < 4096 else {
      throw DocumentationSnapshotError.renderFailed
    }
    window.setContentSize(NSSize(width: ceil(size.width), height: ceil(size.height)))
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let rect = view.bounds
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(ceil(rect.width * 2)),
        pixelsHigh: Int(ceil(rect.height * 2)),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
    else { throw DocumentationSnapshotError.renderFailed }
    bitmap.size = rect.size
    view.cacheDisplay(in: rect, to: bitmap)
    guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
      throw DocumentationSnapshotError.encodingFailed
    }

    return pngData
  }
}

private enum DocumentationSnapshotError: LocalizedError {
  case renderFailed
  case encodingFailed

  var errorDescription: String? {
    switch self {
    case .renderFailed:
      return "The native view did not produce an image"
    case .encodingFailed:
      return "AppKit could not encode the documentation image as PNG"
    }
  }
}
