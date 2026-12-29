# Windows Deep Cleanup Checklist (Claude Desktop + Claude Code + WSL)

Use this reference when auditing or resetting a Windows machine. Items are
separated by cleanup scope and by **automated vs manual** handling.

## 1. Processes, Services & App Packages

| Component | How to Detect | Scope / Notes |
| --- | --- | --- |
| Claude Desktop / Cowork processes | `claude.exe` (Desktop/WindowsApps path), `cowork-svc.exe` | Stopped by `-Desktop` / `-UninstallApp`. Note that `cowork-svc.exe` does **not** match `*claude*`. |
| Claude Code CLI process | `claude.exe` (non-Desktop executable path) | Stopped by `-Cli`. |
| Cowork VM Windows Service | Service name `CoworkVMService` (DisplayName `Claude`) | `-Desktop` stops the running service; `-UninstallApp` uninstalls the MSIX package, which removes the service registration. |
| Verified MSIX Claude Desktop | `PackageFamilyName -eq 'Claude_pzs8sxrjxfjjc'` or `Name -eq 'Claude' -and Publisher -match 'Anthropic'` | Uninstalled only when `-UninstallApp` is passed. |
| Classic / Squirrel install dirs | `%LOCALAPPDATA%\AnthropicClaude`, `AnthropicClaude-updater`, `Programs\Claude` | Removed only when `-UninstallApp` is passed. |
| Global CLI package installs | `where.exe claude`, `npm -g`, `pnpm`, `bun`, `winget` | **Manual** uninstall (`npm uninstall -g @anthropic-ai/claude-code`, `winget uninstall Anthropic.ClaudeCode`, etc.). |

## 2. File & Directory Locations

### A. Claude Desktop Data (`-Desktop`)

- `%LOCALAPPDATA%\Claude-Data\` (**Critical MSIX persistence folder**)
  - Official `README.txt` confirms standard Windows Uninstall and Settings Reset
    **do not** delete this folder.
  - Contains `ant-did`, `ant-device-registry.json`, `ccd-ids.json`,
    `Local Storage`, `Session Storage`, `IndexedDB`, `Network` (Cookies),
    `WebStorage`, `Cache`, `buddy-tokens.json`, `plan-usage-history.json`,
    `sentry`, `claude-code` (embedded `claude.exe`), and `claude-code-sessions`.
- `%LOCALAPPDATA%\Packages\Claude_pzs8sxrjxfjjc\` (MSIX sandbox:
  `.user-data-ids.*`, `Claude-NativeHost`, `INetCookies`, `Settings`)
- `%LOCALAPPDATA%\Claude\` (logs: `main.log`, `claude.ai-web.log`,
  `chrome-native-host.log`)
- `%LOCALAPPDATA%\Claude-3p\` (`claude_desktop_config.json`)
- `%APPDATA%\Claude\` (classic Desktop config/cache)
- `%LOCALAPPDATA%\claude-desktop\` and `%LOCALAPPDATA%\claude-cli-nodejs\`
- `%LOCALAPPDATA%\Temp\claude\`
- `C:\ProgramData\Claude\` (`Logs\cowork-service.log` — owned by `SYSTEM`;
  re-run `clean-windows.ps1` with `-Desktop -Execute` in an Administrator
  PowerShell window if access is denied)

### B. Claude Code CLI on Windows Host (`-Cli`)

- `%USERPROFILE%\.claude\`
  - Contains `.credentials.json`, `.claude.json`, `policy-limits.json` (+
    signature/stamp files), `remote-settings.json`, `mcp-needs-auth-cache.json`,
    `projects/`, `sessions/`, `session-env/`, `telemetry/`, `cache/`, `backups/`,
    `file-history/`, `shell-snapshots/`, `spares/`.
  - **Custom user content**: `skills/`, `plugins/`, `settings.json`,
    `CLAUDE.md` — optionally preserved with `-KeepCustomConfig` (refused if
    `~/.claude` itself is a symlink/junction).
  - **NTFS Junction safety**: `clean-windows.ps1` walks directories
    level-by-level without calling `Remove-Item -Recurse`, unlinks every
    `ReparsePoint` directly, and aborts parent removal if any enumeration or
    unlink fails—protecting shared targets such as `~/.agents/skills/`.
  - **Old transcript warning**: Never migrate `projects/` or `sessions/` `.jsonl`
    files to a new account or resume them with `--resume`, as they embed prior
    `accountUuid` and `organizationUuid` identifiers.
- `%USERPROFILE%\.claude.json` and `%USERPROFILE%\.claude.json.backup*`
  - Persists `machineID`, `userID`, `oauthAccount`, cached feature flags, and
    project metadata.
- `%USERPROFILE%\.local\bin\claude.exe`, `%USERPROFILE%\.local\share\claude\`,
  `%USERPROFILE%\.local\state\claude\`
- `%USERPROFILE%\.config\claude\`, `%USERPROFILE%\.cache\claude\`

### C. Optional Third-Party Host Caches (`-ThirdPartyCaches`)

- `%USERPROFILE%\.t3\caches\claudeAgent.json`
- Manual inspection recommended for IDE extensions under
  `%USERPROFILE%\.vscode\extensions\`, `%USERPROFILE%\.cursor\extensions\`,
  `%USERPROFILE%\.windsurf\extensions\`, `%APPDATA%\JetBrains\`.

### D. WSL Distros (`-Wsl`)

- Enumerated via UTF-16LE decoding of `wsl.exe --list --quiet` (skipping
  `docker-desktop*`).
- **Side-effect note**: Probing a stopped WSL distro via `wsl.exe -d <distro>`
  may start it. Pass `-RunningWslOnly` to both `audit-windows.ps1` and
  `clean-windows.ps1` to restrict scope to already-running distros.
- Cleaned paths per distro:
  - `~/.claude` (supports `-KeepCustomConfig`, refused if `~/.claude` is a
    symlink)
  - `~/.claude.json` and `~/.claude.json.backup*`
  - `~/.local/state/claude`, `~/.local/share/claude`, `~/.local/bin/claude`
  - `~/.config/claude`, `~/.cache/claude`, `~/.cache/claude-cli-nodejs`

## 3. Windows Registry, Credentials & Environment

- **Automated (`-Desktop`)**:
  - `HKCU\Software\Google\Chrome\NativeMessagingHosts\com.anthropic.claude_browser_extension`
  - `HKCU\Software\Microsoft\Edge\NativeMessagingHosts\com.anthropic.claude_browser_extension`
  - `HKCU\Software\Classes\claude` (custom `claude://` URI scheme)
  - `HKCU\Software\Microsoft\Windows\CurrentVersion\App Paths\Claude.exe`
- **Manual (audited read-only, never auto-deleted)**:
  - Windows Credential Manager entries matching `claude` / `anthropic`
    (detected via locale-independent Win32 `CredEnumerateW` target-name listing)
  - User & Machine Environment Variables: `ANTHROPIC_*`, `CLAUDE_*`
  - Optional Administrator DNS flush: `ipconfig /flushdns`

### Claude extension prompts in new Chrome profiles

Chrome checks [external extension registrations](https://developer.chrome.com/docs/extensions/how-to/distribute/install-extensions)
at startup. A registration can survive Desktop removal. The native messaging
host above handles communication with the app and has a separate registry key.

1. Look for `CHROME` lines in the audit. The [Claude extension](https://chromewebstore.google.com/detail/claude/fcoeoabgfenejglbffodgkkbkcdhcgfn)
   uses ID `fcoeoabgfenejglbffodgkkbkcdhcgfn`. The target is
   `HKCU:\Software\Google\Chrome\Extensions\<ID>`. The audit also reports
   `HKLM:\Software\Google\Chrome\Extensions\<ID>` and its `WOW6432Node`
   counterpart for administrator review only. Use 64-bit PowerShell on
   64-bit Windows to check both machine locations.
2. Preview `.\clean-windows.ps1 -ChromeExtension`. After approval, add
   `-Execute`. The cleaner accepts only a leaf key with a single `REG_SZ`
   value named `update_url` set to `https://clients2.google.com/service/update2/crx`.
   Review other layouts manually. Neither `-Desktop` nor `-UninstallApp`
   selects this scope.
3. Run `.\audit-windows.ps1 -RunningWslOnly` again. Review any remaining
   `Extensions\<ID>` directories in `chrome://extensions` in the corresponding
   profile. Files alone do not establish that the extension is enabled. Use
   Chrome's Remove action if requested. Leave `Preferences`, `Secure Preferences`
   and `external_uninstalls` alone. An uninstall record is expected after removal.

## 4. Browser Site Data (Heuristic Read-Only Detection Only)

Scans only regular files directly inside `Local Storage\leveldb` (Chromium) or
`storage\default` (Firefox) without following symlinks, and reports **possible**
matches:

- Chrome: `%LOCALAPPDATA%\Google\Chrome\User Data\<Default | Profile *>`
- Edge: `%LOCALAPPDATA%\Microsoft\Edge\User Data\<Default | Profile *>`
- Brave: `%LOCALAPPDATA%\BraveSoftware\Brave-Browser\User Data\<Default | Profile *>`
- Firefox: `%APPDATA%\Mozilla\Firefox\Profiles\*`

Recommend either creating a brand-new dedicated browser profile, or clearing
site data specifically for `claude.ai`, `claude.com`, `anthropic.com`, and
`claudeusercontent.com`.
