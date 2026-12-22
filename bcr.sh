#!/bin/bash
# 履歴 (history.tsv) をコンソールに表示する。
# 使い方: bcr.sh [-n 実行履歴の表示件数 (既定 10)]
set -eu

STATE_DIR="${BCU_STATE_DIR:-$HOME/Library/Application Support/bcu}"
HISTORY="$STATE_DIR/history.tsv"
N=10

case "${1:-}" in
  "") ;;
  -n) N="${2:-}"; case "$N" in ''|*[!0-9]*) echo "usage: ${0##*/} [-n N]" >&2; exit 2 ;; esac ;;
  *) echo "usage: ${0##*/} [-n N]" >&2; exit 2 ;;
esac

if [ ! -s "$HISTORY" ]; then echo "履歴がありません: $HISTORY"; exit 0; fi

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  B=$'\033[1m'; D=$'\033[2m'; G=$'\033[32m'; Y=$'\033[33m'; R=$'\033[31m'; C=$'\033[36m'; Z=$'\033[0m'
else B=""; D=""; G=""; Y=""; R=""; C=""; Z=""; fi

nz() { if [ "$1" = "-" ]; then echo ""; else echo "$1"; fi; }
dt() { date -r "$1" '+%Y-%m-%d %H:%M' 2>/dev/null || date -d "@$1" '+%Y-%m-%d %H:%M'; }
TAB=$'\t'

last_line=$(awk -F'\t' '$1=="R"{l=$0} END{print l}' "$HISTORY")
IFS=$TAB read -r _ epoch min_days n_up n_wait n_unk n_skip n_fail n_manual <<< "$last_line"
runs=$(awk -F'\t' '$1=="R"' "$HISTORY" | wc -l | tr -d ' ')

echo "${B}bcu${Z}  ${D}最終実行 $(dt "$epoch") / 猶予 ${min_days}日 / 履歴 ${runs}回${Z}"
echo "更新 ${G}${n_up}${Z}  待機 ${C}${n_wait}${Z}  手動 ${Y}${n_manual}${Z}  失敗 ${R}${n_fail}${Z}  判定不能 ${Y}${n_unk}${Z}  スキップ ${n_skip}"

latest=$(awk -F'\t' -v e="$epoch" '$1=="I" && $2==e' "$HISTORY")

attn=$(printf '%s\n' "$latest" | awk -F'\t' '$5=="manual"||$5=="failed"||$5=="undetermined"')
if [ -n "$attn" ]; then
  echo; echo "${B}要対応${Z}"
  printf '%s\n' "$attn" | while IFS=$TAB read -r _ _ kind name status detail _ _; do
    case "$status" in
      manual) echo "  ${Y}手動更新が必要${Z}  $kind $name  ${D}→ brew upgrade --$kind $name${Z}" ;;
      failed) echo "  ${R}失敗${Z}  $kind $name ($(nz "$detail"))" ;;
      *) echo "  ${Y}判定不能${Z}  $kind $name ($(nz "$detail"))" ;;
    esac
  done
fi

waiting=$(printf '%s\n' "$latest" | awk -F'\t' '$5=="waiting"' | sort -t"$TAB" -k6,6n -k4,4)
echo; echo "${B}更新待ち${Z} (前回実行時点)"
if [ -n "$waiting" ]; then
  printf '%s\n' "$waiting" | while IFS=$TAB read -r _ _ kind name _ days from to; do
    from=$(nz "$from"); to=$(nz "$to")
    printf '  %-8s %-24s %-28s あと %s日\n' "$kind" "$name" "${from:+$from → $to}" "$days"
  done
else echo "  なし"; fi

echo; echo "${B}実行履歴${Z} (直近 ${N} 回)"
awk -F'\t' '$1=="R"' "$HISTORY" | tail -n "$N" | awk '{a[NR]=$0} END{for(i=NR;i>=1;i--)print a[i]}' | \
  while IFS=$TAB read -r _ e _ up wait unk _ fail man; do
    printf '  %s  更新 %s  待機 %s  手動 %s  失敗 %s  判定不能 %s\n' "$(dt "$e")" "$up" "$wait" "$man" "$fail" "$unk"
  done

upg=$(awk -F'\t' '$1=="I" && $5=="upgraded"{a[++n]=$0} END{for(i=n;i>=1&&c<10;i--){print a[i];c++}}' "$HISTORY")
echo; echo "${B}最近の更新${Z}"
if [ -n "$upg" ]; then
  printf '%s\n' "$upg" | while IFS=$TAB read -r _ e kind name _ _ from to; do
    from=$(nz "$from"); to=$(nz "$to")
    printf '  %s  %-8s %-24s %s\n' "$(dt "$e")" "$kind" "$name" "${from:+$from → $to}"
  done
else echo "  なし"; fi
