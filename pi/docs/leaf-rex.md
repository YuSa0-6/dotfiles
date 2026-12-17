# Rex の親ウィンドウで Leaf を使う

2026-12-15 更新。手元は macOS、Rex 1.0.1（API 31）、Leaf 0.21.2、Pi 1.10.0。

**左に見たい成果物、右に親の Pi** を置く。担当のログを親の会話に貼らずに、差分・仕様書・動く画面を見られる。
レビューを担当に返す場合だけ、誰の入力欄に届くかを区別する。

## まず、送信しないで見る

親の Pi で `/leaf` を入力する。このセッションの現在の会話ブランチで `watch_rexco` に登録した `spawn --wt` の作業場所を選べる。完了後も `finish` するまで対象。起動元・担当・Git ブランチ・作業場所の実体が一致する候補がなければ、現在のディレクトリの差分が開く。
`/leaf open README.md` ならファイルを読める。パスは選んだ作業場所が起点で、空白もそのまま入力する。
どちらも現在のペインを二分し、右側の Pi にフォーカスを残す。もう一度実行するとさらに分割されるので、不要な閲覧ペインは `q` で閉じる。

Pi 以外でも `Cmd+Shift+P` → `Leaf: Open Left Half` で左半分にファイル選択画面を開ける。
標準の Leaf アクションの配置は変更していない。シェルから別の worktree の差分を見る場合は次のようにする。

```sh
# 親のペインを起点に、担当の作業場所だけを指定。値は実際の絶対パスに置き換える。
wt=/absolute/path/to/rexco-worktree
rex split -b "$REX_BLOCK" -c "$wt" --split=left --ratio 50 --focus=false -- leaf diff --branch
```

`--branch` は分岐点から作業中の未追跡ファイルまで含む。コミット済みだけなら `leaf diff origin/main...HEAD`、ステージ済みだけなら `leaf diff --staged` を使う。
ローカル差分は通常約1秒ごとに再確認する。行コメントを保存したファイルはレビュー時の表示を保つため、最新とは限らない。

| 目的 | Rex 内のシェルで実行 | 操作 |
|---|---|---|
| 設計書を読む | `leaf open docs/plan.md` | `t` 目次、`f` 検索。選択して `@` で質問 |
| 差分を見る | `leaf diff --branch` | `f` ファイル、`i` 左右／一列、`r` 再読込、`q` 終了 |
| PR を確認する | `leaf pr owner/repo#123` | `gh` の認証が必要。承認・マージ・コメントは GitHub 上の操作 |
| UI を指して質問する | `leaf browser --webkit http://localhost:3000` | `Alt+P` で要素を選び、質問を入力。Enter でエージェントに送信 |
| 図で相談する | `leaf board flow.excalidraw` | `@` で作図を依頼。エージェントがファイルを編集すると表示に反映。`E` で画像出力 |

出典：[Leaf 0.21.0 README](https://github.com/DeepanshuMishraa/leaf/blob/v0.21.0/README.md#diffs)、[パレットの処理](https://github.com/DeepanshuMishraa/leaf/blob/v0.21.0/src/place.rs#L76-L143)、手元の `rex split --help` と `rex __internal skill`。

## 計画や変更をまとめて返す

親の Pi では `/leaf plan docs/plan.md` または `/leaf review` を使う。
左のペインで `S` を押して判定すると、結果がそこに残る。宛先を確認して必要な分だけコピーし、読み終えたペインは閉じる。
これは判定を自動送信しないための設定で、Leaf 内の `@` などによる個別の送信は無効にしていない。

### Leaf CLI を直接呼ぶ場合

`leaf plan` は Markdown の見出し単位、`leaf review` はファイル・行単位で指摘を付ける。`S` で承認、注記付き承認、変更要求のいずれかをまとめて返す。
**自分で内容を確認してから渡す**なら、別の対話シェルで次のどちらかを実行する。

```sh
leaf plan --print docs/plan.md
leaf review --print --branch
```

結果は標準出力に出る。必要な部分だけを相手に渡せば、親が別件の下書きを入力中でも干渉しない。
通常の `leaf diff` のコメント欄では `Ctrl+Enter` はエージェント宛て、`Ctrl+G` は GitHub 投稿用なので区別する。

| 誰が起動するか | 判定の戻り先 |
|---|---|
| 人が対話シェルで `leaf review --branch` | 指定または自動検出したエージェントの入力欄。`--print` で標準出力に変更できる |
| Pi などが非 TTY で `leaf review --branch` | 右にペインを開き、呼び出しはすぐ戻る。通常は起動元の block ID を `--reply-to` で渡し、後からその端末に貼り付けて Enter |
| Pi などが非 TTY で `leaf review --wait --branch` | 右にペインを開き、結果が出るまで呼び出しを待たせて標準出力に返す。入力欄には送らない。`--print` も非 TTY では待つ |

`leaf plan` でも同じ。自動分割は `--focus=true` で、**呼び出した担当の横**に出る。親の画面へ集約する仕組みではない。
親で別件を続けたいなら、親のツール呼び出しで `--wait` せず、閲覧用の分割か別シェルの `--print` が向く。
未回答で閉じても終了コードは 0 になり得る。承認は本文で確認する。

`leaf agents` で Pi を選んでも複数の Pi を識別できない。自動選択はフォーカス中、同じ Window、ほかの Window の順で候補を探す。選んだ CLI が開いていないと新規起動する場合もある。
`--reply-to` で宛先を固定しても、端末への貼り付けは `rexco send` の受領確認を通らない。判断への回答は親の Pi で確認してから `rexco send` を使う。

出典：[判定の返却](https://github.com/DeepanshuMishraa/leaf/blob/v0.21.0/src/margin.rs#L448-L509)、[未回答時](https://github.com/DeepanshuMishraa/leaf/blob/v0.21.0/src/margin.rs#L625-L681)、[担当の選択](https://github.com/DeepanshuMishraa/leaf/blob/v0.21.0/src/agent.rs#L776-L805)、[端末への送信と分割](https://github.com/DeepanshuMishraa/leaf/blob/v0.21.0/src/agent.rs#L1025-L1126)、`leaf plan --help`、`leaf review --help`。

## 導入状況と更新の判断

- [Rex 設定](../../rex/init.lua) はローカルの Leaf プラグインがあるときだけパレットを登録する。[インストール手順](../../README.md#leaf-を左半分に開く)では dotfiles に表示状態を書き込まないようにしている。Pi の `/leaf` にはプラグインは不要。
- [`leaf rex install`](https://github.com/DeepanshuMishraa/leaf/blob/v0.21.0/src/plugin.rs#L14-L44) はプラグインを書き、`init.lua` に読み込み処理を追加して Rex を再読み込みする。ここでは `init.lua` が dotfiles への symlink。`leaf rex links on` は [macOS の Markdown 既定アプリも変更する](https://github.com/DeepanshuMishraa/leaf/blob/v0.21.0/README.md#rex)。どちらも閲覧の前提ではない。
- `leaf agent setup --dry-run` では [Pi の2ツール](https://github.com/DeepanshuMishraa/leaf/blob/v0.21.0/integrations/pi/leaf-margin.ts)だけでなく、Claude Code の `ExitPlanMode` など他の CLI のフックや共有 Skills も変更対象になった。Pi のツールは `--wait` 方式。使い方を試すだけなら一括導入しなくてよい。
- [0.21.1](https://github.com/DeepanshuMishraa/leaf/releases/tag/v0.21.1) 以降は開いている PR の状態が [Rex のタブとセッション選択画面](https://github.com/DeepanshuMishraa/leaf/pull/164)に出る。一覧・コード差分・終了時には消えるので、PR の継続監視とは用途が違う。UI 案を並べる `leaf design` も追加された。
- 調査時の最新 [0.21.2](https://github.com/DeepanshuMishraa/leaf/releases/tag/v0.21.2) では、[ローカル差分の行で `e`](https://github.com/DeepanshuMishraa/leaf/pull/171) を押すと右にエディターが開く。担当が編集中のファイルは同時に直さない。

検証範囲：実際の Leaf 0.21.0 と模擬 Rex で、非 TTY の `plan`・`review` 各4ケース（通常の宛先、`--wait` 回答、`--wait` 未回答、`--print` 回答）を確認。更新後は隔離した実機の Rex、Pi（模擬モデル）、Leaf 0.21.2 でペインの位置・フォーカス、旧拡張での作業場所の選択、計画・変更レビューの判定表示を確認。GitHub 投稿は未検証。
