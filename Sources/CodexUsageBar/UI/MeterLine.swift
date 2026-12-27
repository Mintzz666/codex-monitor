import CodexUsageShared
import SwiftUI

enum MonitorPalette {
  static let codex = Color(
    nsColor: NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(srgbRed: 0.33, green: 0.85, blue: 0.72, alpha: 1)
      }
      return NSColor(srgbRed: 0.025, green: 0.465, blue: 0.39, alpha: 1)
    })
  static let gemini = Color(
    nsColor: NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(srgbRed: 0.66, green: 0.70, blue: 1, alpha: 1)
      }
      return NSColor(srgbRed: 0.32, green: 0.35, blue: 0.79, alpha: 1)
    })
  static func color(_ meter: QuotaMeter, at now: Date) -> Color {
    guard let percent = meter.current(at: now) else { return .secondary }
    if percent <= 10 { return .red }
    if percent <= 25 { return .orange }
    return meter.provider == .codex ? codex : gemini
  }
}

extension View {
  func monitorPanel() -> some View {
    self.padding(13)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        Color(nsColor: .controlBackgroundColor).opacity(0.76),
        in: RoundedRectangle(cornerRadius: 13, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
          .stroke(.primary.opacity(0.075), lineWidth: 0.6)
          .allowsHitTesting(false)
      }
  }

  func noteText() -> some View {
    self.font(.system(size: 11)).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct MeterLine: View {
  let meter: QuotaMeter
  let now: Date
  let clock: MonitorClock
  let language: AppLanguage

  var body: some View {
    let state = meter.state(at: now)
    let value = meter.current(at: now)
    let color = MonitorPalette.color(meter, at: now)
    let low = (value ?? 101) <= 10
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(meter.label(language))
          .font(.system(size: 12, weight: .medium))
        Spacer()
        if state == .current && !low {
          Text(language.choose("剩余", "Left")).font(.caption).foregroundStyle(.secondary)
        }
        if low {
          Label(
            value == 0 ? language.choose("已耗尽", "Empty") : language.choose("余额偏低", "Low"),
            systemImage: "exclamationmark.circle.fill"
          )
          .labelStyle(.titleAndIcon).font(.system(size: 10, weight: .medium)).foregroundStyle(
            color)
        }
        if state != .current {
          Text(state.label(language)).font(.caption)
            .foregroundStyle(state == .unavailable ? Color.secondary : .orange)
        }
        Text(QuotaFormat.percent(value))
          .font(.system(size: 19, weight: .semibold, design: .rounded))
          .monospacedDigit()
          .foregroundStyle(state != .current ? Color.secondary : low ? color : .primary)
      }

      if let value {
        GeometryReader { box in
          Capsule().fill(color.opacity(0.14))
            .overlay(alignment: .leading) {
              Capsule().fill(color)
                .frame(width: value > 0 ? max(3, box.size.width * value / 100) : 0)
            }
        }.frame(height: 6)
      }
      if let reset = meter.resetsAt, state == .current {
        HStack(spacing: 6) {
          let stamp = clock.format(reset, "M/d HH:mm")
          Text(language.choose("\(stamp) 重置", "Resets \(stamp)"))
          Spacer(minLength: 3)
          Text(QuotaFormat.span(reset.timeIntervalSince(now), language: language))
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.secondary)
      } else if state == .current {
        Text(language.choose("重置时间未知", "Reset time unknown")).noteText()
      } else if state == .cached, let old = meter.remaining {
        Text(language.choose("上次读取为 ", "Last reading ") + QuotaFormat.percent(old)).noteText()
      }
    }.accessibilityElement(children: .combine)
  }
}

// Explicitly select the back-deployable property wrapper on both the full
// Xcode and the command-line SDK (which may have no SwiftUIMacros plugin).
typealias ViewState<Value> = SwiftUI.State<Value>
