# brew-cooldown

レシピの更新から `BREW_COOLDOWN_DAYS` 日(既定3日)経過した Homebrew の formula / cask だけを upgrade する。

## 目的と脅威モデル

- 目的: 上流の乗っ取りやメンテナのアカウント侵害による悪意あるリリースが、検知されて `homebrew-core` / `homebrew-cask` から取り下げられるまでの猶予を取る
- 判定方式: `Homebrew/homebrew-core` または `Homebrew/homebrew-cask` で、そのレシピファイルに触れた最新コミット(直近10件)の committer 日時を `gh api` で取得し、経過日数とする。ただし bottle 更新コミット(`<name>: update <ver> bottle.`)は除き、バージョンを上げたコミットから数える
- fail closed: 経過日数を判定できない場合(API失敗、レート制限、日付異常、未対応tap)は更新しない
- 対象: `brew outdated --formula` と `brew outdated --cask --greedy`。pin済みformulaは対象外(`brew outdated` の既定動作)

## 限界

- 判定基準はレシピの更新日で、上流の公開日ではない
- bottle 更新以外でレシピに触れる無関係なコミットでは日付がリセットされ、更新がさらに遅れることがある
- bottle 更新コミットを起点から除くため、バージョン公開後に bottle だけが差し替わった場合は猶予に数えない(bottle は CI が機械的に作る前提)
- 脆弱性修正も同じだけ遅れる。緊急時は手動で `brew upgrade <name>` を実行する
- `brew upgrade <name>` が連動して更新する依存formulaは経過日数を確認しない
- bottle / 配布物の完全性の検証は別問題で、対象外
- サードパーティtapは未対応(スキップして警告ログを出す)
- cask の upgrade は `sudo` を要求することがある(例: onedrive)。upgrade を試し、`sudo` のパスワードが得られず失敗した場合は失敗ではなく「manual」として報告する。手元で `brew upgrade --cask <name>` を実行する。`sudo` 不要の cask は launchd でも自動更新される。失敗時は途中まで削除された状態になりうるため、旧版が残っているか確認すること

## 使い方

```sh
./brew-cooldown-upgrade.sh --dry-run   # 対象 / 待機中 / 判定不能を表示するだけ。何も更新しない
./brew-cooldown-upgrade.sh             # 対象のパッケージを upgrade
```

`--dry-run` でも `brew update`(メタデータ更新のみ)は実行する。

| 環境変数 | 既定 | 意味 |
|---|---|---|
| `BREW_COOLDOWN_DAYS` | `3` | レシピの最小経過日数 |
| `BREW_COOLDOWN_SKIP` | 空 | 更新しないパッケージ名(スペース区切り) |
| `BREW_COOLDOWN_CONFIG` | `<STATE_DIR>/config` | パッケージ別の日数設定ファイル |
| `BREW_COOLDOWN_STATE_DIR` | `~/Library/Application Support/brew-cooldown` | 履歴とレポートの保存先 |

### パッケージ別の日数

特定のパッケージだけ `BREW_COOLDOWN_DAYS` と別の日数にできる。設定ファイル(既定 `~/Library/Application Support/brew-cooldown/config`)に `name=days` を1行ずつ書く。`#` 以降はコメント。次回実行から反映される。

```sh
./brew-cooldown-upgrade.sh config                # 現在の設定を表示 (既定日数・除外リスト・上書き)
./brew-cooldown-upgrade.sh config set node 7     # 追加 / 更新
./brew-cooldown-upgrade.sh config unset node     # 削除 (既定日数に戻る)
```

- 未記載のパッケージは `BREW_COOLDOWN_DAYS` を使う。`0` も指定できる
- 値が非数字なら、そのパッケージは判定不能として更新しない
- `config` は `brew` / `gh` を使わないので、未ログインでも実行できる
- `set` / `unset` は、名前が一致する行を置き換える。その行のコメントは消える

必要なもの: macOS、Homebrew、`gh`(ログイン済み: `gh auth login`)、標準の bash 3.2。
出力は標準出力。macOS通知は更新があった場合のみ。終了コード: 0 正常、1 upgrade失敗あり、2 事前チェックエラー。

## テスト

```sh
./tests/test.sh   # brew / gh を偽物に差し替えて実行。ネットワーク不要、macOS (BSD date) 前提
```

GitHub Actions(`.github/workflows/ci.yml`)で shellcheck とテストを実行する。

## インストール(launchd、毎日12:00)

```sh
./setup.sh install                  # スクリプト配置 + plist生成 + launchd登録 (再実行しても同じ結果)
./setup.sh status                   # 登録状態の確認
launchctl kickstart gui/$(id -u)/local.brew-cooldown-upgrade   # 今すぐ実行
./setup.sh uninstall                # 登録解除 + 配置したファイルを削除 (ログと履歴は残す)
./setup.sh uninstall --purge        # ログ・履歴・レポートも削除
```

- 配置先: `~/bin/brew-cooldown-upgrade.sh`、`~/bin/brew-cooldown-report.sh`、`~/Library/LaunchAgents/local.brew-cooldown-upgrade.plist`
- スクリプトを更新したら `./setup.sh install` を再実行して `~/bin` のコピーを置き換える(`./setup.sh status` で古いかどうか分かる)
- plist 内の `YOUR_USERNAME` は `install` が自動で置換する
- launchd 下でも `gh` の認証が使える必要がある(GUIログイン中のセッションならキーチェーン経由で動く)。初回実行後にログを確認すること

## 履歴とレポート

- 実行のたびに(`--dry-run` を除く)、結果を `~/Library/Application Support/brew-cooldown/history.tsv` に追記する。無期限に保持する(削除は手動、または `./setup.sh uninstall --purge`)
  - TAB区切り。`R` 行が実行ごとの要約、`I` 行がパッケージごとの結果(種別・名前・状態・詳細・旧版・新版)。空欄は `-`
- コンソールに表示: `~/bin/brew-cooldown-report.sh [-n 実行履歴の件数]`
  - 最終実行のサマリ、要対応(手動更新が必要 / 失敗 / 判定不能)、更新待ち(あと何日)、実行履歴、最近の更新
  - 色は端末のときだけ付く。`NO_COLOR=1` で無効化
- 履歴はパッケージ名を含む環境情報なので、ローカルにだけ置き、公開しない前提
- 保存先は `BREW_COOLDOWN_STATE_DIR` で変更できる

## ログ

スクリプトは標準出力にのみ書く。launchd が `~/Library/Logs/brew-cooldown-upgrade.log` に追記するが、ローテーションはしない。必要なら `newsyslog` 等で自分でローテーションするか、時々切り詰める。

## 代替案・関連

- 開発用ランタイムは [mise](https://mise.jdx.dev) の `minimum_release_age` が使える
- Homebrew本体に汎用のcooldownはない。上流は #21129 / #21421 / #22000 を採用せず、攻撃のあったエコシステムに限った個別のcooldownで対応する方針
- 関連プロジェクト(いずれも小規模・初期段階。2026-12時点): `kristovatlas/brew-cooldown`、`flutterrausch/brew-cooldown`、`curlewlabs-com/brew-cooldown`

## ライセンス

MIT
