# macOS & Linux Deep Cleanup Checklist (Claude Desktop + Claude Code)

Use this reference when auditing or resetting Claude Desktop and Claude Code on
macOS or Linux. Items are separated by **automated vs manual** handling.

## 1. Processes & Background Services (Manual Stop Recommended Before Cleanup)

- **macOS**:
  - Quit `Claude`, `Claude Helper`, and `claude` CLI processes before running
    `clean-unix.sh --execute`.
  - Check LaunchAgents/Daemons (audited read-only; unload/remove manually if
    present):
    - `~/Library/LaunchAgents/*claude*` / `*anthropic*`
    - `/Library/LaunchAgents/*claude*` / `/Library/LaunchDaemons/*claude*`
- **Linux**:
  - Stop running `claude` CLI or Electron desktop processes.
  - Check systemd user units (audited read-only):
    `~/.config/systemd/user/*claude*`.

## 2. Claude Desktop Locations

### macOS (`--desktop`, plus `--uninstall-app` for `/Applications/Claude.app`)

- Application bundle (`--uninstall-app`, macOS only): `/Applications/Claude.app`
- Application Support & Electron state (`--desktop`):
  - `~/Library/Application Support/Claude/`
  - `~/Library/Caches/com.anthropic.claudefordesktop/`
  - `~/Library/Caches/com.anthropic.claudefordesktop.ShipIt/`
  - `~/Library/HTTPStorages/com.anthropic.claudefordesktop/`
  - `~/Library/WebKit/com.anthropic.claudefordesktop/`
  - `~/Library/Preferences/com.anthropic.claudefordesktop.plist`
  - `~/Library/Logs/Claude/`
  - `~/Library/Saved Application State/com.anthropic.claudefordesktop.savedState/`
  - `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.anthropic.claude_browser_extension.json`
  - `~/Library/Application Support/Microsoft Edge/NativeMessagingHosts/com.anthropic.claude_browser_extension.json`
- **Manual check**: Keychain Access items matching `Claude` or `Anthropic`
  (kept manual so automated audits never trigger unexpected Keychain prompts or
  expose secret values).

### Linux (`--desktop`; note `--uninstall-app` is macOS-only and rejected on Linux)

- `~/.config/Claude/`
- `~/.cache/Claude/`
- `~/.local/share/Claude/`
- `~/.config/google-chrome/NativeMessagingHosts/com.anthropic.claude_browser_extension.json`
- `~/.config/chromium/NativeMessagingHosts/com.anthropic.claude_browser_extension.json`

## 3. Claude Code CLI Locations (`--cli`)

- `~/.claude/`
  - **Symlink safety**: `audit-unix.sh` scans symlinks at unlimited depth
    without following them. If `~/.claude` itself is a symlink (including a
    broken symlink), `clean-unix.sh --keep-custom` **refuses** to enter it;
    full `--cli` removal unlinks the symlink directly without touching targets.
  - **Old transcript warning**: Do not carry `~/.claude/projects/` or
    `~/.claude/sessions/` `.jsonl` files into a new account or use `--resume`.
- `~/.claude.json` and `~/.claude.json.backup*` (including timestamped backups)
- `~/.local/bin/claude`
- `~/.local/share/claude/`
- `~/.local/state/claude/`
- `~/.config/claude/`
- `~/.cache/claude/` and `~/.cache/claude-cli-nodejs/`
- **Manual steps (not run automatically by `clean-unix.sh`)**:
  - Global package installs: `npm uninstall -g @anthropic-ai/claude-code`,
    `pnpm remove -g @anthropic-ai/claude-code`,
    `bun remove -g @anthropic-ai/claude-code`, `brew uninstall --cask claude`
  - Shell profile exports (`~/.zshrc`, `~/.bashrc`, `~/.profile`) for
    `ANTHROPIC_*` or `CLAUDE_*`

## 4. Browser Profiles (Heuristic Read-Only Detection Only)

Scans only regular files directly inside `Local Storage/leveldb` (Chromium) or
`storage/default` (Firefox) without following symlinks:

- **macOS**:
  - `~/Library/Application Support/Google/Chrome/<Default | Profile *>`
  - `~/Library/Application Support/Microsoft Edge/<Default | Profile *>`
  - `~/Library/Application Support/BraveSoftware/Brave-Browser/<Default | Profile *>`
  - `~/Library/Application Support/Firefox/Profiles/*`
- **Linux**:
  - `~/.config/google-chrome/<Default | Profile *>`
  - `~/.config/chromium/<Default | Profile *>`
  - `~/.config/microsoft-edge/<Default | Profile *>`
  - `~/.mozilla/firefox/*`

Recommend creating a fresh dedicated profile or clearing site storage solely for
`claude.ai`, `claude.com`, `anthropic.com`, and `claudeusercontent.com`.
