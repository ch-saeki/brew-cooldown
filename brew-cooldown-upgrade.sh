#!/bin/bash
# brew-cooldown-upgrade: レシピの最終更新から BREW_COOLDOWN_DAYS 日以上
# 経過した formula/cask だけを upgrade する。判定不能な場合は更新しない (fail closed)。
# 使い方: brew-cooldown-upgrade.sh [--dry-run]
set -u

# BREW_COOLDOWN_PATH_PREFIX はテスト用 (コマンドを差し替える)。
export PATH="${BREW_COOLDOWN_PATH_PREFIX:+$BREW_COOLDOWN_PATH_PREFIX:}/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
export HOMEBREW_NO_ENV_HINTS=1

MIN_DAYS="${BREW_COOLDOWN_DAYS:-3}"
SKIP_LIST="${BREW_COOLDOWN_SKIP:-}"
STATE_DIR="${BREW_COOLDOWN_STATE_DIR:-$HOME/Library/Application Support/brew-cooldown}"
HISTORY="$STATE_DIR/history.jsonl"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
DRY_RUN=0

case "${1:-}" in
  "") ;;
  --dry-run) DRY_RUN=1 ;;
  -h|--help)
    echo "usage: ${0##*/} [--dry-run]"
    echo "env: BREW_COOLDOWN_DAYS (既定 3), BREW_COOLDOWN_SKIP (スペース区切りの除外リスト)"
    exit 0 ;;
  *) echo "error: unknown argument: $1" >&2; exit 2 ;;
esac

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }

case "$MIN_DAYS" in
  ''|*[!0-9]*) echo "error: BREW_COOLDOWN_DAYS must be a non-negative integer: $MIN_DAYS" >&2; exit 2 ;;
esac
command -v brew >/dev/null 2>&1 || { echo "error: brew not found in PATH" >&2; exit 2; }
command -v gh >/dev/null 2>&1 || { echo "error: gh not found (brew install gh)" >&2; exit 2; }
gh auth token >/dev/null 2>&1 || { echo "error: gh is not logged in (run: gh auth login)" >&2; exit 2; }

now=$(date +%s)
items=""; vers_formula=""; vers_cask=""
upgraded=""; waiting=""; unknown=""; skipped=""; failed=""; manual=""
n_up=0; n_wait=0; n_unk=0; n_skip=0; n_fail=0; n_manual=0

# 履歴用: "<name> (<旧>) <|!= <新>" 形式の brew outdated --verbose から "旧<TAB>新" を取り出す。
# $1=formula|cask $2=name
version_of() {
  local src=$vers_formula
  [ "$1" = cask ] && src=$vers_cask
  printf '%s\n' "$src" | awk -v n="$2" '$1==n { s=$0; sub(/^[^(]*\(/,"",s); f=s; sub(/\).*/,"",f); print f "\t" $NF; exit }'
}

jesc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

# 履歴用: パッケージ1件の結果を items に追加する。$1=kind $2=name $3=status $4=detail
rec() {
  local v from to
  v=$(version_of "$1" "$2"); from=${v%%$'\t'*}; to=${v#*$'\t'}
  [ -n "$v" ] || { from=""; to=""; }
  items="$items${items:+,}{\"kind\":\"$1\",\"name\":\"$(jesc "$2")\",\"status\":\"$3\",\"detail\":\"$(jesc "${4:-}")\",\"from\":\"$(jesc "$from")\",\"to\":\"$(jesc "$to")\"}"
}

# 判定の起点日: レシピに触れた最新コミットのうち、bottle 更新コミット
# ("<name>: update <ver> bottle.") を除いたもの。bottle 更新は CI が機械的に
# 行うため、バージョンを上げたコミットから数える。直近10件がすべて bottle 更新なら判定不能。
# $1=formula|cask $2=name。"ELIGIBLE" / "WAIT <残り日数>" / "UNKNOWN <理由>" を出力する。
judge() {
  local kind=$1 name=$2 json tap path repo lines d cdate msg t age need
  json=$(brew info --json=v2 "--$kind" "$name" 2>/dev/null) || { echo "UNKNOWN brew-info-failed"; return; }
  tap=$(printf '%s\n' "$json" | sed -n 's/^ *"tap": *"\([^"]*\)".*/\1/p' | head -1)
  path=$(printf '%s\n' "$json" | sed -n 's/^ *"ruby_source_path": *"\([^"]*\)".*/\1/p' | head -1)
  case "$tap" in
    homebrew/core) repo="homebrew-core" ;;
    homebrew/cask) repo="homebrew-cask" ;;
    *) echo "UNKNOWN unsupported-tap:${tap:-none}"; return ;;
  esac
  [ -n "$path" ] || { echo "UNKNOWN no-recipe-path"; return; }
  lines=$(gh api "repos/Homebrew/$repo/commits?path=$path&per_page=10" \
    --jq '.[] | [.commit.committer.date, (.commit.message | split("\n")[0])] | @tsv' 2>/dev/null) || { echo "UNKNOWN api-failed"; return; }
  d=""
  while IFS=$'\t' read -r cdate msg; do
    case "$msg" in *update*bottle*) continue ;; esac
    d=$cdate; break
  done <<< "$lines"
  case "$d" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) ;;
    *) echo "UNKNOWN bad-date"; return ;;
  esac
  t=$(TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%SZ" "$d" +%s 2>/dev/null) || { echo "UNKNOWN date-parse-failed"; return; }
  age=$(( now - t ))
  need=$(( MIN_DAYS * 86400 ))
  if [ "$age" -ge "$need" ]; then
    echo "ELIGIBLE"
  else
    echo "WAIT $(( (need - age + 86399) / 86400 ))"
  fi
}

# $1=formula|cask $2=name。upgrade を実行し結果を集計する。
# cask の upgrade は sudo を要求することがある。パスワード無しで sudo できず
# 失敗した場合 (launchd 等の非対話実行) は、失敗ではなく手動更新として報告する。
# brew が here-string の stdin を消費しないよう </dev/null を付ける。
upgrade_one() {
  local kind=$1 name=$2 tmp rc
  tmp=$(mktemp)
  HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade "--$kind" "$name" </dev/null 2>&1 | tee "$tmp"
  rc=${PIPESTATUS[0]}
  if [ "$rc" -eq 0 ]; then
    log "upgraded: $kind $name"; upgraded="$upgraded $name"; n_up=$((n_up+1)); rec "$kind" "$name" upgraded ""
  elif [ "$kind" = cask ] && grep -qE 'sudo: a (password|terminal)' "$tmp"; then
    log "manual: cask $name needs sudo; run: brew upgrade --cask $name"
    manual="$manual $name"; n_manual=$((n_manual+1)); rec "$kind" "$name" manual "sudo required"
  else
    log "error: upgrade failed: $kind $name"; failed="$failed $name"; n_fail=$((n_fail+1)); rec "$kind" "$name" failed "rc=$rc"
  fi
  rm -f "$tmp"
}

process() { # $1=formula|cask
  local kind=$1 name verdict word rest
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    case " $SKIP_LIST " in
      *" $name "*) log "skip (excluded): $name"; skipped="$skipped $name"; n_skip=$((n_skip+1)); rec "$kind" "$name" skipped excluded; continue ;;
    esac
    case "$name" in
      */*) log "warn: skip third-party tap package (unsupported): $name"; skipped="$skipped $name"; n_skip=$((n_skip+1)); rec "$kind" "$name" skipped third-party-tap; continue ;;
    esac
    verdict=$(judge "$kind" "$name")
    word=${verdict%% *}; rest=${verdict#"$word"}; rest=${rest# }
    case "$word" in
      ELIGIBLE)
        if [ "$DRY_RUN" -eq 1 ]; then
          log "eligible: $kind $name"
        else
          upgrade_one "$kind" "$name"
        fi ;;
      WAIT) log "waiting: $kind $name (${rest} more day(s))"; waiting="$waiting $name(${rest}d)"; n_wait=$((n_wait+1)); rec "$kind" "$name" waiting "$rest" ;;
      *) log "undetermined, not upgrading: $kind $name ($rest)"; unknown="$unknown $name"; n_unk=$((n_unk+1)); rec "$kind" "$name" undetermined "$rest" ;;
    esac
  done
}

log "start (min_days=$MIN_DAYS dry_run=$DRY_RUN)"
brew update >/dev/null 2>&1 || log "warn: brew update failed; using cached metadata"

# 先に一覧を取得してから処理する (process は here-string から読む)。
formulae=$(brew outdated --formula --quiet 2>/dev/null) || formulae=""
casks=$(brew outdated --cask --greedy --quiet 2>/dev/null) || casks=""
vers_formula=$(brew outdated --formula --verbose 2>/dev/null) || vers_formula=""
vers_cask=$(brew outdated --cask --greedy --verbose 2>/dev/null) || vers_cask=""
process formula <<< "$formulae"
process cask <<< "$casks"

if [ "$DRY_RUN" -eq 0 ]; then
  brew cleanup >/dev/null 2>&1 || log "warn: brew cleanup failed"
fi

log "summary: upgraded=$n_up waiting=$n_wait undetermined=$n_unk skipped=$n_skip failed=$n_fail manual=$n_manual"
[ -z "$upgraded" ] || log "  upgraded:$upgraded"
[ -z "$waiting" ] || log "  waiting:$waiting"
[ -z "$unknown" ] || log "  undetermined:$unknown"
[ -z "$failed" ] || log "  failed:$failed"
[ -z "$manual" ] || log "  manual (sudo required):$manual"

# 履歴を追記し (dry-run は記録しない)、レポートHTMLを更新する。失敗しても本処理は止めない。
if [ "$DRY_RUN" -eq 0 ]; then
  if ! { mkdir -p "$STATE_DIR" && printf '{"epoch":%s,"ts":"%s","min_days":%s,"counts":{"upgraded":%s,"waiting":%s,"undetermined":%s,"skipped":%s,"failed":%s,"manual":%s},"items":[%s]}\n' \
    "$now" "$(date -r "$now" '+%Y-%m-%dT%H:%M:%S%z')" "$MIN_DAYS" "$n_up" "$n_wait" "$n_unk" "$n_skip" "$n_fail" "$n_manual" "$items" >> "$HISTORY"; }; then
    log "warn: could not write history: $HISTORY"
  fi
  if [ -x "$SELF_DIR/brew-cooldown-report.sh" ]; then
    BREW_COOLDOWN_STATE_DIR="$STATE_DIR" "$SELF_DIR/brew-cooldown-report.sh" >/dev/null 2>&1 || log "warn: report generation failed"
  fi
fi

if [ "$n_up" -gt 0 ]; then
  osascript -e "display notification \"Upgraded $n_up package(s):$upgraded\" with title \"brew-cooldown\"" >/dev/null 2>&1 || true
fi
[ "$n_fail" -eq 0 ]
