---
name: rex-coordinator
description: Rex の1セッション内で、対話型 Coding CLI（pi / claude）を別 Window のサブタスクとして並列起動し、状態監視・人間への判断確認・完了回収・worktree の片付けまでを統括する。ユーザーが「並列で進めて」「サブに振って」「別 Window の pi / claude に任せて」と頼んだとき、互いに独立した複数タスクを同時に進めたいとき、または sub-* Window や rex/* worktree が残っていて進行中タスクの確認・再開・片付けを頼まれたときに使う。Rex の外（REX_BLOCK が未設定）や、自分で直接やれば済む単発の小さな作業には使わない。
---

# Rex Parallel Coordinator

人間はコーディネータ（この Window）とだけ対話し、裏で最大5件程度のサブタスクを別 Window の対話型 CLI に任せる。サブは通常の対話モードで動くので、人間はいつでもサブ Window に直接書き込める。

操作はすべて同梱スクリプトで行う。以下の `rexco` は、この SKILL.md と同じディレクトリにある `scripts/rexco.sh` の絶対パスに読み替え、プロジェクトのディレクトリで実行する。

- サブへの入力、Window のクローズ、worktree の削除を `rex send` / `rex window close` / `git worktree remove` で直接行わない。人間との競合検査と冪等な片付けは `rexco` の中にある。
- 常駐プロセス、`rex events`、Lua の `rex.on` による Push は使わない。回収は自分のターン内の `rexco wait` で行う。
- 状態監視の対象は pi と claude。codex は状態通知を出さないので、権限待ちや停止を検知できない。
- `send` / `nudge` の自動送信は、この版の `spawn` で起動した Pi の対話モードだけに対応する。受領拡張が未導入の Pi、Claude、その他の CLI では入力せず終了コード 6 を返す。既存の Claude 向け自動 `send` / `nudge` は使えない。対応外のタスクは人間にサブ Window での対応を依頼する。
- Pi の端末入力を一度でも検知した後は、その起動中は入力欄が空でも自動送信を拒否する。人間の直接介入後の競合を避けるため、タスクの扱いを人間に確認する。

## 1. 起動

依頼内容は標準入力で渡す。CLI のコマンドラインにプロンプトは書かない（`rexco` が末尾に付ける）。

```sh
# 調査・読み取りだけのタスク: 現在のディレクトリで起動
rexco spawn <task> -- pi --no-session --thinking low <<'EOF'
<依頼内容: 目的、対象範囲、完了条件>
EOF

# ファイルを編集するタスク: 必ず --wt（専用 worktree で起動）
# claude は既定モデル設定の影響を避けるため、必要に応じて --model を明示する
rexco spawn --wt <task> -- claude --model sonnet --effort low <<'EOF'
<依頼内容>
EOF
```

- `<task>` は英小文字・数字・ハイフンの短い名前で、リポジトリ内で一意にする。Window `sub-<task>`、ブランチ `rex/<task>`、worktree `../.worktrees/<repo>-<task>`、状態 `.git/rex-coordinator/<task>/` がこの名前で対応づく。
- 同名のブランチや worktree が残っていれば `--wt` は再利用する。同じパスに無関係なディレクトリがあると停止するので、人間に確認する。
- worktree は HEAD から作られる。未コミット・未追跡の変更はサブから見えない。必要なら先にコミットするか、依頼内容に書く。
- 報告規約（結果ファイルの書き方、worktree でのコミット）は `rexco` が依頼文に自動で付ける。依頼内容には書かない。

## 2. 監視

```sh
rexco wait      # 対応が必要なタスクが出るか 300 秒経つまで待ち、全タスクの状態を表示
rexco status    # 待たずに表示
```

各タスクは `== <task>  <状態>  rev=<REV>  (<詳細>)` の行で始まり、`|` で始まる行がサブの報告本文。全タスクが作業中のまま返ってきたら、もう一度 `rexco wait` を呼ぶ。詳細が「受理不明」なら、状態が DONE であっても回収・再送せず、3 章の終了コード 5 に従う。

**Claude Code では完了の通知が自動で来る。** `claude/settings.json` の PostToolUse hook（`async` + `asyncRewake`）が、Bash を実行するたびに `scripts/rexco-watch.sh` を起動する。カレントに `rexco` の状態ディレクトリ（`.git/rex-coordinator`）があり、呼び出し元がそのタスクの持ち主（`spawn` したペイン）である間だけ動く。サブ自身や別のコーディネータの Bash では動かない。`spawn` の書き方（変数経由など）には依らない。監視は `rexco wait` を繰り返し、DONE / NEEDS_DECISION / BLOCKED / UNREPORTED / EXITED / GONE のどれかが出た時点で状態を出力して終了コード 2 で終わり、コーディネータが呼び戻される。呼び戻されたら、その出力（`Stop hook blocking error` として届く）を読み、結果をチャットで報告して、3〜5 章の手順に進む。全タスクが作業中のままなら監視は黙って続く。通知済みの（タスク・状態・rev）の組が続いている間は再び起こさない（タスクが一度消えると履歴も消える。DONE が `finish` まで残っても、別のタスクを片付けても、詳細欄が変わっても繰り返さない）。監視は状態ディレクトリごとに1本で、ロックはカーネルが持つ（`lockf`）ので強制終了でも残らない。状態を取得できない失敗が続いたときは、黙って終わらず「監視を止める」旨を出力して呼び戻す。約 55 分で打ち切るときも同様で、その場合は `rexco wait` を `run_in_background: true` で呼び直す。hook が無い環境（自宅の別 Mac など）でも、サブの起動直後に `rexco wait` を `run_in_background: true` で呼べば同じ結果になる。pi にはこの仕組みがないので、人間の次の発話まで完了を拾えない。

| 状態 | 意味 | 対応 |
|---|---|---|
| STARTING / WORKING | 作業中 | 待つ |
| NEEDS_DECISION | 人間への質問がある | 3 章 |
| DONE | 完了した | 5 章 |
| BLOCKED | 権限確認などで止まっている | 4 章 |
| UNREPORTED | 入力待ちだが報告がない | 4 章 |
| EXITED / GONE | CLI が終了した / Window がない | 4 章 |
| FOREIGN | このスキルの管理外の `sub-*` Window | 触らない |
| ORPHAN_WT | 状態のない `rex/*` worktree | 人間に確認してから `rexco finish` |

## 3. 意思決定

1. NEEDS_DECISION のタスクをすべて集め、`questionnaire` ツール1回にまとめて人間に提示する。各質問の `label` はタスク名、選択肢は報告本文のものを使う。
2. 回答ごとに、質問を読んだときの `rev` を付けて1行で送る。
   ```sh
   rexco send <task> <rev> "回答: <選んだ選択肢と補足>"
   ```
3. 成功は Pi が同じ返信 ID と本文を受け取ったことを示す。モデルの理解や作業完了は示さない。終了コード 3 は状態の変化または Pi が処理中、4 は下書きありまたは入力欄の状態が不明で、いずれも送信していない。コード 6 は受領経路がなく、入力していない。人間に状況を伝え、勝手に再送しない。
4. 終了コード 5 は受理不明。受領前に止まった場合と、受け取った後に確認が失われた場合を区別できない。`status` は元の判断を表示し続け、送信と再起動を拒否する。再質問・再送せず、`peek` と結果を人間に見せて扱いを決めてもらう。保全した元の報告はタスク状態ディレクトリの `pending/result.md` にある。`finish --abort` はこの記録も消すため、人間の明示的な判断なしに実行しない。
5. それ以外は `rexco wait` に戻る。回答中に別のサブが NEEDS_DECISION になっていたら、次の `questionnaire` を出す。`status` に「受理不明」とある判断は再質問しない。

## 4. 異常系

- **BLOCKED**: 詳細（承認を求められている操作）を `questionnaire` で人間に見せる。承認なら `rexco key <task> <rev> enter`、拒否なら `rexco key <task> <rev> escape`。人間の回答なしに承認しない。
- **UNREPORTED**: `rexco peek <task>` で画面を確認する。質問や完了報告が画面に出ているだけなら、対応 Pi には `rexco nudge <task> <rev>` を1回送れる。受理不明なら再送せず、対応外なら入力せず、人間に伝える。それでも UNREPORTED なら、画面の内容を人間に伝えて指示を仰ぐ。
- **EXITED / GONE**: EXITED は `rexco peek <task>` で最後の画面を確認する。続けるなら同じ依頼で再起動する（worktree とブランチは引き継がれる）。2回続けて落ちたら人間に報告する。
  ```sh
  rexco spawn [--wt] <task> -- <cli...> </dev/null
  ```
- **WORKING のまま進まない**（目安 15 分）: `rexco peek <task>` で確認し、待つ・中断・中止を人間に聞く。中断は `rexco interrupt <task>`（UNREPORTED になるので `rexco send` で指示する）、中止は `rexco finish --abort <task>`。

## 5. 完了回収

DONE の要約を取り込んだら、すぐ片付ける。

- `--wt` なしのタスク: `rexco finish <task>`
- `--wt` ありのタスク: 変更の扱いを `questionnaire` で確認してから片付ける。

  | 人間の選択 | コマンド |
  |---|---|
  | 現ブランチへマージ | `rexco finish --merge <task>` |
  | ブランチを残す | `rexco finish <task>`（未マージのコミットがなければブランチも消える） |
  | 破棄 | `rexco finish --discard <task>`（worktree とブランチを強制削除。人間が選んだときだけ） |

- 終了コード 7（DIRTY）は未コミットの変更が残っている。8（MERGE_FAILED）はマージできない。どちらも何も消えていない。`rexco send` でサブにコミットや修正を指示するか、人間に扱いを確認する。
- 全タスクを片付けたら、各タスクの要約をまとめて人間に報告する。

## 6. 再開

起動直後、コンパクション後、人間に状況を聞かれたときは、記憶に頼らずまず `rexco status` を実行する。状態は Rex の Window、git の worktree、`.git/rex-coordinator/` から毎回組み立て直される。依頼内容は `.git/rex-coordinator/<task>/task.md` に残っている（git 管理外のディレクトリでは `./.rex-coordinator/`）。
