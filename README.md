<p align="center" width="100%">
<img src="./Docs/logo.png" />
</p>

<h1 align="center">Synctrain（星露谷物语跨端存档同步定制版）</h1>

本仓库 fork 自 [pixelspark/sushitrain](https://github.com/pixelspark/sushitrain)（App Store 名称：**Synctrain**），在完全不改动 Go 同步内核的前提下，针对 **《星露谷物语》（Stardew Valley）在 iPhone、iPad、Mac、Windows 之间通过自建 Syncthing 服务器同步存档** 的实际痛点，在 Swift 层做了四项实用改造。

---

## 为什么要改原版？

用原版 Synctrain 在 iOS 上同步星露谷存档，日常会遇到四个麻烦：

1. **原版快捷指令不等同步真正完成**：原版「后台同步」动作最多只跑十来秒，而且不会主动重扫外部目录（iOS 默认不开启文件监听），经常出现手机刚打完一天关闭游戏、存档其实还没传上去，或者换设备开游戏时拉到的还是旧档。
2. **看不出当前同步下来的是哪天的档**：存档文件夹名叫 `农场名_一串数字`，不进游戏根本不知道里面是第几年几季几日、刚才那台电脑的档到底传过来没有，也容易踩到 PC 先升级游戏版本导致手机打不开存档的坑。
3. **冲突了不容易第一时间发现**：万一两台设备同时改出了 `*.sync-conflict-*` 文件，埋在子目录里很难察觉，继续往下玩只会越乱越深。
4. **新设备配置繁琐**：每次在 iPhone 或 iPad 新装客户端，都要手动关公网发现和中继、手填服务器地址、再逐行粘贴十几条忽略规则。

---

## 本分支新增功能

### 1. 「同步文件夹直到完成」快捷指令（`SynchronizeUntilCompleteIntent`）
专为 iOS「快捷指令 → 自动化」新增了一个真正可靠的同步动作：
- 运行后**先强制触发一次文件夹重新扫描（rescan）**，确保刚睡醒保存的新档立刻进入索引；
- 随后轮询等待本地状态变为空闲（`idle`）、待下载文件数为 `0`，且在线远端服务器完成度达到 `100%`；
- 返回明确的布尔值 `Succeeded` 与文字摘要 `Summary`：如果没联网、超时，或者目录里出现了 `*.sync-conflict-*` 冲突文件，直接返回失败并说明原因，方便快捷指令弹窗拦住你。

### 2. 星露谷农场信息面板（`StardewFarmsSection`）
当同步目录里包含星露谷农场子目录时，文件夹页面顶部和设置页会自动展示农场卡片（普通非星露谷文件夹不显示任何多余内容）：
- 只读取每个农场下约几十 KB 的 `SaveGameInfo`（不加载数 MB 的主存档），展示**农场名、农夫名、游戏内日期（第几年 · 季节 · 日期）、游玩时长、存档修改时间**；
- **最后游玩设备**：读取 Syncthing 索引中的最后修改设备短 ID（即使经过中心服务器中转也保留原始修改端），支持显示 `本机`、编译期预设设备名或点击随时修改备注（如 `Windows`、`Mac`、`iPad`）；
- **紧急存档提醒**：检测到 iOS 中途退出留下的 `EMERGENCY_SAVE` 或 `*_SVEMERG` 时给出提示，提醒进游戏时别误点「恢复上次中断的进度」以免盖掉新档；
- **自动版本比对**：后台每天最多查一次苹果公开的 App Store 版本接口（离线自动跳过），取前三位主版本号与存档版本双向比对。不管是电脑 Steam 升了新版而手机版还没上架，还是存档版本刚发生跳变，都会提前给出警告。

### 3. 同步冲突通知与双存档对比（`ConflictMonitor`）
- 一旦扫描或同步过程中发现 `*.sync-conflict-*` 文件，立即发送 iOS 本地通知（同一未解决冲突不重复轰炸，解决后自动重置）并更新桌面角标；
- 在首页「需要关注的文件夹」、文件夹顶部和对应农场卡片里同时亮起红字提醒；
- **只展示对比，绝不替你删文件**：农场卡片内直接并排展示**当前主存档**与**冲突副本**的**游戏内日期、文件修改时间、来源设备**（遇到只有主存档冲突文件时采用流式读取提取日期，不占内存），由你自己核对后决定保留哪一份。

### 4. 编译期服务器预设与一键星露谷忽略规则
- **首次启动自动配好私有服务器**：如果在编译时传入了可选的服务器参数，新装 App 首次启动会自动关闭全局发现、本地广播、STUN、NAT 和公网中继，自动添加中心服务器（压缩设为 `always`），并跳过首次启动的 5 页引导页。不传参数则保持原版行为。
- **一键填入忽略规则**：在「要忽略的文件」编辑页新增了 **「设为星露谷物语忽略规则」** 按钮，点一下即可填入适配 Windows / macOS / iOS 的 13 条忽略规则：
  ```gitignore
  (?d).DS_Store
  (?d)Thumbs.db
  (?d)desktop.ini
  .AppleDB
  .AppleDesktop
  .Trashes
  .Spotlight-V100
  .localized
  .Trash
  (?d)steam_autocloud.vdf
  /StardewScreenShots
  *EMERGENCY_SAVE*
  *_SVEMERG
  ```

---

## 推荐的跨端同步用法

- **拓扑结构**：一台 24 小时在线的轻量云服务器跑官方 Syncthing Docker 作为中心节点（开启 Staggered 历史版本和定时备份），Mac、Windows、iPhone、iPad 只连这台中心服务器，关闭 Steam 云存档。
- **各端同步目录**（注意每台设备都同步**直接包含 `农场名_数字` 子文件夹的那一层**）：
  - **Windows**：`%APPDATA%\StardewValley\Saves`
  - **macOS**：`~/.config/StardewValley/Saves`
  - **iPhone / iPad**：添加外部文件夹，选到 `文件 App → 我的 iPhone（或 iPad）→ Stardew Valley` 根目录，**关闭「选择性同步」**，并在高级设置中应用星露谷忽略规则。
- **iOS 快捷指令自动化（两条）**：
  1. **当《星露谷物语》打开时（立即运行）**：执行 `同步文件夹直到完成` → 若 `成功` 为是则弹横幅通知「存档已最新，可以开玩」；否则**显示提醒**弹出返回摘要（没网或有冲突时直接拦在标题画面）。
  2. **当《星露谷物语》关闭时（立即运行）**：执行 `同步文件夹直到完成` → 若 `成功` 为是则通知「存档已上传」，否则弹窗提醒。

---

## 自行编译说明

### 环境准备
- macOS + Xcode（带 iOS SDK）+ Apple 开发者签名证书
- Go（建议通过 Homebrew 安装：`brew install go`）

### 1. 构建 Go 框架
```bash
cd SushitrainCore
make
```
构建完成后会在 `SushitrainCore/build/` 下生成 `SushitrainCore.xcframework`。

### 2. 本地签名配置（切勿提交到公开仓库）
1. 在 `Sushitrain.xcodeproj` 中将 `DEVELOPMENT_TEAM`、`PRODUCT_BUNDLE_IDENTIFIER` 以及 `SYNCTRAIN_APP_GROUP` 改为你自己的开发者团队与标识符；
2. 从 `Sushitrain/Sushitrain.entitlements` 中移除个人开发者账号无法申请的 `com.apple.developer.device-information.user-assigned-device-name` 权限项。

### 3. 可选编译期注入参数
`Sushitrain/Info.plist` 预留了四个空占位变量，仓库里不保存任何服务器或设备信息。打包自用时可通过 `xcodebuild` 命令行参数注入（全都不传即退化为原版空白配置）：

| 构建变量 | 说明 | 示例（占位符） |
|---|---|---|
| `STARDEW_PRESET_SERVER_ID` | 中心服务器完整 56 位设备 ID | `XXXXXXX-XXXXXXX-...-XXXXXXX` |
| `STARDEW_PRESET_SERVER_ADDRESSES` | 中心服务器连接地址（逗号分隔） | `tcp://sync.example.com:22000,quic://sync.example.com:22000` |
| `STARDEW_PRESET_SERVER_NAME` | 中心服务器显示名称 | `Stardew-Hub` |
| `STARDEW_DEVICE_LABELS` | 星型拓扑下各端 7 位短 ID 对应的设备名 | `AAAAAAA=Windows,BBBBBBB=Mac,CCCCCCC=iPad,DDDDDDD=iPhone` |

命令行编译示例：
```bash
xcodebuild -project Sushitrain.xcodeproj \
  -scheme Synctrain \
  -configuration Release \
  -destination "generic/platform=iOS" \
  STARDEW_PRESET_SERVER_ID="XXXXXXX-XXXXXXX-XXXXXXX-XXXXXXX-XXXXXXX-XXXXXXX-XXXXXXX-XXXXXXX" \
  STARDEW_PRESET_SERVER_ADDRESSES="tcp://sync.example.com:22000,quic://sync.example.com:22000" \
  STARDEW_PRESET_SERVER_NAME="Stardew-Hub" \
  STARDEW_DEVICE_LABELS="AAAAAAA=Windows,BBBBBBB=Mac,CCCCCCC=iPad,DDDDDDD=iPhone" \
  -allowProvisioningUpdates build
```

---

## License & Upstream Attribution

本仓库二次开发新增代码同样遵循 **Mozilla Public License 2.0 (MPL-2.0)** 开源许可。感谢原作者 Tommy van der Vorst 开发并开源了优秀的 Sushitrain / Synctrain，以下保留原项目的完整版权与商标声明：

---

Sushitrain, Synctrain are (C) Tommy van der Vorst (tommy@t-shaped.nl), 2024-2026.

Except when explicitly noted otherwise, the code in this repository is licensed under the Mozilla Public License 2.0.
Read the license [here](./LICENSE). Contributors to this repository agree to license their contributions under this license.

The initial [3D logo model](./Assets/Sushitrain%20glass%20icon.blend) was made by [Kai Werder](https://werder.fyi) in 2025 with
Blender 4.5.1 LTS, and is distributed under the Mozilla Public License 2.0.

The following items are explicitly _not_ licensed under the abovementioned license. Instead all rights are reserved by the
author / the respective owners:

- The name 'Sushitrain' and the name 'Synctrain'
- The final logo files, contained in:
  - [AppIcon.appiconset](./Sushitrain/Assets.xcassets/AppIcon.appiconset/)
  - [Sushitrain glass.icon](./Assets/Sushitrain%20glass%20icon.icon/)
  - [Sushitrain.icon](./Assets/Sushitrain.icon/)
  - [logo.png](./Docs/logo.png)

Syncthing is a trademark of the Syncthing Foundation. Read more over at [syncthing.net](https://syncthing.net). This project
is not endorsed by, nor affiliated with, neither Syncthing contributors nor the Syncthing Foundation.
