# remote-check：fraktor-rs の check_pr.sh を DGX Spark の使い捨てコンテナで流す

元帥の項目2298（オーナー承認）。案と実測は fraktor-rs の項目2257（R1）。heavy-queue と同じく、fraktor-rs の開発の変更で壊れないようにこのリポジトリに置く。heavy-queue 本体（src/・client/・scripts/・launchd/ など）には触れない。

## 流れ

1. `heavy-queue-remote-check [--priority <kind>:#<issue>] [--all]` を作業ツリーで呼ぶ（fraktor-rs の `scripts/check_pr.sh` は、これが PATH にあれば呼ぶ）。
2. Mac 側は heavy-queue の**別の列**（`~/.cache/heavy-queue-remote-check/queue`、上限は hosts の枠の合計、`HEAVY_QUEUE_CONFIG=~/.config/heavy-queue-remote-check/slots`）で待つ。Mac の列の枠は取らない。
3. 枠を取ったら、空きメモリの多い台から順に、HEAD のうち origin/main に無いコミットだけを `git bundle` にして ssh の標準入力で送る。
4. Spark 側（`spark-entry.sh`、ssh のコマンドとして送るだけで台には何も入れない）が、台ごとの枠（`flock`）、空きメモリ（コンテナの上限＋下限）、推論のコンテナ（`spark-ds41f`）が動いていること、イメージがあることを確かめて、使い捨てのコンテナを起こす。走っている間は 10 秒ごとに空きを見て、下限を割ったらコンテナを止める。ssh が切れたら（書き込みの失敗で）コンテナを消す。コンテナには `timeout` の上限もある。
5. コンテナ（`inner.sh`）は public の GitHub から匿名で clone し、bundle を取り込んで HEAD を作り、origin/main を呼び元の SHA に合わせて `scripts/check_pr.sh` を流す。最後の行に `heavy-queue-remote-check: exit <N>` を出す。

## Mac に戻すとき（自動、`~/.local/state/heavy-queue-remote-check/events.log` に理由を残す）

- 作業ツリーに未コミットか未追跡のファイルがある（送るのはコミットだけなので）。
- どの台も ssh に答えない、空きが足りない、枠が埋まっている、イメージが無い、推論のコンテナが止まっている。
- 走っている途中で ssh が切れた、空きが下限を割って止めた、準備（clone など）に失敗した、コンテナが OOM で殺された。

戻すときは、別の列の札を返してから `heavy-queue run [--priority ...] -- env FRAKTOR_CHECK_PR_LOCAL=1 FRAKTOR_CHECK_PR_QUEUED=1 bash scripts/check_pr.sh` で Mac の列に並ぶ。結果の行（`exit <N>`）が届いたら、それが最終で、落ちた検査を Mac で流し直すことはしない。

## 渡さないもの・残すもの

- コンテナに渡すのはコミット済みのソースの bundle だけ。Mac・Spark のフォルダ、鍵、トークン、Docker のソケット、環境変数の秘密は渡さない。`--cap-drop ALL`・`no-new-privileges`・root でない利用者・`--cpus 4 --memory 6g --memory-swap 6g --pids-limit 8192`。
- Spark に残るもの：イメージ `heavy-queue-remote-check:<tag>`、名前つきの buildx builder `heavy-queue-remote-check` とその build cache、spark2 の名前つきボリューム `heavy-queue-remote-check-cache-<枠>`（枠ごとに1つ）（ビルドの成果と公開の依存だけ、`target` が 120GiB を超えたら次の回に消す。作業ツリーの `target/` をそこへのリンクにし、`CARGO_TARGET_DIR` は Mac と同じく設定しない。設定すると試験の fixture の cargo metadata に受け継がれ、fraktor-rs #1491 の形で試験が空振りする）、`~/.cache/heavy-queue-remote-check/` の空のロックのファイル。どれもラベル `heavy-queue-remote-check` か名前で絞れる。

## 入れ方・片付け

```sh
bash remote-check/install.sh                         # ~/.local/lib と ~/.local/bin、hosts が無ければ作る
# 版ごとに一度、各台で。Spark の仕事なので別の列で待つ（check と同じ枠で数える）
HEAVY_QUEUE_DIR=~/.cache/heavy-queue-remote-check/queue HEAVY_QUEUE_CONFIG=~/.config/heavy-queue-remote-check/slots \
  heavy-queue run -- ~/.local/lib/heavy-queue-remote-check/image.sh build
~/.local/lib/heavy-queue-remote-check/image.sh inventory   # 台に何があるか
~/.local/lib/heavy-queue-remote-check/image.sh clean       # 古いタグと自分の builder の cache を消す
~/.local/lib/heavy-queue-remote-check/image.sh purge       # builder・全タグ・ボリュームも消す
heavy-queue-remote-check status                      # 別の列の札と、各台の空き・走っているコンテナ
bash remote-check/tests/test_entry.sh                # Mac 側の判断の試験（偽の ssh と heavy-queue）
```

`~/.config/heavy-queue-remote-check/hosts` は `<ssh の台> <枠> <ボリューム yes|no>` を1行ずつ。spark3・spark4 は CI のランナー専用なので書かない。設定の値は環境変数で変えられる：`HQRC_MEMORY_GIB`（6）、`HQRC_FLOOR_GIB`（6）、`HQRC_CPUS`（8）、`HQRC_JOBS`（4。Mac の `FRAKTOR_JOBS` は使わない）、`HQRC_TIMEOUT_S`（3600）。`HQRC_WATCH_FLOOR_GIB` は走っている間の見張りの下限だけを変える試験用（既定は `HQRC_FLOOR_GIB` と同じ）。
