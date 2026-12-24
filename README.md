<div align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/icon_ios_1024.png" width="112" height="112" alt="XDC App Icon" />
  <h1>XDC (X Download &amp; Convert)</h1>
  <p><strong>原生 macOS &amp; iOS 的 X (Twitter) 媒体下载与 GIF 转换工具</strong></p>

  <p>
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6.0" />
    <img src="https://img.shields.io/badge/macOS-14.0+-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+" />
    <img src="https://img.shields.io/badge/iOS-17.0+-007AFF?style=flat-square&logo=apple&logoColor=white" alt="iOS 17.0+" />
    <img src="https://img.shields.io/badge/UI-SwiftUI-0A84FF?style=flat-square&logo=swift&logoColor=white" alt="SwiftUI" />
  </p>
</div>

---

## ✨ 核心特性

- **双通道高可用推文解析**
  - 默认对接开源 [FxEmbed](https://github.com/FxEmbed/FxEmbed)（`https://api.fxtwitter.com`），支持在设置中一键配置**自建 FxEmbed 实例域名**并实时测速。
  - 内置 X 官方 `Syndication` 备用接口自动容灾，并自动提取引用推文（Quote Tweet）中的媒体。
- **X 伪 GIF / 视频一键转微信表情 `.gif`**
  - 基于苹果原生 `AVFoundation` 硬件解码与 `ImageIO` 编码，输出标准 `GIF89a`、`LoopCount = 0` 无限循环与合规帧延迟（`≥ 0.04s`）。
  - 支持自定义帧率档位（自动流畅 / 15 / 20 / 25 fps）与体积压缩目标（默认 `≤ 2.8 MB`），超限时自动多轮自适应压缩；支持普通视频选片段转 GIF 以及秒速调帧率重转。
- **原图与高清视频无损下载**
  - 图片自动升级至 `:orig` 无损原图，支持多图推文一键批量下载；视频自动挑选最高码率 MP4。
- **持久化历史表情库**
  - 自动归档所有转换后的 GIF 表情、视频与原图，支持按类型筛选、关键词搜索、全屏预览缩放、**批量多选删除**与一键清理缓存。
- **macOS &amp; iOS 双端原生体验**
  - **macOS**：单实例主窗口 + 顶部菜单栏（`MenuBarExtra`）快捷转换，支持剪贴板 X 链接自动感应、直接拖拽 GIF 到微信、一键保存或在访达中定位，以及「关闭主窗口时自动隐藏 Dock 图标（打开主窗口自动恢复，支持 `⌘Tab` 切换）」。
  - **iOS**：主应用 + 系统分享扩展（`XDCShareExtension`），在 X App 中点击系统分享即可就地下载或转成微信 GIF 表情，支持一键存相册或存文件。

---

## 📸 界面预览

### macOS

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/mac/mac-workspace.png" alt="macOS 下载与转换" />
      <br /><sub><strong>主窗口 · 下载与转换</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/mac/mac-history.png" alt="macOS 历史表情库" />
      <br /><sub><strong>历史表情库（支持筛选、搜索与批量删除）</strong></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/mac/mac-menubar.png" width="320" alt="macOS 顶部菜单栏快捷转换" />
      <br /><sub><strong>顶部菜单栏快捷转换与最近 GIF 拖拽</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/mac/mac-settings.png" alt="macOS 设置" />
      <br /><sub><strong>设置 · 自建 FxEmbed / 帧率体积 / Dock 显隐</strong></sub>
    </td>
  </tr>
</table>

### iOS

<table>
  <tr>
    <td align="center" width="25%">
      <img src="docs/screenshots/ios/ios-share-extension.png" alt="iOS 系统分享扩展" />
      <br /><sub><strong>系统分享扩展</strong></sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/screenshots/ios/ios-workspace.png" alt="iOS 下载与转换" />
      <br /><sub><strong>下载与转换</strong></sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/screenshots/ios/ios-history.png" alt="iOS 历史表情库" />
      <br /><sub><strong>历史表情库</strong></sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/screenshots/ios/ios-settings.png" alt="iOS 设置" />
      <br /><sub><strong>设置</strong></sub>
    </td>
  </tr>
</table>

---

## 📁 项目结构

```text
.
├── App/
│   ├── macOS/                # macOS 主窗口与顶部菜单栏入口
│   ├── iOS/                  # iOS 主应用入口
│   ├── iOSShareExtension/    # iOS 系统分享扩展
│   └── Assets.xcassets/      # 应用图标与主题色资源
├── Config/
│   ├── Signing.xcconfig      # 开源默认签名配置（自动引入本地覆写）
│   └── Local.xcconfig.example# 本地 Team ID 配置模板
├── Packages/
│   └── XDCCore/              # 双端共享 Swift Package（解析、下载、GIF 转换、历史存储、共享 UI 与单测）
├── docs/screenshots/         # README 展示截图
└── XDC.xcodeproj             # 多平台 Xcode 工程
```

---

## 🚀 快速开始

### 环境要求

- Xcode 16+（Swift 6.0）
- macOS 14.0+ / iOS 17.0+

### 本地运行

1. 克隆仓库并打开 `XDC.xcodeproj`：
   - **macOS**：选择 `XDC-macOS` Scheme，直接 `⌘R` 运行（默认本地 Ad-hoc 签名，无需配置 Team）。
   - **iOS 模拟器**：选择 `XDC-iOS` Scheme，直接 `⌘R` 运行。

2. **iOS 真机签名配置（不污染 Git）**：
   ```bash
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   ```
   编辑 `Config/Local.xcconfig`（已被 `.gitignore` 忽略），填入你的 Apple Team ID：
   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   ```
   > 若使用个人免费 Apple 账号遇到 Bundle ID 冲突，可在本地按需修改 Bundle Identifier，请勿将个人 Team ID 提交回 `project.pbxproj`。

3. **配置自建 FxEmbed（可选）**：
   - 打开 App 内 **「设置」→「FxEmbed API 地址」**，填入自建实例域名（如 `https://api.fx.yourdomain.com`），点击 **「测试连接」** 验证延迟即可生效。

4. **iOS 真机开启主应用与分享扩展历史互通（可选）**：
   - 在 Xcode 中为 `XDC-iOS` 与 `XDCShareExtension` 两个 Target 添加相同的 `App Groups`：`group.com.xdc.shared`（未配置时会自动降级为各自独立存储，不影响正常使用）。

---

## 🧪 测试与命令行构建

```bash
# 运行核心库单元测试
swift test --package-path Packages/XDCCore

# 构建 macOS 端
xcodebuild -project XDC.xcodeproj -scheme XDC-macOS -destination 'platform=macOS' build

# 构建 iOS 端（含 Share Extension，模拟器）
xcodebuild -project XDC.xcodeproj -scheme XDC-iOS -sdk iphonesimulator -configuration Debug build
```
