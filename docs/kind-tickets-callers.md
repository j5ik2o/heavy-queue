# 呼び出し側の組み込みガイド（`--kind`・`quint-verify`・`lean-verify`）

`heavy-queue` の種類の札（`docs/kind-tickets.md`）と `remote-check` を各リポジトリから呼び出す際の組み込みパターンをまとめています。導入前に `scripts/install.sh` と `remote-check/install.sh`（および `image.sh build`）を完了させておきます。

## 1. Lean のビルドと証明（`--kind lean` / `heavy-queue-lean-verify`）

Lean のビルド（`lake build`・`lake env lean`・Charon・Aeneas）は多数のファイルディスクリプタとメモリを使うため、従来の `--exclusive` ではなく `--kind lean` で直列化します。ローカル全体で Lean は同時 1 本に抑えつつ、他の通常ビルドや Apalache とは並列に走らせられます。

```sh
# ローカルで実行する場合
heavy-queue run --kind lean -- lake build

# リモート優先で lake build と公理監査を実行する場合（不可時は自動で --kind lean へフォールバック）
heavy-queue-lean-verify --dir lean --axioms Axioms.lean -- HeavyQueue
```

- `lakefile.lean` 等でキュー外の直接実行を防ぐガードを置く場合は、札ファイル（`HEAVY_QUEUE_HELD`）に `"exclusive": true` または `"kind": "lean"` が含まれることを許可します（`json.dump` 既定形式の `"kind": "lean"`）。
- 通常の `heavy-queue run` の札の中から `heavy-queue run --kind lean` を呼ぶと終了コード 2 で拒否されます。入れ子は親が `--exclusive` または同じ `--kind lean` の場合だけ許可されます。
- `--kind` と `--priority` は併用できません（種類の札の飢餓防止のため）。

## 2. Quint モデル検査（`heavy-queue-quint-verify` / `--kind apalache`）

Apalache は 1 本で複数コアとポート 8822 を使うため、リモートコンテナ優先で実行し、ローカル実行時は `--kind apalache` で同時 1 本に制限します。

```sh
# リモート優先で実行する場合（未コミットの .qnt があるときやリモート不可時は --kind apalache へフォールバック）
heavy-queue-quint-verify -- --invariant=safety --max-steps=10 specs/model.qnt

# ローカルで直接実行する場合
heavy-queue run --kind apalache -- quint verify --invariant=safety specs/model.qnt
```

- `heavy-queue-quint-verify` は `heavy-queue run` で包まずに単独で呼び出します。
- コンテナは GitHub から匿名で `git clone` するため、リモート実行の対象は公開リポジトリです（非公開リポジトリでは clone 失敗後に自動でローカルへ戻ります）。

## 3. リモート実行の上限設定

特定リポジトリがリモート枠を占有しないよう、`~/.config/heavy-queue-remote-check/repos` に `<owner>/<repo> <上限>` を設定できます。`heavy-queue-quint-verify` と `heavy-queue-lean-verify` も同じリポジトリ別上限を共有します。
