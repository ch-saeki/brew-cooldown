#!/bin/bash
# history.jsonl から単体で開けるレポート (report.html) を生成する。
# 使い方: brew-cooldown-report.sh [--open]
set -eu

STATE_DIR="${BREW_COOLDOWN_STATE_DIR:-$HOME/Library/Application Support/brew-cooldown}"
HISTORY="$STATE_DIR/history.jsonl"
OUT="$STATE_DIR/report.html"

case "${1:-}" in
  ""|--open) ;;
  *) echo "usage: ${0##*/} [--open]" >&2; exit 2 ;;
esac

mkdir -p "$STATE_DIR"
{
  cat <<'HTML_HEAD'
<!DOCTYPE html>
<html lang="ja"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>brew-cooldown</title>
<style>
:root{--bg:#fff;--fg:#1d1d1f;--mut:#6e6e73;--line:#e5e5ea;--card:#f5f5f7;--ok:#1a7f37;--warn:#9a6700;--bad:#cf222e;--info:#0969da}
@media(prefers-color-scheme:dark){:root{--bg:#1c1c1e;--fg:#f5f5f7;--mut:#98989d;--line:#38383a;--card:#2c2c2e;--ok:#3fb950;--warn:#d29922;--bad:#f85149;--info:#58a6ff}}
body{font:14px/1.5 -apple-system,BlinkMacSystemFont,sans-serif;background:var(--bg);color:var(--fg);max-width:960px;margin:0 auto;padding:24px 16px}
h1{font-size:20px;margin:0 0 4px}h2{font-size:15px;margin:28px 0 8px}
.mut{color:var(--mut)}.chips{display:flex;gap:8px;flex-wrap:wrap;margin:12px 0}
.chip{background:var(--card);border-radius:8px;padding:6px 12px}.chip b{font-size:18px;display:block}
table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:6px 8px;border-bottom:1px solid var(--line)}
th{color:var(--mut);font-weight:500;font-size:12px}td.n{font-variant-numeric:tabular-nums}
.s-upgraded{color:var(--ok)}.s-waiting{color:var(--info)}.s-manual,.s-undetermined{color:var(--warn)}.s-failed{color:var(--bad)}.s-skipped{color:var(--mut)}
details summary{cursor:pointer}.alert{border-left:3px solid var(--warn);background:var(--card);padding:8px 12px;border-radius:4px;margin:6px 0}
.alert.bad{border-color:var(--bad)}code{font-family:ui-monospace,Menlo,monospace;font-size:12px}
</style></head><body>
<h1>brew-cooldown</h1><div class="mut" id="sub"></div>
<div id="app"></div>
<script>
const DATA = [
HTML_HEAD
  if [ -s "$HISTORY" ]; then sed 's/$/,/' "$HISTORY"; fi
  cat <<'HTML_TAIL'
];
const $ = (t, a, ...c) => { const e = document.createElement(t); for (const k in (a||{})) { if (k==='class') e.className=a[k]; else e[k]=a[k]; } for (const x of c) e.append(x); return e; };
const fmt = r => new Date(r.epoch*1000).toLocaleString('ja-JP');
const LABEL = {upgraded:'更新済み',waiting:'待機中',manual:'手動更新が必要',undetermined:'判定不能',skipped:'スキップ',failed:'失敗'};
const app = document.getElementById('app'), sub = document.getElementById('sub');
const runs = DATA.slice().sort((a,b)=>b.epoch-a.epoch);
if (!runs.length) { sub.textContent = '履歴がありません。'; }
else {
  const last = runs[0];
  sub.textContent = `最終実行: ${fmt(last)} / 猶予 ${last.min_days} 日 / 履歴 ${runs.length} 回`;
  const chips = $('div',{class:'chips'});
  for (const k of ['upgraded','waiting','manual','failed','undetermined','skipped'])
    chips.append($('div',{class:'chip'}, $('b',{class:'s-'+k, textContent:String(last.counts[k]||0)}), LABEL[k]));
  app.append(chips);

  const need = last.items.filter(i=>['manual','failed','undetermined'].includes(i.status));
  if (need.length) {
    app.append($('h2',{textContent:'要対応'}));
    for (const i of need) {
      const cmd = i.status==='manual' ? `brew upgrade --${i.kind} ${i.name}` : '';
      app.append($('div',{class:'alert'+(i.status==='failed'?' bad':'')}, $('b',{class:'s-'+i.status,textContent:LABEL[i.status]+': '}), `${i.kind} ${i.name}`, i.detail?` (${i.detail})`:'', cmd? $('br'):'', cmd? $('code',{textContent:cmd}):''));
    }
  }

  const wait = last.items.filter(i=>i.status==='waiting').sort((a,b)=>Number(a.detail)-Number(b.detail));
  app.append($('h2',{textContent:`更新待ち (前回実行時点 ${wait.length} 件)`}));
  if (wait.length) {
    const t = $('table'); t.append($('tr',{}, ...['種別','名前','バージョン','あと'].map(h=>$('th',{textContent:h}))));
    for (const i of wait) t.append($('tr',{}, $('td',{textContent:i.kind}), $('td',{textContent:i.name}), $('td',{textContent: i.from? `${i.from} → ${i.to}`:''}), $('td',{class:'n',textContent:`${i.detail} 日`})));
    app.append(t);
  } else app.append($('div',{class:'mut',textContent:'なし'}));

  app.append($('h2',{textContent:'実行履歴'}));
  const h = $('table'); h.append($('tr',{}, ...['日時','更新','待機','手動','失敗','判定不能'].map(x=>$('th',{textContent:x}))));
  for (const r of runs) {
    const c = r.counts, tr = $('tr');
    const det = $('details',{}, $('summary',{textContent:fmt(r)}));
    const ul = $('div',{class:'mut'});
    for (const i of r.items) ul.append($('div',{}, $('span',{class:'s-'+i.status,textContent:LABEL[i.status]}), ` ${i.kind} ${i.name}`, i.from?` ${i.from} → ${i.to}`:'', i.detail&&i.status!=='waiting'?` (${i.detail})`:'', i.status==='waiting'?` (あと ${i.detail} 日)`:''));
    if (!r.items.length) ul.textContent = '更新対象なし';
    det.append(ul);
    tr.append($('td',{},det), ...[c.upgraded,c.waiting,c.manual,c.failed,c.undetermined].map(v=>$('td',{class:'n',textContent:String(v||0)})));
    h.append(tr);
  }
  app.append(h);

  const pk = {};
  for (const r of runs) for (const i of r.items) { const k = i.kind+' '+i.name; (pk[k] = pk[k] || []).push({r,i}); }
  const names = Object.keys(pk).sort();
  app.append($('h2',{textContent:`パッケージ別 (${names.length} 件)`}));
  const p = $('table'); p.append($('tr',{}, ...['パッケージ','最新の状態','最後に更新','観測回数'].map(x=>$('th',{textContent:x}))));
  for (const k of names) {
    const ev = pk[k], up = ev.find(e=>e.i.status==='upgraded');
    p.append($('tr',{}, $('td',{textContent:k}), $('td',{class:'s-'+ev[0].i.status,textContent:LABEL[ev[0].i.status]}), $('td',{textContent: up? `${fmt(up.r)} (${up.i.from||'?'} → ${up.i.to||'?'})`:'-'}), $('td',{class:'n',textContent:String(ev.length)})));
  }
  app.append(p);
}
</script></body></html>
HTML_TAIL
} > "$OUT.tmp"
mv "$OUT.tmp" "$OUT"
echo "$OUT"
if [ "${1:-}" = "--open" ]; then open "$OUT"; fi
