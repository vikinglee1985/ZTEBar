# ZTEBar

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-007AFF?logo=apple)](https://github.com/vikinglee1985/ZTEBar/releases)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

专为 **中兴 U30 Air** 与 **F50 Pro**（及其他兼容中兴 `goform` 原厂 Web 后台的 5G 随身 Wi-Fi）打造的纯原生 **macOS Menu Bar Extras** 状态监控、SIM 切卡、Mihomo 代理控制与短信交互工具。无需反复打开浏览器登录 `192.168.0.1`，连上热点或插上 USB-C 线即可在顶部菜单栏一目了然掌控设备状态。

> A lightweight, pure native **Swift + SwiftUI** macOS Menu Bar app for **ZTE U30 Air** and **F50 Pro** 5G portable Wi-Fi hotspots (Wi-Fi & USB-C auto-discovery, 4 menu bar display modes, 5G RF metrics, multi-SIM switching, built-in Mihomo proxy control, connected devices, and full interactive SIM SMS inbox).

---

## 预览 / Preview

<p align="center">
  <img src="docs/popover-dark.jpg" alt="ZTEBar Popover Dashboard" width="320" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/menubar-modes.jpg" alt="ZTEBar 4 Menu Bar Display Modes" width="380" />
</p>

---

## 核心功能 / Features

- **4 种顶部菜单栏显示模式**（适配 MacBook 刘海屏，设置中实时切换）
  - **紧凑模式**：原生 5 格精准动态信号图标 + `5G/4G` 制式 + 电池电量（充电自动显示 ⚡）
  - **紧凑 + 无电池设备显示网速（默认智能）**：连 **U30 Air** 显示电量，插无电池的 **F50 Pro** 自动切换实时下行网速
  - **网速优先**：原生 5 格信号图标 + 实时下行速率（如 `↓24.6M`）
  - **极简图标**：仅显示 1 枚随 0–5 格信号精准变化的动态信号图标
  - 支持 **未连接时自动隐藏图标**，切回普通路由器顶部保持整洁
  - **顶部菜单栏代理状态指示**（v2.0.0 新增）：检测到设备运行 Mihomo 时，可选显示紧凑地区国旗/直连徽标、仅非规则模式提示或隐藏
- **内置 Mihomo（Clash Meta）代理控制**（v2.0.0 新增）
  - 自动探测已连接设备网关上的 Mihomo REST API（默认端口 `9090`，支持自定义端口与可选 Secret 鉴权，自动绕过系统代理直连局域网）
  - 弹窗提供「设备状态 / 代理控制」双标签页与顶部紧凑代理快捷栏，支持 **规则 / 全局 / 直连** 三模式切换及总开关
  - 支持常用策略组置顶、嵌套出口链自动解析、紧凑双列节点选择、关键词搜索、子策略组筛选与下钻
  - 支持策略组批量测速、单节点延迟测速、按延迟排序、切换自动清旧连接 / 一键断连接、查看订阅流量与到期日、一键刷新订阅及打开 Mihomo Web UI（可在设置中完全关闭）
- **多卡 SIM / 网络切换与智能切卡**（v2.0.0 新增）
  - 自动适配 **F50 Pro**（内置电信/联通 + 实体卡槽 SIM1/SIM2）与 **U30 Air**（内置电信/移动双卡），支持弹窗一键切卡与内置卡智能切卡开关
  - 自动记忆各实体卡槽识别到的运营商名称，未激活时也可直观区分卡槽归属
- **Wi-Fi & USB-C 双通道自动识别 + 双机切换**
  - 监听系统网络变化，自动探测活跃网卡网关（支持手动添加自定义网关）
  - 同时连接 U30 Air 与 F50 Pro 时，可在弹窗顶部一键切换查看
- **6 大实时状态面板**
  1. **设备与网络概览**：自动识别型号/固件版本、运营商、5G/4G 制式、信号格数、连接方式与网关 IP
  2. **电量与温度**：U30 Air 电量进度条与充放电状态；F50 Pro USB 外部供电标识；设备温度状态
  3. **实时网速与流量**：当前上下行速率、本次在线时长、本次会话流量与本月累计流量
  4. **进阶 5G 射频参数**：实时展示 **频段（Band，如 N1/N28/N41/N78）、RSRP、SINR、RSRQ、带宽、小区 PCI**
  5. **已连接终端列表**：查看当前连入设备数量、名称、IP 与有线/无线标识
  6. **交互式 SIM 卡短信**：
     - 支持展开查看全部短信与完整正文
     - 自动提取验证码并支持一键复制验证码 / 复制短信全文
     - 支持单条 / 全部 **标记已读**（`SET_MSG_READ`）
     - 支持行内二次确认 **删除短信**（`DELETE_SMS`）
     - 支持直接在弹窗内 **发送 / 回复短信**（`SEND_SMS`，如回复 `10001` / `10086`）
- **纯原生体验与隐私安全**
  - 纯 Swift 6 + SwiftUI 编译，零第三方依赖，不占 Dock 栏
  - 智能自适应省电轮询：弹窗展开 2 秒刷新，收起降频，断连自动休眠
  - 免密即可读取基础状态、网速与 5G 射频参数；后台登录支持自由选择 **仅本次会话登录（按设备超时周期自动失效）**、**仅本次运行内存暂存**，或同时勾选「保存登录密码 + 自动登录」后通过 **本机硬件绑定 AES-256-GCM 加密文件**（`~/Library/Application Support/ZTEBar/credentials.enc`，零 macOS 钥匙串授权弹窗）永久加密保存，支持中兴原厂 SHA-256（含 `LD`/`RD` 与 `AD` 签名）及 Base64 鉴权
  - 局域网直连网关（自动绕过系统代理设置，本地数据不上传任何第三方服务器）
  - 支持 U30 Air 低电量提醒与新短信 macOS 系统通知、开机自启动

---

## 安装与使用 / Installation

### 方式一：直接下载安装包（推荐）

前往 [Releases](https://github.com/vikinglee1985/ZTEBar/releases) 下载最新的 `ZTEBar-2.0.2.dmg`，打开后将 `ZTEBar.app` 拖入「应用程序」文件夹即可运行。完整版本变更请查看 [CHANGELOG.md](CHANGELOG.md)。

> **首次打开提示说明**：由于应用采用本地 ad-hoc 签名（未经过 Apple Developer 公证），首次启动如遇 macOS 提示「无法验证开发者」，请右键点击 `ZTEBar.app` 选择「打开」，或在「系统设置 → 隐私与安全性」中点击「仍要打开」。

### 方式二：从源码编译（仅需 Command Line Tools，无需完整 Xcode）

环境要求：**macOS 14.0+**、**Swift 6+**（安装 `xcode-select --install` 即可）。

```bash
git clone https://github.com/vikinglee1985/ZTEBar.git
cd ZTEBar

# 运行单元测试
swift test

# 编译、签名并安装到 ~/Applications/ZTEBar.app
./scripts/build_app.sh
open ~/Applications/ZTEBar.app
```

---

## 兼容性 / Compatibility

- 已实机验证：
  - **ZTE U30 Air**（`U30AirV1.0.0B33`）— Wi-Fi / USB-C
  - **ZTE F50 Pro**（`MU3356` / `F50ProV1.0.0B28`）— Wi-Fi / USB-C
- 理论上兼容其他使用中兴原厂 `/goform/goform_get_cmd_process` 接口的随身 Wi-Fi / CPE（如 F50、U50 Pro 等）。如遇到字段差异，可点击弹窗底部的「复制接口诊断 JSON」提交 Issue 协助适配。

---

## License

[MIT License](LICENSE)
