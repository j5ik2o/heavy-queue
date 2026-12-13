# remote-check：PR 前の検査を DGX Spark の使い捨てコンテナで流す

元帥の項目2298（オーナー承認）。案と実測は fraktor-rs の項目2257（R1）。fraktor-rs のほかのリポジトリ（fraktory など）は、設定を置けば同じ形で流せる（下の「リポジトリごとの設定」）。heavy-queue と同じく、fraktor-rs の開発の変更で壊れないようにこのリポジトリに置く。heavy-queue 本体（src/・client/・scripts/・launchd/ など）には触れない。

## 流れ

1. `heavy-queue-remote-check [--priority <kind>:#<issue>] [--all]` を作業ツリーで呼ぶ（fraktor-rs の `scripts/check_pr.sh` は、これが PATH にあれば呼ぶ）。
2. Mac 側は heavy-queue の**別の列**（`~/.cache/heavy-queue-remote-check/queue`、上限は hosts の枠の合計、`HEAVY_QUEUE_CONFIG=~/.config/heavy-queue-remote-check/slots`）で待つ。Mac の列の枠は取らない。
3. 枠を取ったら、空きメモリの多い台から順に、HEAD のうち origin/main に無いコミットだけを `git bundle` にして ssh の標準入力で送る。
4. Spark 側（`spark-entry.sh`、ssh のコマンドとして送るだけで台には何も入れない）が、台ごとの枠（`flock`）、空きメモリ（コンテナの上限＋下限）、推論のコンテナ（`spark-ds41f`）が動いていること（`mode=dedicated` の台では見ない）、イメージがあることを確かめて、使い捨てのコンテナを起こす。走っている間は 10 秒ごとに空きを見て、下限を割ったらコンテナを止める。ssh が切れたら（書き込みの失敗で）コンテナを消す。コンテナには `timeout` の上限もある。
5. コンテナ（`inner.sh`）は public の GitHub から匿名で clone し、bundle を取り込んで HEAD を作り、origin/main を呼び元の SHA に合わせて `scripts/check_pr.sh` を流す。最後の行に `heavy-queue-remote-check: exit <N>` を出す。設定のあるリポジトリでは、`inner.sh` の代わりに Mac が毎回送る `runner.sh` が同じ準備をして、設定のコマンドを流す。

## Mac に戻すとき（自動、`~/.local/state/heavy-queue-remote-check/events.log` に理由を残す）

- 作業ツリーに未コミットか未追跡のファイルがある（送るのはコミットだけなので）。
- origin が GitHub でない（上の「Spark の枠の分け方」の形に当たらない）。
- どの台も ssh に答えない、空きが足りない、枠が埋まっている（全ホストが `rc=75` のみのときは即戻さずジッタ付きバックオフで `HQRC_BUSY_WAIT_MAX_S` 秒〔既定 300〕まで Spark の枠空きを待機・再試行する）、イメージが無い、推論のコンテナが止まっている。
- 走っている途中で ssh が切れた、空きが下限を割って止めた、準備（clone など）に失敗した、コンテナが OOM で殺された。

Mac へ戻す直前に次のガードを確認し、引っ掛かった場合は Mac ローカル実行を拒否して終了コード 75 で終了する（Spark で成功する経路には影響しない）。

- `HQRC_NO_LOCAL_FALLBACK=1`（`true`・`TRUE` も可）が指定されている。
- `FRAKTOR_LOCAL_RUST_PAUSE_FILE`（既定 `~/.orca/bots/fraktor-ng-rs/state/rust-build-pause.json`）が存在し、`active: true` である（JSON 破損時も安全側で拒否）。
- Mac の空き容量（`df -Pk`、既定 `/System/Volumes/Data`）が `HQRC_LOCAL_MIN_FREE_GIB`（既定 `150` GiB、`0` で無効）未満である。

戻すときは、別の列の札を返してから `heavy-queue run [--priority ...] -- env FRAKTOR_CHECK_PR_LOCAL=1 FRAKTOR_CHECK_PR_QUEUED=1 bash scripts/check_pr.sh` で Mac の列に並ぶ。結果の行（`exit <N>`）が届いたら、それが最終で、落ちた検査を Mac で流し直すことはしない。

## 渡さないもの・残すもの

- コンテナに渡すのはコミット済みのソースの bundle だけ。Mac・Spark のフォルダ、鍵、トークン、Docker のソケット、環境変数の秘密は渡さない（`fraktor-rs` 専用経路の `kache` キャッシュマウントを除く。下の「`fraktor-rs` 経路の `kache` 分離キャッシュ」参照）。`--cap-drop ALL`・`no-new-privileges`・root でない利用者・`--cpus 8 --memory 6g --memory-swap 6g --pids-limit 8192`。
- Spark に残るもの：イメージ `heavy-queue-remote-check:<tag>`、名前つきの buildx builder `heavy-queue-remote-check` とその build cache、spark2 の名前つきボリューム `heavy-queue-remote-check-cache-<枠>`（枠ごとに1つ）（ビルドの成果と公開の依存だけ、`target` が 120GiB を超えたら次の回に消す。作業ツリーの `target/` をそこへのリンクにし、`CARGO_TARGET_DIR` は Mac と同じく設定しない。設定すると試験の fixture の cargo metadata に受け継がれ、fraktor-rs #1491 の形で試験が空振りする）、`~/.cache/heavy-queue-remote-check/` の空のロックのファイル、`fraktor-rs` 経路専用の `~/.cache/fraktor-hqrc-kache/`。どれもラベル `heavy-queue-remote-check` か名前で絞れる。

## `fraktor-rs` 経路の `kache` 分離キャッシュ

`fraktor-rs` の image（`remote-check/Dockerfile`）には `kunobi-ninja/kache v2.5.1`（`kache` / `kache-engine`、arm64 は `KACHE_SHA256_ARM64`、amd64 は `KACHE_SHA256_AMD64` で SHA-256 固定）を含め、`fraktor-rs` 専用経路（`--runner` なし・`inner.sh`）でのみ 2 層分離キャッシュを有効にする。

- **L1（RW・`remote-check` 専用）**: ホストの `~/.cache/fraktor-hqrc-kache`（`HQRC_KACHE_LOCAL_DIR` で変更可）を `/var/cache/hqrc-kache:rw` でマウントし、コンテナ内の `local_max_size = "30GiB"` で運用する。ホスト側 `spark-entry.sh` が作成時に `runner`（コンテナ内 `uid=1001`）向けの POSIX ACL を付与する。rootful Docker（Spark）ではホストでも uid 1001 だが、rootless Docker（AMD 機）ではコンテナ内 uid n（n ≥ 1）がホストの subuid「開始値 + n − 1」になるので、`docker info` で rootless を見分け、`getsubids`（無ければ `/etc/subuid`）の開始値 + 1000 を ACL に書く（`j5ik2o-desktop-ai` では 231072 + 1000 = 232072）。uid 1001 のままだと rootless では書き込めず、`inner.sh` が黙ってコンテナ内の `/tmp/kache-local` に逃げる。
- **L2（RO 専用・任意）**: ホストに本番 CI ランナー用の `~/.cache/fraktor-kache-remote` が存在する場合のみ `/var/cache/kache-remote:ro` で読み取り専用マウントし、`remote_readonly = true`・`remote_key_listing = false` で参照する。本番 CI キャッシュへの RW マウントは絶対に付けない。存在しないホストでは L1 のみで動作する。
- **他リポ完全非干渉**: `.heavy-queue/remote-check.toml`（`--runner`）を使う他リポ（`fraktory` 等）では、`fraktor-hqrc-kache` / `fraktor-kache-remote` のマウントも `KACHE_*` / `RUSTC_WRAPPER` の注入も一切行わない。
- **キルスイッチ（即時無効化）**: 呼び出し元で `KACHE_DISABLED=1`（`true`・`TRUE` も可）を指定すると、Mac `heavy-queue-remote-check` → `spark-entry.sh` → `docker run -e KACHE_DISABLED=...` → `inner.sh` 全段に伝搬し、キャッシュをマウントせず `unset RUSTC_WRAPPER` を強制する。

### 日次 prune 手順（`/home/spark/.cache/fraktor-hqrc-kache`・`50GiB / 30d`）

各 Spark ホストで `remote-check` 専用 L1 キャッシュの肥大化を防ぐため、日次 04:15 JST に `50GiB / 30d` で prune する cron を登録する（`prune-kache-remote.py` は本番ランナー用と同じツールを使用）：

```sh
# 1. prune 対象ディレクトリ作成と ACL 確認
ssh <host> 'mkdir -p /home/spark/.cache/fraktor-hqrc-kache /home/spark/.local/state/kache-prune && chmod 0770 /home/spark/.cache/fraktor-hqrc-kache && setfacl -m u:spark:rwx,u:1001:rwx,g::rwx,o::---,m::rwx -m d:u:spark:rwx,d:u:1001:rwx,d:g::rwx,d:o::---,d:m::rwx /home/spark/.cache/fraktor-hqrc-kache'

# 2. 日次 04:15 JST cron 登録（50GiB / 30d）
ssh <host> '(crontab -l 2>/dev/null | grep -v "fraktor-hqrc-kache" || true; echo "15 4 * * * /usr/bin/python3 /home/spark/.local/bin/prune-kache-remote.py --root /home/spark/.cache/fraktor-hqrc-kache --max-age-days 30 --max-size 50GiB --json >> /home/spark/.local/state/kache-prune/hqrc-prune.log 2>&1") | crontab -'

# 3. dry-run 検証
ssh <host> '/usr/bin/python3 /home/spark/.local/bin/prune-kache-remote.py --root /home/spark/.cache/fraktor-hqrc-kache --max-age-days 30 --max-size 50GiB --dry-run --json'
```

## 入れ方・片付け

```sh
bash remote-check/install.sh                         # ~/.local/lib と ~/.local/bin、hosts が無ければ作る
# 版ごとに一度、各台で。Spark の仕事なので別の列で待つ（check と同じ枠で数える）
HEAVY_QUEUE_DIR=~/.cache/heavy-queue-remote-check/queue HEAVY_QUEUE_CONFIG=~/.config/heavy-queue-remote-check/slots \
  heavy-queue run -- ~/.local/lib/heavy-queue-remote-check/image.sh build
~/.local/lib/heavy-queue-remote-check/image.sh inventory   # 台に何があるか
~/.local/lib/heavy-queue-remote-check/image.sh clean       # 古いタグと自分の builder の cache を消す
~/.local/lib/heavy-queue-remote-check/image.sh cache-reset # 使われていないボリュームを消す（次の回に作り直す）
~/.local/lib/heavy-queue-remote-check/image.sh purge       # builder・全タグ・ボリュームも消す
heavy-queue-remote-check status                      # 別の列の札と、各台の空き・走っているコンテナ
bash remote-check/rollback.sh                        # 直前の install.sh で入れ替える前の版に戻す
bash remote-check/tests/test_entry.sh                # Mac 側の判断の試験（偽の ssh と heavy-queue）
bash remote-check/tests/test_macos_host.sh           # Docker Desktop の macOS の台（/proc/meminfo と flock(1) の無い台）の試験
bash remote-check/tests/test_hosts.sh                # hosts の台ごとの設定・dedicated・rootless の ACL の試験（偽の ssh と docker）
bash remote-check/tests/test_kache.sh                # kache 分離キャッシュ・他リポ非干渉・キルスイッチの試験
bash remote-check/tests/test_image.sh                # image.sh の試験（偽の ssh と docker）
bash remote-check/tests/test_lean.sh                 # heavy-queue-lean-verify の試験（偽の ssh・heavy-queue・lake）
bash remote-check/tests/test_fair.sh                 # 列の上限と公平の試験（本物の heavy-queue と判定役、偽の ssh）
```

`install.sh` は入れ替える前の版を `~/.local/lib/heavy-queue-remote-check.prev` に残し、`rollback.sh` はそれに戻す。設定（`hosts`・`repos`）は残る。リポジトリごとの設定が無い版は `repos` を読まない。

`image.sh clean` が消すのは、今の image のどれでもないタグと、builder の cache のうち `HQRC_BUILD_CACHE_DAYS`（7）日より古いものだけで、cache を丸ごとは消さない。

`~/.config/heavy-queue-remote-check/hosts` は `<ssh の台> <枠> <ボリューム yes|no> [key=value ...] [# コメント]` を1行ずつ（4 列目からは任意。書き方は下の「台ごとの設定（4 列目から）」）。spark3・spark4 は CI のランナー専用なので書かない。枠が 0 の行は使わない。使える台が1つも無いとき（ファイルが無い・空・全行がコメント・枠がすべて 0）は、Spark の列に並ばず、どの台にも ssh せずに、すぐ Mac に戻る（events.log の理由は `no usable host`）。設定の値は環境変数で変えられる：`HQRC_MEMORY_GIB`（6）、`HQRC_FLOOR_GIB`（6）、`HQRC_CPUS`（8）、`HQRC_JOBS`（4。Mac の `FRAKTOR_JOBS` は使わない）、`HQRC_TIMEOUT_S`（3600）、`HQRC_BUSY_WAIT_MAX_S`（300。全ホスト `rc=75` 時の最大待機秒数、`0` で待機なし）、`HQRC_BUSY_BACKOFF_MIN_S`（5）、`HQRC_BUSY_BACKOFF_MAX_S`（30）、`HQRC_BUSY_JITTER_S`（5）、`HQRC_NO_LOCAL_FALLBACK`（`1`/`true`/`TRUE` で Mac フォールバック全面禁止）、`FRAKTOR_LOCAL_RUST_PAUSE_FILE`（既定 `~/.orca/bots/fraktor-ng-rs/state/rust-build-pause.json`）、`HQRC_LOCAL_MIN_FREE_GIB`（150。Mac 空き容量下限 GiB）。`HQRC_WATCH_FLOOR_GIB` は走っている間の見張りの下限だけを変える試験用（既定は `HQRC_FLOOR_GIB` と同じ）。

## 台ごとの設定（4 列目から）

3 列だけの行は、これまでと同じ既定（check は 6 GiB・8 CPU、quint は 4 GiB・`-Xmx3072m`、推論のコンテナが動いていないと `rc=78`）で流れる。check で ssh に送るコマンドは1文字も変わらない。quint では、ヒープを `HQRC_QUINT_HEAP_MIB=3072` としてコンテナに渡す形に変わったが、使うヒープは同じ。4 列目からの `key=value` で、その台だけの値を決められる。

| キー | 値 | 意味（書かないとき） |
| --- | --- | --- |
| `cpus` | 1 以上の整数 | その台のコンテナの `--cpus`（`HQRC_CPUS`、既定 8） |
| `memory` | 1 以上の整数（GiB） | check のコンテナの `--memory`（`HQRC_MEMORY_GIB`、既定 6） |
| `quint_memory` | 1 以上の整数（GiB） | quint verify のコンテナの `--memory`（`heavy-queue-quint-verify` の `HQRC_MEMORY_GIB`、既定 4） |
| `quint_heap_mib` | 1 以上の整数（MiB） | その台での Apalache の `-Xmx`。`quint_memory` と同じ行に書く（`quint_memory` だけなら、それより 1 GiB 少ないヒープ） |
| `lean_memory` | 1 以上の整数（GiB） | Lean（`heavy-queue-lean-verify`）のコンテナの `--memory`（`heavy-queue-lean-verify` の `HQRC_MEMORY_GIB`、既定 8） |

`lean_memory` を知らない版（この入口より前）は、それを書いた `hosts` ですべての実行を断る（終了コード 2）。`lean_memory` を書くのは `install.sh` で入れ替えた後にし、`rollback.sh` で前の版に戻すときは先に消す。
| `mode` | `spark` か `dedicated` | `dedicated` は推論のコンテナの無い専用機。`rc=78` の見張りをしない。空きメモリの下限（入るときと走っている間）はそのまま効く（既定 `spark`） |

- 台の値は、その台について環境変数の既定より優先する。空きメモリの確認（`MemAvailable` ≥ その台のコンテナの上限 + `HQRC_FLOOR_GIB`）も、その台の値で行う。
- `quint_heap_mib` は 256 MiB 以上で、`quint_memory` のうち 1 GiB を残す（`quint_heap_mib + 1024 <= quint_memory * 1024`）。残さない値は PR #21 の検査と同じく断る。
- 読めない行（知らないキー、同じキーの2回目、数でない値・0・負の値・単位つきの値、`key=value` の形でない語、3 列目に書いた `key=value`、余白の足りないヒープ、`quint_memory` の無い `quint_heap_mib`）が1行でもあると、check も quint verify も、列に並ぶ前に理由（`hosts line <n>: ...`）を出して終了コード 2 で止まる。枠 0 の行も読む。黙って既定に戻すことも、Mac に戻すこともしない。待っている間に書き換えた場合も、Spark の枠を取った後の段で同じように 2 で止まる。
- `#` で始まる語から後ろはコメントとして読まない。
- quint verify のヒープは、その台の値が `HQRC_QUINT_HEAP_MIB` としてコンテナに渡り、コマンドの `JVM_ARGS=-Xmx${HQRC_QUINT_HEAP_MIB:-<Mac の値>}m` で使われる。Mac に戻ったときは、Mac で決めたヒープ（既定 3072）で流す。台によってヒープが違うので、メモリの境目にかかる仕様では、流した台によって結果が変わりうる。

### AMD 機 `j5ik2o-desktop-ai`（x86_64・32 CPU・62 GiB・rootless Docker）

```
# <ssh の台> <枠> <ボリューム> [台ごとの設定]
j5ik2o-desktop-ai 4 yes cpus=10 memory=12 quint_memory=12 quint_heap_mib=8192 mode=dedicated
```

- 同時 4 本（check・quint・Lean で分け合う）、1 本あたり 10 CPU・12 GiB まで（4 本で 48 GiB、総メモリ 62 GiB に対して 14 GiB 余り。5 本目は置かない）。Lean は既定 8 GiB（`lean_memory=` を書くなら 12 以下）、quint の Apalache は `-Xmx8192m`（12 GiB のうち 4 GiB が Z3・JVM・quint のぶん）。推論のコンテナは無いので `mode=dedicated`。
- image は `image.sh build j5ik2o-desktop-ai` で、その台の上で `linux/amd64` として作る（Dockerfile は `dpkg --print-architecture` で arm64 と amd64 の取り込み物を選び、それ以外の架構では止まる）。タグは Dockerfile の中身の hash なので、Spark（arm64）と同じタグになる。
- rootless Docker では `cgroup.controllers` が `cpu memory pids` だけなので、使うのは `--cpus`・`--memory`・`--memory-swap`・`--pids-limit` だけ（`--cpuset-cpus` や `io.*` は使わない）。`--user` は付けず、image の `runner` で走らせる。名前つきボリューム（`/cache`）は image の `/cache` の持ち主（`runner`）を引き継ぐので、そのまま書ける。
- `~/.cache/fraktor-hqrc-kache` の中身には、kache が利用者だけに許す権限で作るもの（`out-dirs` など）があり、ホストの `ai` からは消せない（Spark の uid 1001 でも同じ）。中身を消すときは、`runner` としてコンテナから消す：

```sh
ssh j5ik2o-desktop-ai 'docker run --rm --cap-drop ALL --security-opt no-new-privileges -v ~/.cache/fraktor-hqrc-kache:/d \
  --entrypoint sh "$(docker images -q heavy-queue-remote-check | head -1)" -c "find /d -mindepth 1 -delete"'
```

### Mac Studio `studio`（macOS・Docker Desktop・arm64）

```
studio 2 yes cpus=6 memory=12 mode=dedicated
```

- オーナーが手元で使う機械。オーナーの分として CPU 4 コアとメモリ 32 GiB ほどを残す。2 本 × 6 CPU で 12 コア、2 本 × 12 GiB で 24 GiB。Docker Desktop の VM のメモリは 64 GiB（`settings-store.json` の `MemoryMiB` 65536。それまでは既定の 7.75 GiB）、VM の CPU は 16 のまま（台の残しは `--cpus` の合計で守る）。
- macOS には `/proc/meminfo` と `flock(1)` が無い。空きメモリは Docker Desktop の VM のもので、Mac 側の問い合わせと `spark-entry.sh` は、`/proc/meminfo` が読めない台では、その回の image のコンテナ（`--pull never --network none`）で VM の `/proc/meminfo` を読む。走っている間の見張りは走っているコンテナの中で読む。枠の札は perl の `flock(2)` で、`flock(1)` と同じく開いたファイルに付く。読めない空きは受け付けない（終了コード 76）。
- image は fraktor-rs のものだけを、Docker Desktop の既定の builder で作る（`image.sh build` は buildx の builder のコンテナを常駐させるので使わない）。quint・Lean の image は作っていないので、その回は問い合わせで飛ばされ、ほかの台で流れる。

```sh
cd remote-check && tar -cf - Dockerfile inner.sh | ssh studio "set -e; d=\$(mktemp -d); trap 'rm -rf \$d' EXIT; tar -C \$d -xf -; \
  docker build -q --label heavy-queue-remote-check=1 -t $(./image-ref.sh fraktor-rs) \$d"
```

- 台に残るもの：image（約 2 GB）、ボリューム `heavy-queue-remote-check-cache-<枠>`、`~/.cache/heavy-queue-remote-check/` の札のファイル、`~/.cache/fraktor-hqrc-kache`（kache の L1。setfacl は無いが、Docker Desktop のフォルダの共有でそのまま書ける）。

## リポジトリごとの設定

設定が無いリポジトリでは、これまでどおり fraktor-rs の `scripts/check_pr.sh` を fraktor-rs の image で流す。それ以外の検査を流すリポジトリは、自分の中に `.heavy-queue/remote-check.toml` を置き、流すコマンドと image を書く。

### 設定の書き方

```toml
# .heavy-queue/remote-check.toml
command = "scripts/check.sh"
image = "fraktor-rs"
```

- 読むのは、送る HEAD のコミットにある設定だけ。作業ツリーで書き換えただけでは使われないので、コミットしてから流す。未コミットのファイルがあって Mac に戻るときも、HEAD の設定のコマンドを流す。
- `command` は、作業ツリーの一番上のディレクトリで `HQRC_LOCAL=1 bash -c "<command>" heavy-queue-remote-check <引数>` として流す。Spark でも Mac に戻ったときも同じ形なので、検査の中身は変わらない。`heavy-queue-remote-check --all` の `--all` は `$@` で受け取れる。Spark のコンテナには `HQRC_JOBS`（既定 4）も渡す。
- `image` は `fraktor-rs`（`remote-check/Dockerfile`）か、`remote-check/images/<名前>/Dockerfile` の名前。それ以外の名前は断る。選べる image は `image-ref.sh --all` で見られる。
- 書けるのは、`key = "値"` か `key = '値'` の行、`#` のコメント、空行だけ。`"` の中に `\` は書けない。キーは `command` と `image` の2つで、どちらも要る。読めない設定があると、fraktor-rs の検査に切り替えて流すことはせず、理由を出して終了コード 2 で終わる。
- `command` の中から `heavy-queue-remote-check` を呼ばない。`HQRC_LOCAL=1` があると断る。検査のスクリプトから `heavy-queue-remote-check` を呼ぶリポジトリでは、`HQRC_LOCAL=1` のときは呼ばずにその場で検査を流すように書く（fraktor-rs の `FRAKTOR_CHECK_PR_LOCAL=1` と同じ考え）。
- 設定のあるリポジトリでは、コンテナの準備は clone と HEAD の取り出しだけで、fraktor-rs 向けの Pekko のソースのコピーと `npm ci` はしない。要るなら `command` に書く。`command` が失敗したら、それが検査の結果で、Mac でやり直すことはしない。

### Spark の枠の分け方

Spark で同時に走る数は、全リポジトリで `~/.cache/heavy-queue-remote-check/queue` の列（上限は `hosts` の枠の合計）を分け合う。この列の判定役は、走っている札の少ないリポジトリから始める。Mac の列と同じ「リポジトリごとの公平」で、リポジトリは origin の `<owner>/<repo>` で見分ける。

origin は次の形を GitHub と見る（`remote-check/origin.sh`）。clone はどれも `https://github.com/<owner>/<repo>` から匿名で行う。

- `https://github.com/<owner>/<repo>[.git]` と `git@github.com:<owner>/<repo>[.git]`。これまでと同じで、`ssh -G` は呼ばない。
- `ssh://[user@]<host>[:port]/<owner>/<repo>[.git]` と `[user@]<host>:<owner>/<repo>[.git]` で、`<host>` が `~/.ssh/config` の Host 別名のもの（例 `ssh://git@j5ik2o.github.com/ideo-plus/fraktory.git`）。`ssh -G <host>` の hostname が github.com のときだけ GitHub と見る。github.com でないとき、`ssh -G` が hostname を返さないときは、理由を出して Mac に戻る。

上限の鍵の `<owner>/<repo>` は origin に書いてある名前のまま小文字にしたもので、GitHub の転送先の名前にはそろえない（`https://github.com/j5ik2o/fraktor-ng-rs` なら `j5ik2o/fraktor-ng-rs`）。

`~/.config/heavy-queue-remote-check/repos` に書いたリポジトリは、書いた数までしか Spark で同時に走らない。そのリポジトリはまず自分の列（`~/.cache/heavy-queue-remote-check/repo-<owner>.<repo>`）で札を取り、それを持ったまま共有の列に並ぶ。書いていないリポジトリには、共有の列の上限のほかに上限は無い。上限に1以上の整数でない値を書くと、そのリポジトリの実行は理由を出して終了コード 2 で止まる。

```
# <owner/repo> <Spark で同時に走る数の上限>
ideo-plus/fraktory 1
```

### キャッシュの volume

コンテナにホストのフォルダは渡さない。キャッシュは名前つきの Docker volume だけで、`hosts` で yes にした台に作る。

- fraktor-rs はこれまでどおり `heavy-queue-remote-check-cache-<枠>` を使う。設定のあるリポジトリは自分の volume `heavy-queue-remote-check-cache-<owner>.<repo>-<枠>` を使うので、リポジトリどうしで成果物が混ざらない。
- 中に置くのは cargo の registry と git、`target`、npm と uv のキャッシュ。`target` は作業ツリーの `target/` をリンクにしたもので、`CARGO_TARGET_DIR` は設定しない。
- `target` が 120GiB を超えたら、次の回の始めに消す。台ごとの最大は「volume を使うリポジトリの数 × 枠の数 × 120GiB」くらいになる。spark2 で fraktor-rs と fraktory なら 2 × 2 × 120 = 480GiB が目安。
- volume が壊れたら `image.sh cache-reset <台>` で消す。走っているコンテナが使っている volume は docker が消さずに残す。次の回に空の volume を作り直す。

### リポジトリを足す手順

1. 検査に要る道具が `fraktor-rs` の image（Rust 1.100.1、clippy、rustfmt、thumbv7em の target、node 22、uv、python3）で足りるかを確かめる。足りなければ、heavy-queue に `remote-check/images/<名前>/Dockerfile` を足す PR を出す。その image には bash・git・`timeout`（coreutils）と root でない利用者を入れ、`/cache` をその利用者のものにする。秘密は入れない。
2. リポジトリが GitHub の public であることを確かめる（コンテナは匿名で clone する）。
3. リポジトリに `.heavy-queue/remote-check.toml` をコミットする。
4. Spark の枠をいくつまで使ってよいかを決め、`~/.config/heavy-queue-remote-check/repos` に書く。
5. image を足したときは、`bash remote-check/install.sh` のあと、上の「入れ方・片付け」の形で別の列を通して `image.sh build` を流す。
6. 作業ツリーで `heavy-queue-remote-check` を1回流し、`~/.local/state/heavy-queue-remote-check/events.log` の `start` と `done` の行で、Spark で走ったことを確かめる。

## quint verify（`heavy-queue-quint-verify`）

`heavy-queue-quint-verify [--repo DIR] -- <quint verify の引数>` は、上の流れをそのまま使い、image `quint`（`images/quint/Dockerfile`、quint 0.35.0・Apalache 0.62.4、fraktor-rs の CI と同じ版）で `quint verify --apalache-version=0.62.4 <引数>` を流す。HEAD の設定（`.heavy-queue/remote-check.toml`）は使わない。Mac に戻るときは `heavy-queue run --kind apalache` の札で流す（入っている heavy-queue に `--kind` が無ければ `--exclusive`）。最後の行に流した場所・終了コード・時間を出す。合格は、終了コード 0 で、最後に流した quint の標準出力に `[ok]` の行（`--observation` で止まったときは `[observed]`）があり、`[violation]`・`[failure]`・`[error]` の行が無いときだけ。quint は Apalache を起こした後の未処理の reject で、判定行を出さずに 0 で終わることがある（quint 0.32.0・0.35.0、fraktor-rs #1397）。その 0 は終了コード 70 にする。判定行を消す `--help`・`--version`・`--out`・`--verbosity 0` は、流す前に断る（終了コード 2）。リポジトリに `node_modules/.bin/quint` があればそれを使い、どの quint の何版で流したかを出す（CI の 0.35.0 と違えばそう書く）。メモリの既定は 4 GiB（`HQRC_MEMORY_GIB`）。Apalache のヒープは `JVM_ARGS=-Xmx<n>m` で渡し、既定はメモリより 1 GiB 少ない 3072 MiB（`HQRC_QUINT_HEAP_MIB` で変える）。残りの 1 GiB は Z3（JVM の外のメモリ）・JVM 自身・quint のぶん。1 GiB を残さないヒープと数でない値は、列に並ぶ前に終了コード 2 で断る。`apalache-mc` は `JVM_ARGS` に `-Xmx` が無いと `-Xmx4096m` を足し、`JAVA_TOOL_OPTIONS` の `-Xmx` はそれに負けるので、`JVM_ARGS` で渡す。Mac に戻ったときも同じヒープで流す。ただし `hosts` で `quint_memory`・`quint_heap_mib` を書いた台では、その台の値で流す（上の「台ごとの設定」）。image は `image.sh build` で各台に作る。作っていない台は「image が無い」で飛ばされ、どの台にも無ければ Mac に戻る。設計は `docs/kind-tickets.md`。

```sh
bash remote-check/tests/test_quint.sh   # 偽の ssh・heavy-queue・quint での試験
```

## Lean の lake build と公理の監査（`heavy-queue-lean-verify`）

`heavy-queue-lean-verify [--repo DIR] --dir <Lean のディレクトリ> [--axioms <ファイル>]... -- [lake build の引数]` は、上の流れをそのまま使い、image `lean`（`images/lean/Dockerfile`）で `lake build <引数>` と、`--axioms` のファイルごとの `lake env lean <ファイル>` を1回のコンテナで続けて流す（使い捨てのコンテナなので、別の回に分けると build の成果が無い）。Mac に戻るときは `heavy-queue run --kind lean` の札で流す（入っている heavy-queue に `--kind` が無ければ `--exclusive`）。HEAD の設定（`.heavy-queue/remote-check.toml`）は使わない。最後の行に流した場所（`remote` か `mac`）・終了コード・時間を出す。

```sh
# fraktor-ng-rs の tools/lean（check_pr.sh の Lean の段と同じ中身）
heavy-queue-lean-verify --dir tools/lean --axioms RestartHistory/Axioms.lean -- RestartHistory
```

- **image**：Lean v4.36.0（elan v4.5.0）、fraktor-ng-rs の CI と同じ Aeneas の release（`nightly-2026.12.04-bdd300b`。amd64 は fraktor-rs の mirror、arm64 は upstream、どちらも SHA-256 で照合）と、その Lean backend のビルド済み（`lean-build`）、backend の lake manifest の依存（Mathlib `fc4f59e` ほか）と Mathlib の cache を、build のときに `/opt/lean-prebaked` に入れる。流すときは何も取りに行かない。build のときに試しの証明を流し、Lake の成功の行、`sorry` の警告（Lean 4.36 では ``declaration uses `sorry` ``）、偽の定理の失敗、`#print axioms` の行が、下の判定が読む形であることを確かめる。amd64 で約 16 GB。arm64 の分岐は CI と同じ URL と SHA を書いたが、Spark では build していない。
- **リンク**：コンテナの中（image が `HQRC_LEAN_PREBAKED` を立てる）では、作業ツリーの `lake-manifest.json` が言う場所に、image の Aeneas と依存をリンクしてから流す。`aeneas` の `dir` が `.../backends/lean` なら release の根（fraktor-ng-rs・worksteal の `.aeneas`）、そうでなければ backend そのもの（heavy-queue の `vendor/aeneas`）。依存は `packagesDir`（無ければ `.lake/packages`）。すでにあるものは触らない。Mac ではリンクしない。
- **image と合わないとき**：`lean-toolchain` か、manifest の git の依存の rev が image と違うと、Lean を流さずに準備の失敗（`heavy-queue-remote-check: setup lean-prebaked <理由>`）として Mac に戻る。コマンドがそれを伝える口は `runner.sh` の `HQRC_SETUP_REASON_FILE`（書けば `exit` の行の代わりに `setup` の行になる）。版を上げるときは `images/lean/Dockerfile` の ARG を上げる。
- **番人**：fraktor-ng-rs と worksteal の `lakefile.lean`（`heavyQueueGuard`）と `HeavyQueueGuard.lean` は、`"kind": "lean"` の札（`.started` つき）か `GITHUB_ACTIONS=true` でないと Lean を止める。コンテナの中では、remote-check の枠（台ごとの `flock`）をこの回の lean の札とみなし、`$HOME/.heavy-queue-lean-ticket` に `"kind": "lean"` の札と `.started` を書いて `HEAVY_QUEUE_HELD` にする。`GITHUB_ACTIONS` は立てない。Mac では heavy-queue の本物の札で流す。
- **合格**：終了コード 0 で、最後に流した回（`heavy-queue-lean-verify: lean ` で始まる行より後）に、`heavy-queue-lean-verify: lake build exit 0`、Lake の `Build completed successfully` の行があり、``declaration uses `sorry` `` が無く、`--axioms` のファイルごとに `exit 0` の行と `depends on axioms` か `does not depend on any axioms` の行が1つ以上あり、公理が `propext`・`Classical.choice`・`Quot.sound` だけで `sorryAx` が無いときだけ（名前が長いと Lean は一覧を複数行に折り返すので、ファイルごとの出力をつなげて読み、閉じない一覧も失敗にする）。判定の awk 自身が動かなかったときも合格にしない。`sorry` は警告で lake は 0 で終わるので、それ以外の 0 は終了コード 70 にする。判定の行を消す `-h`・`--help`・`--version`・`-q`・`--quiet`・`--no-build` は流す前に断る（終了コード 2）。`--dir` が無い、`--dir` の `lean-toolchain`・`lake-manifest.json` や `--axioms` のファイルが HEAD に無いときも 2。
- **Mac に戻るとき**：`--dir` の下に未コミットか未追跡のファイルがあるとき（ほかの場所の未コミットのファイルでは戻らない）と、remote-check と同じく台が使えないとき・結果の行が届かずに終わったとき。リポジトリが public でないとき（コンテナは匿名で clone する）も clone の失敗で戻る。heavy-queue 自身（private）の `lean/` はこの形になる。
- **メモリと並列**：既定 8 GiB（`HQRC_MEMORY_GIB`、`hosts` の `lean_memory=` が優先）、CPU は `cpus=`（既定 8）。枠は check・quint と同じ台ごとの枠を分け合う（`j5ik2o-desktop-ai` は 4 枠で、1 本 12 GiB までなら 4 本で 48 GiB）。コンテナは `--cpus` の割り当てでも台の全コアを見るので、Lake の並列（`LEAN_NUM_THREADS`）は `HQRC_JOBS`（既定 4）で決める。Mac では Mac の `LEAN_NUM_THREADS`（無ければ 4）。`CI` は外して流す（Aeneas の backend が `CI` のもとで作り直しに入るため）。最後に cgroup の `memory.peak` を出す。
- **呼び方**：heavy-queue の札の外から呼ぶ。普通の札の中からでは Mac に戻ったときの `--kind lean` を heavy-queue が断り（終了コード 2）、lean の札の中から呼ぶと、待っている間も Mac の Lean の1枠を持ったままになる。
- **しないこと**：Charon・Aeneas による Rust からの訳し直し。image に `charon`・`aeneas` の実行ファイルはあるが、Charon が要る nightly の Rust（release の `rust-toolchain`、`nightly-2026-11-25` と `rustc-dev`・`rust-src`・`llvm-tools`）は入れていない。fraktor-ng-rs の実測で、訳し直しは対象ごとに数秒、時間の大半は `lake build` なので、訳し直しは今のまま Mac の `--kind lean` で流す。

