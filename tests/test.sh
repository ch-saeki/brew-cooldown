#!/bin/bash
# brew-cooldown-upgrade.sh の判定ロジックのテスト。
# brew / gh / osascript を偽物に差し替えて実行する (ネットワーク・実環境に触れない)。
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/brew-cooldown-upgrade.sh"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin"
pass=0; fail=0

# --- 偽コマンド (挙動は環境変数 / ファイルで制御) ---
cat > "$W/bin/brew" <<'FAKE'
#!/bin/bash
case "$1" in
  update|cleanup) exit 0 ;;
  outdated)
    case "$2" in --formula) list="${FAKE_FORMULAE:-}"; sep='<' ;; --cask) list="${FAKE_CASKS:-}"; sep='!=' ;; esac
    if [ "${*: -1}" = "--verbose" ]; then
      printf '%s\n' "$list" | while IFS= read -r n; do [ -z "$n" ] || echo "$n (1.0) $sep 2.0"; done
    else printf '%s' "$list"; fi
    exit 0 ;;
  info)
    name="${*: -1}"; kind=formula; case "$*" in *--cask*) kind=cask ;; esac
    [ "$name" != "$FAKE_INFO_FAIL" ] || exit 1
    tap=homebrew/core; dir=Formula; [ "$kind" = cask ] && { tap=homebrew/cask; dir=Casks; }
    printf '{\n  "tap": "%s",\n  "ruby_source_path": "%s/x/%s.rb"\n}\n' "$tap" "$dir" "$name"; exit 0 ;;
  upgrade)
    echo "upgrade $*" >> "$FAKE_LOG"
    cat >/dev/null   # 本物の brew 同様に stdin を読む (呼び出し側が </dev/null していないと一覧が消える)
    [ -z "${FAKE_UPGRADE_MSG:-}" ] || echo "$FAKE_UPGRADE_MSG"
    exit "${FAKE_UPGRADE_RC:-0}" ;;
esac
FAKE
cat > "$W/bin/gh" <<'FAKE'
#!/bin/bash
case "$1" in
  auth) exit "${FAKE_GH_AUTH_RC:-0}" ;;
  api) cat "$FAKE_GH_OUT" 2>/dev/null; exit "${FAKE_GH_RC:-0}" ;;
esac
FAKE
cat > "$W/bin/osascript" <<'FAKE'
#!/bin/bash
echo "notify" >> "$FAKE_LOG"
FAKE
chmod +x "$W/bin"/*

iso() { date -u -v-"$1"S +%Y-%m-%dT%H:%M:%SZ; }   # N秒前のUTC日時 (BSD date)
DAY=86400

# run <説明> <期待rc> <期待ログに含む語(; 区切り可、"!語"は含まない)> -- 環境変数... -- 引数...
run() {
  local desc=$1 want_rc=$2 want=$3; shift 3
  : > "$W/log"; : > "$W/out"
  env FAKE_LOG="$W/log" FAKE_GH_OUT="$W/gh" BREW_COOLDOWN_PATH_PREFIX="$W/bin" BREW_COOLDOWN_STATE_DIR="$W/state" "$@" \
    /bin/bash "$SCRIPT" >"$W/out" 2>&1
  local rc=$? ok=1 w
  [ "$rc" -eq "$want_rc" ] || ok=0
  local IFS=';'
  for w in $want; do
    case "$w" in
      !*) if grep -q -- "${w#!}" "$W/out" "$W/log"; then ok=0; fi ;;
      *)  if ! grep -q -- "$w" "$W/out" "$W/log"; then ok=0; fi ;;
    esac
  done
  if [ "$ok" -eq 1 ]; then pass=$((pass+1)); echo "ok   - $desc"
  else fail=$((fail+1)); echo "FAIL - $desc (rc=$rc, want rc=$want_rc)"; sed 's/^/       /' "$W/out"; fi
}

old=$(iso $((5*DAY))); new=$(iso $((1*DAY)))
printf '%s\tfoo 1.0\n' "$old" > "$W/gh"
run "古いレシピは upgrade される" 0 "upgrade upgrade --formula foo;upgraded=1;notify" FAKE_FORMULAE=foo
printf '%s\tfoo 1.0\n' "$new" > "$W/gh"
run "新しいレシピは待機 (upgrade しない)" 0 "waiting: formula foo;!upgrade upgrade;!notify" FAKE_FORMULAE=foo
printf '%s\tfoo 1.0\n' "$old" > "$W/gh"
# --dry-run は引数なので run() を使わず直接実行する
: > "$W/log"
env FAKE_LOG="$W/log" FAKE_GH_OUT="$W/gh" BREW_COOLDOWN_PATH_PREFIX="$W/bin" BREW_COOLDOWN_STATE_DIR="$W/state" FAKE_FORMULAE=foo /bin/bash "$SCRIPT" --dry-run >"$W/out" 2>&1
if grep -q 'eligible: formula foo' "$W/out" && ! grep -q upgrade "$W/log"; then pass=$((pass+1)); echo "ok   - --dry-run は upgrade しない"; else fail=$((fail+1)); echo "FAIL - --dry-run"; fi

printf '%s\tfoo: update 1.0 bottle.\n%s\tfoo 1.0\n' "$new" "$old" > "$W/gh"
run "bottle更新コミットは起点から除外する" 0 "upgrade upgrade --formula foo" FAKE_FORMULAE=foo
printf '%s\tfoo: update 1.0 bottle.\n' "$old" > "$W/gh"
run "全コミットが bottle 更新なら判定不能" 0 "undetermined;!upgrade upgrade" FAKE_FORMULAE=foo

printf '%s\tfoo 1.0\n' "$old" > "$W/gh"
run "API失敗は判定不能 (fail closed)" 0 "undetermined;api-failed;!upgrade upgrade" FAKE_FORMULAE=foo FAKE_GH_RC=1
printf 'garbage\tfoo 1.0\n' > "$W/gh"
run "日付が不正なら判定不能" 0 "bad-date;!upgrade upgrade" FAKE_FORMULAE=foo
: > "$W/gh"
run "コミット0件なら判定不能" 0 "undetermined;!upgrade upgrade" FAKE_FORMULAE=foo
printf '%s\tfoo 1.0\n' "$old" > "$W/gh"
run "brew info 失敗は判定不能" 0 "brew-info-failed;!upgrade upgrade" FAKE_FORMULAE=foo FAKE_INFO_FAIL=foo

run "サードパーティtapはスキップ" 0 "third-party;!upgrade upgrade" FAKE_FORMULAE=hashicorp/tap/terraform
run "BREW_COOLDOWN_SKIP の除外" 0 "skip (excluded): foo;!upgrade upgrade" FAKE_FORMULAE=foo BREW_COOLDOWN_SKIP="bar foo"
run "@付き formula 名" 0 "upgrade upgrade --formula python@3.12" FAKE_FORMULAE=python@3.12
run "複数件を最後まで処理する (stdin を消費しない)" 0 "upgrade --formula a;upgrade --formula b;upgrade --formula c;upgraded=3" FAKE_FORMULAE=$'a\nb\nc\n'

run "cask: sudo 不可は manual (失敗ではない)" 0 "manual: cask bar;manual=1;failed=0;!notify" FAKE_CASKS=bar FAKE_UPGRADE_RC=1 FAKE_UPGRADE_MSG="sudo: a password is required"
run "cask: その他の失敗は failed (rc=1)" 1 "upgrade failed: cask bar;failed=1" FAKE_CASKS=bar FAKE_UPGRADE_RC=1 FAKE_UPGRADE_MSG="Error: boom"
run "formula の失敗は sudo 文言でも failed" 1 "failed=1" FAKE_FORMULAE=foo FAKE_UPGRADE_RC=1 FAKE_UPGRADE_MSG="sudo: a password is required"

run "gh 未ログインは rc=2" 2 "not logged in" FAKE_GH_AUTH_RC=1
run "BREW_COOLDOWN_DAYS が不正なら rc=2" 2 "must be a non-negative integer" BREW_COOLDOWN_DAYS=x
run "BREW_COOLDOWN_DAYS=0 なら新しくても対象" 0 "upgrade --formula foo" FAKE_FORMULAE=foo BREW_COOLDOWN_DAYS=0

# --- パッケージ別の日数上書き (config) ---
CFG="$W/cfg"; rm -f "$CFG"
printf '%s\tfoo 1.0\n' "$(iso $((2*DAY)))" > "$W/gh"   # 2日前
run "config: 既定3日なら2日前は待機" 0 "waiting: formula foo" FAKE_FORMULAE=foo
printf '# c\nfoo = 1  # 1日でよい\n' > "$CFG"
run "config: foo=1 なら2日前で対象" 0 "upgrade --formula foo" FAKE_FORMULAE=foo BREW_COOLDOWN_CONFIG="$CFG"
printf 'bar=1\n' > "$CFG"
run "config: 他パッケージの設定は影響しない" 0 "waiting: formula foo" FAKE_FORMULAE=foo BREW_COOLDOWN_CONFIG="$CFG"
printf 'foo=10\n' > "$CFG"
run "config: foo=10 なら DAYS=0 でも待機" 0 "waiting: formula foo" FAKE_FORMULAE=foo BREW_COOLDOWN_DAYS=0 BREW_COOLDOWN_CONFIG="$CFG"
printf 'foo=x\n' > "$CFG"
run "config: 不正な値は更新しない (fail closed)" 0 "bad-config-days;!upgrade --formula" FAKE_FORMULAE=foo BREW_COOLDOWN_CONFIG="$CFG"

# config サブコマンド
rm -f "$CFG"; cfg() { BREW_COOLDOWN_CONFIG="$CFG" /bin/bash "$SCRIPT" config "$@"; }
chk() { # <説明> <条件が真なら成功するコマンド...>
  local d=$1; shift
  if "$@"; then pass=$((pass+1)); echo "ok   - $d"; else fail=$((fail+1)); echo "FAIL - $d"; cat "$CFG" 2>/dev/null; fi
}
cfg set foo 7 >/dev/null; cfg set bar 0 >/dev/null; cfg set foo 10 >/dev/null
chk "config set: 追加・同名は置換" test "$(sort "$CFG" | tr '\n' ' ')" = "bar=0 foo=10 "
printf '# keep me\n' >> "$CFG"; cfg unset bar >/dev/null
chk "config unset: 削除してコメントは残す" test "$(tr '\n' ' ' < "$CFG")" = "foo=10 # keep me "
out=$(BREW_COOLDOWN_DAYS=5 BREW_COOLDOWN_SKIP="a b" BREW_COOLDOWN_CONFIG="$CFG" /bin/bash "$SCRIPT" config)
chk "config list: 既定・除外・上書きを表示" sh -c 'printf "%s" "$1" | grep -q "default: 5 day" && printf "%s" "$1" | grep -q "skip:    a b" && printf "%s" "$1" | grep -q "foo=10"' _ "$out"
cfg set foo x >/dev/null 2>&1; r1=$?; cfg set 'a b' 1 >/dev/null 2>&1; r2=$?; cfg bogus >/dev/null 2>&1; r3=$?
chk "config: 不正な入力は rc=2" test "$r1$r2$r3" = "222"
chk "config: 不正な入力で設定ファイルは変わらない" test "$(tr '\n' ' ' < "$CFG")" = "foo=10 # keep me "

# --- 履歴とコンソールレポート ---
H="$W/state/history.tsv"; REPORT="$ROOT/brew-cooldown-report.sh"
rm -rf "$W/state"; printf '%s\tfoo 1.0\n' "$old" > "$W/gh"
run "履歴: upgrade が記録される" 0 "upgraded=1" FAKE_FORMULAE=foo
if [ "$(grep -c '^R' "$H")" -eq 1 ] && grep -q "^I.*formula.foo.upgraded.-.1.0.2.0$" "$H"; then pass=$((pass+1)); echo "ok   - 履歴の内容 (バージョン付き)"; else fail=$((fail+1)); echo "FAIL - 履歴の内容"; cat "$H"; fi
printf '%s\tfoo 1.0\n' "$new" > "$W/gh"
run "履歴: 待機は残り日数付きで追記される" 0 "waiting: formula foo" FAKE_FORMULAE=foo
if [ "$(grep -c '^R' "$H")" -eq 2 ] && tail -1 "$H" | grep -q "^I.*formula.foo.waiting.[0-9]"; then pass=$((pass+1)); echo "ok   - 履歴の追記 (待機)"; else fail=$((fail+1)); echo "FAIL - 履歴の追記"; cat "$H"; fi
env BREW_COOLDOWN_STATE_DIR="$W/state" FAKE_LOG="$W/log" FAKE_GH_OUT="$W/gh" BREW_COOLDOWN_PATH_PREFIX="$W/bin" FAKE_FORMULAE=foo /bin/bash "$SCRIPT" --dry-run >/dev/null 2>&1
if [ "$(grep -c '^R' "$H")" -eq 2 ]; then pass=$((pass+1)); echo "ok   - --dry-run は履歴に記録しない"; else fail=$((fail+1)); echo "FAIL - dry-run が履歴に記録した"; fi

out=$(BREW_COOLDOWN_STATE_DIR="$W/state" /bin/bash "$REPORT")
if printf '%s' "$out" | grep -q '更新待ち' && printf '%s' "$out" | grep -q 'foo  *1.0 → 2.0  *あと' && printf '%s' "$out" | grep -q '最近の更新'; then pass=$((pass+1)); echo "ok   - レポート表示 (更新待ち・バージョン・最近の更新)"; else fail=$((fail+1)); echo "FAIL - レポート表示"; echo "$out"; fi
rm -rf "$W/state"; printf '%s\tfoo 1.0\n' "$old" > "$W/gh"
run "cask の manual が履歴に記録される" 0 "manual=1" FAKE_CASKS=bar FAKE_UPGRADE_RC=1 FAKE_UPGRADE_MSG="sudo: a password is required"
out=$(BREW_COOLDOWN_STATE_DIR="$W/state" /bin/bash "$REPORT")
if printf '%s' "$out" | grep -q '要対応' && printf '%s' "$out" | grep -q 'brew upgrade --cask bar'; then pass=$((pass+1)); echo "ok   - レポート: manual は要対応に手動コマンド付きで出る"; else fail=$((fail+1)); echo "FAIL - レポート要対応"; echo "$out"; fi
out=$(BREW_COOLDOWN_STATE_DIR="$W/none" /bin/bash "$REPORT")
if printf '%s' "$out" | grep -q '履歴がありません'; then pass=$((pass+1)); echo "ok   - 履歴なしでも落ちない"; else fail=$((fail+1)); echo "FAIL - 履歴なし"; fi

echo "---"; echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
