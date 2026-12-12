# MobaMac 产品需求规格与技术架构设计（PRD）

> **项目定位**：面向 macOS（Apple Silicon / macOS 14+）的原生全能终端与运维工作台，融合 **MobaXterm 的高效率工作流（SSH + 自动跟随 SFTP + 会话树 + 监控 + 多协议）**、**现代 macOS 原生视觉与性能**，以及 **智能命令自动补全、纠错与高危防护**。

---

## 1. 基本信息与技术前提

| 项目 | 规格 |
| :--- | :--- |
| **应用名称** | **MobaMac** |
| **源码路径** | `MobaMac`（SwiftPM 独立工程） |
| **技术栈** | Swift 6 + SwiftUI + AppKit + `SwiftTerm`（SwiftPM 构建，直接打包独立 `.app` / `.dmg`，无需完整版 Xcode） |
| **设计风格** | 现代 macOS 原生风格（清爽、高可读性、原生侧边栏与自适应浅色/深色主题，兼顾高效率运维布局） |
| **系统兼容** | macOS 14.0+，复用系统 OpenSSH（当前环境已验证为 `OpenSSH_10.3p1`）与 macOS Keychain |
| **交付方式** | 按 **Phase 1 → Phase 2 → Phase 3** 三阶段迭代交付，每阶段均产出可双击运行的 `MobaMac.app` |

---

## 2. 整体架构设计

```mermaid
flowchart TD
    UI["SwiftUI + AppKit 主工作台 (多标签 / 递归分屏 / SFTP / 监控栏 / 命令面板)"]
    
    subgraph Core["核心业务层 (Core)"]
        SM["SessionManager (会话树 / ~/.ssh/config 同步 / 分组标签)"]
        WM["WorkspaceManager (标签页 / 递归分屏 / MultiExec 广播)"]
        INTEL["CommandIntelligence (补全引擎 / 拼写纠错 / 高危拦截 / 报错诊断 / 可选 AI)"]
        HL["SyntaxHighlightFilter (非全屏输出流正则着色)"]
        MACRO["Snippet & Macro Engine (快捷命令变量 / 录制回放)"]
    end

    subgraph Transport["协议传输层 (Transport)"]
        SSH["OpenSSH ControlMaster 复用引擎 + SSH_ASKPASS"]
        SFTP["原生 Swift SFTP v3 二进制客户端 (ssh -s sftp)"]
        MON["RemoteMonitorProbe (复用 ControlMaster 定时采集)"]
        TUN["TunnelManager (Local -L / Remote -R / SOCKS5 -D)"]
        LOCAL["LocalPTY (forkpty + 本地 Shell)"]
        SERIAL["SerialTransport (IOKit 枚举 + termios)"]
        TELNET["TelnetTransport (纯 Swift NWConnection + RFC854)"]
        VNC["VNCClient (纯 Swift RFB + CoreGraphics 渲染)"]
        RDP["RDPLauncher (.rdp 生成 + 唤起 Windows App)"]
    end

    subgraph Storage["本地持久化与安全层 (Storage)"]
        KC["macOS Keychain (密码 / 私钥口令 / AI Key)"]
        DB["本地 SQLite + JSON (会话树 / 历史命令 / 规则 / 宏)"]
    end

    UI --> SM & WM & INTEL & MACRO
    WM --> HL
    HL --> SSH & LOCAL & SERIAL & TELNET
    SSH --> SFTP & MON & TUN
    UI --> VNC & RDP
    SM --> KC & DB
    INTEL --> DB & SFTP & KC
```

### 关键架构选型理由

1. **为什么选择「OpenSSH ControlMaster + 原生 Swift SFTP 二进制客户端」？**
   - **100% 兼容现有配置**：自动支持 `~/.ssh/config`、`ProxyJump`、`ProxyCommand`、`ssh-agent`、硬件密钥，以及老旧交换机/防火墙/传统 Linux 常见的旧加密算法（`ssh-rsa`、`diffie-hellman-group14-sha1` 等可按会话开启兼容模式）。
   - **一次登录，四处复用**：交互终端、SFTP 文件浏览器、底部资源监控、SSH 端口转发全部复用同一条主控连接（`ControlPath`），无需重复输入密码或二次认证。
   - **真正的原生 SFTP 体验**：通过 `ssh -o ControlPath=... -s <host> sftp` 通道直接用 Swift 实现 SFTP v3 二进制协议（`OPENDIR` / `READDIR` / `STAT` / `READ` / `WRITE` / `MKDIR` / `REMOVE` / `RENAME` / `SETSTAT`），不依赖脆弱的文本输出解析，支持精确字节进度条、大文件并发传输、暂停/取消与目录递归同步。
   - **Keychain 无感认证**：借助 OpenSSH 的 `SSH_ASKPASS` + `SSH_ASKPASS_REQUIRE=force`，将存储在 macOS Keychain 中的密码/私钥口令通过本地一次性 Unix Socket 安全传递给认证流程，不落盘、不暴露于进程命令行参数。

---

## 3. 主界面布局规划

```text
┌──────────────────────────────────────────────────────────────────────────────────────┐
│  ● ● ●   [🏠 首页] [⚡ prod-web-01] [⚡ core-fw] [+ 新建]    [分屏▾] [⚡MultiExec] [🔍⌘K] │
├────────────────────┬─────────────────────────────────────────────────┬───────────────┤
│ [会话树] [SFTP]    │                                                 │ 快捷命令 /    │
│ 🔍 搜索会话/主机... │  root@prod-web-01:/var/log/nginx# tail -f err  │ 宏 / 隧道 /   │
│ ▾ 📁 生产环境       │  ┌─────────────────────────────────────────┐   │ AI 助手       │
│   🔴 prod-web-01   │  │ tail -f error.log      (远程路径补全)     │   │ (可折叠抽屉)  │
│   🔴 prod-db-01    │  │ tail -n 100 error.log  (历史命令)         │   │               │
│ ▾ 📁 网络设备       │  └─────────────────────────────────────────┘   │ ▸ 常用排查    │
│   🟠 core-fw (SSH) │  [正常渲染终端内容，IP / ERROR / WARN 自动高亮]   │   查端口占用  │
│   🟣 console (串口) │                                                 │   抓包 80口   │
│ ▾ 📁 ~/.ssh/config │  ⚠️ 检测到 Permission denied — [一键 sudo !!]    │   查看日志    │
│   🔗 bastion-bj    ├─────────────────────────────────────────────────┤               │
│                    │ CPU 14% ▂▃▄▂ │ MEM 6.2/16G │ DISK 48% │ ↓12K ↑4K │               │
└────────────────────┴─────────────────────────────────────────────────┴───────────────┘
```

- **左侧边栏**：支持在「会话树」与「SFTP」间快捷切换，也支持 **上下分栏同屏显示**（上方会话、下方 SFTP）。
- **底部传输与监控条**：SSH 会话底部默认展示精简的单行系统监控（点击可展开 CPU/内存/网络实时迷你波形图）；有文件传输时在 SFTP 底部平滑滑出传输队列与进度。
- **MultiExec 安全护栏**：开启同步输入时，所有参与广播的窗格四周显示醒目琥珀色边框，每个窗格标题栏提供独立勾选开关，防止误广播到生产关键主机。

---

## 4. 功能需求明细

### M1. 会话管理与凭据安全
- **树形目录管理**：支持无限级文件夹分组、拖拽排序、颜色徽章（如「生产/红」「测试/蓝」「网络设备/橙」）、收藏置顶、最近连接、全局模糊搜索（`Cmd+K`）。
- **认证与跳板机**：支持密码、私钥文件、系统 `ssh-agent`、多级跳板机（`ProxyJump` / 关联已有会话作为跳板机）、以及「兼容老旧设备算法」开关（自动附加旧 KEX/HostKey/Cipher 选项）。
- **`~/.ssh/config` 自动兼容**：实时监听并解析 `~/.ssh/config`（含 `Include` 指令），以独立只读分组呈现，支持一键直连或「克隆为托管会话」进行个性化配置。
- **Keychain 安全存储**：密码、私钥口令、AI API Key 全部存入 macOS Keychain；普通会话元数据与分组结构保存至 `~/Library/Application Support/MobaMac/`。

### M2. 原生终端引擎与多视图协作
- **高性能原生终端**：基于 `SwiftTerm`，支持 VT100/Xterm-256color/TrueColor、中文 CJK 宽字符、鼠标事件、OSC-52 剪贴板同步、选中即复制（可配置）、右键粘贴、终端内正则查找（`Cmd+F`）、自定义字体与主流配色方案（Dark/Light/Dracula/One Dark/Solarized/Nord）。
- **任意分屏布局**：支持标签页内递归水平/垂直拆分、拖拽调整比例、快捷 2 分屏/4 分屏模板、单窗格临时最大化（Zoom `Cmd+Shift+Enter`）。
- **MultiExec 多终端同步输入**：将键盘输入同步广播至当前标签页内勾选的多个窗格（支持一键全选/排除特定窗格）。
- **终端输出语法高亮**：
  - 针对非全屏交互流（自动检测并跳过 `vim`/`less`/`top`/`htop` 等 Alternate Screen 模式，且不覆盖已有 ANSI 颜色）。
  - 内置规则集：**通用运维**（IPv4/IPv6、MAC、URL、路径、`ERROR`/`FATAL`/`FAIL` 红色、`WARN` 黄色、`OK`/`SUCCESS`/`UP` 绿色、时间戳）、**网络设备/日志增强**，并支持用户自定义正则规则与配色。

### M3. SFTP 侧边栏与远程文件编辑
- **目录自动跟随（Follow Terminal Folder）**：
  - 优先响应标准 OSC 7 转义序列；
  - 对未配置 OSC 7 的通用 Linux 服务器，自动结合终端 `cd` 指令与提示符路径识别 + SFTP `REALPATH` 校验（可选启用无感 `/proc/<pid>/cwd` 探测），做到主流发行版开箱即用。
- **完整文件管理**：路径面包屑导航、快速路径跳转、新建文件/目录、重命名、删除（二次确认）、`chmod` 权限可视化编辑、隐藏文件显隐开关、按名称/大小/修改时间排序。
- **拖拽传输与队列**：支持从 Finder 拖入上传、拖出到本地下载、多文件/递归文件夹传输、实时速度与进度条、取消任务。
- **双击编辑自动回传**：双击远程文本/配置文件时下载到隔离临时区，使用内置轻量编辑器或用户指定的 macOS 编辑器（VS Code / Cursor / Zed / TextEdit）打开；通过文件事件监听（`DispatchSource`）检测保存动作（`Cmd+S`），**自动回传远程覆盖并弹出轻提示**。

### M4. 远程服务器实时状态监控
- 复用当前 SSH 的 `ControlMaster` 通道，每 2–3 秒执行一次极轻量的单行 `/proc` + `df` 采集脚本（无远程 Agent 部署要求，后台标签页自动降频/暂停）。
- 底部常驻紧凑指标条：CPU 使用率、内存已用/总量、1/5/15 分钟负载、根分区磁盘占用、实时网卡收发速率（KB/s 或 MB/s）。
- 点击展开浮层：显示主机名、内核与发行版（Ubuntu/CentOS/Kylin/Debian 等）、Uptime、各挂载点磁盘进度条、近 60 秒 CPU/内存/网络迷你趋势图。

### M5. 智能命令补全、错误检测与高危拦截（核心亮点）

> 该模块遵循 **「不干扰原生 Shell、进入全屏程序自动静默、本地零延迟优先」** 原则，随时可按标签页一键开关。

1. **本地离线补全引擎（零延迟、零网络依赖）**
   - **Ghost Text 行内灰字预测**：类似 Fish Shell，基于本机 SQLite 历史命令（按当前主机优先 + 全局高频兜底），按 `→` 快速采纳。
   - **浮动补全菜单**：
     - 内置高频运维/网工命令与参数词典（`systemctl`、`journalctl`、`tcpdump`、`ss`、`ip`、`iptables`/`nft`、`docker`、`kubectl`、`tar`、`rsync`、`find`、`grep`、`chmod`、`nginx`、`git` 等），附简明中文说明。
     - **远程路径补全**：异步利用当前 SFTP 目录缓存补全远端文件/目录路径，不干扰终端输入流。
     - **快捷命令片段检索**：输入触发前缀快速匹配用户保存的 Snippets。
2. **输入前实时纠错与高危命令拦截**
   - **拼写与基础语法检测**：常见命令误拼提示（如 `systmctl` → `systemctl`、`gti` → `git`、`ifconifg` → `ifconfig`、`tcpudmp` → `tcpdump`）、未闭合单双引号、错误括号匹配、危险空格缺失（如 `rm -rf/`）。
   - **高危命令防护（支持按环境标签分级）**：
     - 匹配危险模式：`rm -rf /`、`rm -rf *`、`mkfs.*`、`dd of=/dev/...`、`> /etc/...`、`iptables -F`、`reboot`/`poweroff`/`halt`、`chmod -R 777 /` 等。
     - 对标记为「生产环境」的会话，按下回车前弹出醒目确认条，防止手滑酿成事故。
3. **执行后报错识别与一键修复**
   - 监听命令输出中的常见错误特征（`command not found`、`Permission denied`、`No such file or directory`、`Address already in use`、`Connection refused`、`read-only file system` 等）。
   - 在终端底部弹出非侵入式建议胶囊，例如：检测到 `Permission denied` 提供「一键 `sudo !!`」、检测到缺少 `netstat` 提示改用 `ss -tunlp`。
4. **可选 AI 增强（默认关闭，用户按需配置）**
   - 支持配置任意 OpenAI 兼容接口（API Base URL / Model / API Key 存 Keychain）或本地 **Ollama**。
   - **`Cmd+I` 自然语言转命令**：输入中文需求（如「抓 eth0 网卡 443 端口的包并保存到 /tmp/a.pcap」），直接生成可解释命令并允许一键填入输入框（不自动回车执行）。
   - **报错深度排障**：点击报错胶囊上的「AI 分析」或选中一段报错日志右键解释，自动脱敏敏感凭据后给出排障步骤与修复命令。

### M6. 效率套件（快捷命令 / 宏 / SSH 隧道）
- **快捷命令（Snippets）**：分组管理、支持参数占位符（如 `tcpdump -i {{iface}} port {{port}} -w /tmp/{{name}}.pcap` 弹窗填参后发送）、支持发送至当前窗格或全部 MultiExec 窗格。
- **宏录制与回放（Macros）**：点击录制捕获键盘输入序列与按键间隔，保存为命名宏，支持在任意终端一键回放。
- **SSH 隧道 / 端口转发管理**：
  - 可视化表单创建 **Local (`-L`)**、**Remote (`-R`)**、**Dynamic SOCKS5 (`-D`)** 转发规则。
  - 展示直观链路拓扑（如 `本机 :18080 ──▶ 跳板机 ──▶ 内网 10.0.0.5:80`），支持启停开关、状态灯、断线自动重连与日志查看。

### M7. 多协议扩展
- **本地 Shell**：直接启动本机 `$SHELL`（zsh/bash），支持同窗口混排与分屏。
- **串口（Serial）**：通过 `IOKit` 自动发现 `/dev/cu.*` USB 转串口设备，支持波特率（9600–921600）、数据位、校验位、停止位、流控配置，适配交换机/防火墙 Console 调试。
- **Telnet**：纯 Swift 基于 `Network.framework` 实现 RFC 854 协议协商（`NAWS`/`TTYPE`/`ECHO`/`SGA`），无需外部 `telnet` 命令。
- **VNC**：纯 Swift 实现基础 RFB 客户端，在应用标签页内原生渲染画面并支持键盘/鼠标交互与剪贴板同步。
- **RDP**：在会话树中统一管理主机、端口、分辨率、用户名（凭据入 Keychain），双击时自动生成临时 `.rdp` 配置并唤起 macOS 官方 **Windows App**（原 Microsoft Remote Desktop）。

---

## 5. 分阶段迭代交付路线图

### Phase 1 — 核心可用版（可替代日常主力 SSH + SFTP 工具）
- [x] 创建 `MobaMac` SwiftPM 工程架构、打包脚本（生成独立 `.app`）与应用图标
- [x] 现代 macOS 主窗口框架：多标签栏、可折叠侧边栏、浅色/深色主题、设置面板
- [x] 会话树形管理（文件夹、环境色标、增删改查、搜索）+ `~/.ssh/config` 自动读取 + Keychain 密码/私钥托管 + 跳板机与老旧算法兼容选项
- [x] 本地 Shell 终端 + SSH 终端（OpenSSH `ControlMaster` + `SSH_ASKPASS` + `SwiftTerm` 原生渲染）
- [x] **侧边栏 SFTP 原生客户端**（目录浏览、自动跟随终端目录、上传/下载/拖拽、文件管理、传输进度条、双击外部编辑保存自动回传）

### Phase 2 — 运维效率全套工具
- [x] 标签页内递归分屏（水平/垂直拆分、布局预设、窗格最大化）+ **MultiExec 多端同步输入**（带安全护栏与单窗格勾选）
- [x] 底部**远程服务器实时状态监控**（CPU / 内存 / 负载 / 磁盘 / 网卡流量 + 可展开迷你趋势图）
- [x] **终端输出语法高亮引擎**（内置运维/网络规则 + 自定义正则编辑器 + 全屏程序自动避让）
- [x] **快捷命令（Snippets 含模板变量）**与**宏录制回放（Macros）**
- [x] **SSH 隧道 / 端口转发可视化管理器**（`-L` / `-R` / `-D` 启停与拓扑展示）

### Phase 3 — 智能命令助手 + 全协议扩展
- [x] **本地离线智能命令引擎**：行内 Ghost 历史预测 + 运维命令词典/SFTP 路径浮动补全 + 拼写与语法检查 + 生产环境高危命令拦截 + 执行后报错胶囊建议
- [x] **可选 AI 增强模块**：OpenAI 兼容接口 / 本地 Ollama 配置、`Cmd+I` 自然语言转命令、选中日志一键排障
- [x] **多协议完整接入**：串口（`IOKit` + `termios`）、Telnet（纯 Swift RFC 854）、VNC（标签页内原生 RFB 视图）、RDP（自动生成 `.rdp` 唤起 Windows App）
