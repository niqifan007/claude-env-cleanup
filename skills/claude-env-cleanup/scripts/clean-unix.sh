#!/usr/bin/env sh
# Safe, dry-run-by-default cleanup script for Claude Desktop and Claude Code
# on macOS and Linux. Pass --execute to apply changes.
# Protects symlink targets (refuses --keep-custom when ~/.claude is a symlink)
# and verifies every deletion postcondition.
set -u

case "${HOME:-}" in
  /*) ;;
  *) printf 'ERROR: HOME must be a non-empty absolute path.\n' >&2; exit 1 ;;
esac

OS_NAME=$(uname -s)
DO_DESKTOP=0
DO_CLI=0
UNINSTALL_APP=0
KEEP_CUSTOM=0
EXECUTE=0

REMOVED_COUNT=0
PRESERVED_COUNT=0
FAILED_COUNT=0

usage() {
  cat <<'EOF'
Usage: clean-unix.sh [--desktop] [--cli] [--uninstall-app] [--keep-custom] [--execute]

Options:
  --desktop        Clean Claude Desktop caches, app data, logs, and NativeMessaging hosts
  --cli            Clean Claude Code (~/.claude, ~/.claude.json*, ~/.local/*/claude, caches)
  --uninstall-app  Remove /Applications/Claude.app on macOS (macOS only)
  --keep-custom    Preserve ~/.claude/{skills,plugins,settings.json,CLAUDE.md}
  --execute        Actually delete files (omit for safe dry-run preview)
EOF
}

for arg in "$@"; do
  case "$arg" in
    --desktop) DO_DESKTOP=1 ;;
    --cli) DO_CLI=1 ;;
    --uninstall-app) UNINSTALL_APP=1 ;;
    --keep-custom) KEEP_CUSTOM=1 ;;
    --execute) EXECUTE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown argument: %s\n' "$arg" >&2; usage; exit 1 ;;
  esac
done

if [ "$DO_DESKTOP" -eq 0 ] && [ "$DO_CLI" -eq 0 ] && [ "$UNINSTALL_APP" -eq 0 ]; then
  usage
  exit 1
fi

if [ "$UNINSTALL_APP" -eq 1 ] && [ "$OS_NAME" != "Darwin" ]; then
  printf 'ERROR: --uninstall-app is only supported on macOS (current OS: %s).\n' "$OS_NAME" >&2
  exit 1
fi

MODE="DRY-RUN"
[ "$EXECUTE" -eq 1 ] && MODE="EXECUTE"
printf '=== CLAUDE CLEANUP (%s / %s) ===\n' "$MODE" "$OS_NAME"

remove_target() {
  target="$1"
  if [ ! -e "$target" ] && [ ! -L "$target" ]; then
    return 0
  fi
  if [ "$EXECUTE" -eq 0 ]; then
    if [ -L "$target" ]; then
      printf '[DRY-RUN] Would unlink symlink (preserving target): %s\n' "$target"
    else
      printf '[DRY-RUN] Would remove: %s\n' "$target"
    fi
    return 0
  fi

  # On POSIX, rm -f unlinks a symlink without following its target, and rm -rf
  # never traverses nested symlinks.
  if [ -L "$target" ]; then
    if rm -f -- "$target" && [ ! -L "$target" ] && [ ! -e "$target" ]; then
      REMOVED_COUNT=$((REMOVED_COUNT + 1))
      printf 'UNLINKED : %s\n' "$target"
    else
      FAILED_COUNT=$((FAILED_COUNT + 1))
      printf 'FAILED   : could not unlink %s\n' "$target" >&2
    fi
  else
    if rm -rf -- "$target" && [ ! -e "$target" ] && [ ! -L "$target" ]; then
      REMOVED_COUNT=$((REMOVED_COUNT + 1))
      printf 'REMOVED  : %s\n' "$target"
    else
      FAILED_COUNT=$((FAILED_COUNT + 1))
      printf 'FAILED   : could not remove %s\n' "$target" >&2
    fi
  fi
}

if [ "$UNINSTALL_APP" -eq 1 ] && [ "$OS_NAME" = "Darwin" ]; then
  remove_target "/Applications/Claude.app"
fi

if [ "$DO_DESKTOP" -eq 1 ]; then
  if [ "$OS_NAME" = "Darwin" ]; then
    for p in \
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
      remove_target "$p"
    done
  else
    for p in \
      "$HOME/.config/Claude" \
      "$HOME/.cache/Claude" \
      "$HOME/.local/share/Claude" \
      "$HOME/.config/google-chrome/NativeMessagingHosts/com.anthropic.claude_browser_extension.json" \
      "$HOME/.config/chromium/NativeMessagingHosts/com.anthropic.claude_browser_extension.json"
    do
      remove_target "$p"
    done
  fi
fi

if [ "$DO_CLI" -eq 1 ]; then
  if [ -L "$HOME/.claude" ]; then
    if [ "$KEEP_CUSTOM" -eq 1 ]; then
      FAILED_COUNT=$((FAILED_COUNT + 1))
      printf 'REFUSED  : %s/.claude is a symlink; --keep-custom refuses to enter a linked root.\n' "$HOME" >&2
    else
      remove_target "$HOME/.claude"
    fi
  elif [ -d "$HOME/.claude" ]; then
    if [ "$KEEP_CUSTOM" -eq 1 ]; then
      for entry in "$HOME/.claude"/* "$HOME/.claude"/.[!.]* "$HOME/.claude"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        base=$(basename "$entry")
        case "$base" in
          skills|plugins|settings.json|CLAUDE.md)
            PRESERVED_COUNT=$((PRESERVED_COUNT + 1))
            printf 'PRESERVE : %s\n' "$entry"
            ;;
          *)
            remove_target "$entry"
            ;;
        esac
      done
    else
      remove_target "$HOME/.claude"
    fi
  elif [ -e "$HOME/.claude" ]; then
    remove_target "$HOME/.claude"
  fi

  for p in \
    "$HOME/.claude.json" \
    "$HOME/.claude.json.backup" \
    "$HOME/.local/bin/claude" \
    "$HOME/.local/share/claude" \
    "$HOME/.local/state/claude" \
    "$HOME/.config/claude" \
    "$HOME/.cache/claude" \
    "$HOME/.cache/claude-cli-nodejs"
  do
    remove_target "$p"
  done

  for b in "$HOME"/.claude.json.backup*; do
    if [ "$b" != "$HOME/.claude.json.backup" ] && { [ -e "$b" ] || [ -L "$b" ]; }; then
      remove_target "$b"
    fi
  done
fi

printf '\n=== SUMMARY (%s) ===\n' "$MODE"
printf 'Removed   : %d\n' "$REMOVED_COUNT"
printf 'Preserved : %d\n' "$PRESERVED_COUNT"
printf 'Failed    : %d\n' "$FAILED_COUNT"

if [ "$FAILED_COUNT" -gt 0 ]; then
  printf 'Cleanup completed with failures. Re-run audit-unix.sh to inspect remaining items.\n' >&2
  exit 1
fi

printf 'Next step: run audit-unix.sh to independently verify remaining items.\n'
exit 0
