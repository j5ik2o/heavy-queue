# heavy-queue

[English](README.en.md)

ローカルマシン上の重い処理（ビルドやテスト、形式検証など）を1つの順番待ちの列に並べ、同時実行数をマシンの負荷に合わせて制限するツールです。

複数の作業ツリーやリポジトリから重いコマンドが同時に走ると、CPU やメモリを取り合って全体が遅くなります。`heavy-queue` はマシン全体で1つの列と1つの常駐判定役を持ち、同時実行数の上限を守りながら、リポジトリ間の公平さや優先実行を両立させます。検査コマンドをリモートホストの使い捨て Docker コンテナへ逃がす `heavy-queue-remote-check`（および Quint / Lean 向けのラッパー）も同梱しています。

macOS（`launchd`）および Linux（`systemd --user`）の両方に対応しています。Linux 向けの導入・運用手順は [docs/linux-support.md](docs/linux-support.md) を参照してください。

## 仕組み

### 常駐の判定役と札

`heavy-queue` は、順番を判定する常駐プロセス `heavy-queue-decider`（Rust、標準ライブラリのみ）と、列に並んで待つクライアント `heavy-queue`（`client/heavy_queue.py`、Python 3 標準ライブラリのみ）に分かれています。

- **札（ticket）**: `heavy-queue run` を呼ぶと、列のディレクトリ（既定は `~/.cache/heavy-queue/queue`）に連番の札ファイル `<20桁の連番>-<pid>.ticket` を作り、`flock` を保持したまま待ちます。クライアント自身は順番を判定しません。
- **常駐の判定役**: macOS では LaunchAgent（`local.heavy-queue.decider`）が `heavy-queue-decider run` を常駐させます。判定役は `.decider.lock` を保持し、250 ms ごとに `.start.lock` の中で次の順を判定します。
  - 持ち主が終了してロックが外れた札を回収する。
  - 同時実行数の設定ファイルを読み直す。
  - 始められる札に `<札>.started` を作る。
- **起動の確認と回収**: クライアントは `.started` を見つけると、`.start.lock` の中でコマンドを起動して `<札>.running` を作ります。開始から 30 秒たっても `.running` が付かない札（`SIGSTOP` で止まった持ち主など）は、判定役が `.started` を取り消し、60 秒間候補から外して次の札へ枠を回します。
- **その場の判定役**: 常駐判定役が動いていない列（別ディレクトリを指定したテストや手動運用など）では、待つクライアントが 2 秒以内に `heavy-queue-decider run --idle-exit 600` を起動します。列が空になって 10 分で終了し、常駐の判定役が起動すれば 250 ms 以内に引き継ぎます。

### 順番の決まり（段・公平・優先・種類・最後の1枠）

判定の規則は `src/decide.rs` の `may_start` にあります。待ち札は次の3つの段で選びます。

1. **優先の段（`--priority`）**: 通常の札より先に始めます。段の中では、現在実行中の札が少ないリポジトリを優先し、同数なら先に並んだ札を選びます。
2. **60分超えの段**: 3,600 秒以上待った札が入ります。どの札も飢えないよう、リポジトリを問わず列に並んだ順（古い札から）で始めます。
3. **その他の段**: そのリポジトリで実行中の「優先でない札」が少ないリポジトリを優先し、同数なら先に並んだ札を選びます。

優先の札ばかりが枠を埋め続けないよう、**最後の1枠の決まり**があります。

- **上限が 2 以上のとき**: 優先でない札が待っていて、かつ優先でない札が1本も走っていない間だけ、最後の1枠を優先でない札のために残します。優先でない札がすでに1本以上走っているか、優先でない札が待っていなければ、優先の札がすべての枠を使えます。
- **上限が 1 のとき**: 判定役が最後に始めた札が優先の札であり（`.decider.last-priority` に記録）、60分を超えた札が待っている場合は、次は優先の札を始めず交互に回します。

**種類（`--kind lean` / `--kind apalache`）** の札は、同じ種類を同時に1本だけ走らせます。同じ種類の札が走っている間は後ろの同種の札が待ち、別種や通常の札は上限まで並べて走れます。

**独占（`--exclusive`）** の札は、列の先頭に来たときだけ始まります。独占の札より後ろに並んだ札は、独占の札を追い越せません。

## 入れ方・戻し方

### heavy-queue 本体

先に Rust のバイナリをビルドしてから `scripts/install.sh` を実行します（macOS では `launchd`、Linux では `systemd --user` を自動選択します。Linux の詳細は [docs/linux-support.md](docs/linux-support.md) を参照してください）。

```sh
cargo build --release
bash scripts/install.sh
```

`scripts/install.sh` は次のファイルを配置し、LaunchAgent を読み込みます。

| 配置先 | 中身 |
|---|---|
| `~/.local/bin/heavy-queue-decider` | 判定役のバイナリ |
| `~/.local/lib/heavy-queue/heavy_queue.py` | クライアント |
| `~/.local/bin/heavy-queue` | `heavy_queue.py` へのシンボリックリンク |
| `~/Library/LaunchAgents/local.heavy-queue.decider.plist` | 常駐判定役の LaunchAgent（`launchd/local.heavy-queue.decider.plist.in` から生成） |

配置先は環境変数 `HEAVY_QUEUE_BIN`・`HEAVY_QUEUE_LIB`・`HEAVY_QUEUE_AGENTS` で変えられます。`bash scripts/install.sh --no-launchd` とすると plist の書き出しだけを行い、`launchctl` は呼びません（常駐なしで使う場合は、クライアントが必要に応じてその場の判定役を自動起動するか、`heavy-queue-decider run` を手動起動します）。

直前の版へ戻すときは `scripts/rollback.sh` を使います。`install.sh` が退避した `$HEAVY_QUEUE_LIB/prev` のバイナリとクライアントを復元し、LaunchAgent を再読み込みします（`--no-launchd` で再読み込みを省略可）。

```sh
bash scripts/rollback.sh
```

### heavy-queue-remote-check

リモート Docker ホストへ検査を逃がす場合は、本体を入れたあとで次を実行します。

```sh
bash remote-check/install.sh
```

`~/.local/lib/heavy-queue-remote-check/` と `~/.local/bin/heavy-queue-remote-check`（および `heavy-queue-quint-verify`・`heavy-queue-lean-verify`）が入り、`~/.config/heavy-queue-remote-check/hosts` と `repos` が無ければコメント付きの雛形が作られます。`hosts` にリモートホストを記入したうえで、タグごとに一度、リモート用の別列を通して各台でイメージをビルドします。

```sh
HEAVY_QUEUE_DIR=~/.cache/heavy-queue-remote-check/queue \
HEAVY_QUEUE_CONFIG=~/.config/heavy-queue-remote-check/slots \
  heavy-queue run -- ~/.local/lib/heavy-queue-remote-check/image.sh build
```

確認や片付けには `image.sh` を使います。

- `image.sh inventory`: 各台のイメージ・ボリューム・コンテナ・キャッシュを表示
- `image.sh clean`: 古いタグと builder キャッシュを削除（ボリュームは残す）
- `image.sh cache-reset`: 未使用のキャッシュボリュームを削除
- `image.sh purge`: builder・全タグ・ボリューム・状態ディレクトリをすべて削除

## 使い方

### コマンド実行（`run`）

```sh
# 通常の順番待ちで実行する
heavy-queue run -- cargo test

# 他の処理が何も走っていないときに単独で実行する（計測・ベンチマーク用）
heavy-queue run --exclusive -- cargo bench

# 同じ種類の処理を同時1本に制限しつつ、他の処理とは並べて実行する
heavy-queue run --kind lean -- lake build
heavy-queue run --kind apalache -- quint verify specs/model.qnt

# 通常の札より先に始める（理由は <種類>:#<番号> の形式で必須）
heavy-queue run --priority bug:#1510 -- cargo test
```

`--priority` の理由は `heavy-queue status` に表示されます。`--exclusive`・`--kind`・`--priority` は互いに併用できません。

### 状態の確認（`status`）

```sh
heavy-queue status
```

同時実行数の上限、設定ファイルと列のパス、判定役の pid、実行中・順番待ちの札（pid・作業ツリー・並んだ時刻・開始時刻）、列の外で動いている `cargo` / `rustc` を表示します。

### 主な環境変数

| 変数 | 既定値 | 用途 |
|---|---|---|
| `HEAVY_QUEUE_DIR` | `~/.cache/heavy-queue/queue` | 列のディレクトリ（互換名: `FRAKTOR_CHECK_PR_QUEUE_DIR`） |
| `HEAVY_QUEUE_CONFIG` | `~/.config/heavy-queue/slots` | 同時実行数の設定ファイル |
| `HEAVY_QUEUE_SLOTS` | なし | この実行だけ同時実行数の上限を下げる（1以上の整数。互換名: `FRAKTOR_CHECK_PR_SLOTS`） |
| `HEAVY_QUEUE_DECIDER` | 自動検出 | 判定役バイナリのパスを明示指定する |
| `HEAVY_QUEUE_STALL_SECONDS` | `900`（15分） | 実行中の札の子プロセス CPU が動かない状態がこの秒数以上続いたら「止まっている見込み」と判定する（`0` で無効） |
| `HEAVY_QUEUE_STALL_CPU_SECONDS` | `0.5` | 累積 CPU 時間の増分がこの秒数以下なら「CPU 動きなし」とみなす |
| `HEAVY_QUEUE_STALL_NOTIFY_CMD` | なし | 止まり見込みを検知したときに1回だけ非同期起動する通知コマンド（シェルを介さず直接実行し、札の情報は `HEAVY_QUEUE_*` 環境変数で渡す） |

`HEAVY_QUEUE_CONFIG` は判定役が読みます。LaunchAgent の常駐判定役は既定の `~/.config/heavy-queue/slots` を見ます。

### リモート実行（`heavy-queue-remote-check`）

対象リポジトリの `HEAD` をリモートホストの使い捨てコンテナで検証し、リモート実行できないときだけローカルの `heavy-queue` に戻します。実行するコマンドとイメージは、リポジトリ内の `.heavy-queue/remote-check.toml`（`command` と `image`）または環境変数（`HQRC_COMMAND`・`HQRC_IMAGE_NAME` / `HQRC_DEFAULT_IMAGE`）で指定します。

```sh
# 作業ツリー内で実行する（.heavy-queue/remote-check.toml を使用）
heavy-queue-remote-check --all

# リポジトリと優先理由を指定して実行する
heavy-queue-remote-check --repo /path/to/worktree --priority bug:#1510

# リモート用の列と各台の空きメモリ・コンテナを確認する
heavy-queue-remote-check status
```

- **ローカルの列とは別の列**: `~/.cache/heavy-queue-remote-check/queue` と `~/.config/heavy-queue-remote-check/slots`（`hosts` に書いた枠数の合計）で待つため、リモート実行がローカルの枠を消費しません。
- **ホスト設定**: `~/.config/heavy-queue-remote-check/hosts` に `<ssh の台> <枠数> <キャッシュ用ボリューム yes|no> [オプション...]` を1行ずつ書きます。オプションには `cpus=`・`memory=`・`quint_memory=`・`quint_heap_mib=`・`lean_memory=`・`mode=shared|dedicated`・`inference=<コンテナ名>` を指定できます。
- **渡すものと制限**: `origin/main` に無いコミットだけを `git bundle` にして標準入力から送ります。ローカルやリモートホストのディレクトリ、鍵、トークン、Docker ソケットはコンテナに渡しません。コンテナは `--cap-drop ALL`・`no-new-privileges`・既定 `--cpus 8 --memory 6g --memory-swap 6g --pids-limit 8192`・`HQRC_JOBS=4`・タイムアウト 3,600 秒で動きます（`HQRC_MEMORY_GIB`・`HQRC_FLOOR_GIB`・`HQRC_CPUS`・`HQRC_JOBS`・`HQRC_TIMEOUT_S` で変更可）。
- **ローカルに戻る経路（自動フォールバック）**: 次のいずれかに当てはまると、リモート側の札を返したうえでローカルの `heavy-queue run` に並び直します（`HQRC_NO_LOCAL_FALLBACK=1`・`HQRC_LOCAL_PAUSE_FILE` の `active=true`・空きディスク容量が `HQRC_LOCAL_MIN_FREE_GIB` 未満のときはローカル実行を拒否して終了コード 75 で止まります）。
  - 作業ツリーに未コミットまたは未追跡のファイルがある
  - `HQRC_LOCAL_ONLY=1`（互換名 `FRAKTOR_CHECK_PR_LOCAL=1`）が設定されている
  - `hosts` が空、またはどの台も ssh に応答しない・空きメモリ不足・枠が埋まっている（既定 300 秒の再試行後も埋まっている）・イメージが無い・`inference=` または `HQRC_INFERENCE` で指定したコンテナが止まっている
  - 実行中に ssh が切れた、空きメモリが下限（既定 6 GiB）を割って止められた、準備（clone など）に失敗した、コンテナが OOM kill された
- コンテナから結果行（`heavy-queue-remote-check: exit <N>`）が届いた場合はそれが最終結果となり、失敗した検査をローカルでやり直すことはありません。

詳しくは [remote-check/README.md](remote-check/README.md) を参照してください。

## 同時実行数の設定ファイル

同時実行数の上限は `~/.config/heavy-queue/slots` に1以上の整数を1行で書きます。ファイルが無い、または内容が不正な場合は既定値の `3` になります。

判定役は 250 ms ごとの判定のたびにこのファイルを読み直すため、書き換えるだけで即座に反映されます（判定役の再起動は不要です）。外部の負荷監視プロセスから動的に書き換える運用にも対応しています。

## やってはいけないこと

### 入れ子にしない（#8）

`heavy-queue run` の中から `heavy-queue-remote-check` や別の `heavy-queue run` を呼ばないでください。

`heavy-queue-remote-check` はリモート用の別列で待ったあと、ローカルに戻る経路に入ると外側の札の引き継ぎ情報（`HEAVY_QUEUE_HELD`）を外してローカルの列に並び直します。そのため `heavy-queue run` の中から `heavy-queue-remote-check` を呼ぶと、自分の外側が握っているローカルの枠を自分で待って止まります。上限が 1 のときは列全体が止まります。`heavy-queue-remote-check` は `heavy-queue run` で包まず単独で実行してください（入れ子を検出して即座に失敗させる対応は [#8](https://github.com/j5ik2o/heavy-queue/issues/8) で追跡中です）。

また、通常の `heavy-queue run` の枠の中から `heavy-queue run --exclusive` や `heavy-queue run --kind <種類>` を呼ぶとエラーになります。

### パターン一致で kill しない

`pkill -f` のようなパターン一致でプロセスを止めないでください。判定役や別の作業ツリーの札を巻き込むおそれがあります。

また、札の持ち主（`heavy-queue` プロセス）を `SIGKILL` するとロックが外れて札が回収される一方、子コマンド自体は終了せず「列の外」で走り続けます。特定のジョブを止めたいときは、`heavy-queue status` で対象の pid を確認し、その pid に `SIGTERM`（通常の `kill <pid>`）を送ってください。持ち主が `SIGTERM` / `SIGHUP` を子コマンドへ転送し、札を片付けます。

## 判定の正しさ

判定ロジック（`src/decide.rs`）は I/O を持たない純粋な関数として切り出し、形式証明とランダム照合の2本立てで検証しています。詳細は [REPORT.md](REPORT.md) にまとめています。

- **Lean 4 + Aeneas による証明（`lean/`）**: `src/decide.rs` を Charon と Aeneas（`-loops-to-rec`）で `lean/HeavyQueue/Decide.lean` に変換し、`lean/HeavyQueue/Spec.lean`・`Refine.lean`・`Properties.lean` で性質を証明しています。
  - 主補題 `may_start_spec`: 列の範囲内の添字に対して、あふれ・範囲外・無限ループなしで終了し、仕様 `starts` と同値であること。
  - 上限の厳守: `within_limit`、`one_at_a_time`、`exclusive_only_at_head`、`never_passes_exclusive`、`legacy_within_position`。
  - 優先・種類・最後の1枠: `priority_within_share`、`no_priority_past_share`、`last_slot_kept_for_others`、`kind_at_most_one`、`kind_does_not_block_others`。
  - 順序と60分超えの保護: `least_key_first`、`aged_passed_only_by_priority_or_older`。
  - 進行: `some_candidate_starts`、`head_exclusive_starts`。
  - 使用している公理は `propext`・`Classical.choice`・`Quot.sound` のみで、`sorry` や `native_decide` はありません（`lean/Axioms.lean`）。
- **参照実装との照合（`oracle/`・`parity/`）**: 規則の記述から独立に書いた Python 参照実装（`oracle/tiered_rule.py`・`oracle/kind_rule.py`）と、`sha256` で固定した旧 Python 規則（`oracle/check_pr_queue_rules.py`）を用意しています。`parity/parity.py` が乱数の列を Rust（`decide-cases`）と突き合わせ、食い違いが 0 であることを確かめています。
- **性質のランダム検査とミュータント検査**: `src/bin/check-properties.rs` が定理の主張を Rust で独立に書き直して乱数の列で検査します。`scripts/mutants.py` は `src/decide.rs` を意図的に1か所ずつ壊した版を作り、意味が変わる壊し方がすべて Lean の証明・`parity.py`・`check-properties` のいずれでも検出されることを確かめています（結果は `results/`）。
- **証明の外にある範囲**: ファイル I/O・`flock`・`ps` の読み取り・判定役の再起動・旧版との混在は Lean の証明対象外であり、`cargo test`・`tests/pass_property.rs`・`tests/test_decider.py`（実プロセス試験）で検証しています。

## ログの場所と困ったとき

### ログの場所

| ログ | 場所 | 中身 |
|---|---|---|
| 判定役イベントログ | `~/.cache/heavy-queue/queue/decider-events.log` | 開始（`start`）・飛ばし（`skip`）・取り消し（`take-back`）・止まり見込み（`stalled`）を1行ずつ記録。10 MB 超で `.1` に移して新規作成（`HEAVY_QUEUE_DIR` を変えた列ではそのディレクトリ内） |
| 常駐判定役の標準エラー | `~/Library/Logs/heavy-queue-decider.log` | macOS の LaunchAgent で動く `heavy-queue-decider` のエラー出力 |
| その場の判定役のログ | `<列ディレクトリ>/.decider.log` | クライアントが起動した一時的な判定役の出力 |
| remote-check 判断ログ | `~/.local/state/heavy-queue-remote-check/events.log` | リモート実行の開始・終了・スキップ・ローカルへのフォールバック理由 |
| remote-check 実行出力 | `~/.cache/heavy-queue/remote-check-logs/<時刻>-<worktree>-remote-<pid>.log` | 各リモート実行の標準出力・標準エラー（`HQRC_LOG_DIR`、互換名 `FRAKTOR_CHECK_PR_LOG_DIR` で変更可） |

### 困ったとき（止まった札の見つけ方）

1. **列と判定役の状態を見る**:
   ```sh
   heavy-queue status
   ```
   「判定役が動いていません」と出ている場合は、`launchctl print gui/$(id -u)/local.heavy-queue.decider` と `~/Library/Logs/heavy-queue-decider.log` を確認します。
2. **長く終わらない実行中の札を調べる**:
   判定役は実行中の札の子プロセス群の累積 CPU 時間を定期観測しており、既定で 15 分（`HEAVY_QUEUE_STALL_SECONDS`）以上 CPU 増分が `0.5` 秒（`HEAVY_QUEUE_STALL_CPU_SECONDS`）以下のまま止まっている札を「止まっている見込み」として検知します。検知すると `heavy-queue status` に経過時間付きで表示し、`decider-events.log` に `stalled` 行を1回記録します（`HEAVY_QUEUE_STALL_NOTIFY_CMD` を設定していれば通知コマンドも1回起動します）。判定役が札を自動で終了することはありません。CPU が再び動くと止まり見込みは自動解除されます。
   `heavy-queue status` に出た実行中の札の pid について詳細を確認し、必要なら対象の pid へ `SIGTERM` を送って終了させてください。
   ```sh
   ps -o pid,ppid,stat,pcpu,etime,command -p <pid>
   ps -Ao pid,ppid,stat,pcpu,etime,command | awk -v p=<pid> '$2 == p'
   ```
3. **直近の判定の経緯を追う**:
   ```sh
   tail -n 30 ~/.cache/heavy-queue/queue/decider-events.log
   ```
   どの札がどの理由（`priority`・`waited over an hour`・`fair order`・`exclusive ticket at the head of the queue` など）で開始・スキップ・取り消しされたかを追えます。

## ライセンス

このプロジェクトは、以下のいずれかのライセンスのもとでデュアルライセンスされています。

- MIT License（[LICENSE-MIT](LICENSE-MIT)）
- Apache License, Version 2.0（[LICENSE-APACHE](LICENSE-APACHE)）
