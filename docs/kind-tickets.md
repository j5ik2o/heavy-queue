# 種類の札（`--kind lean`・`--kind apalache`）とリモート検証の設計

## 背景と目的

Lean（`lake build`・Charon・Aeneas）と `quint verify`（Apalache）を `heavy-queue run --exclusive` で直列化すると、独占の札が先頭に到達するまで後ろの通常ビルドまで全面停止してしまいます。

独占にしていた本来の理由は、Lean のビルドが 1 本で 1 万以上のファイルディスクリプタを開くことと、Apalache が 1 本で複数コアおよび同一ポートを使うことにあります。どちらも「同じ種類はマシン全体で同時 1 本」であれば防げるため、次の 2 点を導入しました。

- **種類の札（`--kind`）**: 同じ種類は同時 1 本に制限し、別の種類や通常の札とは同時実行数の上限まで並列に走らせる。同じ種類が走っている間は後ろの同種の札が待ち、他の札はそれを追い越して開始できる。
- **リモート実行ラッパー**: `quint verify`（`heavy-queue-quint-verify`）と `lake build`（`heavy-queue-lean-verify`）はリモートコンテナを優先し、リモートが使えないときだけローカルの `--kind` の札へ戻す。

## 札の仕様

```sh
heavy-queue run --kind lean -- lake build
heavy-queue run --kind apalache -- quint verify ...
heavy-queue-quint-verify -- <quint verify args>
heavy-queue-lean-verify --dir <lean dir> -- <lake build args>
```

- クライアント（`client/heavy_queue.py`）は札ファイルに `"kind": "lean"` のように記録します。CLI が受け付ける種類は `lean` と `apalache` です。判定役（`src/tickets.rs`）は種類名を整数 ID に写像するため、判定ロジック自体は種類名に依存しません。
- `--kind` は `--exclusive` および `--priority` と併用できません（終了コード 2 で拒否）。
- 入れ子実行では、親の札（`HEAVY_QUEUE_HELD`）が `--exclusive` または同じ `--kind` の場合だけそのまま実行し、通常の札や別種の札の中では終了コード 2 で拒否します。
- `heavy-queue status` では種類の札に `[種類 lean]` のように表示します。

## 判定規則の変更

`src/decide.rs` の `has_room` に「同じ種類の札が走っていないこと（`kind_free`）」を加えました。`waiting` と `chosen` の両方が `has_room` を通るため、次が一貫して成り立ちます。

- 種類の札もマシン全体の上限に数えます。Lean と Apalache が 1 本ずつ同時に走ることは許可されます。
- 同じ種類がすでに走っていて待っている札は候補にならず、`waiting` にも数えません。そのため、別の種類や通常の札が追い越して開始でき（`kind_does_not_block_others`）、優先の札のための「最後の 1 枠」取り置きも始まれない種類の札のために空転しません。
- 判定役は札を読み込む境界（`src/tickets.rs`）で種類の札の `priority` を落とします。

独立した参照実装は `oracle/kind_rule.py` に置き、同じ種類が走っている札を `oracle/tiered_rule.py` の `skip` 集合として渡す別表現でパリティ検証しています。

## 飢餓防止の根拠

段の規則における「60 分を超えた札は飢えない」議論に、次の前提を追加します。

- (A5) 種類の札は優先の札にならない（入口と読み込み境界の両方で禁止）。

60 分を超えて待つ種類 K の札 A を考えると、実行中の種類 K の札が有限時間で終了した後、A に枠の空きがある判定では優先の札または A より古い 60 分超えの札しか開始できません（`aged_passed_only_by_priority_or_older`）。(A5) により優先の札は種類 K ではないため、A より古い同種の札がすべて終わった後は種類 K が空いたままになり、最後の 1 枠ルールまたは上限 1 の交互ルールにより A が開始されます。

`scripts/simulate_kinds.py` では、(A5) を外して優先つきの同種札が到着し続けると A が開始しないこと、および独占から種類の札へ変えることで通常札の最長待ちが大きく縮むことを確認しています。

## 形式証明と検証

`lean/HeavyQueue/Properties.lean` に次の定理を追加し、`lean/Axioms.lean` で標準公理（`propext`・`Classical.choice`・`Quot.sound`）のみに依存することを確認しています。

- `one_per_kind`: 種類 K の札が開始できるのは、種類 K の札が 1 本も走っていないときだけ。`one_at_a_time` と合わせて同時 1 本を保証。
- `kind_does_not_block_others`: 種類 K の札が同種の実行中札のために待っている間、枠に空きのある別種または通常の札があれば開始でき、列を止めない。

検証結果：

- `parity/parity.py`: 参照実装 `oracle/kind_rule.py` と Rust（`decide-cases`）の乱数パリティで食い違い 0。
- `src/bin/check-properties.rs`: 20 万本の乱数列で `one_per_kind`・`kind_does_not_block_others` を含む全性質に違反なし。
- `tests/pass_property.rs`・`tests/test_decider.py`: 1 パス内で同種を 2 本始めないこと、入れ子拒否、CLI 併用拒否を確認。
- `scripts/mutants.py`（`results/kinds/`）: K1〜K4・M1 のミュータントすべてが Lean 証明・パリティ・性質検査で検出されることを確認。

## 切り替えとロールバック

- `scripts/install.sh` はバイナリとクライアントを atomic rename で配置し、直前の組を `$HEAVY_QUEUE_LIB/prev` に退避します。実行中の札はそのまま継続し、待機中の札は新しい判定役に引き継がれます。
- `scripts/rollback.sh` は `$HEAVY_QUEUE_LIB/prev` の組へ戻します（`--kind` 非対応の旧 Python 版へは戻しません）。検証は `tests/test_rollback.py` で行っています。
- `scripts/watch-kinds.sh` はキューディレクトリの `.started` ファイルを定期監視し、同一種類が同時に 2 本走らないことを確認できます。
