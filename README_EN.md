# claude-env-cleanup

English | [简体中文](./README.md)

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

## Installation

### Via `skills` CLI

```bash
npx skills add niqifan007/claude-env-cleanup
```

### Manual Copy

Copy `skills/claude-env-cleanup` into your agent's skills directory (for example
`.agents/skills/claude-env-cleanup`, `~/.codex/skills/claude-env-cleanup`, or
`~/.claude/skills/claude-env-cleanup`).

### Standalone Script Usage

**Windows (PowerShell 5.1 / 7+):**

```powershell
# 1. Read-only audit (-IncludeNetwork traces active proxy parent; -RunningWslOnly avoids starting stopped distros)
.\skills\claude-env-cleanup\scripts\audit-windows.ps1 -IncludeNetwork

# 2. Dry-run preview
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -Desktop -Cli -Wsl -UninstallApp

# 3. Execute approved cleanup (optional: -KeepCustomConfig, -ThirdPartyCaches, -RunningWslOnly)
.\skills\claude-env-cleanup\scripts\clean-windows.ps1 -Desktop -Cli -Wsl -UninstallApp -Execute

# 4. Independent post-cleanup audit
.\skills\claude-env-cleanup\scripts\audit-windows.ps1
```

**macOS / Linux:**

```sh
# 1. Read-only audit
sh ./skills/claude-env-cleanup/scripts/audit-unix.sh

# 2. Dry-run preview
sh ./skills/claude-env-cleanup/scripts/clean-unix.sh --desktop --cli

# 3. Execute approved cleanup (optional: --keep-custom; macOS: --uninstall-app)
sh ./skills/claude-env-cleanup/scripts/clean-unix.sh --desktop --cli --execute

# 4. Independent post-cleanup audit
sh ./skills/claude-env-cleanup/scripts/audit-unix.sh
```

---

## License

[MIT](./LICENSE)
