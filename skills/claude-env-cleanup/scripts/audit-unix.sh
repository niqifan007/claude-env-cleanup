#!/usr/bin/env sh
# Read-only audit of Claude Desktop, Claude Code CLI, LaunchAgents/systemd,
# symlinks (unlimited depth), and browser profiles on macOS and Linux.
set -u

case "${HOME:-}" in
  /*) ;;
  *) printf 'ERROR: HOME must be a non-empty absolute path.\n' >&2; exit 1 ;;
esac

OS_NAME=$(uname -s)

section() {
  printf '\n=== %s ===\n' "$1"
}

check_path() {
  p="$1"
  if [ -L "$p" ]; then
    if [ -e "$p" ]; then
      printf 'SYMLINK : %s -> %s\n' "$p" "$(readlink "$p" 2>/dev/null || printf unknown)"
    else
      printf 'BROKEN  : %s -> %s (dangling symlink)\n' "$p" "$(readlink "$p" 2>/dev/null || printf unknown)"
    fi
  elif [ -d "$p" ]; then
    printf 'DIR     : %s\n' "$p"
  elif [ -f "$p" ]; then
    printf 'FILE    : %s\n' "$p"
  fi
}

section "1. PROCESSES & CLI BINARY"
ps -eo pid,comm 2>/dev/null | grep -iE 'claude|anthropic' | grep -v grep || printf 'PROCESS : none\n'
if command -v claude >/dev/null 2>&1; then
  printf 'CLI_BIN : %s\n' "$(command -v claude)"
else
  printf 'CLI_BIN : none on PATH\n'
fi

section "2. CLAUDE CODE CLI PATHS"
for p in \
  "$HOME/.claude" \
  "$HOME/.claude.json" \
  "$HOME/.claude.json.backup" \
  "$HOME/.local/bin/claude" \
  "$HOME/.local/share/claude" \
  "$HOME/.local/state/claude" \
  "$HOME/.config/claude" \
  "$HOME/.cache/claude" \
  "$HOME/.cache/claude-cli-nodejs"
do
  check_path "$p"
done

for b in "$HOME"/.claude.json.backup*; do
  if [ "$b" != "$HOME/.claude.json.backup" ] && { [ -e "$b" ] || [ -L "$b" ]; }; then
    check_path "$b"
  fi
done

if [ -L "$HOME/.claude" ]; then
  section "3. SYMLINK & CUSTOM CONFIG CHECK INSIDE ~/.claude"
  printf 'WARNING : %s/.claude ITSELF is a symlink! Do NOT use --keep-custom.\n' "$HOME"
elif [ -d "$HOME/.claude" ]; then
  section "3. SYMLINK & CUSTOM CONFIG CHECK INSIDE ~/.claude"
  # POSIX find does not traverse symlinks unless -L is given.
  find "$HOME/.claude" -type l 2>/dev/null | while IFS= read -r link; do
    printf 'SYMLINK : %s -> %s\n' "$link" "$(readlink "$link" 2>/dev/null || printf unknown)"
  done
  for c in skills plugins settings.json CLAUDE.md; do
    if [ -e "$HOME/.claude/$c" ] || [ -L "$HOME/.claude/$c" ]; then
      printf 'CUSTOM  : %s\n' "$HOME/.claude/$c"
    fi
  done
fi

section "4. CLAUDE DESKTOP & NATIVE HOST PATHS ($OS_NAME)"
if [ "$OS_NAME" = "Darwin" ]; then
  for p in \
    "/Applications/Claude.app" \
    "$HOME/Library/Application Support/Claude" \
    "$HOME/Library/Caches/com.anthropic.claudefordesktop" \
    "$HOME/Library/Caches/com.anthropic.claudefordesktop.ShipIt" \
    "$HOME/Library/HTTPStorages/com.anthropic.claudefordesktop" \
    "$HOME/Library/WebKit/com.anthropic.claudefordesktop" \
    "$HOME/Library/Preferences/com.anthropic.claudefordesktop.plist" \
    "$HOME/Library/Logs/Claude" \
    "$HOME/Library/Saved Application State/com.anthropic.claudefordesktop.savedState" \
    "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.anthropic.claude_browser_extension.json" \
    "$HOME/Library/Application Support/Microsoft Edge/NativeMessagingHosts/com.anthropic.claude_browser_extension.json"
  do
    check_path "$p"
  done
  find "$HOME/Library/LaunchAgents" /Library/LaunchAgents /Library/LaunchDaemons -maxdepth 1 \( -iname '*claude*' -o -iname '*anthropic*' \) 2>/dev/null | while IFS= read -r la; do
    printf 'LAUNCH  : %s\n' "$la"
  done
  printf 'KEYCHAIN: manual check recommended (open Keychain Access and search Claude/Anthropic)\n'
else
  for p in \
    "$HOME/.config/Claude" \
    "$HOME/.cache/Claude" \
    "$HOME/.local/share/Claude" \
    "$HOME/.config/google-chrome/NativeMessagingHosts/com.anthropic.claude_browser_extension.json" \
    "$HOME/.config/chromium/NativeMessagingHosts/com.anthropic.claude_browser_extension.json"
  do
    check_path "$p"
  done
  find "$HOME/.config/systemd/user" -maxdepth 1 \( -iname '*claude*' -o -iname '*anthropic*' \) 2>/dev/null | while IFS= read -r su; do
    printf 'SYSTEMD : %s\n' "$su"
  done
fi

section "5. ENV VARS (NAMES ONLY)"
env | grep -iE '^(CLAUDE|ANTHROPIC)(_|$)' | cut -d= -f1 | while IFS= read -r k; do
  printf 'ENV     : %s=[REDACTED] (manual edit if persisted in shell profile)\n' "$k"
done

section "6. BROWSER PROFILES WITH POSSIBLE CLAUDE / ANTHROPIC DATA (HEURISTIC, READ-ONLY)"
scan_chromium() {
  label="$1"
  root="$2"
  [ -d "$root" ] || return 0
  for prof in "$root/Default" "$root"/Profile\ *; do
    lsdir="$prof/Local Storage/leveldb"
    [ -d "$lsdir" ] && [ ! -L "$lsdir" ] || continue
    # Inspect only regular files directly inside leveldb (never follow symlinks).
    if find "$lsdir" -maxdepth 1 -type f -exec grep -qsE 'claude\.ai|claude\.com|anthropic\.com' {} + 2>/dev/null; then
      printf 'BROWSER : %s | %s | PossibleClaudeLocalStorage=true (heuristic)\n' "$label" "$(basename "$prof")"
    fi
  done
}

scan_firefox() {
  root="$1"
  [ -d "$root" ] || return 0
  for prof in "$root"/*; do
    st="$prof/storage/default"
    [ -d "$st" ] && [ ! -L "$st" ] || continue
    if find "$st" -maxdepth 1 -type d \( -name '*claude.ai*' -o -name '*claude.com*' -o -name '*anthropic.com*' \) 2>/dev/null | grep -q .; then
      printf 'BROWSER : Firefox | %s | PossibleClaudeStorage=true (heuristic)\n' "$(basename "$prof")"
    fi
  done
}

if [ "$OS_NAME" = "Darwin" ]; then
  scan_chromium "Chrome" "$HOME/Library/Application Support/Google/Chrome"
  scan_chromium "Edge"   "$HOME/Library/Application Support/Microsoft Edge"
  scan_chromium "Brave"  "$HOME/Library/Application Support/BraveSoftware/Brave-Browser"
  scan_firefox  "$HOME/Library/Application Support/Firefox/Profiles"
else
  scan_chromium "Chrome"   "$HOME/.config/google-chrome"
  scan_chromium "Chromium" "$HOME/.config/chromium"
  scan_chromium "Edge"     "$HOME/.config/microsoft-edge"
  scan_chromium "Brave"    "$HOME/.config/BraveSoftware/Brave-Browser"
  scan_firefox  "$HOME/.mozilla/firefox"
fi
