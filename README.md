# MobaMac

面向 macOS（Apple Silicon / macOS 14+）的原生全能终端与运维工作台，融合 MobaXterm 的高效率工作流（SSH + 自动跟随 SFTP + 会话树 + 监控 + 分屏广播 + 多协议）、现代 macOS 原生界面与性能，以及本地离线智能命令补全、纠错与高危防护。

![MobaMac 主工作台全景：SSH 终端 + 自动跟随 SFTP + 行内灰字补全 + 底部零 Agent 实时监控](docs/images/01-workbench-hero.png)

[查看更新记录](CHANGELOG.md)

## 下载与安装

前往 [GitHub Releases](https://github.com/Cang34/MobaMac/releases) 下载最新版 DMG（如 `MobaMac-1.0.7.dmg`，Apple Silicon, macOS 14+）。

1. 双击打开 DMG，将 `MobaMac.app` 拖入「应用程序（`/Applications`）」。
2. 应用目前为本地自签名，首次打开若系统提示「已损坏」或「无法验证开发者」，在终端执行以下命令清除隔离属性后再双击启动即可：

```bash
xattr -cr /Applications/MobaMac.app
```

## 界面与功能示意图

### 递归分屏 + MultiExec 同步广播 + 右侧效率抽屉
支持标签页内任意左右/上下拆分与四分屏网格，开启 MultiExec 时自带醒目橙色边框与「一键排除生产主机」安全护栏；右侧可折叠抽屉集成参数化快捷命令、操作宏录制回放与 SSH 端口转发隧道。

![MobaMac 递归分屏、MultiExec 同步广播安全护栏与右侧快捷命令/SSH 隧道抽屉](docs/images/02-split-multiexec-tools.png)

### 本地离线智能护栏 & 凭据加密双模式
所有高危拦截、报错诊断与超时快捷重连提示条均位于终端画布外侧，绝不遮挡命令行；凭据采用 Apple `CryptoKit` AES-256-GCM 硬件绑定加密存储，默认「始终允许（本次启动期间触控 ID / 本机密码验 1 次免输）」，同时单独提供「允许一次」与单主机「每次手动输入密码」策略。

![MobaMac 本地离线高危命令拦截、报错胶囊、按 R 键重连与 AES-256-GCM 凭据双模式](docs/images/03-intelligence-security.png)

### 原生架构示意图
纯 Swift 6 + SwiftUI + AppKit + SwiftTerm（Metal GPU 加速），基于 OpenSSH ControlMaster 单通道复用终端、原生 SFTP v3、零 Agent `/proc` 监控与隧道转发。

![MobaMac 原生架构示意图](docs/images/04-architecture.png)

## 核心特性一览

### Phase 1 — 核心 SSH + SFTP 工作台
- **会话管理与凭据安全**：无限级文件夹树、拖拽整理、环境色标（生产/测试/网络设备/开发）、收藏与最近连接、`~/.ssh/config`（含 `Include`）实时只读同步与一键克隆托管、本机 AES-256-GCM 硬件绑定加密凭据库（默认「始终允许」、单独列出「允许一次」、支持单主机「每次手动输入密码」）、跳板机（`ProxyJump` 或关联已有会话）与老旧设备加密算法兼容开关。
- **OpenSSH ControlMaster 复用 + `SSH_ASKPASS`**：终端、SFTP、底部资源监控与 SSH 隧道复用同一主控连接；无秘密落盘的一次性本地 Unix Socket 凭据桥接，支持主机指纹确认与交互重试。
- **原生 Swift SFTP v3 二进制客户端**：直接实现 SFTP v3 协议（非脆弱文本解析），支持目录自动跟随（OSC 7 + `cd` + 提示符识别 + `REALPATH` 校验）、面包屑与路径直达、Finder 拖拽上传、多文件/递归目录并发分块传输、进度与速度队列、可视化 `chmod`、内置轻量编辑器以及**双击外部编辑器（VS Code / Cursor / Zed / TextEdit）保存自动回传**。

### Phase 2 — 运维效率全套工具
- **递归分屏与 MultiExec 同步输入**：标签页内任意左右/上下拆分、可拖拽分隔条、四分屏网格模板、单窗格临时最大化（`⌘⇧↩`）；MultiExec 广播带醒目琥珀色边框、单窗格勾选开关与「一键排除生产主机」安全护栏。超过四个窗格时停用四宫格模板，最大化期间只向可见窗格广播。
- **远程服务器实时监控**：复用 ControlMaster 零 Agent 采集 `/proc` 与 `df`，底部紧凑指标条（CPU 波形、内存、负载、根分区磁盘、实时网卡上下行速率），点击展开 60 秒趋势图与各挂载点进度条。
- **终端输出语法高亮**：内置通用运维与网络日志正则规则，支持自定义正则与配色；自动识别 `vim`/`top`/`less` 等 Alternate Screen 全屏程序并静默避让，且不覆盖已有 ANSI 色彩。
- **右侧可折叠工具抽屉**：
  - **快捷命令（Snippets）**：分组管理、支持 `{{变量}}` 弹窗填参、支持广播至 MultiExec 窗格。
  - **宏录制回放（Macros）**：实时捕获键盘输入与按键间隔，支持正常速度/快速/广播回放。切换目标时会停止回放。识别到常见密码或验证码提示后录制自动暂停，敏感操作前也可手动暂停，保存前请检查预览。
  - **SSH 隧道管理器**：可视化配置 `-L` / `-R` / `-D` 转发，展示链路拓扑、启停开关、断线自动重连与日志面板。

### Phase 3 — 智能命令助手 + 全协议扩展
- **本地离线智能命令引擎**：
  - **行内光标后灰字补全（Fish / zsh-autosuggestions 风格）**：零遮挡直接渲染在终端光标后，按 `→` 一键采纳、按 `⌥→` 按词/路径分段采纳、按 `Esc` 隐藏；优先基于 SQLite 本机历史，并结合上下文感知的 SFTP 远端路径（如 `cd` 仅提示目录，非文件命令不乱弹文件）与高频运维词典；
  - 拼写与危险语法提示（`systmctl`、`gti`、`rm -rf/` 等）；
  - **高危命令拦截** 会在发送回车前拦截 `rm -rf /`、`rm -rf *`、`mkfs.*`、`dd of=/dev/...`、`iptables -F`、`reboot` 等命令。核对命令和环境后，在对应终端按 `Y` 或点击「立即执行」。再次回车或粘贴 `y` 不会确认。
  - **报错胶囊建议**：位于终端画布底部外侧（不遮挡命令行），自动识别 `Permission denied`（一键 `sudo`）、缺少 `netstat`/`ifconfig`、`Address already in use`、`No space left on device` 等。
- **可选 AI 增强（默认关闭）**：支持任意 OpenAI 兼容 API 或本地 Ollama，API Key 加密存储于本机凭据库，发送日志前自动脱敏私钥/Token/密码；支持 `⌘I` 自然语言转命令（仅填入不自动执行）与选中报错一键排障。
- **全协议扩展**：本地 Shell、SSH、**串口**（`IOKit` 自动枚举 `/dev/cu.*` + `termios`/`IOSSIOSPEED`）、**Telnet**（纯 Swift `NWConnection` RFC 854 `NAWS`/`TTYPE`/`ECHO`/`SGA`）、**VNC**（纯 Swift RFB 3.3/3.8 + CoreGraphics 标签页内原生渲染与键鼠/剪贴板同步）、**RDP**（生成 `.rdp` 唤起 macOS Windows App）。

## 常用快捷键

| 快捷键 | 功能 |
| :--- | :--- |
| `⌘T` | 新建本地终端标签 |
| `⌘N` | 新建会话 |
| `⌘K` | 全局模糊搜索 / 快速连接（支持 `user@host:port`、`telnet://`、`vnc://`、`rdp://`） |
| `⌘I` | AI 自然语言转命令 |
| `⌘D` / `⌘⇧D` | 左右分屏 / 上下分屏 |
| `⌘⇧↩` | 临时最大化 / 恢复当前分屏窗格 |
| `⌘⇧M` | 开启 / 关闭 MultiExec 同步广播 |
| `⌘F` | 终端内查找（支持正则） |
| `Y` / `N`（高危确认时） | 在当前终端按 `Y` 执行，按 `N`、`Esc` 或 `Ctrl+C` 取消，字母不区分大小写 |
| `⌘\` / `⌘⇧T` | 显示/隐藏左侧边栏 / 右侧效率抽屉 |
| `R` / `↩`（断开时） | 会话超时或断开后直接按 `R` 或回车立即重连（连接中可用 `⌘⇧R` 强制重连） |
| `⌘W` | 关闭当前窗格或标签 |
| `⌘,` | 打开偏好设置 |

## 构建、测试与打包（无需完整版 Xcode）

```bash
# 运行全部单元与 SFTP 端到端集成测试
./scripts/run_tests.sh

# 编译打包独立可双击运行的 dist/MobaMac.app
./scripts/build_app.sh

# 同时生成安装包 dist/MobaMac-1.0.7.dmg
./scripts/build_app.sh --dmg
```
