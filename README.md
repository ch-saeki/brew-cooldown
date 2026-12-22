# brew-cooldown

レシピの更新から一定日数(既定3日)経過した Homebrew の formula / cask だけを upgrade する。
上流の乗っ取りで悪意あるリリースが出ても、取り下げられるまでの猶予を取るのが目的。

## クイックスタート

必要なもの: macOS、Homebrew、`gh`(ログイン済み: `gh auth login`)。bash は標準の 3.2 で動く。

```sh
./brew-cooldown-upgrade.sh --dry-run   # 何が更新されるか確認だけする (更新しない)
./brew-cooldown-upgrade.sh             # 経過日数を満たしたものを upgrade
./setup.sh install                     # 毎日12:00に自動実行 (launchd)
```

## 使い方

### 手動で実行

| コマンド | 動作 |
|---|---|
| `./brew-cooldown-upgrade.sh --dry-run` | 対象 / 待機中 / 判定不能を表示するだけ。履歴にも記録しない |
| `./brew-cooldown-upgrade.sh` | 対象を upgrade し、結果を履歴に記録 |
| `./brew-cooldown-upgrade.sh config ...` | パッケージ別の日数を管理 (下記) |
| `./brew-cooldown-upgrade.sh -h` | ヘルプ |

- `--dry-run` でも `brew update`(メタデータ更新のみ)は実行する
- 対象は `brew outdated --formula` と `brew outdated --cask --greedy`。pin 済み formula は対象外
- 出力は標準出力。macOS 通知は更新があったときだけ
- 終了コード: `0` 正常 / `1` upgrade 失敗あり / `2` 事前チェックエラー

各パッケージの判定:

| ログ | 意味 |
|---|---|
| `eligible` / `upgraded` | 経過日数を満たした / upgrade した |
| `waiting` | 待機中(あと何日か表示) |
| `undetermined` | 日数を判定できないので更新しない |
| `skip` | 除外リストまたは未対応 tap |
| `manual` | cask が `sudo` を要求。手元で `brew upgrade --cask <name>` を実行する |
| `error` | upgrade に失敗 |

### 設定

環境変数で変える。

| 環境変数 | 既定 | 意味 |
|---|---|---|
| `BREW_COOLDOWN_DAYS` | `3` | 最小経過日数 |
| `BREW_COOLDOWN_SKIP` | 空 | 更新しないパッケージ名(スペース区切り) |
| `BREW_COOLDOWN_CONFIG` | `<STATE_DIR>/config` | パッケージ別の日数設定ファイル |
| `BREW_COOLDOWN_STATE_DIR` | `~/Library/Application Support/brew-cooldown` | 履歴・レポートの保存先 |

例: `BREW_COOLDOWN_DAYS=7 BREW_COOLDOWN_SKIP="node python@3.13" ./brew-cooldown-upgrade.sh --dry-run`

launchd 実行時に環境変数を変えたい場合は `launchd/local.brew-cooldown-upgrade.plist` に書いてから `./setup.sh install` を再実行する。

### パッケージ別の日数

特定のパッケージだけ別の日数にできる。

```sh
./brew-cooldown-upgrade.sh config                # 現在の設定を表示 (既定日数・除外リスト・上書き)
./brew-cooldown-upgrade.sh config set node 7     # node は7日待つ
./brew-cooldown-upgrade.sh config unset node     # 上書きを削除 (既定日数に戻る)
```

- 設定ファイルは `name=days` を1行ずつ書く形式で、直接編集してもよい。`#` 以降はコメント。次回実行から反映される
- 未記載のパッケージは `BREW_COOLDOWN_DAYS` を使う。`0` も指定できる
- 値が非数字のパッケージは判定不能として更新しない
- `config` は `brew` / `gh` を使わないので、未ログインでも実行できる
- `set` / `unset` は一致する行を置き換える。その行のコメントは消える

## 自動実行 (launchd)

```sh
./setup.sh install      # 配置 + launchd 登録 (再実行しても同じ結果)
./setup.sh status       # 登録状態と、配置したコピーが古くないかを確認
./setup.sh uninstall    # 登録解除 + 配置したファイルを削除 (ログと履歴は残す)
./setup.sh uninstall --purge   # ログ・履歴・レポートも削除
launchctl kickstart gui/$(id -u)/local.brew-cooldown-upgrade   # 今すぐ実行
```

- 配置先: `~/bin/brew-cooldown-upgrade.sh`、`~/bin/brew-cooldown-report.sh`、`~/Library/LaunchAgents/local.brew-cooldown-upgrade.plist`
- スクリプトを更新したら `./setup.sh install` を再実行して `~/bin` のコピーを置き換える
- launchd 下でも `gh` の認証が使える必要がある(GUI ログイン中ならキーチェーン経由で動く)。初回実行後にログを確認する
- ログ: `~/Library/Logs/brew-cooldown-upgrade.log`。追記のみでローテーションしない。必要なら `newsyslog` 等で回すか、時々切り詰める

## 履歴とレポート

実行のたびに(`--dry-run` を除く)、結果を `<STATE_DIR>/history.tsv` に追記する。削除は手動、または `./setup.sh uninstall --purge`。パッケージ名を含むので、ローカルにだけ置き公開しない前提。

```sh
~/bin/brew-cooldown-report.sh          # 要約を表示
~/bin/brew-cooldown-report.sh -n 30    # 実行履歴を30件表示 (既定10)
NO_COLOR=1 ~/bin/brew-cooldown-report.sh   # 色なし (端末以外では自動で無色)
```

表示内容: 最終実行のサマリ、要対応(手動更新 / 失敗 / 判定不能)、更新待ち(あと何日)、実行履歴、最近の更新。

<details>
<summary>history.tsv の形式</summary>

TAB 区切り。`R` 行が実行ごとの要約、`I` 行がパッケージごとの結果(種別・名前・状態・詳細・旧版・新版)。空欄は `-`。
</details>

## 仕組み

- `Homebrew/homebrew-core`(formula)または `Homebrew/homebrew-cask`(cask)で、そのレシピファイルに触れた最新コミット(直近10件)の日時を `gh api` で取得し、経過日数とする
- bottle 更新コミット(`<name>: update <ver> bottle.`)は除き、バージョンを上げたコミットから数える
- fail closed: 経過日数を判定できない場合(API 失敗、レート制限、日付異常、未対応 tap)は更新しない

## 対象外と注意点

- 基準はレシピの更新日で、上流の公開日ではない。無関係なコミットで日付がリセットされ、更新がさらに遅れることがある
- 公開後に bottle だけ差し替わった場合は猶予に数えない(bottle は CI が機械的に作る前提)
- 脆弱性修正も同じだけ遅れる。緊急時は手動で `brew upgrade <name>` を実行する
- `brew upgrade <name>` が連動して更新する依存 formula は、経過日数を確認しない
- bottle / 配布物の完全性の検証は対象外
- サードパーティ tap は未対応(スキップして警告ログを出す)
- cask の upgrade が `sudo` のパスワードを得られず失敗した場合は、失敗ではなく `manual` として報告する。途中まで削除された状態になりうるので、旧版が残っているか確認する。`sudo` 不要の cask は自動更新される

## 開発

```sh
./tests/test.sh   # brew / gh を偽物に差し替えて実行。ネットワーク不要、macOS (BSD date) 前提
```

GitHub Actions(`.github/workflows/ci.yml`)で shellcheck とテストを実行する。

## 関連

- 開発用ランタイムは [mise](https://mise.jdx.dev) の `minimum_release_age` が使える
- Homebrew 本体に汎用の cooldown はない

## ライセンス

MIT
