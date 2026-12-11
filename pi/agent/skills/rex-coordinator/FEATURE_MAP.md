# Rex Parallel Coordinator — Feature Map

1つの Rex Session 内で、人間は Window 1（コーディネータ）だけと対話しながら、Window 2..N の対話型 Coding CLI を並列統括するための構成と検証マトリクス。

## 1. コンポーネント構成

| ファイル | 役割 | 配置先（`mise.toml`） |
|---|---|---|
| `rex/init.lua` | Rex 設定（`leaf` プラグイン読み込みのみ、`hq` ハーネス廃止） | `~/.config/rex/init.lua` |
| `pi/agent/extensions/questionnaire.ts` | 単一／複数並列の選択式質問カード UI（タブ切替＋自由記述） | `~/.pi/agent/extensions/questionnaire.ts` |
| `pi/agent/extensions/focus.ts` | Thinking 非表示・ツール折りたたみ表示（`/focus`） | `~/.pi/agent/extensions/focus.ts` |
| `pi/agent/skills/rex-coordinator/SKILL.md` | コーディネータ運用規約（起動・監視・意思決定・異常系・回収・再開） | `~/.pi/agent/skills/rex-coordinator/SKILL.md` |
| `pi/agent/skills/rex-coordinator/scripts/rexco.sh` | 状態検知・楽観ロック送信・worktree 冪等管理を行う POSIX `sh` ヘルパー | 同スキル配下 |
| `pi/agent/skills/rex-coordinator/scripts/rexco-watch.sh` | `rexco wait` を繰り返し、対応が必要な状態が出たら出力して終了コード 2 で終わる。Claude Code の PostToolUse hook（`asyncRewake`）から Bash のたびに起動され、状態ディレクトリがあるときだけ監視してコーディネータを自動で呼び戻す。通知済みの状態は繰り返さず、約 55 分で打ち切る | 同スキル配下。hook は `claude/settings.json` |
| `pi/agent/skills/rex-coordinator/scripts/receipt.ts` / `receipt-client.py` | Pi 対話モードでの下書き検査と返信 ID の受領確認 | 同スキル配下 |
| `pi/agent/skills/rex-coordinator/scripts/verify_rexco.sh` | 状態機械・不変条件・境界条件の自動検証スイート | 同スキル配下 |
| `pi/agent/skills/rex-coordinator/scripts/verify_receipt.py` | 隔離した Rex・Pi とダミー入力で送信・受領・下書き保護を検証 | 同スキル配下 |
| `pi/agent/skills/rex-coordinator/scripts/verify_watch.sh` | 監視スクリプトの回帰テスト（32項目）。スタブの `rexco` で、通知・重複抑止・持ち主の判定・取得失敗・TERM・強制終了後のロック・外側消失後の孤児・0件を挟む再利用を検証する | 同スキル配下 |

## 2. UI / UX モデル

```text
[Rex Session = 1 Project]
 ├── Window 1 (常駐): [左: 資料/Diff閲覧 (任意)] | [中央: コーディネータ] | [右: Rex標準サイドバー]
 └── Window 2..N (動的): sub-<task>（通常の対話モード。直接介入可・完了後自動クローズ）
```

- 進捗通知は Rex 標準の Program Status Protocol に委譲し、常駐デーモンや Lua `rex.on` による Push は使わない。
- 状態は Rex の Window、`git worktree`、`.git/rex-coordinator/<task>/` から毎回再構築する（ステートレス再開）。

## 3. コマンドと機能一覧（`rexco.sh`）

| コマンド | 機能 | 主な保護・終了コード |
|---|---|---|
| `spawn [--wt] TASK -- CLI...` | `--focus=false --keep-open` で対話型サブ起動、`brief.md` 生成、`--wt` で worktree 作成／再利用 | 無関係な既存ディレクトリ衝突時は非破壊停止（`1`）、起動直後終了検知（`1`） |
| `status` | 全管理タスク + `FOREIGN` + `ORPHAN_WT` を一覧表示 | 管理外 `sub-*` は読取のみ |
| `wait [SECONDS]` | 要対応タスクが出るかタイムアウト（既定 300 秒）まで待機し `status` を出力 | 人間の入力欄を邪魔しない Pull 待機 |
| `peek TASK [LINES]` | 診断用にサブ画面末尾を表示 | 管理外タスク拒否（`1`） |
| `send TASK REV TEXT...` | 対応 Pi に返信 ID 付きで送信し、同じ ID と本文の受領を確認 | 状態変化・処理中（`3`）、下書き・確認不能（`4`）、受理不明（`5`）、未対応（`6`） |
| `nudge TASK REV` | `UNREPORTED` サブへ `result.md` 書き出しを促す | `send` と同じ保護 |
| `key TASK REV KEY...` | `BLOCKED` サブへ承認／拒否キー送信 | `BLOCKED` 以外・`REV` 不一致は `STALE`（`3`） |
| `interrupt TASK` | `WORKING` / `BLOCKED` / `STARTING` に `escape` 送信 | 非稼働時は拒否（`1`） |
| `finish [--merge\|--discard] [--abort] TASK` | Window クローズ・worktree 削除・ブランチ整理・状態削除 | `DIRTY`（`7`）、`MERGE_FAILED`（`8`）時は何も消さず停止 |

## 4. 状態機械（State Machine）

| 状態 | 判定条件 | 次のアクション |
|---|---|---|
| `STARTING` | `process.child` あり・`result.md` なし・起動 30 秒未満 | 待つ |
| `WORKING` | `program_status.state == working`（または通知なし稼働中） | 待つ |
| `BLOCKED` | `program_status.state == blocked` | `questionnaire` で承認確認 → `rexco key` |
| `NEEDS_DECISION` | アイドル・`result.md` 1行目が `NEEDS_DECISION`、または受理不明の判断を保全中 | 受理不明でなければ `questionnaire` で回答回収 → `rexco send`。受理不明なら人間に報告し再送しない |
| `DONE` | アイドル／終了／Window なし・`result.md` 1行目が `DONE` | 要約回収 → `rexco finish` |
| `UNREPORTED` | アイドルで `result.md` なし（30 秒超）／1行目不正／`updated_at` のみ進行 | `rexco peek` → `rexco nudge` または人間へ報告 |
| `EXITED` | `process.child` なし・`result.md` が `DONE` 以外 | `rexco peek` → 再起動または報告 |
| `GONE` | Window なし・`result.md` が `DONE` 以外 | 報告・必要なら再起動または `finish` |
| `FOREIGN` | 状態ディレクトリのない `sub-*` Window | 操作しない |
| `ORPHAN_WT` | 状態ディレクトリのない `rex/*` worktree | 人間確認後 `rexco finish` |

## 5. 形式検証マトリクス（`verify_rexco.sh`）

| 不変条件 | 検証内容 | 項目数 |
|---|---|---|
| **I-1 入力境界** | 空文字・`-` 始まり・`../`・`/`・大文字（ロケール非依存）・空白・41文字超を全拒否 | 7 |
| **I-2 状態写像** | 全 10 状態 + `FOREIGN` + `ORPHAN_WT` + 直接介入時の `seen` 進行検知 + 管理外拒否 + 孤児回収 | 16 |
| **I-3 競合回避** | `send` の `STALE(3)`・未対応（`6`）・中断時の判断保持と `key` の `BLOCKED` 制約 | 12 |
| **I-4 worktree 安全性** | `.worktrees` 自動作成、未完了 `finish` 拒否、`DIRTY(7)`・`MERGE_FAILED(8)` 時の完全非破壊、`--merge`・`--discard` 後のゼロ残留、無関係ディレクトリ衝突時の非破壊 | 21 |

実行コマンド:
```sh
pi/agent/skills/rex-coordinator/scripts/verify_rexco.sh
pi/agent/skills/rex-coordinator/scripts/verify_watch.sh
python3 pi/agent/skills/rex-coordinator/scripts/verify_receipt.py
```

## 6. 既知の制約・未実測範囲

- `codex` は Rex の `program_status` 通知を出さないため、権限待ちや停止検知の対象外（検証済み対象は `pi` と `claude`）。
- `pi` と `--wt` の組み合わせはモック検証済みだが、実 Rex セッションでの通し確認は未実測（`claude` + `--wt` と `pi` 読み取りは実機通し確認済み）。
- 受領対応は新規 `spawn` の Pi 対話モードのみ。Claude・未導入 Pi・その他の CLI の `send` / `nudge` は入力せず非ゼロ。Pi のカスタムエディタや入力状態を確定できない場合も送信しない。
- Pi の端末入力を一度でも検知した後は、その起動中は入力欄が空でも自動送信を拒否する。人間が直接介入した後の競合を避けるための制限。受理不明時は人間が配送の扱いを決める。
