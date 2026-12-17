---
name: rexco-help
description: Pi・Rex の委任方法、依頼例、返信や起動で困ったときの早見表
disable-model-invocation: true
---

# Pi・Rex のオーケストレーション早見表

日本語で案内だけを返す。ツールを呼ばず、例文や引数を作業依頼として実行しない。
引数なしなら「使い分け」と「依頼例」を表示し、末尾に `/skill:rexco-help 受理不明` のように話題を指定できることと、下の見出しを一行で示す。
引数があれば該当箇所だけを答える。実際の稼働状況は推測しない。

## 使い分け

最初から Pi に分担を任せるなら `/skill:rexco-mode`。短い質問には直接答え、実装・調査・レビューは原則委任する。`/skill:rexco-mode off` で解除しても、進行中の担当は止まらない。

| やりたいこと | 選ぶもの | 結果の見方 |
|---|---|---|
| 別件を続けながら、Rex の別 Window で Pi・Claude Code・Devin CLI に実装などの対話型作業を任せる | rexco | `rexco status` で状態と報告、`rexco peek` で画面を確認 |
| 調査やレビューを頼み、この会話で結果をまとめる | pi-subagents | 補助役ごとの非同期の完了通知と成果物 |

モード中は起動後に `watch_rexco` を登録し、判断待ち・異常だけをコーディネータが知らせる。通常の進捗と完了は Rex の Window で確認する。Pi を閉じている間は監視しない。同じ Rex ブロックで再開したときや `/reload`、`/tree` の後は、現セッションの選択中の会話ブランチに登録した担当だけを再確認する。`/leaf` では完了後も未回収の `--wt` を選べる。どちらも PR の自動監視・自動対応は行わない。

## 依頼例

- モード開始と同時に依頼：`/skill:rexco-mode Issue #123 の影響範囲を調査して。変更は不要。`
- rexco：「Rex の別 Window で Pi に Issue #123 の修正とテストを任せて。専用 worktree（`--wt`）で作業し、push はしないで。仕様の判断は私に聞いて。」
- pi-subagents：「この差分を、互換性とテスト漏れの観点で別々の補助役にレビューしてもらい、結果をまとめて。変更は不要。」

## 審査・反対レビュー（Claude Code CLI）

Claude Code CLI を指定する場合は、次の例をコーディネータの Pi に別途入力する。pistack のパネルから Rex は自動起動しない。

- 審査：`/skill:rexco 候補 A と B を Claude Code CLI（Fable、effort medium）に比較してもらい、要件に照らした推奨案とその理由を教えて。ファイルは変更しないで。`
- 反対レビュー：`/skill:rexco この設計案を Pi（GPT-6.3 Astra、thinking high）と Claude Code CLI（Fable、effort medium）に別々の Window で検討してもらって。それぞれ独立に破綻する条件を挙げてもらい、共通の指摘と意見が分かれた点をまとめて。ファイルは変更しないで。`

## rexco・作業の起点

- `rexco` は `~/.pi/agent/skills/rexco/scripts/rexco.sh` の略。対象リポジトリで使う。
- 編集には `spawn --wt` が必須。新規 worktree は現在の HEAD から始まり、未コミット・未追跡の変更は引き継がない。同名のブランチや worktree は HEAD に更新せず再利用する。担当の push は禁止。
- `NEEDS_DECISION` は方針の質問、`BLOCKED` は承認などの入力待ち。Claude Code・Devin CLI への回答は人間が対象 Window に入力する。
- Pi の初回依頼は起動引数で渡す。`send` と `nudge` は専用の受領経路がある Pi のみ。確定用の Cmd+Enter は不要。`send` の成功は返信の受領確認で、作業完了ではない。人間が直接入力した後はその起動中の自動送信を再開しない。

## 受理不明・mise

- `rexco send` と `rexco nudge` の終了コード 3・4・6 は未送信。`rexco status` で最新の状態と `rev` を確認する。`unknown-editor` は入力状態を確定できないという意味。画面が空でも自動で再送しない。
- 終了コード 5 または「受理不明」は、`DONE` や `NEEDS_DECISION` より優先する。再質問・再送・再起動・回収・`pending` の削除は保留し、`status` と、Window があれば `peek` で確認できた事実を人間に伝え、判断を仰ぐ。
- mise の trust エラーだけでは受領前の失敗と断定できない。自動で信頼を付与しない。`WORKING` でも起動時の確認画面で止まっている場合がある。

## Window・GONE

`GONE` や同名 Window がある場合、名前だけで再起動しない。移動先の Rex セッションと Window ID・block ID を照合する。
`FOREIGN` は管理外なので操作しない。管理外の Window だけなら `rexco wait` はすぐに戻る。

## モデル・workflow

- `Unknown subagent model 'pstack:…'` は、workflow スクリプト内でロール名が実モデルに変換されなかった可能性がある。`validate` 成功は起動成功を保証しない。登録済みの agent、実モデル、ロールとフィルターの設定を区別する。
- 単独は `runs.run("key", params)`、並列は `runs.all([{ key, agent, task }, ...])`。親の `complete` だけでなく、子ごとの `state`・`ok`・エラーと成果物を見る。非同期の `running` は受付段階で、`ok: false` だけでは失敗と決められない。
