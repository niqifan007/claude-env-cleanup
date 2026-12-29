# claude-env-cleanup

[English](./README.md) | 简体中文

一个面向 **AI Coding Agent**（支持 Antigravity、Codex、Claude Code、Cursor 等 Agent Skills 生态）的 **Claude 本地环境排查与深度清理 Skill**，覆盖 **Windows（含新版 MSIX、CoworkVMService 与 WSL）**、**macOS** 和 **Linux**。

---

## 为什么需要这个 Skill？

常规卸载和市面上大多数旧清理脚本，经常会漏掉以下几个真实踩坑点：

1. **新版 Windows MSIX 的持久化目录不会被卸载删除**：MSIX 版 Claude Desktop 将 `ant-did`、`ant-device-registry.json`、`ccd-ids.json`、内置 `claude.exe` 与登录态存在 `%LOCALAPPDATA%\Claude-Data\`，官方 `README.txt` 明确说明“卸载和 Windows 重置都不会删除该目录”。
2. **后台常驻服务容易漏查**：MSIX 版附带名为 `CoworkVMService` 的开机自启服务（可执行文件为 `cowork-svc.exe`，不匹配 `*claude*`），且 `C:\ProgramData\Claude` 归属 `SYSTEM` 权限。停服务只停止运行，卸载 MSIX 应用包（`-UninstallApp`）才会注销该服务。
3. **PowerShell 5.1 删除 NTFS Junction 存在“连坐误删”风险**：如果你用 `npx skills` 等工具管理技能，`~/.claude/skills/` 下通常是指向 `~/.agents/skills/` 的目录联接（NTFS Junction）。在 Windows PowerShell 5.1 中直接 `Remove-Item -Recurse` 可能穿透联接误删共享技能源文件。本 Skill 的清理脚本采用**严格逐层非递归遍历（绝不调用 `Remove-Item -Recurse`）**，将所有 ReparsePoint/Junction 视为叶子节点先安全解链；若任何枚举或解链失败立即中止父目录删除；若 `~/.claude` 本身就是软链/联接，保留模式会直接拒绝进入。
4. **WSL 双环境盲区**：只清了 Windows 宿主，却遗漏了 WSL（如 Ubuntu）中的 `~/.claude`、`~/.claude.json*`、`~/.local/{bin,share,state}/claude`、`~/.config/claude` 与缓存。本脚本以 UTF-16LE 正确解析 WSL 发行版列表并通过纯 LF 字节流传递命令，同时支持 `-RunningWslOnly` 避免拉起已停止的发行版。
5. **代理客户端误判陷阱**：电脑上装过多个代理软件时，容易误读旧软件遗留的配置文件。本 Skill 的网络排查指南要求**先通过运行中核心进程的 `ParentProcessId` 反查真正活跃的代理客户端**，并核查真实路由日志，避免误诊。
6. **旧会话记录携带旧账号标识**：提醒切勿将旧 `~/.claude/projects/` 或 `sessions/` 的 `.jsonl` 记录迁移给新账号或执行 `--resume`。
7. **新建 Chrome 资料时反复提示安装 Claude**。Windows 卸载客户端后可能仍保留扩展安装注册项。审计脚本会检查这些注册项，并列出仍有 Claude 扩展文件的 Chrome 资料。

---

## 核心安全设计

- **先只读排查，确认后再动手**：内置只读审计脚本，先输出本机完整清单，绝不未经用户同意直接删文件。
- **默认 Dry-Run 演练模式**：清理脚本默认只预览（`DRY-RUN`），必须显式传入 `-Execute`（Windows）或 `--execute`（macOS/Linux）才会执行删除，且每一步均校验删除后置条件，失败或需提权时返回非零退出码。
- **清晰的作用域隔离**：
  - `-Desktop` / `--desktop`：清理客户端数据、缓存、日志与注册表（不删程序本体）；
  - `-UninstallApp` / `--uninstall-app`（macOS 专用）：卸载应用本体与安装目录；
  - `-Cli` / `--cli`：清理 Claude Code（可加 `-KeepCustomConfig` / `--keep-custom` 保留 `skills/`、`plugins/`、`settings.json`、`CLAUDE.md`）；
  - `-Wsl`：清理 WSL 发行版中的 Claude Code 数据；
  - `-ChromeExtension`（Windows 单独选用）只清理当前用户的 Claude 扩展标准安装注册项。机器级注册项和浏览器资料仅做只读检查。
  - `-ThirdPartyCaches`（Windows 可选）：清理第三方宿主缓存（如 `~/.t3/caches/claudeAgent.json`）。
- **明确区分自动清理与手动项**：Windows 凭据管理器、macOS Keychain、环境变量、全局 `npm`/`pnpm`/`bun`/`winget`/`brew` 包与浏览器站点数据仅做只读审计提示，不静默篡改；清理完成后需独立重跑审计脚本核验 `remaining / preserved / failed / unknown` 四类状态。
- **严格脱敏**：不打印 OAuth Token、API Key、代理认证信息、未脱敏的命令行参数或订阅链接；Windows 凭据扫描使用不依赖系统语言的 Win32 `CredEnumerateW` 接口仅读取目标名。

---

## 目录结构

```text
claude-env-cleanup/
├── README.md
├── README_ZH.md
├── LICENSE
├── tests/chrome-extension.ps1                 # Windows 注册表隔离测试
└── skills/
    └── claude-env-cleanup/
        ├── SKILL.md                           # Agent 主指令（4 阶段标准工作流）
        ├── references/
        │   ├── windows-checklist.md           # Windows（MSIX / CoworkVMService / WSL / 注册表）全清单
        │   ├── macos-linux-checklist.md       # macOS / Linux 全清单
        │   └── network-audit.md               # 只读代理与网络排查指南（含父进程反查）
        └── scripts/
            ├── audit-windows.ps1              # Windows + WSL 只读排查脚本（PS 5.1 & 7+）
            ├── clean-windows.ps1              # Windows + WSL 安全清理脚本（逐层非递归、防 Junction 误删）
            ├── audit-unix.sh                  # macOS / Linux 只读排查脚本
            └── clean-unix.sh                  # macOS / Linux 安全清理脚本
```

---

## 安装与使用

### 方式一：通过 `skills` CLI 安装（推荐）

```bash
npx skills add niqifan007/claude-env-cleanup
```

### 方式二：手动安装到任意支持 Agent Skills 的工具

将 `skills/claude-env-cleanup` 复制到对应工具的技能目录：

- **Antigravity / 通用工作区**：`.agents/skills/claude-env-cleanup` 或 `~/.gemini/config/skills/claude-env-cleanup`
- **Codex**：`~/.codex/skills/claude-env-cleanup`
- **Claude Code**：`~/.claude/skills/claude-env-cleanup`

安装后直接对 Agent 说：

> “帮我排查一下本机的 Claude 环境残留，先给我清理清单，我确认后再清理。”

### 方式三：独立运行脚本

**Windows（PowerShell 5.1 / 7+）：**

```powershell
# 1. 只读全面排查（-IncludeNetwork 附带活跃代理父进程检测；-RunningWslOnly 仅扫运行中的 WSL）
.\skills\claude-env-cleanup\scripts\audit-windows.ps1 -IncludeNetwork

# 2. 安全预览（默认 DRY-RUN，不会删除任何文件）
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -Desktop -Cli -Wsl -UninstallApp

# 3. 确认无误后执行（可选 -KeepCustomConfig / -ThirdPartyCaches / -RunningWslOnly）
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -Desktop -Cli -Wsl -UninstallApp -Execute

# 4. 独立复检验证
.\skills\claude-env-cleanup\scripts\audit-windows.ps1
```

如果只是新建 Chrome 资料时反复弹出 Claude 安装提示，可单独运行下面这组命令。机器级注册项请由管理员核查，已安装的扩展可在对应资料的 `chrome://extensions` 中查看和移除。

```powershell
.\skills\claude-env-cleanup\scripts\audit-windows.ps1 -RunningWslOnly
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -ChromeExtension
# 检查预览结果并确认删除后再执行
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -ChromeExtension -Execute
.\skills\claude-env-cleanup\scripts\audit-windows.ps1 -RunningWslOnly
```

**macOS / Linux：**

```sh
# 1. 只读排查
sh ./skills/claude-env-cleanup/scripts/audit-unix.sh

# 2. 安全预览（默认 DRY-RUN）
sh ./skills/claude-env-cleanup/scripts/clean-unix.sh --desktop --cli

# 3. 确认无误后执行（可选 --keep-custom；macOS 可加 --uninstall-app）
sh ./skills/claude-env-cleanup/scripts/clean-unix.sh --desktop --cli --execute

# 4. 独立复检验证
sh ./skills/claude-env-cleanup/scripts/audit-unix.sh
```

---

## 许可协议

[MIT License](./LICENSE)
