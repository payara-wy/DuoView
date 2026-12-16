# Duo View

Duo View 是一个原生 macOS 菜单栏状态应用：把 **电池、Wi‑Fi、音量** 合并成一个紧凑图标，并在右侧附上 **CPU / 内存活动条**。它基于 [Status Trio](https://github.com/lingyired/status-trio) 精简并改造，面向 Apple Silicon Mac。

<p align="center">
  <img src="assets/demo-wifi.svg?v=2" width="30%" alt="Wi-Fi 已连接：供电中，绿色电量圈">
  <img src="assets/demo-airpods.svg?v=2" width="30%" alt="蓝牙音频连接：中心显示 AirPods">
  <img src="assets/demo-volume.svg?v=2" width="30%" alt="音量指示：底部圆点 3/4">
</p>
<p align="center">
  <img src="assets/demo-battery-85.svg" width="30%" alt="电量 85%：Wi-Fi 已连接，圆弧音量">
  <img src="assets/demo-battery-orange.svg" width="30%" alt="电量 85%：橙色电量圈">
  <img src="assets/demo-wifi-off.svg" width="30%" alt="Wi-Fi 已关闭">
</p>

## 功能

- **一个图标，三种状态**
  - 外圈：电池电量；充电时显示闪电，仅供电时显示插头，低电量时按阈值变色
  - 中心：Wi‑Fi / 以太网 / 个人热点图标；蓝牙音频连接时会短暂替换为设备符号
  - 底部：音量指示，可选四个圆点或圆弧条
- **CPU / 内存活动条**：图标右侧两根像素对齐的竖条，2 Hz 更新；可分别开关
- **左键面板**
  - 电源方式（电池 / 电源适配器）
  - 最近 10 分钟「大量能耗 App」排行
  - 原生「电池设置… / 系统电源设置…」菜单项
- **右键菜单**：设置…、关于 Duo View、退出
- **蓝牙设备连接动画**：新连接蓝牙音频时显示设备图标，支持「减弱动态效果」
- **休眠 / 唤醒生命周期**：息屏、系统睡眠、会话切换时自动暂停采样；唤醒后恢复并避免旧数据残留
- **菜单栏自适应**：默认墨色跟随浅色 / 深色外观；自定义颜色严格按所选颜色显示
- **设置面板**
  - 面板内容：电源方式、大量能耗 App
  - 图标条：CPU 条、内存条
  - 音量指示样式：四个点 / 圆弧条
  - 开机自启动（登录项）及状态提示
  - 颜色：电池、充电、供电、低电量、严重低电量、音量、蓝牙音量、CPU、内存，可恢复默认
  - 未满部分透明度：0%–80%
- **辅助功能**：菜单栏图标提供完整的 VoiceOver 状态摘要

## 系统要求

- macOS 13.0 或更高版本
- Apple Silicon（arm64）

## 安装

前往 GitHub Releases(https://github.com/payara-wy/DuoView/releases) 下载 .dmg 安装包。

打开安装包，将「Duo View」拖入「应用程序」，再从 Finder 的「应用程序」中打开它。

此版本采用 ad hoc 签名，未经 Apple 公证。如果首次启动提示无法验证开发者或 Apple 无法检查该应用，确认安装包来自本仓库且完整后，打开「系统设置 → 隐私与安全性」，向下滚动并点「仍要打开」，再在提示框中确认。按钮只会在尝试打开应用后出现。详见 Apple 的打开应用说明。

## 使用

- **左键点击** 菜单栏图标：打开电池与能耗面板
- **右键点击**（或 Control + 左键）：打开设置、关于、退出菜单
- **设置…（⌘,）**：打开设置窗口
- **恢复默认颜色**：点击颜色行右侧的逆时针按钮
- **选择自定义颜色**：点击颜色色块，使用系统取色器

> Duo View 的菜单栏图标默认会跟随系统浅色 / 深色外观；自定义颜色按所选颜色原样显示。

## 从源码构建

需要 Xcode Command Line Tools。

### 本地开发构建

```bash
./build.sh
```

生成 `build/DuoView.app`。默认使用 ad-hoc 签名，仅用于本地开发。

### 本地 DMG 打包

```bash
./package.sh
```

生成 `build/DuoView-<版本号>.dmg`。

### 正式签名与公证

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARIZE=1 \
NOTARY_PROFILE="your-notary-profile" \
./package.sh
```

也可以单独构建：

```bash
swift build -c release
```

## 项目结构

```text
Sources/DuoView/
├── main.swift              应用入口、菜单栏图标、窗口与通知
├── SystemMonitor.swift     电池、Wi‑Fi、网络、音量快照与事件监听
├── EnergyMonitor.swift     高能耗 App 归因与 10 分钟窗口统计
├── ActivityMeter.swift     CPU / 内存活动条采样
├── StatusIcon.swift        菜单栏图标矢量绘制与辅助功能摘要
├── AudioVolume.swift       默认输出设备音量 / 静音监听
├── AudioOutput.swift       CoreAudio 输出设备查询
├── BluetoothAudio.swift    蓝牙音频设备连接监听
├── AppSettings.swift       设置与颜色持久化
├── SettingsPanelView.swift 设置面板
├── BatteryPanelView.swift  左键电池面板
└── LaunchAnimation.swift   启动动画
Support/
├── Info.plist
└── AppIcon.icns
Design/
├── build_logo.py
└── duoview-*.svg
```

## 技术说明

- Swift 5.9+ / AppKit + SwiftUI
- `LSUIElement` 菜单栏辅助应用
- 系统状态优先通过事件驱动（IOPS、CoreWLAN、NWPathMonitor、CoreAudio），并保留低频兜底
- 无第三方运行时依赖

## 致谢

Duo View 是在 [Status Trio](https://github.com/lingyired/status-trio)（作者：lingyired）基础上精简并修改的项目。感谢原作者的开源工作。

- Status Trio: Copyright 2026 lingyired，Apache License 2.0
- Duo View modifications: Copyright 2026 payara，Apache License 2.0

详见 [CREDITS.md](CREDITS.md)、[NOTICE](NOTICE) 与 [LICENSE](LICENSE)。

## 许可证

[Apache License 2.0](LICENSE)
