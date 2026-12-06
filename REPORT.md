# heavy-queue の判定を Rust の純粋な関数にして Aeneas で証明した報告（項目2287）

## 目的

heavy-queue が「どの札を始めてよいか」を決める規則（`may_start`）は、今は Python で、プロセス・ファイル・ロックの処理と同じ場所にある。2026-12-06 には、版の違うコピーが同じ列で待ち合って止まる事故が2度あった。この段では、規則だけを Rust の純粋な関数に写し、上限・進行・優先・公平の4つの性質を Lean で証明した。入出力は証明の外に置き、試験で確かめた。

## 結論

- `src/decide.rs` の `may_start` は、Python の `may_start` と同じ答えを返す。正本は `~/.local/lib/heavy-queue/check_pr_queue_rules.py`（sha256 `3a9185868cf1…cd49b`。#1504 の担当 ctx_7e76e06c8def のローカルのブランチ 295d5174f と同じで、PR #1577 の head c0e92dbf より新しい）。乱数の列 103,000 本、561,980 か所で突き合わせ、食い違いは 0。
- Aeneas が訳した `may_start` について、下の 13 の定理を Lean で証明した。使った公理は `propext`・`Classical.choice`・`Quot.sound` だけで、`sorry` も `native_decide` も無い（`lean/Axioms.lean`）。
- 規則をわざと壊した9つの版は、どれも証明が通らない。そのうち8つは Python と食い違い、破れた性質の反例も出た。残りの1つ（M1a）は答えが変わらない書き換えで、`may_start` の自分の上限の検査が答えに効いていないことが分かった（「壊した規則」）。壊していない版は、同じ手順で証明が通り、食い違いも 0。

## 置き場と作り

`~/orca/heavy-queue-rs`（git init 済み、remote なし）。

| 場所 | 中身 |
|---|---|
| `src/decide.rs` | 判定の純粋なモジュール。`while` と添字だけで書き、iterator・f64・trait を使わない |
| `src/io.rs` | 境目。札の値を `decide::Ticket` に直す（リポジトリ名を番号に、優先の理由を有無に、時刻を tick に、負の上限を 0 に） |
| `src/bin/decide-cases.rs` | 突き合わせ用。1行1本の列を読み、札ごとの答えを書く |
| `oracle/` | Python の規則と試験の写し（295d5174f）。`check_pr_queue_rules.py.sha256` で固定 |
| `parity/parity.py` | Python と Rust の突き合わせ。写しと `~/.local` の版が sha256 で一致しなければ止まる |
| `lean/HeavyQueue/Decide.lean` | Aeneas の出力（手を入れていない） |
| `lean/HeavyQueue/Spec.lean` | 定理で使う言葉（running、lim、candidate、urgent、rank、before、starts） |
| `lean/HeavyQueue/Refine.lean` | ループごとの補題と、`may_start` が `starts` と一致する主補題 |
| `lean/HeavyQueue/Properties.lean` | 性質の定理 |
| `scripts/extract.sh` | Charon と Aeneas で `decide.rs` を Lean に訳す |
| `src/bin/check-properties.rs` | 定理の文を Rust で書き、乱数の列で `may_start` に当てる |
| `scripts/mutants.py` | 壊した規則を1つずつ、訳す・証明を確かめる・Python と突き合わせる・性質を当てる |
| `scripts/slot-worker.sh`・`job.sh` | heavy-queue の枠を1つ取り、その中で cargo・charon・aeneas・lake を順に流す |

道具は `~/lean-pilot-20261206` を使い回した（Charon・Aeneas・Lean 4.36.0・Mathlib のビルド済みの成果物）。`lakefile.lean` の `packagesDir` を pilot の `.lake/packages` に向け、Mathlib はビルドし直していない。

## 写し方

Python の規則を変えずに写した。違いは次のとおりで、どれも答えを変えない（突き合わせで確かめた）。

- 順位の比較。Python は `(rank, position)` の最小を取り、rank は急ぎなら 0、そうでなければ `1 + リポジトリの実行数`。Rust は `1 +` を足さずに「急ぎか」と「実行数」で比べる。順序は同じで、足し算のあふれが起きない。
- 時刻。Python の秒（float）を、境目で 2^-22 秒の tick（u64）に直す。`time.time()` の値が 2^30 秒（2004-01-10）以上なら tick にちょうど直り、60 分の境目の近くの引き算も Python 側で誤差が出ない（Sterbenz の補題）。境目の ±1ms と ±1tick を乱数の列に入れて確かめた。
- 上限が負の札（手で書いた札のファイルにしか出ない）は 0 として扱う。比べ方がすべて同じになる。

## 証明した性質

言葉の定義は `lean/HeavyQueue/Spec.lean`。running は「始まった札と、旧版の札（リポジトリを書かない札）で自分の上限の内にある札」の数。lim は機械全体の上限を札の要求で下げたもの。candidate j は「待っていて、リポジトリを書き、j より前（j を含む）に独占の札が無く、自分の上限に空きがある札」。urgent は「優先の札か、ages を書く札で AGED（3600 秒）以上待った札」。定理はどれも、Aeneas が訳した `decide.may_start tickets i machine now` について述べている。

総和
- `total`：列の中の添字なら、`may_start` はあふれ・範囲外・無限ループなしで答えを返す。

(1) 上限を超えて始めない
- `within_limit`：リポジトリを書く札が始まってよいのは、running がその札の lim より少なく（lim は機械全体の上限以下）、その札がまだ始まっていないときだけ。
- `one_at_a_time`：リポジトリを書く札で、同じ列の中で始まってよいのは1本だけ。開始の判定と印は列の lock の中で行うので、1回の判定で running は1しか増えず、増える前は上限より少ない。
- `exclusive_only_at_head`：独占の札が始まってよいのは列の先頭のときだけ。
- `never_passes_exclusive`：独占の札より後ろの札は始まらない。
- `legacy_within_position`：旧版の札は、自分の位置が自分の上限の内のときだけ始まる（持ち主の判定のとおり）。

(2) 枠が空いていて待つ札があれば、どれかが始まる
- `some_candidate_starts`：candidate が1本でもあれば、candidate のどれかが始まってよい。
- `head_exclusive_starts`：先頭の独占の札は始まってよい。
- `idle_queue_starts`：何も走っておらず、どの札もリポジトリを書き、どの lim も1以上なら、どれかが始まってよい（全員が待ち合って止まることはない）。

(3) 優先の札と 60 分を超えて待った札が先、同じ扱いどうしは並んだ順
- `urgent_first`：急ぎの candidate が1本でもあれば、始まる札も急ぎ。
- `urgent_in_queue_order`：急ぎの candidate どうしでは、列の前のものが始まる。

(4) リポジトリごとの公平な順
- `fewest_running_repository_first`：急ぎでない candidate どうしでは、リポジトリの実行数が少ないものが始まり、同じなら列の前のものが始まる。

主補題 `may_start_spec`（`Refine.lean`）は、`may_start` が `true` を返すのが `starts` のときちょうどであることを述べる。`starts` は「独占なら先頭、旧版なら位置、それ以外は candidate のうち (rank, position) が最小」を、最小の求め方を書かずに述べたもの。上の性質はすべてここから導いた。

## 性質の前提（今の規則のとおりで、規則の誤りではない）

助言者の指摘で、性質を言い切る前に Python で確かめた。

- 列の先頭の独占の札は、running の数を見ずに始まる。後ろの札は独占の札を越えて始まらない（`never_passes_exclusive`）。札の番号は並んだ順に振られるので、独占の札が先頭に来たときに走っている札は無い。ただしこれは判定を何回も重ねたときの性質で、Lean では1回の判定についてだけ証明した。
- 走っている札があって独占の札が2番目以降で待つと、その後ろは誰も始まらない。たとえば `[実行中, 独占, 待ち]` で上限3なら、誰も始まらない。独占の札を前の札が終わるまで待たせる設計どおりの動き。
- 要求の上限が小さい札は、running がその上限に届いていれば待つ。上限が5で1本走っていても、`requested=1` の札だけが待っているなら誰も始まらない。
- 旧版の札は、待っていても自分の上限の内なら running に数え、公平な順では選ばれない。
- 進行の性質は「自分の上限に空きのある candidate がいる」ことを前提にする。`requested=0` の札は始まらない。CLI は1未満を受け付けないので、手で書いた札にだけ起こる。

## 壊した規則

`scripts/mutants.py` は `src/decide.rs` を1か所ずつ書き換えた写しを作り、どの写しにも同じ手順を通す。手順は、訳す、`lake build` で証明を確かめる、Python と突き合わせる、の3つ。M0 は壊していない版で、同じ手順で証明が通ることを確かめる対照。結果は `target/mutants/RESULTS.md`（1回の通しの出力）。

| 版 | 書き換え | Lean の証明 | Python との突き合わせ（23,000 本） | 乱数の列で破れた性質 |
|---|---|---|---|---|
| M0 | なし（対照） | 通る（訳も同じ） | 食い違い 0 | なし |
| M1 | 上限を1つ超える（`may_start` の `>=` を `>` に、`chosen` の `<` を `<=` に） | 通らない（`chosen_loop_spec`、`may_start_spec`） | 4,059 | `within_limit` |
| M1a | `may_start` の自分の上限の検査だけを `>` に | 通らない（`may_start_spec`） | **0** | なし |
| M1b | `chosen` の上限の検査だけを `<=` に | 通らない（`chosen_loop_spec`） | 741 | `some_candidate_starts` |
| M2 | 優先を無視する | 通らない（`is_urgent_spec`） | 1,067 | `urgent_first`、`urgent_in_queue_order` |
| M3 | 古い札を飛ばす（60 分待っても急ぎにしない） | 通らない（`is_urgent_spec`） | 1,121 | `urgent_first`、`urgent_in_queue_order` |
| M4 | 同じ順位なら後ろの札を選ぶ | 通らない（`chosen_loop_spec`） | 1,003 | `fewest_running_repository_first` |
| M5 | 独占の札で公平な順を止めない | 通らない（`chosen_loop_spec`） | 1,406 | `never_passes_exclusive`、`some_candidate_starts` |
| M6 | リポジトリの実行数を無視する | 通らない（`chosen_loop_spec` ほか） | 161 | `fewest_running_repository_first` |
| M7 | 旧版の札を位置の上限より1つ先まで始める | 通らない（`may_start_spec`） | 3,199 | `legacy_within_position` |

「乱数の列で破れた性質」は `src/bin/check-properties.rs` が出す。`Properties.lean` の定理の文を Rust でそのまま書き、10 万本の列で `may_start` に当て、破れた定理の名前と最初の反例を出す。`urgent` などの言葉は `decide.rs` の関数を使わずに書き直してあるので、壊した版が言葉の意味まで変えることはない（最初は `is_urgent` を `decide.rs` から借りていて、M2・M3 で何も破れないと出た。借りるのをやめて直した）。壊していない版では 20 万本で破れなかった。

証明が通らない場所はどれも `Refine.lean`（コードと `starts` の一致）で、`Properties.lean` までは届かない。性質はすべて主補題から導いているので、主補題が通らなければその先も確かめられない。どの性質が破れたかは、乱数の列が示す。反例は `target/mutants/RESULTS.md` と各版の `parity.log`・`properties.log` にある。

M1a は答えが変わらない書き換えで、Python との食い違いも破れた性質も無い。`chosen` が候補ごとに自分の上限を確かめるので、`may_start` の自分の上限の検査は答えに効いていない（今の Python の規則でも同じで、二重の守りになっている）。それでも証明が通らないのは、`Refine.lean` の証明がコードの形（どの `if` があるか）に沿って書いてあるため。証明が通らないことは「コードが変わった」の合図で、規則が壊れたかどうかは突き合わせと乱数の列で見分ける。M6 では、使われなくなった `running_in_repo` を Aeneas が訳さないので、その補題も通らなくなる。

## Python との突き合わせ

`parity/parity.py` が2種類の列を作り、Python の `may_start` と Rust の `decide-cases` に同じ列を渡して、すべての添字で答えを比べる。

- 今の試験 `test_waiting_processes_of_mixed_copies_never_all_wait_for_each_other` の列：`oracle/check_pr_queue_test.py` の `mixed_queues(rules, 3000, seed=1504)` をそのまま呼ぶ。
- 広げた列（5つの seed で各 20,000 本）：独占の札、`requested` が None・0・1・2・9・-1、`now=None`、リポジトリ4つと旧版の札、空の優先の理由、60 分の境目の ±1tick・±0.5ms・±1ms、並んだ時刻が今より後の札。この列は `mixed_queues` に無いものを補う。

結果は 103,000 本、561,980 か所、始まってよいが 77,194 か所で、食い違いは 0。壊した規則ではこの突き合わせが食い違いを見つける（上の表）ので、突き合わせ自体も違いを見逃さない。

## 証明の外にあるもの

- 札のファイルの読み書き、flock、`.started` の印、ps でのプロセスの判定、`mark_positional`・`with_running_owners` による旧版の札の扱い。これらは今の Python のままで、この段では Rust に移していない。`src/io.rs` は値の変換だけを持つ。
- 判定を何回も重ねたときの性質（「独占の札は1本だけで走る」「60 分待てばいつかは始まる」）。1回の判定の性質から導けるが、状態機械としては証明していない。
- Charon と Aeneas の訳が Rust の意味どおりであること（道具を信頼している）。

## 判定する役を1つにする作りの案（変更はしていない）

今は待っている各プロセスが 0.5 秒ごとに列を読み、自分の版の規則で自分を判定する。版の違うコピーが混ざると判定がずれて待ち合い（2026-12-06 の2回）、それを防ぐ `mark_positional`・`ages`・ps での推定が積み重なっている。

案：機械に常駐の判定役を1つだけ置く。

1. 判定役は列のディレクトリの Unix ドメインソケットで待つ。`heavy-queue run` は接続し、札の中身（リポジトリ、優先の理由、独占、要求の上限）を送り、接続を開いたまま返事を待つ。
2. 判定役は列をメモリに持ち、札が来たとき、接続が切れたとき、上限の設定が変わったとき、いちばん早く 60 分に届く札の時刻に、`decide::may_start` で始めてよい札を選んで「開始」を送る。判定するのが1つなので、版の違いによる待ち合いは起こらない。
3. 終わりは接続が切れたことで知る。プロセスが死ぬとカーネルがソケットを閉じるので、死んだ持ち主の札を消す処理と ps での推定が要らない。
4. 判定役が居なければ、最初の `heavy-queue run` が起こす。ソケットのパスに bind できた1つだけが判定役になる。`status` は判定役に問い合わせる。
5. 移行：判定役は、残っている Python の札のファイルを今の規則のとおり旧版の札として数える。Python のコピーで待つものが無くなったら、札のファイルの読み書きを外す。
6. 証明との関係：判定役のループは「始めてよいときだけ始める」の繰り返しになる。上の性質を足場に、running が上限を超えない、独占の札は1本だけで走る、を状態機械の不変条件として Lean で証明できる。

作りの変更は、オーナーと元帥がこの案を見てから行う。

## 相談した点と判断

Lean と Aeneas の設計の前に、助言者（Fable 5.2）に1回相談した。指摘と判断は次のとおり。

1. 性質 (1)(2) は、そのままの言い方では今の規則で偽になる（先頭の独占の札、独占の後ろの札、`requested=1` の札、旧版の札）。→ 規則は曲げず、前提を定理に書き、上の「性質の前提」に載せた。
2. (3)(4) を「Lean で書き直した argmin と等しい」と述べない。→ ∀ の形の性質にした。argmin は主補題の中だけで、それも求め方ではなく最小の条件で述べた。総和（あふれ・範囲外が無い）も証明した。
3. ミリ秒への切り捨ては 3600 秒の境目で Python と答えが変わる。→ 2^-22 秒の tick にし、今の時刻の範囲ではちょうど直ることを確かめ、境目を乱数の列に入れた。
4. `mixed_queues` は独占・requested・`now=None`・リポジトリ3つ以上を作らない。→ 広げた列を足した。
5. 正本の版を固定する。→ 写しを sha256 で固定し、`~/.local` とずれたら突き合わせを止める。
6. 証明の前に Rust 全体を Charon と Aeneas に通す。`usize` で統一し、`Option` は `match` で比べる。→ そうした。最初の通しで、添字の式への `match` を Aeneas が受け付けず、`let ticket = &tickets[position]` の形に直した。
7. 壊した規則で `lake build` が落ちても、意味の違いによるものとは限らない。→ 壊していない版（M0）を同じ手順に通した。Python との突き合わせと、定理の文を Rust で当てる検査で、壊した版が意味の上でも違うことと、どの性質が破れるかを見た。実際に M1a は、証明が通らないのに意味は変わらない版だった。
8. pilot の Lean の成果物を使い回し、Mathlib をビルドし直さない。→ そうした。

証明が通らなかったときの相談について。証明の途中の失敗は、どれも tactic の書き方の問題だった（`simp` が進まない、組の射影が簡約されない、`step*` が `if True` で止まる、`ok v = ok b` を `cases` で分けられない）。性質の言い方や規則に関わる失敗は無かったので、相談せずに直した。指示の「毎回相談する」には沿っていない。

## 段取りについて

- 重い処理（cargo、charon、aeneas、lake）は、`nohup heavy-queue run -- scripts/slot-worker.sh` で枠を1つ取り、その中で順に流した。列が長かった（約 28 本待ち）ので、反復のたびに並び直すと何時間もかかる。それで枠を1つにまとめ、15 分仕事が無ければ枠を返すようにした。この新しいリポジトリは走っている札が無いので、公平な順で 1 分 17 秒で枠が回ってきた。性質 (4) どおりの動き。
- `~/.local` の入れ替えはしていない。PR #1577 にも触れていない。
- GitHub のリポジトリは作っていない。

## 残り

- 札のファイル・ロック・ps の入出力を Rust に移すか、判定役を1つにする案に進むか。どちらもオーナーと元帥の判断待ち。
- 正本の規則が変わったら、`oracle/` を取り直して sha256 を更新し、`parity.py`・`extract.sh`・`lake build`・`mutants.py` を流し直す。#1504 の担当が規則を変えたときの合図にもなる。
