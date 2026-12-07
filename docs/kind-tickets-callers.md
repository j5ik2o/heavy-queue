# 呼び出し側の変更（issue の下書き）

heavy-queue の種類の札（`docs/kind-tickets.md`）を入れた後に、呼び出し側で要る変更。heavy-queue の切り替え（`scripts/install.sh`）と `remote-check/install.sh`・quint の image の build が済んでから入れる。先に入れると、今の待つ側が `--kind` を知らずに終了コード 2 で止まる。

行の番号は 2026-12-07 の各リポジトリの origin/main（fraktor-rs 020a2132a、fraktory 8d619fe）で見たもの。

---

## 1. fraktor-rs：Lean を `--kind lean` の札で流す

起票先：j5ik2o/fraktor-ng-rs。タイトル：「Lean を `heavy-queue run --kind lean` の札で流す（build.sh・番人・lakefile）」。

### 何をするか

Lean（lake build・lake env lean・Charon・Aeneas）を `heavy-queue run --exclusive` から `heavy-queue run --kind lean` に移す。Mac 全体で Lean は同時1本のまま、ほかの札は Lean と並んで走れるようになる（元帥 msg_cb335872c5c3）。

### 変える場所

- `tools/lean/scripts/build.sh`
  - `queued()`（59 行目）：`run --exclusive --` を `run --kind lean --` に。
  - `in_ticket()`（35〜40 行目）：札が `"exclusive": true` か `"kind": "lean"` のどちらかなら通す。独占の札の中（計測など）で Lean を流すのは今どおり許す。
  - 頭のコメント（9〜20 行目）と `in-ticket` の説明。
- `tools/lean/HeavyQueueGuard.lean`（初期化の検査とメッセージ）：`"exclusive": true` に加えて `"kind": "lean"` を通す。メッセージの「--exclusive の札の外で」を「`--kind lean`（か `--exclusive`）の札の外で」に。
- `tools/lean/lakefile.lean` の `heavyQueueGuard`（10〜19 行目）：同じ直し。
- `tools/lean/scripts/build_test.py`：`ticket(exclusive=...)` に種類を足し、`"kind": "lean"` の札で通ること、`"kind": "apalache"` と普通の札では落ちることを試す。`run --kind lean --` で呼ぶことを確かめる。
- `AGENTS.md` 27 行目の表：「`heavy-queue run --exclusive` の札の中で流す（Mac 全体で同時1本）」を「`heavy-queue run --kind lean` の札の中で流す（Lean は Mac 全体で同時1本、ほかの札とは並んで走る）」に。

### 気を付けること

- 入れ子：普通の札（`check_pr.sh` の札など）の中から `build.sh lake …` を呼ぶと、新しい heavy-queue は `--kind lean` を断る（今の `--exclusive` と同じ）。今それが通っている呼び方は無いはずだが、`build.sh` の試験で入れ子の形も見る。
- 札のファイルの書き方は `json.dump` の既定で、`"kind": "lean"`（コロンの後に空白1つ）。番人の文字列の照合はこれに合わせる。
- `--kind lean` と `--priority` は併用できない（種類の札の飢えを防ぐため、中将 msg_06cff3397d4b）。

### 受け入れ

- `tools/lean/scripts/build.sh lake build` が `heavy-queue status` に `[種類 lean]` で出る。
- Lean が走っている間に `check_pr.sh` の札が始まる。2本目の Lean の札は1本目が終わるまで待つ。
- 番人が普通の札と `apalache` の札の中の Lean を落とす（試験）。

---

## 2. 担当の共通文：quint verify の流し方

起票先：無し（担当の共通文の書き換え）。中将の段2では、まず `heavy-queue run --kind apalache -- timeout 300 quint verify …` にし、Spark の入口（`heavy-queue-quint-verify`）は remote-check を入れた後に替える。

### 何をするか

quint verify を `heavy-queue-quint-verify` で流す。Spark の使い捨てのコンテナで流れ、Mac の枠を取らない。Spark が使えないときは Mac の `heavy-queue run --kind apalache` に自動で戻る。

### 書き換える文の案

> quint verify は `heavy-queue-quint-verify -- <quint verify の引数>`（例：`heavy-queue-quint-verify -- --invariant=safety --max-steps=10 crates/x/specs/y.qnt`）で流す。HEAD のコミットの `.qnt` を Spark で確かめ、最後の行に流した場所・終了コード・時間を出す。Spark の結果が最終で、Mac で流し直さない。未コミットの `.qnt` は Mac の `heavy-queue run --kind apalache` の札で流れる（Apalache は Mac 全体で同時1本）。`quint verify` を `heavy-queue` の外や `--exclusive` で直接流さない。

### 気を付けること

- Spark の image の quint と Apalache は CI と同じ版（quint 0.35.0、Apalache 0.62.4）。手元の quint（takt の 0.32.0）とは違うので、Mac に戻ったときは手元の quint で `--apalache-version=0.62.4` を流す。
- コンテナはリポジトリを GitHub から匿名で clone するので、public のリポジトリだけが Spark で流れる。

---

## 3. fraktory：Lean と quint verify の流し方

起票先：ideo-plus/fraktory。タイトル：「Lean を `heavy-queue run --kind lean`、quint verify を `heavy-queue-quint-verify`（Mac では `--kind apalache`）で流す」。

### 変える場所

- `mise.toml` の `verify-model`（87〜89 行目の3本の `quint verify`）と `mutate-model`（`scripts/mutate-model.mjs` が呼ぶ `quint verify`）：`heavy-queue-quint-verify --` で流すか、Mac で流すなら `heavy-queue run --kind apalache --` で包む。`docs/tooling.md` 185 行目の「同じマシンの別の Apalache とのポート 8822 の取り合い」は、`--kind apalache` の同時1本で起きなくなる。
- `verify-lean`・`lean-build`（`scripts/verify-lean.sh`）と `quint-lean` の itf（`lake env lean`）：`scripts/verify-lean.sh` の中には heavy-queue を呼ぶ所が無く、包むのは呼び出す側（12/7 の列には fraktory の作業ツリーの独占の札があった）。包むときの `--exclusive` を `heavy-queue run --kind lean --` に替える。スクリプトの中で包むなら、`HEAVY_QUEUE_HELD` があるときはその場で流す形にする（入れ子は親が `lean` か独占のときだけ通る）。
- `docs/tooling.md` の「heavy-queue をどこで包むか」（154 行目〜）に、Lean は `--kind lean`、quint verify は `heavy-queue-quint-verify` と書く。

### 気を付けること

- fraktory は `~/.config/heavy-queue-remote-check/repos` で Spark の同時1本に絞ってある。quint verify もその枠を分け合う。
- `--kind` と `--priority` は併用できない。
