<div align="center">
  <img src="Resources/AppIcon/AppIcon-1024.png" width="88" height="88" alt="Codex Monitor icon" />
  <h1>Codex Monitor</h1>
  <p><strong>Codex 用量，抬眼就知道。</strong></p>
  <p>原生 macOS 菜单栏 · 桌面小组件 · 统一管理 ChatGPT 外观增强</p>
  <p>
    <a href="https://github.com/Mintzz666/codex-monitor/releases/latest"><img src="https://img.shields.io/github/v/release/Mintzz666/codex-monitor?style=flat-square&amp;color=2563eb" alt="Latest release" /></a>
    <img src="https://img.shields.io/badge/macOS-13%2B-111827?style=flat-square" alt="macOS 13 or later" />
    <img src="https://img.shields.io/badge/Apple_Silicon_%2B_Intel-universal-111827?style=flat-square" alt="Universal macOS build" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-16a34a?style=flat-square" alt="MIT license" /></a>
  </p>
  <p><a href="README.zh-CN.md">简体中文</a> · <a href="README.md">English</a></p>
  <p><a href="https://github.com/Mintzz666/codex-monitor/releases/latest"><strong>下载 macOS 版</strong></a> · <a href="docs/setup-macos.md">构建指南</a> · <a href="NOTICE.md">作者与来源</a></p>
  <p>由 <a href="https://github.com/Mintzz666">Mintzz</a> 主导开发与维护。</p>
</div>

---

## [1.8.3](docs/release-notes/v1.8.3.md) 更新

菜单栏只保留「概览」和「趋势」，移除预算功能。趋势默认从上次重置时的 100% 画到当前余额，浅色线段标出首条记录前的估算部分。选择「近 6 小时」或「近 7 天」时，曲线会按实际记录铺满横轴。悬停可查看实测值。

## [1.8.2](docs/release-notes/v1.8.2.md) 更新

在「设置 → ChatGPT 外观增强」开启静态壁纸。可以使用内置的梵高《杏花》或选择本地图片，独立调节透明度和模糊。100% 透明时图片完全隐藏。壁纸默认关闭，仅作用于对话区。设置和自选图片副本保存在本机的 `~/Library/Application Support/Codex Monitor/Wallpaper/`。

新建对话保留临时标识时，侧栏会使用同一行的正式本机会话 ID 匹配 Token 用量和项目颜色。无法关联的远端会话仍显示虚线框。

## 1.8.1 更新

双订阅菜单栏从左到右显示 Codex 和 Gemini 图标及各自的周剩余额度。5 小时额度与重置时间可在概览中查看。
大号小组件在当天 Token 统计缺失时显示 **待更新**，仅在上游明确返回零时显示 0。

支持消耗趋势、预计耗尽区间、Persistent 预算、智能提醒与交接摘要。默认使用新加坡时间。
[更新说明](docs/release-notes/v1.8.1.md) · [预算用法与限制](docs/release-notes/v1.8.0.md)

## 1.7.1 更新

修复刷新额度时子进程关闭管道导致的退出或空转。[版本说明](docs/release-notes/v1.7.1.md)

## 1.7.0 更新

将鼠标悬停在 Gemini 的任一额度条上，即可查看可用的 Codex 重置卡张数和最近到期时间（新加坡时间）。上方蓝条显示 5 小时剩余额度，下方绿条显示本周剩余额度。

升级 Monitor 后，在 **ChatGPT 外观增强** 中点击 **安装 / 更新 / 修复** 即可更新侧栏组件。[版本说明](docs/release-notes/v1.7.0.md)

## 随手查看，统一管理

在菜单栏查看剩余额度和重置时间，在桌面了解近期 Token 用量，
从同一入口管理定制版 ChatGPT 外观增强。无需再单独安装 Badge。

| 菜单栏一览 | 桌面常驻 | ChatGPT 外观增强 |
|---|---|---|
| Codex 和 Gemini 剩余额度、重置时间和公开重置雷达 | WidgetKit 显示双订阅余额与近期 Codex Token 用量 | 额度徽章、文件夹颜色继承、Recent 会话匹配与 Token 色阶 |

<p align="center"><img src="docs/images/usage-popover.png" width="372" alt="Codex Monitor 中文菜单示意图，使用演示用量数据" /></p>
<p align="center"><sub>用量为演示数据。应用支持简体中文和 English。</sub></p>

## 侧边栏颜色：项目与会话一眼对应

项目文件夹可选择七种颜色，会话自动继承所属项目的色系，并用五级深浅表示
累计 Token 区间。在 Recent 中，能唯一匹配到项目的会话也会延续项目颜色；
无法明确匹配的条目保持中性色。

![使用虚构项目和会话的侧边栏颜色示意](docs/images/sidebar-colors-demo-zh-CN.svg)

*根据当前颜色规则绘制的界面示意。所有名称均为虚构，不包含真实聊天、文件路径、
账号信息或额度数值。*

## 开始使用

1. 从[最新发布页](https://github.com/Mintzz666/codex-monitor/releases/latest)下载 **通用 DMG**。
2. 将 **Codex Monitor** 拖入 **Applications（应用程序）**。
3. 确认官方 Codex CLI/App 已安装并登录，然后打开 Monitor。
4. 若需要外观增强，在 Monitor 的 **ChatGPT 外观增强** 中选择 **安装 / 更新 / 修复**。
   该功能需要 ChatGPT 自带的 Node.js 运行时。

ChatGPT Plus 用户可用自己的 ChatGPT 账号登录 Codex，查看该账号实际返回的额度。
Gemini 功能可选。连接失败时保留服务入口并支持单独重试。

**macOS 13+ · 同时支持 Apple Silicon 与 Intel。** 社区构建使用临时签名；
首次启动受系统拦截时，按 macOS 的“打开”或“仍要打开”流程处理，也可自行构建。
Windows 仍属后续移植方向；仓库中的上游 Windows 参考代码不代表已发布 Windows 版。

应用会记住登录启动偏好。外观组件安装一次后，其启动助手会随登录常驻，
处理先于助手启动的登录恢复窗口，以及一分钟内尚未操作的慢启动窗口；
必要时温和重开该窗口以加载外观，后台恢复保持在后台。已经开始操作的窗口会被跳过。
若 ChatGPT 的本地接口仍未连接，请用 ⌘Q 完全退出，再从原来的图标重新打开，无需重新安装组件。

## 本地组件与数据流

| 组件 | 数据来源 | 刷新方式 |
|---|---|---|
| 菜单栏 | 本机 `codex app-server` | 成功读取后约每分钟 |
| Gemini 额度 | 运行中的 Antigravity 或 Gemini for Mac，失败时尝试 Gemini for Mac 自带且已登录的 CLI | 桌面服务成功后约 60 秒，CLI 成功后约 105 秒 |
| 桌面小组件 | 优先使用本机回环接口，断开时回退到 Codex 缓存 | WidgetKit 时间线 |
| ChatGPT 外观增强 | 同一份 Monitor 额度快照；内置本地后台助手 | 约每 5 秒 |
| 全局重置雷达 | [codex-reset.com](https://codex-reset.com/) 的公开记录与预测 | Monitor 运行时约每 5 分钟 |

额度由 Monitor 统一采集，外观助手复用本地快照。完整 fork 源码保存在
[ThirdParty/codex-usage-badge](ThirdParty/codex-usage-badge)，不会一并复制进安装后的应用。

全局重置卡片显示社区来源给出的 **24h / 48h** 概率和置信度。预测过期或读取失败时隐藏百分比。

## 从源码构建

需要：

- macOS 13 或更高版本；
- 完整 Xcode，以及支持 Swift 6.3 的工具链；
- 运行真实 macOS 数据测试时，需要官方 Codex CLI/App；
- 只有重新生成已检入的 Xcode 工程时才需要 XcodeGen。

```sh
git clone https://github.com/Mintzz666/codex-monitor.git
cd codex-monitor

make test
make package
make dmg
```

使用 Apple Development Team 签名前，请把
`com.example.codexmonitor` 和 `group.com.example.codexmonitor`
全部替换成属于你团队的唯一标识，然后重新生成工程：

```sh
brew install xcodegen
make xcode-project
```

完整步骤：[macOS 构建指南](docs/setup-macos.md)。

## 隐私与文档

项目不包含统计分析、广告、云数据库或 Monitor 自营后端。用量通过本机 Codex
app-server 读取，登录凭据由 Codex 管理。账号切换检查会读取本地认证文件以生成
身份指纹，不使用访问令牌或刷新令牌的值。公开重置数据请求不携带 Codex 凭据或额度数据。
Monitor 将 Gemini 额度与计划保留在内存中。Codex 的本机有限历史按已核实的账号隔离。
启用提醒或复制摘要后，系统通知中心与剪贴板可能保留额度信息。

[架构与隐私](docs/architecture-and-privacy.md) ·
[发布流程](docs/releasing.md) ·
[Windows 移植交接](docs/windows-porting-handoff.md) ·
[参与贡献](CONTRIBUTING.md) · [安全策略](SECURITY.md)

## 作者与许可

**[Mintzz](https://github.com/Mintzz666)**：当前 Codex Monitor 整合与定制版本的
主要作者和维护者。

原始菜单栏基础来自 [CMMUU/codex-usage-bar](https://github.com/CMMUU/codex-usage-bar)，
外观增强基础来自 [jaykinhoo9/codex-usage-badge](https://github.com/jaykinhoo9/codex-usage-badge)。
保留两项上游工作的贡献说明和 MIT 版权声明。

[MIT 许可证](LICENSE) · [完整作者与来源说明](NOTICE.md)

本项目是非官方社区项目，与 OpenAI 或 Apple 不存在隶属或背书关系。
