#!/bin/bash
# brew-cooldown のセットアップ / 解除。何度実行しても同じ結果になる。
# 使い方: ./setup.sh install | uninstall [--purge-log] | status
set -eu

LABEL="local.brew-cooldown-upgrade"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="$HOME/bin/brew-cooldown-upgrade.sh"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/brew-cooldown-upgrade.log"
DOMAIN="gui/$(id -u)"

loaded() { launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; }
unload() { if loaded; then launchctl bootout "$DOMAIN/$LABEL"; fi; }

case "${1:-}" in
  install)
    command -v gh >/dev/null 2>&1 || { echo "error: gh not found (brew install gh)" >&2; exit 2; }
    gh auth token >/dev/null 2>&1 || { echo "error: gh is not logged in (run: gh auth login)" >&2; exit 2; }
    mkdir -p "$HOME/bin" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
    install -m 755 "$SRC_DIR/brew-cooldown-upgrade.sh" "$BIN"
    sed "s|YOUR_USERNAME|$(id -un)|g" "$SRC_DIR/launchd/$LABEL.plist" > "$PLIST"
    plutil -lint "$PLIST" >/dev/null
    unload
    launchctl bootstrap "$DOMAIN" "$PLIST"
    echo "installed: $BIN, $PLIST (daily 12:00)"
    echo "run now: launchctl kickstart $DOMAIN/$LABEL"
    ;;
  uninstall)
    unload
    rm -f "$PLIST" "$BIN"
    if [ "${2:-}" = "--purge-log" ]; then rm -f "$LOG"; fi
    echo "uninstalled (log kept unless --purge-log: $LOG)"
    ;;
  status)
    if loaded; then echo "launchd: registered"; else echo "launchd: not registered"; fi
    if [ -e "$BIN" ]; then
      if cmp -s "$SRC_DIR/brew-cooldown-upgrade.sh" "$BIN"; then echo "installed copy: up to date"
      else echo "installed copy: OUTDATED (run: ./setup.sh install)"; fi
    fi
    for f in "$BIN" "$PLIST" "$LOG"; do
      if [ -e "$f" ]; then echo "exists:  $f"; else echo "missing: $f"; fi
    done
    ;;
  *)
    echo "usage: ${0##*/} install | uninstall [--purge-log] | status" >&2
    exit 2 ;;
esac
