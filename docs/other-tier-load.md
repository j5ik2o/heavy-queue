# 「その他」の段の負荷から優先の札を除く（案D）

2026-12-11。元帥の裁定 msg_b61c9b41b546（副元帥の項目 3087）。原因の調査と案の比較は、副元帥の調査レポート `report-heavy-queue-lean-starvation.md`（このリポジトリの外）の §3・§4・§6 にある。

## 目的

12/11、fraktor-rs の `--kind lean` の札が 62 分始まらなかった。判定役は規則どおりに動いていた。fraktor は優先の札をほぼずっと 2〜3 本走らせており、「その他」の段で比べるリポジトリの負荷に、その優先の札も数えていた。そのため fraktor の優先でない札は、負荷 0〜1 のほかのリポジトリの札に毎回負け、60 分たって 60分超えの段に上がるまで始まらなかった。種類の札は優先にできない（(A5)）ので、fraktor の lean の札はいつもこの形になる。

## 変えた規則

段の中で比べる負荷（`src/decide.rs` の `load`）だけを変えた。

| 段 | 負荷 |
|---|---|
| 優先（`TIER_PRIORITY`） | そのリポジトリの走っている札の数（`running_in_repo`、今までと同じ） |
| 60分超え（`TIER_AGED`） | 0。並んだ順だけで決める（今までと同じ） |
| その他（`TIER_OTHER`） | そのリポジトリの走っている札のうち、**優先でない札**の数（`running_others_in_repo`、新しく足した） |

`running_others_in_repo` は `running_in_repo` と同じ形のループで、`!ticket.priority` の札だけを数える。参考実装 `oracle/tiered_rule.py` と、性質の検査 `src/bin/check-properties.rs` の `load`（`decide.rs` を借りずに書き直したもの）も同じに直した。

その他の段の公平の意味は「リポジトリの走っている札が少ない順」から「リポジトリの走っている**優先でない**札が少ない順」に変わる。優先の段の中の比べ方は変えていない。

## 変えないもの

- `--kind` と `--priority` の併用の禁止（(A5)、`client/heavy_queue.py` と `src/tickets.rs`）。
- 札のファイルの形、状態のファイル（`.decider.last-priority`）、待つ側。
- 候補になる条件 `has_room`（`kind_free` を含む）と、優先が枠を取れる条件 `priority_allowed`。
- 証明した性質の文面。`within_limit`、`one_per_kind`、`one_at_a_time`、`last_slot_kept_for_others`、`aged_passed_only_by_priority_or_older`、`some_candidate_starts`、`kind_does_not_block_others` ほか全部そのまま通る。`least_key_first` の「負荷」は `loadOf` の新しい定義で読む。
- 60分を超えた札が飢えない筋（REPORT.md「60分を超えた札は飢えない」、`docs/kind-tickets.md`「飢えない保証」）。筋はリポジトリの負荷について何も仮定していないので、変わらない。

## Fail First（直す前に落ちることを確かめた）

| 確かめ | 直す前 | 直した後 |
|---|---|---|
| `tests/repo_load.rs`（fraktor の優先 2 本とほかのリポジトリの普通の札 1 本が走り、先に並んだ fraktor の lean／普通の札と、後に並んだ別のリポジトリの札が待つ形、3 本） | 3 本とも落ちる。後に並んだ札が始まる | 8 本とも通る |
| 同じファイルの負の対照 5 本（fraktor の優先でない走っている札は数える、優先の段は全部の札で比べる、60分超えは並んだ順、最後の 1 枠は優先でない札へ、lean は同時 1 本） | 通る | 通る |
| `tests/test_decider.py` の `test_a_repository_running_only_priority_tickets_starts_its_lean_ticket_before_a_later_one`（本物の判定役で 1 回判定する） | 直す前のコミットの判定役で落ちる | 通る |
| `parity/parity.py`（参考実装を先に直し、Rust は直す前のまま） | 53,000 本のうち食い違い 71 | 食い違い 0 |
| `scripts/simulate_tiers.py` の 12/11 の形（上限 4、1 判定 1 分、5 seed × 1500 判定） | 終了コード 1。fraktor の lean の p95 が 60 分 | 終了コード 0 |

12/11 の形の模擬は、調査レポート §6.4 の模擬を参考実装（`tiered_rule.next_index` と `kind_rule.blocked`）の上に移したもの。乱数を引く順も同じにしてあり、数字は調査レポートの「今」と「案D（E2）」の行と一致した。待ちの分、p50/p95/最長。

| 札の組 | 直す前 | 直した後 |
|---|---|---|
| fraktor の lean | 11/60/65 | 3/20/47 |
| fraktor の普通の札 | 6/45/63 | 2/18/38 |
| fraktor の優先 | 0/3/6 | 0/2/6 |
| ほかのリポジトリの lean | 4/16/33 | 4/26/49 |
| ほかのリポジトリの普通の札 | 2/14/29 | 3/25/49 |

合格の条件は、fraktor の優先でない札の p95 が 60 分未満で、どの組の最長も 60 分未満であること（終わりに待っている札は、それまでの待ちを数える）。代償として、ほかのリポジトリの札の待ちは伸びる（普通の札の p95 が 14 分から 25 分）。到着と長さは作った値で、待ち時間の予測ではない。

## 証明

`lean/HeavyQueue/Spec.lean` に `runOthersIn`（`runOthersInFrom`）と `repoOthersLoad` を足し、`loadOf` を段ごとの 3 通りにした。`scripts/extract.sh` で `Decide.lean` を抜き直すと、`running_others_in_repo_loop` が足され、`load` が 3 通りの `if` になった（ほかは行番号だけ）。`Refine.lean` には `running_others_in_repo_loop_spec`・`running_others_in_repo_spec` を足し（`running_in_repo_loop_spec` と同じ筋に `others_running_loop_spec` の優先の枝を足したもの）、`load_spec` の結論を 3 通りにし、`chosen_update_spec` の `loadOf` を開く所に `repoOthersLoad` を足した。`Properties.lean` は変えていない。

`heavy-queue run --kind lean` の札の中で `lake build` が通り（3621 ジョブ、終了コード 0）、`lake env lean Axioms.lean` では 21 の定理（今までの 19 に `running_others_in_repo_spec`・`load_spec` を足した）がどれも `propext`・`Classical.choice`・`Quot.sound` だけを使う。公理は増えていない。`lean/HeavyQueue/` に `sorry`・`admit`・`native_decide` は無い。直す前の `main`（M0）を抜き直すと `Decide.lean` は変わらず、証明も通った（道具の版はずれていない）。

## わざと壊した規則（`scripts/mutants.py`）

足した版は D1〜D3。`load` の文字列に依っていた M5・M8 は、新しい `load` に合わせて書き換える場所を直した。突き合わせは 53,000 本、性質の検査は 10 万本。

| 版 | 書き換え | Lean | 食い違い | 破れた性質 |
|---|---|---|---|---|
| M0 | なし（対照） | 通る | 0 | なし |
| M5 | 60分超えの段もリポジトリごと | 通らない（`load_spec`） | 42 | 60分超え・順 |
| M8 | リポジトリの負荷を無視 | 通らない（`load_spec` ほか） | 919 | 順 |
| D1 | その他の段でも優先の札を数える（直す前の規則） | 通らない（`load_spec`・`running_others_in_repo_loop_spec` ほか） | 71 | 順（`least_key_first`） |
| D2 | 優先の段でも優先でない札だけを数える | 通らない（`load_spec`・`running_in_repo_loop_spec` ほか） | 338 | 順（`least_key_first`） |
| D3 | `running_others_in_repo` が優先の札も数える | 通らない（`running_others_in_repo_loop_spec`） | 71 | 順（`least_key_first`） |

ほかの版（M1〜M9、K1〜K4）も突き合わせと性質の検査を流し直し、M1a（答えが変わらない書き換え）を除いて全部が食い違いか破れた性質で落ちた。Lean の段はこの 6 つだけを流した（Mac 全体で Lean は同時 1 本のため）。D1 は証明・突き合わせ・性質の検査に加え、`tests/repo_load.rs` の 3 本でも落ちるので、直す前の規則に戻ると気づける。D2 は 12/11 の形の模擬では数字が変わらない（調査レポート §6.4）が、`tests/repo_load.rs` の `priority_tickets_still_compare_every_running_ticket_of_their_repository` と突き合わせで落ちる。

## 入れ替えと戻し方

- 入れ替えるのは判定役だけ。札の形と待つ側は変わらない。
- 先に `scripts/launchd-trial.sh` で、別の列・別のラベル（`local.heavy-queue.decider.trial`、列は `target/launchd-trial`）の LaunchAgent を試す。12/11 に流すと、最後の 1 つを除いて全部 ok だった。落ちた 1 つ「the machine's queue has no agent of ours」は、本番の `local.heavy-queue.decider` が読み込まれていないことを確かめるもので、入れ替えの後の今は読み込まれているのが正しい。この変更とは関係ない。
- 本番は `cargo build --release` の後に `scripts/install.sh`。判定役のバイナリを rename で置き換え、LaunchAgent を `bootout` → `bootstrap` で起こし直す。待っている札はそのまま待ち続ける。
- 戻すときは、前のコミット（この変更の親）を `cargo build --release` して `scripts/install.sh` を流し直す。`scripts/rollback.sh` は使わない。あれは種類の札を知らない Python の写しにリンクを向け直すもので、今流すと `--kind` が受け付けられず、lean・apalache の同時 1 本の守りも外れる。

## 記録

`results/other-tier/` に置いた。直す前は `red-*`、直した後は `green-*`。`mutants-parity.md` と `mutants-lean.md` は `scripts/mutants.py` の出力、`axioms.log` は `lake env lean Axioms.lean` の出力、`launchd-trial.log` は試しの LaunchAgent の出力。`red-test-decider.log` では、直す前の判定役が後に並んだ `other-later` を始めている。

## 未確認事項

- 本番には入れていない。12/11 の流れで fraktor の lean の札が実際に早く始まるかは、入れ替えた後のイベントログでしか確かめられない。
- 模擬の到着と長さは作った値で、12/11 の実際の到着の列を流し直したものではない。
- Lean の段（抜き直しと証明）は 20 の版のうち M0・M5・M8・D1・D2・D3 だけで流した。ほかの版は、突き合わせと性質の検査だけを流し直した。
- `tests/pass_property.rs` は今のまま流した。調査レポート §6.5 にある「優先の多いリポジトリの種類の札を乱数の列に足す」は入れていない。lean の同時 1 本は、`one_per_kind` の証明・性質の検査・`tests/repo_load.rs` の対照で確かめている。
- `scripts/launchd-trial.sh` の最後の確かめ「FAILED: the machine's queue has no agent of ours」が落ちた。本番の LaunchAgent が読み込まれていないことを確かめるもので、本番が判定役に移った今は落ちるのが正しい（推定。試しの仕組みはそれ以外の 14 の確かめが ok）。このスクリプトは直していない。
