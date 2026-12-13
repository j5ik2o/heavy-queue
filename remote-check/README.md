# remote-check：PR 検査をリモートホストの使い捨てコンテナで実行する

`heavy-queue-remote-check` は、作業ツリーの `HEAD` をリモート Docker ホスト上の使い捨てコンテナで検査し、リモートで実行できないときだけローカルの `heavy-queue` に戻す仕組みです。`heavy-queue` 本体（`src/`・`client/`・`scripts/`・`launchd/`）から独立して動作します。

## 処理の流れ

1. 作業ツリー内で `heavy-queue-remote-check [--repo DIR] [--priority <種類>:#<番号>] [検査コマンドの引数...]` を実行します。実行するコマンドとイメージは、リポジトリの `.heavy-queue/remote-check.toml` または環境変数（`HQRC_COMMAND`・`HQRC_IMAGE_NAME` / `HQRC_DEFAULT_IMAGE`）で指定します。
2. ローカル側は `heavy-queue` の**別列**（`~/.cache/heavy-queue-remote-check/queue`、上限は `hosts` の枠の合計、`HEAVY_QUEUE_CONFIG=~/.config/heavy-queue-remote-check/slots`）で待ちます。ローカル本体の列の枠は消費しません。
3. 枠を取ったら、空きメモリの多いホストから順に、`HEAD` のうち `origin/main` に無いコミットだけを `git bundle` にして `ssh` の標準入力で送ります。
4. リモート側（`spark-entry.sh`、毎回 `ssh` 越しに送るためホスト側への事前配置は不要）が、ホストごとの枠（`flock`）、空きメモリ（コンテナ上限 + 下限）、指定された必須コンテナ（`inference=` または `HQRC_INFERENCE`、未指定時は検査しない、`mode=dedicated` でも検査しない）、イメージの存在を確かめて使い捨てコンテナを起動します。実行中は 10 秒ごとに空きメモリを監視し、下限を割ったらコンテナを停止します。`ssh` 切断や `timeout` でもコンテナを片付けます。
5. コンテナ内では、`runner.sh`（`.heavy-queue/remote-check.toml` または `HQRC_COMMAND` 指定時）または `inner.sh`（`HQRC_DEFAULT_IMAGE` のみ指定時）が公開 GitHub リポジトリを匿名 clone し、bundle を取り込んで `HEAD` を再現してから検査を実行します。最後に `heavy-queue-remote-check: exit <N>` を出力します。

## ローカルに戻す条件（自動フォールバック）

次のいずれかに当てはまると、理由を `~/.local/state/heavy-queue-remote-check/events.log` に記録し、リモート側の札を返してからローカルの `heavy-queue run` に並び直します。

- 作業ツリーに未コミットまたは未追跡のファイルがある（送信対象はコミット済み履歴のみのため）。
- `HQRC_LOCAL_ONLY=1`（互換名 `FRAKTOR_CHECK_PR_LOCAL=1`）が設定されている。
- `origin` が GitHub でない。
- `hosts` が空、またはどのホストも `ssh` に応答しない・空きメモリ不足・枠が埋まっている（全ホストが `rc=75` のみのときはジッタ付きバックオフで `HQRC_BUSY_WAIT_MAX_S` 秒〔既定 300〕まで再試行する）・イメージが無い・指定した推論コンテナが止まっている。
- 実行中に `ssh` が切れた、空きメモリが下限を割って止まった、準備（clone 等）に失敗した、コンテナが OOM kill された。

ローカルへ戻す直前に次のガードを確認し、該当する場合はローカル実行を拒否して終了コード 75 で止まります（リモート実行が成功する経路には影響しません）。

- `HQRC_NO_LOCAL_FALLBACK=1`（`true`・`TRUE` も可）が指定されている。
- `HQRC_LOCAL_PAUSE_FILE`（互換名 `FRAKTOR_LOCAL_RUST_PAUSE_FILE`、既定は未設定で無効）が明示指定されており、その JSON ファイルが `active: true` である（JSON 破損時も安全側で拒否）。
- ローカルの空き容量（`df -Pk`）が `HQRC_LOCAL_MIN_FREE_GIB`（既定 `150` GiB、`0` で無効）未満である。

コンテナから結果行（`heavy-queue-remote-check: exit <N>`）が届いた場合はそれが最終結果となり、失敗した検査をローカルで再実行しません。

## 隔離とキャッシュ

- コンテナに渡すのはコミット済みソースの `git bundle` のみです。ローカルやリモートホストのディレクトリ、鍵、トークン、Docker ソケット、環境変数の秘密は渡しません（デフォルトイメージ経路の `kache` キャッシュマウントを除く）。コンテナは `--cap-drop ALL`・`no-new-privileges`・非 root ユーザー・既定 `--cpus 8 --memory 6g --memory-swap 6g --pids-limit 8192` で起動します。
- リモートホストに残るのは、イメージ `heavy-queue-remote-check:<tag>`、buildx builder `heavy-queue-remote-check` とその build cache、名前付きボリューム `heavy-queue-remote-check-cache-<repo>-<枠>`（`target` が 120 GiB を超えたら次回実行時に初期化）、`~/.cache/heavy-queue-remote-check/` のロックファイル、デフォルトイメージ経路の `~/.cache/heavy-queue-kache/` です。

### `kache` 2 層分離キャッシュ（デフォルトイメージ経路）

`remote-check/Dockerfile` には `kunobi-ninja/kache v2.5.1`（arm64 / amd64 とも SHA-256 固定）を含めており、`--runner` を使わないデフォルトイメージ経路（`inner.sh`）で 2 層分離キャッシュを使えます。

- **L1（RW・ローカル専用）**: ホストの `~/.cache/heavy-queue-kache`（`HQRC_KACHE_LOCAL_DIR` で変更可）を `/var/cache/hqrc-kache:rw` でマウントし、`local_max_size = "30GiB"` で運用します。`spark-entry.sh` がコンテナ内の `runner`（uid 1001、rootless Docker では `subuid` 開始値 + 1000）向けに POSIX ACL を設定します。
- **L2（RO 専用・任意）**: ホストに共有キャッシュ `~/.cache/heavy-queue-kache-remote`（`HQRC_KACHE_REMOTE_DIR` で変更可）が存在する場合のみ `/var/cache/kache-remote:ro` で読み取り専用マウントします。RW マウントは行いません。
- **他リポ非干渉**: `.heavy-queue/remote-check.toml`（`--runner`）を使うリポジトリでは、`kache` マウントや `RUSTC_WRAPPER` の注入を行いません。
- **キルスイッチ**: `KACHE_DISABLED=1`（`true`・`TRUE` も可）を指定するとキャッシュをマウントせず `unset RUSTC_WRAPPER` を強制します。

## 導入・運用コマンド

```sh
bash remote-check/install.sh                         # ~/.local/lib と ~/.local/bin、雛形の hosts/repos を配置
# タグごとに一度、各ホストでイメージをビルド
HEAVY_QUEUE_DIR=~/.cache/heavy-queue-remote-check/queue HEAVY_QUEUE_CONFIG=~/.config/heavy-queue-remote-check/slots \
  heavy-queue run -- ~/.local/lib/heavy-queue-remote-check/image.sh build
~/.local/lib/heavy-queue-remote-check/image.sh inventory   # 各ホストのイメージ・ボリューム・コンテナ一覧
~/.local/lib/heavy-queue-remote-check/image.sh clean       # 古いタグと古い build cache を削除
~/.local/lib/heavy-queue-remote-check/image.sh cache-reset # 未使用のキャッシュボリュームを削除
~/.local/lib/heavy-queue-remote-check/image.sh purge       # builder・全タグ・ボリュームを削除
heavy-queue-remote-check status                      # リモート列と各ホストの空きメモリ・コンテナを確認
bash remote-check/rollback.sh                        # 直前の install.sh 実行前の版へ復元
```

テスト（すべて隔離ディレクトリ・モックで実行）：

```sh
for t in remote-check/tests/test_*.sh; do bash "$t"; done
```

`install.sh` は入れ替え前の版を `~/.local/lib/heavy-queue-remote-check.prev` に退避し、`rollback.sh` はそこから復元します（`hosts`・`repos` は残ります）。`image.sh clean` は現行以外のタグと `HQRC_BUILD_CACHE_DAYS`（既定 7 日）より古い build cache だけを削除します。

## ホスト設定（`~/.config/heavy-queue-remote-check/hosts`）

1 行につき `<ssh ホスト> <枠数> <ボリューム yes|no> [key=value ...] [# コメント]` を書きます。枠数 0 の行は使いません。使えるホストが無い場合（ファイル不在・空・全行コメント・枠数すべて 0）はリモート列に並ばず直ちにローカルへ戻ります。

4 列目以降のオプションでホストごとの設定を上書きできます。

| キー | 値 | 意味（省略時の既定値） |
|---|---|---|
| `cpus` | 1 以上の整数 | コンテナの `--cpus`（`HQRC_CPUS`、既定 8） |
| `memory` | 1 以上の整数（GiB） | 通常検査コンテナの `--memory`（`HQRC_MEMORY_GIB`、既定 6） |
| `quint_memory` | 1 以上の整数（GiB） | `quint verify` コンテナの `--memory`（既定 4） |
| `quint_heap_mib` | 1 以上の整数（MiB） | Apalache の `-Xmx`。`quint_memory` と同じ行に書く（省略時は `quint_memory` より 1 GiB 少ない値） |
| `lean_memory` | 1 以上の整数（GiB） | Lean コンテナの `--memory`（既定 8） |
| `mode` | `shared` / `dedicated`（互換: `spark`） | `dedicated` は推論コンテナ検査をスキップし、空きメモリ下限だけを維持する（既定 `shared`） |
| `inference` | コンテナ名 | このホストで稼働している必要があるコンテナ名（`mode=dedicated` のときは無視） |

- 不正なオプションが 1 行でもあると、枠数 0 の行も含めて列に並ぶ前に終了コード 2 で拒否します（黙って既定へ戻したりローカルへ逃がしたりしません）。
- Docker Desktop on macOS のようにホスト側に `/proc/meminfo` と `flock(1)` が無いホストでも動作します（空きメモリは対象イメージのコンテナ経由で VM の `/proc/meminfo` を読み、枠のロックは `perl` の `flock(2)` を使います）。

設定例：

```
# <ssh host> <slots> <volume yes|no> [options...]
build-host-1 4 yes cpus=10 memory=12 quint_memory=12 quint_heap_mib=8192 lean_memory=12 mode=dedicated
build-host-2 2 yes cpus=8 memory=6 inference=my-inference-container
```

## リポジトリごとの設定

### `.heavy-queue/remote-check.toml`

リポジトリのルートに `.heavy-queue/remote-check.toml` をコミットします。

```toml
command = "scripts/check.sh"
image = "rust"
```

- 参照されるのは `HEAD` にコミット済みのファイルだけです。未コミット変更があってローカルへ戻る場合も `HEAD` の設定を使います。
- `command` は作業ツリーのトップディレクトリで `HQRC_LOCAL=1 bash -c "<command>" heavy-queue-remote-check <引数>` として実行されます。リモートとローカルフォールバックで実行形式は同一です。
- `image` は `rust`（`remote-check/Dockerfile`）または `remote-check/images/<名前>/Dockerfile` の名前です（一覧は `image-ref.sh --all`）。
- 構文エラーや未知のキーがある場合は終了コード 2 で拒否します。
- `.heavy-queue/remote-check.toml` が無く、`HQRC_COMMAND` や `HQRC_DEFAULT_IMAGE` も未設定の場合は終了コード 2 で理由を出して終了します。
- `command` の中から `heavy-queue-remote-check` を再帰呼び出ししないでください（`HQRC_LOCAL=1` を検出すると終了コード 2 で拒否します）。

### クロスターゲット用イメージ（`rust-armv5te`・ビルド引数による拡張）

既定の `rust` イメージ（`remote-check/Dockerfile`）は軽量なまま維持しています。`armv5te-unknown-linux-gnueabi` のクロスコンパイルおよび `qemu-arm`（ユーザーモードエミュレーション）によるテスト実行が必要なリポジトリでは、専用の `rust-armv5te` イメージ（`remote-check/images/rust-armv5te/Dockerfile`）を `.heavy-queue/remote-check.toml` で選択できます。

```toml
command = "cargo test --target armv5te-unknown-linux-gnueabi"
image = "rust-armv5te"
```

`rust-armv5te` イメージには次が組み込まれています（コンテナは通常と同じ `--cap-drop ALL`・`no-new-privileges`・非 root ユーザーで実行されます）。

- `gcc-arm-linux-gnueabi`・`libc6-dev-armel-cross`（リンカ `arm-linux-gnueabi-gcc` と armel クロス C ライブラリ）
- `qemu-user`（`qemu-arm`）
- Rust ターゲット `armv5te-unknown-linux-gnueabi`
- 環境変数 `CARGO_TARGET_ARMV5TE_UNKNOWN_LINUX_GNUEABI_LINKER=arm-linux-gnueabi-gcc`・`CARGO_TARGET_ARMV5TE_UNKNOWN_LINUX_GNUEABI_RUNNER=qemu-arm`・`QEMU_LD_PREFIX=/usr/arm-linux-gnueabi`

その他のターゲットや追加パッケージを既定の `rust` イメージへ一時的に組み込みたい場合は、`image.sh build`・`heavy-queue-remote-check`（または `HQRC_IMAGE` への解決）・`image.sh clean` で同じビルド引数用環境変数を指定します（タグのハッシュに自動で反映され、`image.sh clean` は既定の `rust` タグと指定中のカスタムタグの両方を保持します）。恒久的に使う構成は `rust-armv5te` のように `remote-check/images/<名前>/Dockerfile` として定義してください。

```sh
export HQRC_EXTRA_APT_PACKAGES="gcc-arm-linux-gnueabi libc6-dev-armel-cross qemu-user"
export HQRC_RUST_TARGETS="armv5te-unknown-linux-gnueabi"
~/.local/lib/heavy-queue-remote-check/image.sh build
# 実行時も同じ環境変数（または HQRC_IMAGE="$(~/.local/lib/heavy-queue-remote-check/image-ref.sh rust)"）を指定する
heavy-queue-remote-check
```

### 枠の配分と `~/.config/heavy-queue-remote-check/repos`

共有列（`~/.cache/heavy-queue-remote-check/queue`）の判定役は、`origin` の `<owner>/<repo>` ごとに公平に枠を配分します。`origin` は `https://github.com/<owner>/<repo>[.git]`・`git@github.com:<owner>/<repo>[.git]` に加え、`~/.ssh/config` の Host 別名が `ssh -G` で `github.com` に解決される場合も認識します。

`~/.config/heavy-queue-remote-check/repos` にリポジトリごとの同時実行上限を書けます。

```
# <owner/repo> <リモートでの同時実行上限>
owner/repo 1
```

## `heavy-queue-quint-verify`

`heavy-queue-quint-verify [--repo DIR] -- <quint verify の引数>` は、`images/quint/Dockerfile`（Quint 0.35.0・Apalache 0.62.4）を使ってリモートコンテナで `quint verify` を実行し、リモートが使えないときはローカルの `heavy-queue run --kind apalache` に戻します。最後に `heavy-queue-quint-verify: ran on remote|local, exit <N>, wall <N>s` を出力します。

- 終了コード 0 に加えて、標準出力に `[ok]` または `[observed]` があり、`[violation]`・`[failure]`・`[error]` が無い場合だけ合格とします。判定行が無い終了コード 0 は終了コード 70 として失敗扱いします。
- `--help`・`--version`・`--out`・`--verbosity 0` は判定行を消すため終了コード 2 で拒否します。
- 既定メモリは 4 GiB（`HQRC_MEMORY_GIB`）、Apalache のヒープは 1 GiB の余白を残す 3072 MiB（`HQRC_QUINT_HEAP_MIB`）です。
- `.qnt` ファイルに未コミット変更があるときだけローカルへ戻します（`HQRC_DIRTY_PATHSPEC='*.qnt'`）。

## `heavy-queue-lean-verify`

`heavy-queue-lean-verify [--repo DIR] --dir <Lean dir> [--axioms <file>]... -- [lake build の引数]` は、`images/lean/Dockerfile`（Lean v4.36.0・Aeneas backend・Mathlib cache 同梱）を使ってリモートコンテナで `lake build` と `--axioms` の `lake env lean` を連続実行し、リモートが使えないときはローカルの `heavy-queue run --kind lean` に戻します。最後に `heavy-queue-lean-verify: ran on remote|local, exit <N>, wall <N>s` を出力します。

- `lean-toolchain` や `lake-manifest.json` の git 依存リビジョンがイメージと一致しない場合は `HQRC_SETUP_REASON_FILE` 経由で準備失敗としてローカルへ戻します。
- コンテナ内では `HQRC_LEAN_PREBAKED` の Aeneas とパッケージを `lake-manifest.json` の指定先へシンボリックリンクし、`HEAVY_QUEUE_HELD` に `"kind": "lean"` の札を用意します。
- 合格条件は、終了コード 0、`Build completed successfully` の出力、``declaration uses `sorry` `` が無いこと、および各 `--axioms` ファイルの出力に `sorryAx` や標準 3 公理（`propext`・`Classical.choice`・`Quot.sound`）以外の公理が無いことです。条件を満たさない終了コード 0 は終了コード 70 になります。
- 既定メモリは 8 GiB（`HQRC_MEMORY_GIB`、`hosts` の `lean_memory=` が優先）、`LEAN_NUM_THREADS` はコンテナ内で `HQRC_JOBS`（既定 4）を使います。
- Charon・Aeneas による Rust からの再変換はコンテナに含めないため、変換作業はローカルの `heavy-queue run --kind lean` で実行します。
