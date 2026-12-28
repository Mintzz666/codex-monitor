<div align="center">
  <img src="Resources/AppIcon/AppIcon-1024.png" width="88" height="88" alt="Codex Monitor icon" />
  <h1>Codex Monitor</h1>
  <p><strong>Your Codex usage, one glance away.</strong></p>
  <p>A native macOS menu bar app, desktop widgets and managed ChatGPT appearance.</p>
  <p>
    <a href="https://github.com/Mintzz666/codex-monitor/releases/latest"><img src="https://img.shields.io/github/v/release/Mintzz666/codex-monitor?style=flat-square&amp;color=2563eb" alt="Latest release" /></a>
    <img src="https://img.shields.io/badge/macOS-13%2B-111827?style=flat-square" alt="macOS 13 or later" />
    <img src="https://img.shields.io/badge/Apple_Silicon_%2B_Intel-universal-111827?style=flat-square" alt="Universal macOS build" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-16a34a?style=flat-square" alt="MIT license" /></a>
  </p>
  <p><a href="README.zh-CN.md">简体中文</a> · <a href="README.md">English</a></p>
  <p><a href="https://github.com/Mintzz666/codex-monitor/releases/latest"><strong>Download for macOS</strong></a> · <a href="docs/setup-macos.md">Build guide</a> · <a href="NOTICE.md">Authors & credits</a></p>
  <p>Created and maintained by <a href="https://github.com/Mintzz666">Mintzz</a>.</p>
</div>

---

## A quieter way to keep track

See your remaining quota and reset time from the menu bar. Check recent Token
activity on your desktop, and manage the customized ChatGPT appearance from
one place. No separate Badge installation is required.

| At a glance | On your desktop | Inside ChatGPT |
|---|---|---|
| Codex and Gemini quota, reset times, and public reset radar | Dual balances and recent Codex Token activity in WidgetKit | Quota badge, folder colors, Recent thread matching and Token shades |

<p align="center"><img src="docs/images/usage-popover-en.png" width="372" alt="Codex Monitor English menu preview with example usage values" /></p>
<p align="center"><sub>Preview with example usage values. The app supports English and Simplified Chinese.</sub></p>

## Changes in [1.8.3](docs/release-notes/v1.8.3.md)

The menu now has two tabs, Overview and Trends. Budget plans have been retired. Trends opens at the last reset, starting at 100%. A lighter line marks the estimate before the first reading. The six-hour and seven-day views fit the available readings to the chart width. Hover for measured values.

## Changes in [1.8.2](docs/release-notes/v1.8.2.md)

Open Settings → ChatGPT Appearance to enable a static chat wallpaper. Choose the bundled *Almond Blossom* by Vincent van Gogh or a local image. Adjust blur and transparency independently. At 100% transparency the image disappears. This feature is off by default. Settings and the imported image copy stay in `~/Library/Application Support/Codex Monitor/Wallpaper/`.

When a new chat retains a temporary sidebar key, Monitor uses the same row’s persisted local thread ID to match token totals and project colors. Unlinked remote threads keep their dashed markers.

## Changes in 1.8.1

The default menu bar shows Codex and Gemini weekly balances side by side.
Open the menu for five-hour readings and reset times. The large widget shows
**Pending** when today's token total is missing. Only reported zeros appear as 0.

Track recent usage, estimate when a window might run out, set a Persistent budget,
opt in to alerts or copy a handoff summary. Singapore time is the default.
[Release notes](docs/release-notes/v1.8.1.md) · [Budget guide](docs/release-notes/v1.8.0.md)

## Changes in 1.7.1

Monitor now survives an early pipe closure during quota refresh. [Release notes](docs/release-notes/v1.7.1.md)

## Changes in 1.7.0

Hover over either Gemini quota bar to see your available Codex reset cards and the earliest expiry in Singapore time. The blue bar shows five-hour quota and the green bar shows weekly quota.

After upgrading Monitor, choose **Install / Update / Repair** in **ChatGPT Appearance** to update the sidebar helper. [Release notes](docs/release-notes/v1.7.0.md)

## Sidebar colors that stay with your projects

Assign one of seven colors to a project folder. Its conversations inherit that
color, with five shades indicating cumulative Token ranges. Uniquely matched
threads keep their project color in Recent; unresolved matches stay neutral.

![Sidebar color illustration with fictional projects and conversations](docs/images/sidebar-colors-demo-en.svg)

*Illustration based on the current color rules. All names are fictional; no
real chats, file paths, account details or quota values are shown.*

## Get started

1. Download the **universal DMG** from [the latest release](https://github.com/Mintzz666/codex-monitor/releases/latest).
2. Drag **Codex Monitor** to **Applications**.
3. Make sure the official Codex CLI/app is installed and signed in, then open Monitor.
4. For the optional appearance integration, open **ChatGPT Appearance** in Monitor
   and choose **Install / Update / Repair**. ChatGPT’s bundled Node.js runtime is required.

ChatGPT Plus users can sign in to Codex with their own ChatGPT account to see
the limits reported for that account. Gemini is optional. The menu shows a
Gemini quota bar for each window Monitor can read.

**macOS 13 or later · Apple Silicon and Intel.** Community builds are ad-hoc
signed. If macOS blocks the first launch, use its **Open** / **Open Anyway**
flow or build from source. Windows is a future port; the upstream Windows
reference files do not constitute a Windows Monitor release.

Monitor remembers your launch-at-login preference. Install the appearance helper
once; its login watcher handles clients restored before the watcher and unused
launches up to one minute old. It may gracefully reopen a new, untouched client
to load the appearance; background restoration stays hidden. Clients already in
use are skipped. If the local interface is still disconnected, fully quit
ChatGPT with ⌘Q and reopen it from its usual icon; no reinstall is needed.

## What runs locally

| Component | Source | Refresh |
|---|---|---|
| Menu bar app | Local `codex app-server` | About once a minute after a successful read |
| Gemini quota | Running Antigravity or Gemini for Mac, with a fallback to the signed-in Gemini for Mac CLI | About 60 seconds after desktop reads, 105 seconds after CLI reads |
| Desktop widgets | Local loopback first, cached Codex status offline | WidgetKit timeline |
| ChatGPT appearance | The same Monitor quota snapshot; included local helper | About every 5 seconds |
| Global reset radar | Public [codex-reset.com](https://codex-reset.com/) records and forecast | About every 5 minutes while Monitor runs |

Monitor is the quota collector. The managed appearance helper reuses its local
snapshot. The full fork source is retained in
[ThirdParty/codex-usage-badge](ThirdParty/codex-usage-badge); it is not copied
into the installed application.

The reset card shows the community source’s **24h / 48h** probabilities and
confidence for a global event. The percentages disappear when the forecast
expires or the source check fails.

## Build from source

Requirements:

- macOS 13 or later;
- a full Xcode installation with a Swift 6.3-capable toolchain;
- the official Codex CLI/app for the live macOS integration test;
- XcodeGen only when regenerating checked-in Xcode projects.

```sh
git clone https://github.com/Mintzz666/codex-monitor.git
cd codex-monitor

make test
make package
make dmg
```

Before signing with an Apple Development team, replace every
`com.example.codexmonitor` and `group.com.example.codexmonitor` identifier with
values unique to your team, then regenerate the projects:

```sh
brew install xcodegen
make xcode-project
```

Full instructions: [macOS build guide](docs/setup-macos.md).

## Privacy and documentation

No analytics, ads, cloud database or Monitor-operated backend. Usage is read
through the local Codex app-server; credentials remain under Codex’s control.
Account-change checks read the local authentication file to derive an identity
fingerprint, without using access or refresh token values. Public reset-data
requests send no Codex credentials or quota data. Gemini uses the local Google
client and its existing sign-in. Gemini quota is kept in memory.

[Architecture & privacy](docs/architecture-and-privacy.md) ·
[Release process](docs/releasing.md) ·
[Windows porting handoff](docs/windows-porting-handoff.md) ·
[Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

## Authors and license

**[Mintzz](https://github.com/Mintzz666)** — primary author and maintainer of the
current Codex Monitor integration and customizations.

The original menu bar foundation is by
[CMMUU](https://github.com/CMMUU/codex-usage-bar). The appearance helper derives
from [jaykinhoo9’s Codex Usage Badge](https://github.com/jaykinhoo9/codex-usage-badge).
Their upstream contributions and MIT notices are preserved.

[MIT License](LICENSE) · [Full attribution](NOTICE.md)

Unofficial community project; not affiliated with or endorsed by OpenAI or Apple.
