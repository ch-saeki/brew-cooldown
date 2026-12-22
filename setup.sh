#!/bin/bash
# brew-cooldown のセットアップ / 解除。何度実行しても同じ結果になる。
# 使い方: ./setup.sh install | uninstall [--purge] | status
set -eu

LABEL="local.brew-cooldown-upgrade"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="$HOME/bin/brew-cooldown-upgrade.sh"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
REPORT_BIN="$HOME/bin/brew-cooldown-report.sh"
LOG="$HOME/Library/Logs/brew-cooldown-upgrade.log"
STATE_DIR="$HOME/Library/Application Support/brew-cooldown"
DOMAIN="gui/$(id -u)"

loaded() { launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; }
unload() { if loaded; then launchctl bootout "$DOMAIN/$LABEL"; fi; }

case "${1:-}" in
  install)
    command -v gh >/dev/null 2>&1 || { echo "error: gh not found (brew install gh)" >&2; exit 2; }
    PATH="$HOME/.local/bin:$PATH"
    gh auth token >/dev/null 2>&1 || { echo "error: gh is not logged in (run: gh auth login)" >&2; exit 2; }
    mkdir -p "$HOME/bin" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
    install -m 755 "$SRC_DIR/brew-cooldown-upgrade.sh" "$BIN"
    install -m 755 "$SRC_DIR/brew-cooldown-report.sh" "$REPORT_BIN"
    sed "s|YOUR_USERNAME|$(id -un)|g" "$SRC_DIR/launchd/$LABEL.plist" > "$PLIST"
    plutil -lint "$PLIST" >/dev/null
    unload
    launchctl bootstrap "$DOMAIN" "$PLIST"
    echo "installed: $BIN, $PLIST (daily 12:00)"
    echo "run now: launchctl kickstart $DOMAIN/$LABEL"
    ;;
  uninstall)
    unload
    rm -f "$PLIST" "$BIN" "$REPORT_BIN"
    if [ "${2:-}" = "--purge" ]; then rm -rf "$LOG" "$STATE_DIR"; fi
    echo "uninstalled (log と履歴は --purge を付けない限り残す: $LOG, $STATE_DIR)"
    ;;
  status)
    if loaded; then echo "launchd: registered"; else echo "launchd: not registered"; fi
    if [ -e "$BIN" ]; then
      if cmp -s "$SRC_DIR/brew-cooldown-upgrade.sh" "$BIN" && cmp -s "$SRC_DIR/brew-cooldown-report.sh" "$REPORT_BIN"; then echo "installed copy: up to date"
      else echo "installed copy: OUTDATED (run: ./setup.sh install)"; fi
    fi
    for f in "$BIN" "$REPORT_BIN" "$PLIST" "$LOG" "$STATE_DIR/history.tsv"; do
      if [ -e "$f" ]; then echo "exists:  $f"; else echo "missing: $f"; fi
    done
    ;;
  *)
    echo "usage: ${0##*/} install | uninstall [--purge] | status" >&2
    exit 2 ;;
esac
