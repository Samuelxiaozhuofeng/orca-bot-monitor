# Orca Bot 监控

一款轻量的 macOS 菜单栏小工具，让你随时一眼看清本机（以及可选的远程 VPS）上各个 Orca 助手的忙闲动态、等你拍板的事项，并能直接在菜单栏里快速回复或派活。

<p align="center">
  <img src="docs/images/panel-overview.png" alt="主面板：等你拍板、正在干活与最近刚忙完" width="380" />
  &nbsp;&nbsp;
  <img src="docs/images/quick-dispatch.png" alt="快速派活小窗（⌥ 空格）" width="420" />
</p>

## 使用前提

- **系统要求**：macOS 14.0（Sonoma）及以上。
- **运行 Orca**：本机需已安装并运行 Orca。小工具通过检测本机 Orca 数据文件变化并调用本机 `orca` 命令行获取状态。
- **远程 VPS（可选）**：如果你在 Orca 中配对了远程服务器环境（如 `my-vps`），小工具会自动发现并一同展示其助手动态；无需远程监控时，可在右上角齿轮菜单中随时关闭「扫描 VPS」。

## 安装

1. 前往 [Releases](https://github.com/Samuelxiaozhuofeng/orca-bot-monitor/releases) 下载最新的 `.dmg` 安装包（如 `Orca-Bot-Monitor-0.1.1.dmg`）。
2. 双击打开安装包，将 **Orca Bot 监控.app** 拖入 **应用程序（Applications）** 文件夹。
3. 首次启动后，应用不会出现在 Dock，请直接查看屏幕右上角菜单栏的虎鲸图标；建议在系统弹窗或「系统设置 → 通知」中允许本应用发送通知。

> **重要提示：应用未经 Apple 公证**
>
> 本工具目前采用本机 ad-hoc 签名发布，尚未经过 Apple 公证（Notarization），首次打开时会被 macOS 拦截。请任选以下方式放行：
> - **方式一（推荐）**：在「应用程序」中**右键**点击「Orca Bot 监控」→ 选择「打开」→ 在弹窗中点击「仍要打开」。
> - **方式二**：双击被拦截后，打开「系统设置 → 隐私与安全性」，滚动到底部找到拦截记录，点击「仍要打开」。
> - **备用命令**：若系统仍提示“已损坏”或无法验证开发者，可在「终端」执行以下命令移除隔离属性后重新打开：
>   ```bash
>   xattr -dr com.apple.quarantine "/Applications/Orca Bot 监控.app"
>   ```

## 主要功能

- **菜单栏实时状态**：顶部菜单栏虎鲸图标右上角附带状态小圆点——有待你拍板或未读回复亮红点，有助手正在干活亮绿点，全员空闲无圆点；可在齿轮菜单开启计数显示。
- **面板三块一目了然**：
  - **等你拍板 / 有未读回复**：集中展示需要你关注的消息；鼠标悬停可浮出完整 Markdown 预览，支持本机「标为已读」。
  - **正在干活**：按助手分组展示当前运行中的任务、名下工人与已耗时。
  - **最近刚忙完**：展示最近完成的主题与最后一句回复，支持本机归档收起（不动 Orca 里的对话）。
- **面板内直接拍板**：点「拍板」即可展开问题全文、推荐选项与自由回复框，确认后倒数 3 秒发送（期间可随时撤销），防止误发。
- **快速派活（`⌥ 空格`）**：随时按 `⌥ 空格`（可在齿轮菜单自定义）呼出轻量输入条，键盘切换助手、选已有对话或直接开「＋新对话」（新对话可选模型），回车发出、自动收起。
- **系统通知直达**：助手刚忙完、出现新未读或等你拍板时弹出系统通知，支持在通知按钮上直接选答案、写回复、去 Orca 打开或 30 分钟后再提醒。
- **省电安静**：平时按变化触发刷新，全员空闲自动放慢节奏，锁屏或休眠期间暂停轮询。

## 从源码构建

需要 macOS 14.0+ 与 Xcode Command Line Tools（Swift 6.0+）：

```bash
# 编译（开发版）
swift build

# 运行单元测试（隔离本机真实数据）
scripts/test.sh

# Release 编译、安装到 ~/Applications 并立即启动
scripts/build-and-install.sh

# 生成带「应用程序」快捷方式的发版 dmg（产物输出到 dist/）
scripts/make-dmg.sh 0.1.1
```

## 隐私与安全说明

- **不调用 AI、不上传数据**：小工具本身不调用任何大模型接口、不消耗额度，也不向任何外部服务器发送或收集数据。
- **本地只读为主**：仅读取本机 Orca 数据文件的更新时间/大小以触发刷新，并通过本机 `orca` 命令行获取状态；不打开或修改 Orca 内部数据库，也不读取任何密钥或凭证文件。
- **写操作仅在你主动触发时发生**：只有当你主动在面板/通知中回复拍板，或通过快速派活发送消息时，才会通过本机 `orca` 命令行把你的原话转给对应助手。

## 许可证

本项目基于 [MIT License](LICENSE) 开源。

---

## About

**Orca Bot Monitor** (`Orca Bot 监控`) is a lightweight native Swift/SwiftUI macOS menu bar utility (macOS 14+) for keeping an eye on your local (and optionally paired remote VPS) Orca assistants at a glance. It shows pending decisions, unread replies, active tasks/workers, and recent activity, lets you answer decisions or quickly dispatch messages via `⌥ Space`, and delivers actionable macOS notifications—all strictly locally via the `orca` CLI with zero AI API calls or telemetry. Prebuilt `.dmg` packages in Releases are ad-hoc signed and not Apple-notarized (right-click → Open, or clear quarantine via `xattr -dr com.apple.quarantine`). Released under the MIT License.
