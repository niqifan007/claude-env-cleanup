# claude-env-cleanup

English | [简体中文](./README_ZH.md)

An Agent Skill (compatible with Antigravity, Codex, Claude Code, Cursor, and
other Agent Skills harnesses) for **auditing, diagnosing, and cleanly resetting
or uninstalling local Claude Desktop and Claude Code environments** across
**Windows (MSIX, `CoworkVMService`, and WSL)**, **macOS**, and **Linux**.

---

## What Makes This Skill Different

Standard uninstallers and older cleanup scripts commonly miss several real-world
traps:

1. **Windows MSIX `Claude-Data` persistence**: Modern MSIX Claude Desktop stores
   device IDs (`ant-did`, `ant-device-registry.json`, `ccd-ids.json`), cookies,
   sessions, and an embedded `claude.exe` inside `%LOCALAPPDATA%\Claude-Data\`.
   Its own `README.txt` confirms standard Windows Uninstall and App Reset do not
   remove it.
2. **Hidden `CoworkVMService` background service**: The service binary is named
   `cowork-svc.exe` (does not match `*claude*`) and writes `SYSTEM`-owned logs
   to `C:\ProgramData\Claude`. Stopping the service halts it, while uninstalling
   the MSIX package (`-UninstallApp`) removes its registration.
3. **PowerShell 5.1 NTFS Junction footgun**: Skill managers such as `npx skills`
   link shared skills into `~/.claude/skills/` via NTFS Directory Junctions
   pointing to `~/.agents/skills/`. Naive `Remove-Item -Recurse` in PowerShell
   5.1 can traverse junctions and wipe shared targets. `clean-windows.ps1` uses
   a **strictly non-recursive, level-by-level walker** (never calls
   `Remove-Item -Recurse`), unlinks every reparse point as a terminal leaf,
   aborts parent removal on any enumeration/unlink error, and refuses
   preservation mode if `~/.claude` itself is a symlink or junction.
4. **WSL dual-environment residues**: Cleaning Windows alone misses
   `~/.claude`, `~/.claude.json*`, `~/.local/{bin,share,state}/claude`,
   `~/.config/claude`, and `~/.cache/claude*` inside installed WSL distros.
   Distro names are decoded cleanly as UTF-16LE, shell commands are sent over
   LF-only stdin bytes, and `-RunningWslOnly` avoids starting stopped distros.
5. **Active proxy client verification**: Instead of reading the first stale
   proxy folder found in AppData, the network audit traces the running proxy
   core's `ParentProcessId` and checks actual routing logs.
6. **Stale session transcripts**: Warns never to carry old `~/.claude/projects/`
   or `sessions/` `.jsonl` transcripts into a fresh account or run `--resume`,
   as they embed prior account and organization UUIDs.
7. **Claude prompts in new Chrome profiles on Windows** can persist after
   uninstalling Desktop. The audit checks the external install registry keys
   and reports Claude extension files in individual Chrome profiles.

---

## Safety Guarantees

- **Read-only audit first**: Inspects the machine and presents a concrete
  checklist before modifying anything.
- **Dry-run by default & strict postcondition checks**: Cleanup scripts preview
  actions unless `-Execute` (Windows) or `--execute` (Unix) is passed, verify
  every deletion postcondition, and exit nonzero on failure or elevation needs.
- **Strict scope isolation**:
  - `-Desktop` / `--desktop`: app data, caches, logs, and HKCU registry keys
    (does not remove installation binaries);
  - `-UninstallApp` / `--uninstall-app` (macOS only): verified app package and
    install directories;
  - `-Cli` / `--cli`: Claude Code CLI files (optional `-KeepCustomConfig` /
    `--keep-custom` preserves `skills/`, `plugins/`, `settings.json`,
    `CLAUDE.md`);
  - `-Wsl`: Claude Code paths inside WSL distros;
  - `-ChromeExtension` (Windows opt-in) removes only the current user's
    standard Chrome registration for Claude. Machine-wide keys and browser
    profiles stay read-only.
  - `-ThirdPartyCaches` (Windows opt-in): third-party host caches such as
    `~/.t3/caches/claudeAgent.json`.
- **Automated vs manual boundary**: Credential Manager / Keychain entries,
  shell/OS env vars, global `npm`/`pnpm`/`bun`/`winget`/`brew` installs, and
  browser site data are audited read-only (never silently altered). Always run
  the separate audit script afterward to verify `remaining`, `preserved`,
  `failed`, and `unknown` states.
- **Secret redaction**: Never prints OAuth tokens, API keys, proxy credentials,
  unfiltered process command lines, or subscription URLs. Windows credential
  discovery uses locale-independent Win32 `CredEnumerateW` target-name listing.

---

## Repository Structure

```text
claude-env-cleanup/
├── README.md
├── README_ZH.md
├── LICENSE
├── tests/chrome-extension.ps1                 # Isolated Windows registry tests
└── skills/
    └── claude-env-cleanup/
        ├── SKILL.md                           # Main agent workflow (4-phase audit -> confirm -> clean -> verify)
        ├── references/
        │   ├── windows-checklist.md           # Windows (MSIX / CoworkVMService / WSL / Registry) checklist
        │   ├── macos-linux-checklist.md       # macOS / Linux checklist
        │   └── network-audit.md               # Read-only proxy & network audit guide (with parent-process trace)
        └── scripts/
            ├── audit-windows.ps1              # Windows + WSL read-only audit (PowerShell 5.1 & 7+)
            ├── clean-windows.ps1              # Windows + WSL junction-safe cleaner (non-recursive walker)
            ├── audit-unix.sh                  # macOS / Linux read-only audit (POSIX sh)
            └── clean-unix.sh                  # macOS / Linux symlink-safe cleaner (POSIX sh)
```

---

## Installation & Usage

### Option 1: Install via `skills` CLI (Recommended)

```bash
npx skills add niqifan007/claude-env-cleanup
```

### Option 2: Manual Installation

Copy `skills/claude-env-cleanup` into your agent's skills directory:

- **Antigravity / Workspace**: `.agents/skills/claude-env-cleanup` or `~/.gemini/config/skills/claude-env-cleanup`
- **Codex**: `~/.codex/skills/claude-env-cleanup`
- **Claude Code**: `~/.claude/skills/claude-env-cleanup`

Then ask your agent:

> "Audit my machine for Claude residues and give me a cleanup checklist first before removing anything."

### Option 3: Run Helper Scripts Directly

**Windows (PowerShell 5.1 / 7+):**

```powershell
# 1. Read-only audit (-IncludeNetwork traces active proxy parent; -RunningWslOnly avoids starting stopped distros)
.\skills\claude-env-cleanup\scripts\audit-windows.ps1 -IncludeNetwork

# 2. Dry-run preview (default, makes no changes)
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -Desktop -Cli -Wsl -UninstallApp

# 3. Execute approved cleanup (optional: -KeepCustomConfig, -ThirdPartyCaches, -RunningWslOnly)
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -Desktop -Cli -Wsl -UninstallApp -Execute

# 4. Independent post-cleanup audit
.\skills\claude-env-cleanup\scripts\audit-windows.ps1
```

For repeated Claude prompts in new Chrome profiles, use this narrower Windows
workflow on its own. Review any machine-wide findings with your administrator
and any existing profile installs in `chrome://extensions`.

```powershell
.\skills\claude-env-cleanup\scripts\audit-windows.ps1 -RunningWslOnly
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -ChromeExtension
# After reviewing the preview and approving removal
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -ChromeExtension -Execute
.\skills\claude-env-cleanup\scripts\audit-windows.ps1 -RunningWslOnly
```

**macOS / Linux:**

```sh
# 1. Read-only audit
sh ./skills/claude-env-cleanup/scripts/audit-unix.sh

# 2. Dry-run preview (default, makes no changes)
sh ./skills/claude-env-cleanup/scripts/clean-unix.sh --desktop --cli

# 3. Execute approved cleanup (optional: --keep-custom; macOS: --uninstall-app)
sh ./skills/claude-env-cleanup/scripts/clean-unix.sh --desktop --cli --execute

# 4. Independent post-cleanup audit
sh ./skills/claude-env-cleanup/scripts/audit-unix.sh
```

---

## License

[MIT](./LICENSE)
