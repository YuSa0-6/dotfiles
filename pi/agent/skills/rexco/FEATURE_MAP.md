# Rex Parallel Coordinator — Feature Map

Rex セッション内で対話型 Coding CLI を並列に動かすための構成と検証範囲。状態を見て次に何をするかは [SKILL.md](SKILL.md)、設計前提と調査結果は [ORCHESTRATION.md](ORCHESTRATION.md) を参照する。

## 1. コンポーネント構成

| ファイル | 役割 | 配置先（`mise.toml`） |
|---|---|---|
| `rex/init.lua` | Rex 設定（`leaf` プラグイン読み込みのみ、`hq` ハーネス廃止） | `~/.config/rex/init.lua` |
| `pi/agent/settings.json` | `npm:pi-ask-user` の質問ツール `ask_user`（既定は中央のモーダル） | `~/.pi/agent/settings.json` |
| `pi/agent/extensions/focus.ts` | Thinking 非表示・ツール折りたたみ表示（`/focus`） | `~/.pi/agent/extensions/focus.ts` |
| `pi/agent/extensions/rexco/` | Pi の会話ブランチごとの `watch_rexco` と `/leaf` | `~/.pi/agent/extensions/rexco/` |
| `pi/agent/skills/rexco/SKILL.md` | コーディネータ運用規約（起動・監視・意思決定・異常系・回収・再開） | `~/.pi/agent/skills/rexco/SKILL.md` |
| `pi/agent/skills/rexco/scripts/rexco.sh` | 状態検知・楽観ロック送信・worktree 冪等管理を行う POSIX `sh` ヘルパー | 同スキル配下 |
| `pi/agent/skills/rexco/scripts/rexco-watch.sh` | Claude Code の親を呼び戻す監視 hook | 同スキル配下。hook は `claude/settings.json` |
| `pi/agent/skills/rexco/scripts/receipt.ts` / `receipt-client.py` | Pi 対話モードでの下書き検査と返信 ID の受領確認 | 同スキル配下 |
| `pi/agent/skills/rexco/scripts/verify_rexco.sh` | 状態機械・不変条件・境界条件の自動検証スイート | 同スキル配下 |
| `pi/agent/skills/rexco/scripts/verify_receipt.py` | 隔離した Rex・Pi とダミー入力で送信・受領・下書き保護を検証 | 同スキル配下 |
| `pi/agent/skills/rexco/scripts/verify_watch.sh` | 監視スクリプトの回帰テスト（32項目）。スタブの `rexco` で、通知・重複抑止・持ち主の判定・取得失敗・TERM・強制終了後のロック・外側消失後の孤児・0件を挟む再利用を検証する | 同スキル配下 |

## 2. UI / UX モデル

```text
[Rex Session = 1 Project]
 ├── Window 1 (常駐): [左: 資料/Diff閲覧 (任意)] | [中央: コーディネータ] | [右: Rex標準サイドバー]
 └── Window 2..N (動的): sub-<task>（通常の対話モード。人間の直接介入可。回収時に親が finish）
```

- `rexco status` は Rex の Window・Program Status Protocol、Git の worktree、保存済みの依頼・報告・受領状態を突き合わせる。状態の保存先は既定で Git 共通ディレクトリの `rex-coordinator/<task>/`、Git 管理外では `.rex-coordinator/<task>/`。`REXCO_STATE` で上書きできる。

### Pi の自動通知

`watch_rexco` の登録を Pi のセッションに保存する。再開と `/reload`、`/tree` では現在の会話ブランチから登録と通知済みの状態を読み直す。`observe` で起動元と担当を確認し、通常の進捗・完了ではモデルを起動しない。実行中・質問中・下書き中は保留し、送信直前にも再確認する。`/leaf` の候補は完了後も `finish` まで検証する。

### Claude Code の呼び戻し

- `claude/settings.json` の Bash 用 PostToolUse hook（`async` + `asyncRewake`）が `rexco-watch.sh` を起動する。タスクがなければ終了し、Rex のペインが分かる場合はメタデータからサブ自身や別のコーディネータを除外する。
- 状態ディレクトリ単位で `lockf` または `flock` を使う。どちらもなければロックなしで動き、重複して呼び戻すことがある。ロックがある場合、外側プロセスだけが通知を確定するため、孤児になった監視は通知を消費しない。
- `rexco wait` を繰り返し、要対応の状態を検出すると出力して終了コード 2 で親を呼び戻す。通知済みの識別にはタスク名・状態・`rev` を使い、詳細欄だけの変化では通知しない。タスクがゼロになれば通知履歴を捨てる。
- 状態取得の失敗が規定回数続いた場合や、既定約55分で打ち切る場合も、理由を出力して終了コード 2 で呼び戻す。通知はタスクの回収や返信を実行しない。

## 3. コマンドと機能一覧（`rexco.sh`）

| コマンド | 機能 | 主な保護・終了コード |
|---|---|---|
| `spawn [--wt] TASK -- CLI...` | 保存した依頼 `task.md` に作業場所・着手前の確認・報告規約を添えて `brief.md` を生成し、対話型サブへ渡す。`--wt` で worktree 作成／再利用 | 空の標準入力で再起動するときも `task.md` から再生成する。無関係な既存ディレクトリ衝突・起動直後終了は停止（`1`） |
| `observe TASK BLOCK` | 状態と rev のみ返す。受理不明を優先し `seen` は更新しない | 起動元ディレクトリ・親ブロック・担当ブロックの不一致は `4` |
| `worktree TASK BLOCK` | `/leaf` 用。登録時の実体と Git の所属・ブランチを再確認 | 未回収の `--wt` だけを返す |
| `status` | 全管理タスク + `FOREIGN` + `ORPHAN_WT` を一覧表示 | 管理外 `sub-*` は読取のみ |
| `wait [SECONDS]` | 要対応タスクが出るかタイムアウト（既定 300 秒）まで待機し `status` を出力 | 人間の入力欄を邪魔しない Pull 待機 |
| `peek TASK [LINES]` | 診断用にサブ画面末尾を表示 | 管理外タスク拒否（`1`） |
| `send TASK REV TEXT...` | 対応 Pi に返信 ID 付きで送信し、同じ ID と本文の受領を確認 | 状態変化・処理中（`3`）、下書き・確認不能（`4`）、受理不明（`5`）、未対応（`6`） |
| `nudge TASK REV` | `UNREPORTED` サブへ `result.md` 書き出しを促す | `send` と同じ保護 |
| `key TASK REV KEY...` | `BLOCKED` サブへ承認／拒否キー送信 | `BLOCKED` 以外・`REV` 不一致は `STALE`（`3`） |
| `interrupt TASK` | `WORKING` / `BLOCKED` / `STARTING` に `escape` 送信 | 非稼働時は拒否（`1`） |
| `finish [--merge\|--discard] [--abort] TASK` | Window クローズ・worktree 削除・ブランチ整理・状態削除 | `DIRTY`（`7`）、`MERGE_FAILED`（`8`）時は何も消さず停止 |

## 4. 状態機械（State Machine）

`pending/` の有無を最初に調べる。存在する場合は表示状態を保全した内容から復元し、詳細に「受理不明」を出す。`DONE` も例外ではない。`status` は報告の表示に `pending/result.md` を優先し、必要に応じて `result.prev` を使う。

| 状態 | `pending/` がない場合の判定条件 |
|---|---|
| `STARTING` | 稼働中、`working` / `blocked` の通知なし、報告の先頭行なし、起動から30秒未満 |
| `WORKING` | `program_status.state == working`、または30秒以上経過しても通知・報告なし |
| `BLOCKED` | `program_status.state == blocked` |
| `NEEDS_DECISION` | CLI は稼働中だが `working` / `blocked` ではなく、現行の報告の先頭行が `NEEDS_DECISION` |
| `DONE` | 現行の報告の先頭行が `DONE` で `working` / `blocked` ではない。CLI 終了時や Window 消失時にも報告から判定 |
| `UNREPORTED` | 停止中で報告なし（起動から30秒以上）／報告の先頭行が不正／報告が更新されず `updated_at` だけ進行 |
| `EXITED` | `process.child` なし、報告の先頭行が `DONE` 以外 |
| `GONE` | Window なし、報告の先頭行が `DONE` 以外 |
| `FOREIGN` | 管理タスクのブロックを含まない `sub-*` Window |
| `ORPHAN_WT` | 状態ディレクトリのない `rex/*` worktree |

## 5. 形式検証マトリクス（`verify_rexco.sh`）

| 不変条件 | 検証内容 | 項目数 |
|---|---|---|
| **I-1 入力境界** | 空文字・`-` 始まり・`../`・`/`・大文字（ロケール非依存）・空白・41文字超を全拒否 | 7 |
| **I-2 状態写像** | 全 10 状態 + `FOREIGN` + `ORPHAN_WT` + 直接介入時の `seen` 進行検知 + 管理外拒否 + 孤児回収 | 16 |
| **I-3 競合回避** | `send` の `STALE(3)`・未対応（`6`）・中断時の判断保持と `key` の `BLOCKED` 制約 | 12 |
| **I-4 worktree 安全性** | `.worktrees` 自動作成、未完了 `finish` 拒否、`DIRTY(7)`・`MERGE_FAILED(8)` 時の完全非破壊、`--merge`・`--discard` 後のゼロ残留、無関係ディレクトリ衝突時の非破壊 | 21 |
| **I-5 サブへの引き継ぎ** | Pi・Claude の `spawn` に着手前の確認を含め、空入力の再起動でも重複させない。依頼の原文は保持 | 12 |

実行コマンド:
```sh
pi/agent/skills/rexco/scripts/verify_rexco.sh
pi/agent/skills/rexco/scripts/verify_watch.sh
python3 pi/agent/skills/rexco/scripts/verify_receipt.py
```

## 6. 既知の制約・未実測範囲

- Devin CLI 3000.16.16 を `rexco spawn` で2つの Rex Window に直接起動し、同時に `WORKING` になることを確認した。両方で報告ファイルの書き込み許可待ちを `BLOCKED` として検知し、承認後の `DONE`、対話入力待ちへの復帰、`finish` による回収まで確認した。2ターン目と `--wt` は未検証。自動返信は Pi のみ対応。
- `codex` は Rex の `program_status` 通知を出さないため、権限待ちや停止検知の対象外。
- `pi` と `--wt` の組み合わせはモック検証済みだが、実 Rex セッションでの通し確認は未実測（`claude` + `--wt` と `pi` 読み取りは実機通し確認済み）。
- Pi のカスタムエディタなど、入力状態を確定できない場合の自動送信は未対応。対応するサブと失敗時の手順は [SKILL.md の意思決定](SKILL.md#3-意思決定) を参照する。
