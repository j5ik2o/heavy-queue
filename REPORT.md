# heavy-queue 技術検証レポート

この文書は、`heavy-queue` の判定ロジック（`src/decide.rs`）を純粋な Rust 関数として切り出し、Lean 4 + Aeneas による形式証明、Python 参照実装とのパリティ検証、ミュータント検証、および常駐判定役（`heavy-queue-decider`）の実プロセス試験で検証した記録です。

## 1. 背景とアーキテクチャ

従来のクライアント自己判定方式では、異なるバージョンのクライアントが同じキューディレクトリに混在した際に互いに待ち合って停滞する問題がありました。これを構造的に防ぐため、判定役を 1 つの常駐プロセス（`heavy-queue-decider`、Rust 標準ライブラリのみ）に集約し、クライアント（`client/heavy_queue.py`、Python 3 標準ライブラリのみ）は札の書き込みと待機に専念する構成にしました。

| 構成要素 | 役割 |
|---|---|
| `src/decide.rs` | I/O を持たない純粋な判定モジュール。`while` と添字のみで記述し、iterator・`f64`・trait を使わない |
| `src/io.rs` | 境界層。札データを `decide::Ticket` に変換（リポジトリ名を整数 ID に、時刻を 2^-22 秒 tick の `u64` に、負の上限を `0` に正規化） |
| `src/decider.rs`・`src/bin/heavy-queue-decider.rs` | 常駐判定役（`run`）・オンデマンド判定役（`run --idle-exit`）・状態表示（`status`）・単発判定（`pass`） |
| `client/heavy_queue.py` | 札の起票、`flock` 保持、`.started` 待機、`.running` 作成、シグナル転送 |
| `lean/HeavyQueue/` | Charon + Aeneas（`-loops-to-rec`）で生成した `Decide.lean` と、仕様 `Spec.lean`・詳細化 `Refine.lean`・性質 `Properties.lean` |
| `oracle/`・`parity/parity.py` | 仕様から独立に記述した Python 参照実装（`tiered_rule.py`・`kind_rule.py`）および旧 Python 規則（`check_pr_queue_rules.py`）と Rust（`decide-cases`）のランダム照合 |
| `src/bin/check-properties.rs`・`scripts/mutants.py` | 性質のランダム検査と、1 か所ずつ壊したミュータントの検出検証 |

## 2. 判定ロジックと形式証明

### 規則の概要

待ち札は次の 3 つの段と制約で選びます。

1. **優先の段（`--priority`）**: 通常の札より先に開始します。段の中では実行中の札が少ないリポジトリを優先し、同数なら並んだ順です。
2. **60 分超えの段**: 3,600 秒以上待った札が入ります。飢餓を防ぐためリポジトリを問わず並んだ順（古い札から）で開始します。
3. **その他の段**: そのリポジトリで実行中の**優先でない札**が少ないリポジトリを優先し、同数なら並んだ順です（詳細は [docs/other-tier-load.md](docs/other-tier-load.md)）。

加えて、以下の制約を持ちます。

- **最後の 1 枠**: 上限が 2 以上で、優先でない札が待っており、かつ優先でない札が 1 本も走っていない間は、最後の 1 枠を優先でない札のために残します。上限が 1 のときは、直前に優先の札を開始しており 60 分超えの札が待っていれば交互に回します。
- **種類の札（`--kind lean` / `--kind apalache`）**: 同じ種類は同時に 1 本だけ走らせ、同種が実行中の間も別種や通常の札は上限まで並べて走れます（詳細は [docs/kind-tickets.md](docs/kind-tickets.md)）。
- **独占（`--exclusive`）**: 列の先頭に到達したときだけ開始し、後ろの札は独占の札を追い越せません。

### 証明した性質（`lean/HeavyQueue/Properties.lean`）

主補題 `may_start_spec`（`Refine.lean`）により、配列範囲内の添字に対して `may_start` があふれ・範囲外アクセス・無限ループなしで終了し、宣言的仕様 `starts` と同値であることを証明しています。ここから以下の性質を導いています。

- **上限と排他**: `within_limit`、`one_at_a_time`、`exclusive_only_at_head`、`never_passes_exclusive`、`legacy_within_position`
- **優先と最後の 1 枠**: `priority_within_share`、`no_priority_past_share`、`last_slot_kept_for_others`
- **種類の直列化**: `one_per_kind`、`kind_does_not_block_others`
- **順序と 60 分超え保護**: `least_key_first`、`aged_passed_only_by_priority_or_older`
- **進行**: `some_candidate_starts`、`head_exclusive_starts`

`lean/Axioms.lean` で全定理の依存公理を監査し、標準公理（`propext`・`Classical.choice`・`Quot.sound`）のみであること、`sorry` や `native_decide` が無いことを確認しています。抽出は Aeneas の推奨手順に従い `-loops-to-rec`・`scalar_tac` を用いています。

### 証明の外にある範囲

ファイル I/O、`flock`、`ps` の読み取り、常駐判定役とオンデマンド判定役の引き継ぎ、プロセス強制終了からの回復、および旧クライアントとの混在は Lean の証明対象外であり、`cargo test`・`tests/pass_property.rs`・`tests/test_decider.py`・`tests/test_rollback.py` で実プロセスを使って検証しています。

## 3. パリティ・性質・ミュータント検証

- **パリティ検証（`parity/parity.py`）**: 独立した Python 参照実装（`oracle/kind_rule.py`・`oracle/tiered_rule.py`）と Rust（`decide-cases`）を大量の乱数列（優先・60 分超え・種類・独占・境界時刻 ±1 tick / ±1 ms・skip を含む）で突き合わせ、食い違いが 0 であることを確認しています。優先・60 分超え・種類を含まない列では、SHA-256 で固定した旧 Python 規則（`oracle/check_pr_queue_rules.py`）とも完全一致します。
- **ランダム性質検査（`src/bin/check-properties.rs`）**: `Properties.lean` の主張を `decide.rs` の補助関数を借りずに独立実装し、20 万本の乱数列で違反 0 を確認しています。
- **ミュータント検証（`scripts/mutants.py`）**: `src/decide.rs` を 1 か所ずつ意図的に改変したミュータント（上限超過 M1、優先枠違反 M2/M2b/M3、段・順序違反 M4〜M9、種類違反 K1〜K4、負荷計算違反 D1〜D3）を生成し、意味を変えるすべてのミュータントが Lean 証明・パリティ検証・性質検査で検出されることを確認しています（各記録は `results/` に保存）。

## 4. 常駐判定役の運用設計

- **ロックと引き継ぎ**: 判定役は `.decider.lock` を保持して 250 ms ごとに `.start.lock` の中で判定を行います。常駐判定役は `.decider.resident` を保持して待機し、オンデマンド判定役は常駐の待機を検知すると 1 パス以内に終了して引き継ぎます。
- **起動確認と回収**: クライアントは `.started` を検出すると `.start.lock` 内でコマンドを起動して `.running` を作成します。30 秒以内に `.running` が付かない札（`SIGSTOP` 等で停止した持ち主）は判定役が `.started` を取り消し、60 秒間候補から外して次の札へ枠を回します。
- **イベントログ**: 開始（`start`）・飛ばし（`skip`）・取り消し（`take-back`）を `<列ディレクトリ>/decider-events.log`（既定 `~/.cache/heavy-queue/queue/decider-events.log`）へ 1 行ずつ記録します。10 MB を超えると `.1` へローテーションします。
