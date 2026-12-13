# 「その他」の段の負荷計算から優先の札を除く設計

## 背景と目的

あるリポジトリが優先の札（`--priority`）を継続的に 2〜3 本走らせている状況で、「その他」の段の負荷にその優先の札も含めて数えると、同じリポジトリの通常札や `--kind` 札が毎回他リポジトリに負け、60 分超えの段に上がるまで開始できなくなります。`--kind` の札は `--priority` と併用できないため、この影響を受けやすい状態でした。

## 規則の変更

`src/decide.rs` の `load` だけを次のように変更しました。

| 段 | 負荷の定義 |
|---|---|
| 優先（`TIER_PRIORITY`） | そのリポジトリで実行中の札の総数（`running_in_repo`、変更なし） |
| 60 分超え（`TIER_AGED`） | `0`（並んだ順のみで判定、変更なし） |
| その他（`TIER_OTHER`） | そのリポジトリで実行中の**優先でない札**の数（`running_others_in_repo`） |

優先の段の比較基準、`--kind` と `--priority` の併用禁止、札ファイル形式、候補条件 `has_room`、最後の 1 枠ルール `priority_allowed` は変更していません。

## 検証と証明

- **単体・結合テスト**: `tests/repo_load.rs`（8 本）および `tests/test_decider.py` で、優先の札だけを実行中のリポジトリの `--kind lean` / 通常札が他リポジトリの通常札に押し負けずに開始すること、一方で優先でない実行中札は引き続き負荷として数えられることを確認しています。
- **パリティ・シミュレーション**: `oracle/tiered_rule.py` と `src/bin/check-properties.rs` を同様に更新し、`parity/parity.py` で食い違い 0、`scripts/simulate_tiers.py` の優先飽和シナリオで優先でない札が 60 分未満で開始することを確認しました。
- **Lean 4 + Aeneas 証明**: `lean/HeavyQueue/Spec.lean` に `runOthersIn`・`repoOthersLoad` を追加して `loadOf` を 3 段に分け、`Refine.lean` に `running_others_in_repo_loop_spec`・`running_others_in_repo_spec` を追加しました。`Properties.lean` の全定理は文面変更なしでそのまま通り、使用公理は `propext`・`Classical.choice`・`Quot.sound` のみです。
- **ミュータント検証（`results/other-tier/`）**: D1（その他の段でも優先の札を数える旧規則）・D2（優先の段でも優先でない札だけ数える）・D3（`running_others_in_repo` が優先も数える）を追加し、すべて Lean 証明・パリティ・性質検査で検出されることを確認しました。
