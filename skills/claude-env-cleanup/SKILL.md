---
name: claude-env-cleanup
description: >-
  Audit, diagnose, and cleanly reset or uninstall local Claude Desktop and
  Claude Code environments on Windows (including MSIX, CoworkVMService, and
  WSL), macOS, and Linux. Use this skill when the user asks to clean up Claude
  residues, stop repeated Claude extension prompts in new Chrome profiles on
  Windows, deeply uninstall or reset Claude Desktop / Claude Code, investigate
  why Claude exposed a local environment or proxy/DNS mismatch, check for
  leftover device IDs, sessions, registry keys, or WSL traces, or generate a
  safe pre-cleanup checklist before removing any files.
---

# Claude Environment Audit & Deep Cleanup

Use this skill to perform a **read-only environment audit first**, present a
clear, machine-specific cleanup checklist for explicit user approval, execute a
**junction/symlink-safe cleanup**, and run an **independent post-cleanup audit**.

## Core Safety Rules

1. **Audit first, never delete without confirmation.** Always run the read-only
   discovery phase and show the exact paths, services, packages, and browser
   profiles found on the user's machine. Wait for explicit approval before
   deleting or uninstalling anything.
2. **Never dump secrets.** Never print OAuth tokens, `.credentials.json`
   contents, API keys, proxy passwords/UUIDs, raw proxy credentials, unfiltered
   process command lines, or subscription URLs into output.
3. **Protect shared skill sources (NTFS Junction / Symlink safety).** Tools
   such as `npx skills` often create NTFS Directory Junctions or symlinks under
   `~/.claude/skills/` pointing to shared directories (for example,
   `~/.agents/skills/`). On Windows, `clean-windows.ps1` uses a non-recursive
   level-by-level walker that treats every reparse point as a terminal entry,
   unlinks links directly without traversing targets, and aborts parent removal
   on any enumeration or unlink error. If `~/.claude` itself is a symlink or
   junction, preservation mode (`-KeepCustomConfig` / `--keep-custom`) must be
   refused so shared targets are never mutated.
4. **Keep scopes strictly separated.** Do not uninstall app binaries unless app
   uninstallation is explicitly approved (`-UninstallApp` / `--uninstall-app`),
   and do not delete third-party host caches unless explicitly approved
   (`-ThirdPartyCaches`).
5. **Do not delete unrelated user files or entire browser profiles.** Ignore
   personal documents or unrelated third-party repositories that match
   `*claude*` or `*anthropic*`. Distinguish site data hints from extension
   files and external install registrations. Never edit browser preferences.
6. **No bypass or spoofing.** Keep all actions strictly within legitimate local
   environment diagnostics, clean uninstallation, cache/credential reset, and
   network/proxy hygiene.

---

## Workflow

### Phase 1: Read-Only Audit & Root-Cause Diagnostics

1. Identify the operating system and run the bundled read-only audit helper:
   - **Windows**: Run [scripts/audit-windows.ps1](./scripts/audit-windows.ps1)
     (pass `-IncludeNetwork` if diagnosing proxy/locale; pass `-RunningWslOnly`
     to avoid starting stopped WSL distros) and consult
     [references/windows-checklist.md](./references/windows-checklist.md).
   - **macOS / Linux**: Run [scripts/audit-unix.sh](./scripts/audit-unix.sh) and
     consult [references/macos-linux-checklist.md](./references/macos-linux-checklist.md).
2. If the user asks why their region, IP, or proxy setup may have leaked or
   triggered checks, follow [references/network-audit.md](./references/network-audit.md):
   - Trace the **actual running proxy core** via its parent process before
     reading any proxy config—never assume the first proxy folder found in
     AppData/`~/.config` is active.
   - Check actual proxy routing logs for `claude` / `anthropic` requests when
     available, plus IPv4 vs IPv6 egress consistency, DNS `respect-rules`, and
     system timezone/locale signals.
3. Highlight commonly missed traps found in the audit:
   - **Windows MSIX persistence**: `%LOCALAPPDATA%\Claude-Data\` persists across
     standard Windows Uninstall and App Reset (`ant-did`,
     `ant-device-registry.json`, `ccd-ids.json`, embedded `claude.exe`,
     cookies, sessions).
   - **Background service**: `CoworkVMService` (`cowork-svc.exe`, DisplayName
     `Claude`) and `SYSTEM`-owned `C:\ProgramData\Claude`. Stopping the service
     halts it; uninstalling the MSIX package (`-UninstallApp`) removes its
     registration.
   - **Claude prompts in new Chrome profiles**: Check `CHROME` findings for
     an external install registration even if Desktop is gone. Removing Claude
     in one profile can leave the registration in place for new profiles.
   - **WSL dual-environment**: Every Linux WSL distro may have its own
     `~/.claude`, `~/.claude.json*`, `~/.local/{bin,share,state}/claude`,
     `~/.config/claude`, and `~/.cache/claude*`.
   - **Old session transcripts**: Warn never to carry old `~/.claude/projects/`
     or `sessions/` `.jsonl` files into a fresh account or run `--resume`, as
     they contain prior account/organization UUIDs.

### Phase 2: Present the Confirmation Checklist

Group findings clearly into **Automated** vs **Manual** items and ask the user
to confirm the exact scope:

- **A. Claude Desktop & System Layer (Automated)**:
  - `-UninstallApp` / `--uninstall-app` (macOS only): Uninstall verified Claude
    Desktop MSIX/app package and install directories.
  - `-Desktop` / `--desktop`: Stop Desktop/Cowork processes & service, remove
    `Claude-Data`, `Packages\Claude_pzs8sxrjxfjjc`, logs/caches, `Temp\claude`,
    `ProgramData\Claude`, and HKCU NativeMessaging / URI handler registry keys.
  - `-ChromeExtension` (Windows, separate opt-in) removes the current user's
    standard Claude external install registration for Chrome. For a prompt-only
    fix, preview this flag alone and add `-Execute` after approval.
- **B. Claude Code CLI — Host & WSL (Automated)**:
  - `-Cli` / `--cli`: Remove `~/.claude`, `~/.claude.json*`,
    `~/.local/{bin,share,state}/claude`, `~/.config/claude`, `~/.cache/claude*`.
    Flag any `skills/`, `plugins/`, `settings.json`, or `CLAUDE.md` and offer
    `-KeepCustomConfig` / `--keep-custom` (unless `~/.claude` itself is a link).
  - `-Wsl` (Windows): Clean Claude CLI paths across detected Linux WSL distros
    (supports `-KeepCustomConfig` and `-RunningWslOnly`).
  - `-ThirdPartyCaches` (Windows, optional): Remove third-party host caches
    such as `~/.t3/caches/claudeAgent.json`.
- **C. Manual Actions (Not Automated by Cleanup Scripts)**:
  - Review machine-wide Chrome registrations with the administrator. Check
    `chrome://extensions` for remaining installed copies in flagged profiles.
    Leave Chrome's per-profile uninstall records intact.
  - Browser site data: Clear `claude.ai`, `claude.com`, `anthropic.com`, and
    `claudeusercontent.com` in reported profiles, or create a new dedicated
    browser profile.
  - Credentials & env vars: Remove any flagged Windows Credential Manager /
    macOS Keychain entries, shell profile exports (`ANTHROPIC_API_KEY`,
    `CLAUDE_*`), or global `npm`/`pnpm`/`bun`/`winget`/`brew` packages.
- **D. Network / Proxy Observations (Advisory)**: Only include if diagnostics
  were requested and verified against the active proxy client.

Do not mutate anything until the user approves the exact scope.

### Phase 3: Execute Safe Cleanup

1. Preview first (default dry-run), then execute only the approved flags:
   - **Windows**: Run [scripts/clean-windows.ps1](./scripts/clean-windows.ps1)
     without `-Execute` for preview, then with `-Execute` (e.g.,
     `-Desktop -Cli -Wsl -UninstallApp -Execute`).
   - **macOS / Linux**: Run [scripts/clean-unix.sh](./scripts/clean-unix.sh)
     without `--execute` for preview, then with `--execute` (e.g.,
     `--desktop --cli --execute`).
2. Check script exit code and handle elevated-only items safely:
   - Both cleaners return nonzero if any operation fails or requires elevation.
   - If `SYSTEM`-owned items (such as `C:\ProgramData\Claude`) require
     Administrator privileges, report the paths as plain data and instruct the
     user to re-run `clean-windows.ps1` with their approved flags in an
     elevated Administrator PowerShell window (do **not** dynamically construct
     copy-paste deletion commands from arbitrary filesystem paths). Flushing
     Windows DNS cache (`ipconfig /flushdns`) is a separate optional step.

### Phase 4: Independent Post-Cleanup Verification

The cleanup scripts check individual deletion postconditions, but **always**
re-run the separate read-only audit script (`audit-windows.ps1` or
`audit-unix.sh`) after cleanup and report four explicit buckets:

- **Remaining**: Any leftover processes, services, packages, files, registry
  keys, WSL paths, or manual-only items (credentials/browsers/global packages).
- **Preserved**: Confirmed intact user-requested paths or shared symlink /
  junction targets (for example, `~/.agents/skills`).
- **Failed**: Any target that errored or required elevation.
- **Unknown**: Any check that could not be verified (for example, unreachable
  WSL distro or Credential Manager query failure).
