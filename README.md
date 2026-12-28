# 折本 LapDuo — iPhone Duo 半折叠远程掌上笔记本

> **参考向日葵远程桌面直觉交互 · 专为 iPhone Duo (iOS 27.1+ / 27.2 SDK) 半折叠悬停形态原生打造**  
> **上半屏 100% 零遮挡显示电脑远程画面 / PowerShell 终端；下半屏整块化身带 CoreHaptics 多级微动震感的虚拟触控板 + 68 键机械键盘 + 顶部「AI 快捷宏按键栏」。**

[![Build Unsigned IPA](https://github.com/zhenxiaow01-cmd/LapDuo/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/zhenxiaow01-cmd/LapDuo/actions/workflows/build-ipa.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-amber.svg)](LICENSE)
[![Platform: iOS 27+ iPhone Duo](https://img.shields.io/badge/iPhone_Duo-iOS_27.1%2B-FF8A00)](project.yml)

---

## 核心亮点 (Why LapDuo)

传统手机远程桌面（向日葵 / ToDesk / Microsoft RD Client）在直板屏上最大痛点是：**虚拟键盘一弹出就遮挡大半块电脑屏幕，悬浮球/工具栏到处挡代码，中文输入法切换极度繁琐**。

**折本 LapDuo** 利用 iPhone Duo 原生铰链传感器（`onHingeChange`）与物理折痕分区（`reservedRegions(kind: .division)`），在 **90°–135° 半折叠立于桌面**时自动切换为一台精密的「掌上生产力笔记本」：

1. **上半屏：100% 零遮挡纯净显示器（120fps 硬件高刷双引擎） / 远程终端**
   - **零悬浮球、零顶栏、零工具条**：所有控制全部收进折痕下方操控座，上半屏每一颗像素都留给电脑画面或终端输出。
   - **TailRemote 120fps 硬件编码 + 5G 异地中继双引擎**：局域网 / Tailscale 下自动对接 Windows 端 `TailRemote` 伴侣引擎（`DXGI + NVENC/QSV/AMF` 零拷贝硬编 WebRTC 视频流，并通过 CSS 注入 100% 剥离网页悬浮按钮），同时自动暂停 Python 抓屏节省 CPU；出门在外纯 5G 流量下自动无感回退至 `LDF1` 异地中继流。
2. **下半屏顶部：单行 `30pt` 极简 AI TouchBar**
   - 紧贴折痕一条扁平磨砂 OLED TouchBar，内置 `继续 ⏎`、`确认执行`、`切反重力`（一键置顶电脑上的 Antigravity 窗口）、`回车 ⏎`、`中断 Esc`、`粘贴 ^V`、`终止 ^C`、`回归自检`、`Git 状态`，右侧 `⌨️` 一键收起/展开键盘，`⋯` 菜单收拢低频操作。
3. **下半屏主区：真笔记本 C 面（5 行标准错位键盘 + MacBook 式一体无字触控板）**
   - **5 行 ANSI 笔记本错位键位**：第一行自带独立 `Esc + 1~0 数字与上标符号 + ⌫`（点亮左下角 `fn` 原位变为 `F1~F12`），左侧 `中/语` 键一键呼出单行中文/语音直输框（Win32 `KEYEVENTF_UNICODE` 瞬间直发免切输入法），底部配备 `fn / ctrl / win / alt / 宽空格 / 倒 T 方向键`。
   - **MacBook 式居中 `76%` 一体无字 Force-Touch 触控板 + 左右防误触掌托**：零水印文字干扰，支持单指移动/轻点左键、双指或右下角轻点右键、双指滑动滚轮、右侧边缘隐藏式单指棘轮滚轮及左掌托齐平 `拖拽锁`。
4. **向日葵式 9 位永久本机识别码 + 免每次验证码 + 5G 随时随地穿透（不锁物理显示器！）**
   - **固定 9 位本机识别码（如 `518 392 746`）**：首次启动自动生成并持久化保存在本地，重启永不变化，彻底告别输入 `192.168.x.x:9480`。
   - **绑定一次永久免验证码**：默认支持**免密码凭识别码直连**或自定义**长期固定密码**；手机首次连接成功后自动签发设备信任令牌并生成「我的常驻电脑」卡片，以后在外点一下卡片即可零输码秒进桌面。
   - **三通道自动异地穿透**：自动按「局域网直连（`< 8ms`）→ Cloudflare 高速公网隧道（`wss://*.trycloudflare.com/ws`）→ 内置 5G 异地中继（`wss://broker.emqx.io:8084/mqtt`）」智能选路，在外用 5G 流量无需公网 IP 也能随时随地接管电脑与反重力。

---

## 快速上手 (Quick Start)

### 1. 手机端安装（iPhone Duo · 全能签 / TrollStore / 自签）
- **最新未签名 IPA 直链**：[`LapDuo-unsigned.ipa` (GitHub Releases)](https://github.com/zhenxiaow01-cmd/LapDuo/releases/latest/download/LapDuo-unsigned.ipa)
- **全能签软件源地址**：
  ```text
  https://raw.githubusercontent.com/zhenxiaow01-cmd/LapDuo/main/appsource.json
  ```
- *离线体验*：即使手边没有电脑，打开 App 点击 **「开启沙盒」** 也能立即体验半折叠上屏桌面/终端 + 下屏 Taptic 触控板、键盘与 AI 快捷宏。

### 2. Windows 电脑被控端一键启动
```powershell
cd D:\LapDuo\host
.\start_host.bat
```
启动后会自动打开配对控制台窗口，展示 **配对二维码**、**局域网 / Tailscale 地址** 与 **6 位动态 PIN 验证码**。打开手机端「折本 LapDuo」点击 **「扫码秒连」** 即可一秒进入半折叠远程桌面。

---

## 折叠姿态自适应矩阵 (iPhone Duo Postures)

| 物理形态 | 触发条件 (`iOS 27.1+`) | 上半屏 / 左屏 | 下半屏 / 右屏 |
| :--- | :--- | :--- | :--- |
| **半折叠笔记本态 (`laptopHalfFold`)** | 铰链 `< 160°` + 横向折痕 `division` | **100% 零遮挡**远程桌面 / 终端 | 顶部 AI 快捷宏栏 + Taptic 触控板 / 机械键盘 |
| **书本双屏态 (`bookDualPane`)** | 铰链 `< 160°` + 纵向折痕 `division` | **100% 零遮挡**远程桌面 / 终端 | 右侧 AI 快捷宏 + 双拼触控键盘座 |
| **180° 展开态 (`expandedFlat`)** | 铰链 `>= 160°` 7.6" 全开内屏 | 默认保持上下折本分屏（可切左右分屏） | 完整机械键盘 + 触控板同屏展开 |
| **合盖外屏态 (`coverCompact`)** | `hinge.status == .closed` | 50% 实时电脑画面快看窗 | 50% 单手拇指 AI 宏遥控器 + 迷你触控板 |

---

## 工程目录结构

```text
LapDuo/
├── App/                          # iOS 27.1+ 原生 SwiftUI 客户端
│   ├── Connect/                  # 向日葵风主机连接台 & AVCapture 扫码秒连
│   ├── Deck/                     # 下半屏：AI 快捷宏栏、多点触控 Taptic 触控板、68 键机械键盘
│   ├── Duo/                      # iOS 27 onHingeChange & reservedRegions 硬件桥接
│   ├── Haptics/                  # CoreHaptics 双段微动/棘轮滚轮/段落轴震感引擎
│   ├── Root/                     # 折叠几何编排根视图 & URL Scheme 唤起
│   ├── Session/                  # LDF1 二进制帧 WebSocket 客户端 & 离线交互沙盒
│   ├── Sheets/                   # 远程电脑活跃窗口切换器 & AI 快捷宏自定义编组器
│   ├── Stage/                    # 上半屏：100% 零遮挡纯净桌面画布（光标跟随缩放）& 远程终端
│   └── System/                   # 工业深色钛金主题 & ScreenAwakeGuard 防息屏守护
├── Packages/LapDuoCore/          # 纯 Swift 核心包 + XCTest 单元测试（CI 自动运行）
├── host/                         # 零依赖 Windows 被控端（屏幕流 + Win32 键鼠/中文直输 + PowerShell 终端）
├── scripts/                      # 图标超采样生成器 & 本地静态/协议契约校验脚本
├── .github/workflows/build-ipa.yml # Xcode 27 云端未签名 IPA 打包 + Mach-O SDK >= 27 验包守卫
├── project.yml                   # XcodeGen 工程声明
└── appsource.json                # 全能签软件源清单
```

---

## 本地校验与构建

```powershell
# 1. 在 Windows 本地生成 1024x1024 应用图标并运行全套静态 + LDF1 协议契约校验
D:\Python312\python.exe -X utf8 D:\LapDuo\scripts\generate_icons.py
D:\Python312\python.exe -X utf8 D:\LapDuo\scripts\verify_project.py

# 2. 在 macOS (Xcode 27+) 运行核心包单元测试并生成工程
swift test --package-path Packages/LapDuoCore
xcodegen generate
```

## License

MIT License.
