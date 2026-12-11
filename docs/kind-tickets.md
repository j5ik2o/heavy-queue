# 種類の札（lean・apalache）と、quint verify を Spark で流す道

2026-12-07。元帥の決め msg_cb335872c5c3、中将の決め msg_06cff3397d4b。

## 目的

12/7 の夜、Mac の列がほぼ直列になった。18:57〜19:38 は、CPU 0% の clippy の札と先頭の独占の札の待ちで 18 本が待ち、19:39〜19:58 は独占の札が続いて 19 分間1本も始まらなかった（待ち 23 本）。この日から Lean（lake build・Charon・Aeneas）と quint verify（Apalache）が `heavy-queue run --exclusive` になったためで、独占の札は前の札が全部終わるまで始まらず、先頭にいる間は後ろの札も止める（`exclusive_only_at_head`・`never_passes_exclusive`）。

独占にした理由は2つある。Lean のビルドが開くファイルの数（1本で1万を超え、12:44 にカーネルパニック）と、Apalache の CPU（1本で7コア分）が重なること。どちらも「その種類は Mac 全体で同時1本」で防げる。そこで、

- (a) 種類の札を足す。同じ種類は同時1本、ほかの札とは上限まで並べて走らせる。種類の札が待つ間も、別の種類の札と普通の札は追い越して始まる。
- (b) quint verify は Spark で流し、Mac で流すのは Spark が使えないときだけにする。

## 札の形

```
heavy-queue run --kind lean -- <lake build・Charon・Aeneas>
heavy-queue run --kind apalache -- quint verify …
heavy-queue-quint-verify -- <quint verify の引数>     # Spark で流す入口（下）
```

- 待つ側（`client/heavy_queue.py`）は札に `"kind": "lean"` を書く（`json.dump` の既定の形で、`"kind": "lean"` の空白も同じ）。`--kind` が受けるのは `lean` と `apalache` だけ。判定役は種類の名前を番号にするだけで、名前を限らない。
- `--kind` と `--exclusive` は併用できない。`--kind` と `--priority` も併用できない（理由は「飢えない保証」）。どちらも終了コード 2 で止まり、札は書かない。この前提は試験でも縛る：`tests/pass_property.rs` は種類と優先の両方を書いた札のファイルを作り、判定役が読んだ札に両方を持つものが無いことを毎回確かめる。Lean の `decide` は種類つきの優先の札にも答える一般の形のままで、この前提は Lean の性質には入れていない。
- 入れ子。`HEAVY_QUEUE_HELD` の札の中で `heavy-queue run --kind K` を呼ぶと、親の札が独占か、親の種類が同じ K のときだけ、その場で流す（今の入れ子と同じ）。それ以外（普通の札の中、別の種類の札の中）は断り、終了コード 2 で終わる（quint の違反の 1 と分けるため）。断らないと、普通の札の中で Lean が種類の数の外で走る。
- `--exclusive` は残す（計測・ベンチ用）。規則も今のまま。
- status は種類の札に `[種類 lean]` を付ける。

## 判定の規則

`src/decide.rs` の `has_room`（候補になれるか）に、「同じ種類の札が走っていない」を足した。足したのはこの1か所で、`waiting`（待っている札があるか）と `chosen`（どれを始めるか）は同じ `has_room` を通る。

- 走っている札は、今までと同じ数え方（始まった札と、旧版の札で自分の上限の内にあるもの）。そのうち同じ種類の札が1本でもあれば、その種類の札は候補にならない。
- 種類の札も機械全体の上限（今は5）に数える。Lean と Apalache が1本ずつ同時に走るのはよい。
- 種類が走っていて待つ札は、候補にならず、待っている札にも数えない。そのため、
  - 後ろの札（別の種類、普通の札）はそれを追い越して始まる。独占の札のように列を止めない（`kind_does_not_block_others`）。
  - 優先の札のための最後の1枠の取り置き（`last_slot_kept_for_others`）を、始まれない種類の札のために働かせない。数えると、優先の札が待つのに枠が空いたまま誰も始まらない。
  - 上限1の交互（60分を超えた札が待つ間は優先が続かない）にも数えない。
- 段（優先 → 60分超え → その他）、段の中の順（リポジトリの負荷・並んだ順）、独占の札、旧版の札の扱いは変えない。種類の札も同じ段に入る。
- 判定役は、札のファイルを読むところで、種類の札の `priority` を捨てる（`src/tickets.rs`）。入口が併用を断るので来ないはずの札だが、手で書いた札にも効くように境目でも断つ。`decide.rs` の規則は種類つきの優先の札にも答えを返し、それも突き合わせで確かめる。

参考実装は `oracle/kind_rule.py`。元帥の文から書き、規則の形を `decide.rs` と変えてある。種類が走っていて待つ札を、段の規則（`oracle/tiered_rule.py`）の `skip` として渡すだけで、`has_room` には手を入れない。

## 飢えない保証

段の規則の「60分を超えた札は飢えない」（REPORT.md「60分を超えた札は飢えない」）は、種類の札にもそのまま効く。仮定は今までの (A1)〜(A4) に1つ足す。

- (A5) 種類の札は優先の札ではない。入口が `--kind` と `--priority` の併用を断り、判定役は種類の札の `priority` を読まない。

筋。60分を超えて待つ種類 K の札 A を考える。

1. A が候補になれない（K が走っている）間、ほかの札は A を追い越す。これは決めたとおりの動き。
2. K の札が走り終わると（A2）、K は空く。K がふたたび埋まるのは、K の札が始まるときだけ。A に枠の空きがある判定では、A 以外に始まるのは優先の札か A より前に並んだ60分超えの札だけ（`aged_passed_only_by_priority_or_older`、`hasRoom` に種類を足した後も成り立つ）。(A5) から優先の札は K ではない。A より前の60分超えの K の札は有限なので、有限回の後は、A に空きがある判定で K を取る札は無い。A に枠の空きが無い判定では、誰も始まらない（`within_limit`、(A4)）。
3. そこから先は K がずっと空いているので、A は「枠さえ空けば候補」になり、今までの筋（最後の1枠、上限1の交互）がそのまま効いて A が始まる。

(A5) を置かないとどうなるか。`scripts/simulate_kinds.py` で、上限5、2時間待った Lean の札 A に対して、判定のたびに優先の Lean の札が1本来る列を流すと、A は20回の開始で一度も始まらなかった。優先を外すと、A は最初に始まった。

今は入れない案。種類つきの優先の札が要ると分かったら、種類ごとに上限1の交互を入れる（その種類の最後の開始が優先で、同じ種類の60分超えの札が待っていれば、次はその種類の優先の札を始めない）。種類ごとの状態のファイルが要り、`decide::may_start` の入力と証明が増える。今は、`--priority` と `--exclusive` が併用できないので優先の Lean・Apalache は無く、(A5) で何も減らない。

### 12/7 19:39 の形での違い

`scripts/simulate_kinds.py` は、上限5で、4本に1本が Lean か Apalache の札、1本が1〜4回の判定の間走る列を300回の判定で流す。

| 扱い | 普通の札の最長の待ち（判定の回数） |
|---|---|
| 今（Lean・Apalache は独占の札） | 112 |
| 種類の札 | 1 |

## 証明した性質

`lean/HeavyQueue/Properties.lean`。言葉は `Spec.lean` にあり、`kindFree`（自分の種類の札が走っていない）を `hasRoom` に足した。

- 足した性質
  - `one_per_kind`：リポジトリを書く札で種類 K の札が始まってよいのは、K の札が1本も走っていないときだけ。`one_at_a_time`（1回の判定で始まるのは1本）と合わせて、K は同時1本。
  - `kind_does_not_block_others`：種類 K の札 a が待ち、K の札が走っているとき、優先でない札で枠の空きのある札（別の種類か種類なし）が1本でもあれば、どれかが始まり、それは a ではない。
- 強めた性質：`some_candidate_starts` は、始まる札が候補であることも返すようにした（`kind_does_not_block_others` の証明に使う）。
- そのまま保たれる性質：`within_limit`・`one_at_a_time`・`exclusive_only_at_head`・`never_passes_exclusive`・`legacy_within_position`・`priority_within_share`・`no_priority_past_share`・`last_slot_kept_for_others`・`least_key_first`・`aged_passed_only_by_priority_or_older`・`head_exclusive_starts`。どれも外していない。`hasRoom` が強くなったので、`hasRoom` を仮定に持つ性質（最後の1枠、60分超え）は「種類の空いた札」についての性質になる。

## 確かめたこと

| 確かめ | 結果 |
|---|---|
| `parity/parity.py`（参考実装 `kind_rule.py` と Rust、すべての添字） | 245,000 本、1,319,492 か所で食い違い 0。うち種類の札のある列 55,987 本、種類が走っていて待つ札のある列 27,661 本。種類の札の無い列で `kind_rule` と `tiered_rule` の食い違い 0、ふつうの列で `tiered_rule` と固定した前の規則の食い違い 0 |
| `src/bin/check-properties.rs`（定理の文を `decide.rs` を借りずに書き直し、乱数の列に当てる） | 20 万本で破れた性質なし（`one_per_kind`・`kind_does_not_block_others` を含む） |
| `tests/pass_property.rs`（判定役の1回の判定、乱数の札のファイル 400 組） | 1回の判定で同じ種類を2本始めない。走っている種類の札がいれば、その種類は始めない |
| `tests/test_decider.py`（実プロセス、27 本） | 全部通る。種類の札で足した6本：2本目の Lean は1本目が終わるまで待ち、その間に Apalache と普通の札が始まる／先頭の Lean の札が後ろを止めない／手で書いた優先つきの種類の札は優先なしで判定される／入れ子は親が同じ種類か独占のときだけ／`--kind` と `--priority`・`--exclusive`・知らない種類は終了コード 2 で札を書かない |
| `cargo test` | 全部通る（種類の札の `priority` を捨てる読み方を含む） |
| `remote-check/tests/test_quint.sh`・`test_entry.sh` | 全部通る |
| Spark で実際に流す（fraktor-rs 020a2132a の手元の写し） | CI の一覧にある `actor_event_bus_order`（`--invariant=invariant --max-steps=5`）は spark2 で exit 0、22 秒。不変条件をわざと壊してコミットした写しは spark1 で反例を出して exit 1、22 秒。Mac では流し直していない |

### わざと壊した規則

`scripts/mutants.py` で、抽出と Lean の証明（`results/kinds/mutants-lean.md`）、突き合わせ（各 4,000 本×生成器）と性質の検査（10 万本、`results/kinds/mutants-parity.md`）を通した。

| 版 | 書き換え | Lean | 食い違い | 破れた性質 |
|---|---|---|---|---|
| M0 | なし（対照） | 通る（訳も同じ） | 0 | なし |
| K1 | 同じ種類を2本始める（`kind_free` が常に真） | 通らない（`kind_free_spec` ほか） | 650 | `one_per_kind` ほか |
| K2 | 種類が走っていて待つ札が、独占の札のように後ろを止める | 通らない（`chosen_loop_spec`） | 674 | `kind_does_not_block_others`・`some_candidate_starts` ほか |
| K3 | 種類が走っていて待つ札を、待っている札に数える | 通らない（`waiting_loop_spec`） | 2,001 | `some_candidate_starts` |
| K4 | 種類を数えるのに旧版の札（位置で走る札）を数えない | 通らない（`running_of_kind_loop_spec`） | 92 | `one_per_kind` ほか |
| M1 | 上限を1つ超える（`may_start` と `has_room`） | 通らない（`has_room_spec`・`may_start_spec`） | 9,189 | `within_limit` ほか |

K3 は最初の生成器では 51,000 本で1か所しか食い違わなかった。効くのは「最後の1枠で、走っているのが優先の札だけ」の形なので、その形の生成器（`kind_slot_queues`、2,000 本）を足し、2,001 か所になった。

段の規則の M2〜M9 も、突き合わせで食い違い、名前のある性質が破れる（M1a は答えが変わらない書き換えで、今までどおり 0）。M2〜M9 の Lean はこの版では流していない（書き換えた場所は種類の変更と関わらない）。

Lean は `lake build` が通り、使った公理は `propext`・`Classical.choice`・`Quot.sound` だけ（`lean/Axioms.lean`、19 の定理）。`omega`・`grind`・`maxHeartbeats`・`sorry` は使っていない。壊していない版（M0）を空の `.lake` から作ると、1つのファイルが 3 秒以内（Refine.lean が 2.9 秒で最長）で、60 秒を超える定理は無い。Lean・Charon・Aeneas は今の決まりどおり `heavy-queue run --exclusive` の札の中で流し、札は約 6 分半で返した。

## quint verify を Spark で流す入口

`remote-check/heavy-queue-quint-verify`（`remote-check/install.sh` が `~/.local/bin` に入れる）。

```
heavy-queue-quint-verify [--repo DIR] -- --invariant=safety --max-steps=10 specs/queue.qnt
```

- 作りは `heavy-queue-remote-check` の流れをそのまま使う。Spark の別の列で待ち、HEAD のうち origin/main に無いコミットを bundle で送り、使い捨てのコンテナで `quint verify --apalache-version=0.62.4 <引数>` を流す。結果（quint の出力と終了コード）が届いたら、それが最終で、Mac で流し直さない。最後に `heavy-queue-quint-verify: ran on spark|mac, exit N, wall Ns` を出す。
- image は `remote-check/images/quint/Dockerfile`。quint 0.35.0 と Apalache 0.62.4（fraktor-rs の CI の `quint-verify.yml` と同じ版）。build のときに1回 `quint verify` を流して Apalache を `~/.quint` に入れておくので、流すときに取りに行かない。
- `heavy-queue-remote-check` に足したのは3つの環境変数だけ。`HQRC_COMMAND` と `HQRC_IMAGE_NAME` が HEAD の設定（`.heavy-queue/remote-check.toml`）の代わりになり、`HQRC_KIND` が Mac に戻るときの札を `heavy-queue run --kind apalache` にする。入っている heavy-queue に `--kind` が無ければ（切り替えの前）、今の決まりの `--exclusive` で並ぶ。
- Mac に戻るのは、未コミットか未追跡の `.qnt` があるとき（ほかの未コミットのファイルでは戻らない。`HQRC_DIRTY_PATHSPEC='*.qnt'`）と、remote-check と同じく Spark が使えないとき（どの台も ssh に答えない・空きが足りない・枠が埋まっている・image が無い）、結果の行が届かずに終わったとき（ssh が切れた、空きが下限を割った、OOM、1時間の timeout）。OOM で戻すのは Mac のほうがメモリが多いため。timeout でも戻るので、1時間を超える verify は Mac でもう一度流れる。今の fraktor-rs の CI の上限（`full_timeout_sec` 180 秒など）より十分長いので、そのままにした。
- 普通の札の中（`HEAVY_QUEUE_HELD`）から呼ぶと、Mac に戻ったときの `--kind apalache` を heavy-queue が断る（終了コード 2）。札の外から呼ぶ。
- コンテナに渡すのはコミット済みのソースの bundle だけ。フォルダ・鍵・トークン・Docker のソケットは渡さない（remote-check の決まりのまま）。メモリは既定 4 GiB（`HQRC_MEMORY_GIB`）、Apalache のヒープはそれより 1 GiB 少ない `-Xmx3072m`（`HQRC_QUINT_HEAP_MIB`、`JVM_ARGS` で渡す）、CPU は 8（`HQRC_CPUS`）。
- Mac で Apalache を2本流すと、どちらもサーバーのポート 8822 を取り合って落ちることがある（fraktory の docs/tooling.md）。`--kind apalache` の同時1本で、これも起きなくなる。コンテナはそれぞれ自分のネットワークを持つので、Spark では取り合わない。
- 試験は `remote-check/tests/test_quint.sh`（偽の ssh・heavy-queue・quint）。

## Lean を AMD 機で流す入口

`remote-check/heavy-queue-lean-verify`（`remote-check/install.sh` が `~/.local/bin` に入れる）。`heavy-queue-quint-verify` と同じ作りで、image `lean`（`remote-check/images/lean/Dockerfile`）で `lake build` と `--axioms` のファイルの `lake env lean` を流す。Mac に戻るときは `heavy-queue run --kind lean` の札で流すので、Mac の Lean は同時1本のまま。合格の決め方、番人の札、image と合わないときの扱いは `remote-check/README.md` の「Lean の lake build と公理の監査」。

```
heavy-queue-lean-verify --dir tools/lean --axioms RestartHistory/Axioms.lean -- RestartHistory
```

- `heavy-queue-remote-check` に足したのは、`HQRC_PROFILE=lean`（`hosts` の `lean_memory=` を読む）と、`runner.sh` の `HQRC_SETUP_REASON_FILE`（コマンドが「この image では流せない」と書けば、結果ではなく準備の失敗として Mac に戻る）の2つ。
- `j5ik2o-desktop-ai` での実測（fraktor-ng-rs `217c7a36` の全 34 対象と 22 の公理のファイル）：全体 82 秒（clone と準備 7 秒）、`memory.peak` 1772 MiB、`LEAN_NUM_THREADS=4`。

## 呼び出し側の変更

この PR は fraktor-rs・fraktory を触らない。issue の下書きは `docs/kind-tickets-callers.md`。

## 切り替えと戻し方

### 順番

1. heavy-queue を切り替える（`scripts/install.sh`）。判定役と待つ側が同時に新しくなる。呼び出し側はまだ `--exclusive` を使うので、動きは今と同じ。
2. remote-check を入れ替える（`remote-check/install.sh`）と、`image.sh build` で quint の image を各台に作る。
3. 呼び出し側（fraktor-rs の build.sh と番人、担当の共通文、fraktory）を `--kind` と `heavy-queue-quint-verify` に移す。番人は `"kind": "lean"` の札も通すように直す。

呼び出し側を先に変えると、今の待つ側は `--kind` を知らず、argparse のエラー（終了コード 2）で止まる。黙って独占の外で流れることはない。

### 入れ替えの間に走っている札・並んでいる札

`scripts/install.sh` は、新しい判定役の実行ファイルと待つ側を名前の付け替えで置き、LaunchAgent を `bootout` してから `bootstrap` する。

- 走っている札は止まらない。札と `.started`・`.running` の印はファイルにあり、持ち主のプロセスは判定役と関係なく走り続ける。新しい判定役は印から読み直して、走っている数と種類を数える（今の試験 `test_a_restarted_decider_keeps_the_running_and_waiting_tickets`）。
- 並んでいる札は、`bootout` から `bootstrap` までの間、判定役がいない。待つ側は2秒ごとに確かめ、判定役がいなければその場の判定役を起こす。実行ファイルは `bootout` の前に置き換えてあるので、起きるのは新しい判定役。常駐が起きれば 250 ms 以内に引き継ぐ。
- 入れ替えの前から待っている待つ側のプロセスは古い Python のままだが、判定はしないので、新しい判定役がそのまま捌く。古い待つ側は `--kind` の札を作れないので、切り替えの直後は種類の札は無い。

### 切り替えた後の1時間（元帥 msg_c490a8f5d712）

切り替えの直後に、別の端末で流す。

```sh
scripts/watch-kinds.sh 3600 5 3 > ~/heavy-queue-watch-$(date +%Y%m%d-%H%M).tsv
```

5秒ごとに、列のディレクトリの始まった札（`.started` のある札）を種類ごとに数え、`sysctl -n kern.num_files` と一緒に1行ずつ書く。1時間たっても、apalache の札が3本（3つ目の引数）始まるまでは見続ける。終わると標準エラーに「種類ごとの同時の最大、見ている間に始まった札の本数（札の名前で数える）、kern.num_files の最大」を出し、どれかの種類が2本以上になった瞬間があれば終了コード 1 で終わる。読むのはファイルと sysctl だけで、何も変えない。判定役のログ（`decider-events.log`）は始めた行しか無く、終わった時刻が分からないので、同時の本数はログからではなく列のディレクトリから数える。

### 戻し方

戻し方は2つある。

- 1つ前の版（main、種類の札の無い判定役）に戻す。`git checkout 18f082c && cargo build --release && bash scripts/install.sh`。判定役の常駐が入れ替わるだけで、走っている札は止まらない（入れ替えと同じ理由）。
- `scripts/rollback.sh`。`scripts/install.sh` が入れ替えのときに `~/.local/lib/heavy-queue/prev` に残した直前の判定役と待つ側（`heavy-queue-decider` と `heavy_queue.py` の組）を戻し、LaunchAgent を読み込み直す。リンクは `heavy_queue.py` を指したままで、`--kind` の無い `check_pr_queue.py` には戻らない。残した組が無いとき（初めて入れた後、同じビルドを入れ直しただけのとき、一度戻した後）は何も変えずに終了コード 1 で止まり、上の `git checkout … && cargo build --release && bash scripts/install.sh` を案内する。

18f082c に戻すと、その版は札の `"kind"` を読まないので、種類の札を普通の札として扱い、Lean が同時に何本も始まりうる。`rollback.sh` で戻す組も、それが種類の札より前の版なら同じことが起きる。その場合に戻すのは、`heavy-queue status` に `[種類 …]` の札が無いときにする。呼び出し側を先に `--exclusive` に戻すか、種類の札が終わるのを待つ。戻した後に `--kind` を使う呼び出しは、前の版の待つ側が知らない引数として終了コード 2 で断るので、黙って種類の数の外で流れることはない。

`rollback.sh` は別のフォルダで試す（`HEAVY_QUEUE_LIB`・`HEAVY_QUEUE_BIN`・`HEAVY_QUEUE_AGENTS` を一時ディレクトリにし、`--no-launchd`）。`tests/test_rollback.py` は、`install.sh` を2回流した後の `rollback.sh` が1回目の判定役と待つ側に戻り、リンクが `heavy_queue.py` のままで plist も残ることを確かめる。残した組が無いとき、2回目の `rollback.sh`、知らない引数（`--legacy-python-without-kind` など）では、何も変えずに止まることも確かめる。

remote-check は `remote-check/rollback.sh` で前の版に戻る。前の版には `heavy-queue-quint-verify` が無いので、そのリンクも消す。
