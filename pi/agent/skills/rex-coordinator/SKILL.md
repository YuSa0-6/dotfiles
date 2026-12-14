---
name: rex-coordinator
description: Rex の1セッション内で、対話型 Coding CLI（Pi / Claude Code / Devin CLI）を別 Window のサブタスクとして並列起動し、状態監視・人間への判断確認・完了回収・worktree の片付けまでを統括する。ユーザーが別 Window への委任や独立タスクの並列実行を頼んだとき、または sub-* Window や rex/* worktree に残ったタスクの確認・再開・片付けを頼んだときに使う。Rex の外（REX_BLOCK が未設定）や、自分で直接やれば済む単発の小さな作業には使わない。
---

# Rex Parallel Coordinator

コーディネータはタスクの分担・人間への判断確認・成果の受け入れを担う。サブは最大5件程度を目安に別 Window の対話型 CLI で動き、担当範囲内で自走する。人間は必要に応じてサブ Window に直接書き込める。

操作はすべて同梱スクリプトで行う。以下の `rexco` は、この SKILL.md と同じディレクトリにある `scripts/rexco.sh` の絶対パスに読み替え、プロジェクトのディレクトリで実行する。

サブへの入力と片付けは `rexco` の保護を通す。`rex send`、`rex window close`、`git worktree remove` で代用しない。監視には `rexco wait` または同梱の Claude Code hook を使う。常駐プロセスや Rex のイベント購読は追加しない。

ユーザーの判断・承認や手動対応が必要なら、通常の返答だけで待たず、親の質問ツールを使う。対象タスク、待っている理由、選択肢または必要な操作を示し、回答や対応完了の確認を受けてから進む。質問ツールが使えない環境に限り、通常の返答で尋ねる。

## 1. 分担と起動

担当同士が互いの未確定な成果を待たずに完了できるときだけ並列化する。前提となる成果があるなら先に回収してから後続を起動する。同じ箇所を直す作業は一人にまとめるか、順に進める。

依頼内容は標準入力で渡す。CLI のコマンドラインにプロンプトは書かない（`rexco` が末尾に付ける）。Pi は起動引数の依頼を自動で処理し、`send` と `nudge` は入力欄を経由しない。確定用の Enter や Cmd+Enter は送らない。

新規タスクの依頼文は次のひな形を埋めて渡す。コーディネータが目的と担当の境界を決める。サブが着手前に担当内の進め方を具体化し（sharpen）、境界が変わる場合は `NEEDS_DECISION` で返す指示は、`rexco` が CLI にかかわらず付ける。追加のスキル起動は不要。

```text
目的: <ユーザーが得たい結果>
担当範囲: <このサブが扱う対象>
対象外: <触らない範囲、他のサブの担当>
完了条件: <成果物と確認すべき結果>
```

```sh
# 調査・読み取りだけのタスク: 現在のディレクトリで起動
rexco spawn <task> -- pi --no-session --thinking low <<'EOF'
<上のひな形を埋めた依頼文>
EOF

# ファイルを編集するタスク: 必ず --wt（専用 worktree で起動）
# claude は既定モデル設定の影響を避けるため、必要に応じて --model を明示する
rexco spawn --wt <task> -- claude --model sonnet --effort low <<'EOF'
<上のひな形を埋めた依頼文>
EOF
```

- Devin CLI で読み取りタスクを起動する場合は `rexco spawn <task> -- devin --` に依頼文を標準入力で渡す。末尾の `--` は `rexco` が付ける依頼プロンプトの区切り。対話モードを維持するため `--print` は付けない。
- `<task>` は英小文字・数字・ハイフンの短い名前で、リポジトリ内で一意にする。Window `sub-<task>`、ブランチ `rex/<task>`、worktree `../.worktrees/<repo>-<task>`、状態 `.git/rex-coordinator/<task>/` がこの名前で対応づく。
- 新規 worktree は HEAD から作る。親の未コミット・未追跡の変更は見えないので、必要な前提は確定済みのコミットや依頼文で渡す。
- `--wt` は同名のブランチや worktree が残っていれば再利用し、現在の HEAD には更新しない。同じパスに無関係なディレクトリがあると停止するので、人間に確認する。
- 作業場所・着手前の確認・報告規約は `rexco` が `brief.md` に付ける。標準入力にはタスク固有の依頼だけを書く。

## 2. 監視

```sh
rexco wait      # 対応が必要なタスクが出るか 300 秒経つまで待ち、全タスクの状態を表示
rexco status    # 待たずに表示
```

各タスクは `== <task>  <状態>  rev=<REV>  (<詳細>)` で始まり、`|` で始まる行がサブの報告本文。全タスクが作業中なら `rexco wait` に戻る。状態監視は Pi、Claude Code、Devin CLI で確認済み。Codex の権限待ちや停止は検知できない。CLI ごとの検証範囲は [FEATURE_MAP.md](FEATURE_MAP.md) を参照する。

Claude Code の親は、設定済みの hook から対応が必要な状態で呼び戻される。通知は回収や送信を行わない。通知を読んで下表に従う。監視が打ち切られたら `rexco status` で確認し、作業中のタスクがあれば `rexco wait` を再開する。Claude Code で hook が使えない場合は Bash の `run_in_background: true` でも `rexco wait` を実行できる。Pi の親はターン内で `rexco wait` を使う。

**受理不明を先に判定する。** 状態欄が `NEEDS_DECISION` や `DONE` でも、詳細に「受理不明」とあれば下表に進まず、[受理不明の手順](#受理不明)に従う。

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

1. 受理不明を除いた `NEEDS_DECISION` を集め、親の質問ツールでまとめて聞く。Pi で `questionnaire` が使えるなら、1回の呼び出しでタスク名を `label` にし、報告本文の選択肢を提示する。
2. 自動返信は、この版の `spawn` で受領経路が用意された Pi の対話モードだけに行う。質問を読んだときの `rev` を付けて1行で送る。Claude Code や Devin CLI など未対応の場合は、回答を対象 Window に入力するよう人間に依頼する。
   ```sh
   rexco send <task> <rev> "回答: <選んだ選択肢と補足>"
   ```
3. 成功は Pi が同じ返信 ID と本文を受け取ったことだけを示す。`rexco wait` に戻り、新たな質問があれば集め直す。

`send` と `nudge` の終了コード 3（状態変化・処理中）、4（下書き・入力状態不明）、6（受領経路なし）は入力していない。`rexco status` を取り直し、勝手に再送しない。人間が Pi に直接入力した後は、その起動中の自動送信を再開せず、人間に対応を依頼する。

### 受理不明

`send` / `nudge` が終了コード 5 を返すか、`status` の詳細に「受理不明」が出たら、次の通知を待たずに保留する。再質問・再送・再起動・完了回収は行わない。`status` と、Window があれば `peek` を確認し、受領前に止まったか受領確認だけが失われたか判別できないことを人間に伝え、扱いを決めてもらう。元の報告は `pending/result.md` に保全されている場合がある。`finish --abort` は保全記録も消すため、人間の明示的な判断なしに実行しない。

## 4. 異常系

- **BLOCKED**: 承認を求められている操作を人間に見せる。承認なら `rexco key <task> <rev> enter`、拒否なら `rexco key <task> <rev> escape`。人間の回答なしに承認しない。`key` を判断回答の代用にしない。
- **UNREPORTED**: `rexco peek <task>` で画面を確認する。質問や完了報告が画面にだけ出ているなら、対応 Pi に `rexco nudge <task> <rev>` を1回送れる。送信結果は3章に従う。未対応、または報告が出ないままなら、画面の内容を人間に伝えて指示を仰ぐ。
- **EXITED / GONE**: EXITED は `rexco peek <task>` で最後の画面を確認する。続けるなら標準入力を空にして元の依頼を再利用する。CLI と `--wt` は明示し直す。2回続けて落ちたら人間に報告する。
  ```sh
  rexco spawn [--wt] <task> -- <cli...> </dev/null
  ```
- **WORKING のまま進まない**（目安 15 分）: `rexco peek <task>` で確認し、待つ・中断・中止を人間に聞く。中断は `rexco interrupt <task>` の後に `rexco status` を取り直す。中止は `rexco finish --abort <task>`。

## 5. 完了回収

受理不明でない `DONE` は、報告と成果物を依頼の完了条件に照らしてから回収する。編集タスクは差分と報告された検証結果も確認する。

- `--wt` なしのタスク: `rexco finish <task>`
- `--wt` ありのタスク: 変更の扱いを人間に確認してから片付ける。

  | 人間の選択 | コマンド |
  |---|---|
  | 現ブランチへマージ | `rexco finish --merge <task>` |
  | ブランチを残す | `rexco finish <task>`（未マージのコミットがなければブランチも消える） |
  | 破棄 | `rexco finish --discard <task>`（worktree とブランチを強制削除。人間が選んだときだけ） |

- 終了コード 7（DIRTY）は未コミットの変更が残っている。8（MERGE_FAILED）はマージできない。どちらも片付けは行われていない。状態を取り直し、対応 Pi が入力待ちなら3章の送信手順で修正を依頼する。そうでなければ人間に扱いを確認する。
- 全タスクを片付けたら、各タスクの要約をまとめて人間に報告する。

## 6. 再開

起動直後、コンパクション後、人間に状況を聞かれたときは、記憶に頼らずまず `rexco status` を実行する。依頼内容はタスクの状態ディレクトリの `task.md` に残っている。

状態の判定根拠、監視 hook の挙動、回帰テストを調べるときは [FEATURE_MAP.md](FEATURE_MAP.md) を読む。
