# Pi で機能の実装から PR の修正までを任せる

普段は親の Pi だけを操作し、必要なときだけ Rex で担当の作業を見る。
この用途では、導入済みの `pi-subagents@0.90.0` で手順を組み、GitHub の状態確認だけを別に考えるのが最小の案になる。
実装を終えた子と PR を直す子が同じプロセスである必要はない。
引き継ぐのは依頼の目的、対象リポジトリ、PR の URL、対象ブランチ、作業場所、判断の記録である。

## 導入済みの機能

- [Scripted workflows](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/docs/workflows.md#scripted-workflows)。`runs.run` で順番に実行し、`runs.all` で独立した処理を並列に実行する。JS ファイルに保存でき、結果に応じて次のステップを選べる。
- [Parallel sequential lanes](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/docs/workflows.md#parallel-sequential-lanes)。`runs.lanes` なら API と Web を並行して進めつつ、それぞれでは実装の後にレビューする。一方が失敗しても、独立した他方は続く。両方の結果が必要な結合テストは、その後に別途実行する。
- [Missions and schedules](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/docs/missions.md)。Mission に実行履歴、判断、PR へのリンクを残せる。記録するだけでは CI 監視もマージも行わない。定期実行の `quiet: true` は成功時に親のターンを起動しないが、結果は表示される。スケジューラーは常駐サービスではない。
- [Typed steps](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/docs/workflows.md#typed-post-run-checks-and-typed-steps)。ローカルのコマンドを `external-cli` の子として登録できる。GitHub の状態確認をこのコマンドで行い、差がある場合だけ AI に修正を任せる案なら、定期確認そのものにモデルは不要。任意の JS ワークフローから直接 `gh` を実行できるわけではない。

## Rex で見える子と通常の子の違い

[ローカルタブ起動](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/docs/agents.md#running-a-pi-child-in-a-new-tab-on-this-machine-rex-or-herdr)では、Workflow の `runs.run` に `machine: "local"` を指定すると、親と同じ Rex セッションの背面タブに Pi が開く。
通常完了ならタブが残るが、親からその実行を `resume` できるわけではない。
この方式は新規コンテキストの Pi 専用で、子からの再委任もできない。
[起動時の検証](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/src/runs/shared/herdr-machine.ts#L287-L304)で `machine` と管理対象の `worktree: true` の併用を拒否する。

長く使うブランチでは、先に専用の Git worktree を作り、そのパスを `cwd` に渡す案がある。
通常の子を使う場合でも、[自動管理の worktree](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/docs/workflows.md#worktree-isolation) は実行後に片付けられる場合がある。
既存の [rexco](../agent/skills/rexco/scripts/rexco.sh#L216) は `--wt` の子に push を禁止しているため、そのまま PR 修正担当にはできない。

## 用途別の拡張候補

| 拡張 | 利用できる機能 | この用途での注意点 |
|---|---|---|
| [pi-subagentura 4.6.0](https://github.com/lmn451/pi-subagentura/blob/db2b6bfe762af29bf313f34bcf6cac83aa8f5e1c/README.md) | [Rex 対応](https://github.com/lmn451/pi-subagentura/blob/db2b6bfe762af29bf313f34bcf6cac83aa8f5e1c/docs/rex-multiplexer.md)。対話可能な子と `/workflow-tree` での進捗表示 | Workflow は親のセッションに属し、reload や終了でキャンセルされる。単独の対話型の子とは寿命が異なる |
| [pi-extensible-workflows 6.4.0](https://github.com/vekexasia/pi-extensible-workflows) | `pipeline`、`checkpoint`、`withWorktree`、`reviewLoop` | 明示的な承認や途中再開が必要な場合の代替。既存の実行基盤と重複する |
| [pi-crew 0.11.59](https://github.com/baphuongna/pi-crew/tree/b0a2d512707d2a70e0df2626646afc1324f42472) | フェーズ内の並行実行、worktree 分離、再試行、進捗の永続化 | `.crew/` で状態を別管理する |
| [pi-loop 0.8.6](https://github.com/trvon/pi-loop/tree/f2156c861360bd76f02f0bfcc9786be2e75ddeab) | 時刻、イベント、外部コマンドの結果による再起動 | Pi が稼働中の仕組み。常駐サービスではない |
| [pi-prs 0.7.1](https://github.com/mavam/pi-prs/tree/8c876ae4ea45f42929d5637974ad776bd67b968d) | `/pr watch` で未解決の指摘や CI 失敗を検知。`--babysit` で対応手順を渡す | 監視を始めた会話に本文とログ抜粋を届ける。親で動かすと他の仕事に混ざる |
| [Agent PR Alerts 0.2.0](https://www.npmjs.com/package/@rwjblue/pi-agent-pr-alerts/v/0.2.0) | 保存した会話で PR 作成を検出し、監視を開始する | 別途 CLI が必要。会話を再度開いた際の未読分だけでは自動実行しない |
| [PR Monitor 0.10.0](https://github.com/sesori-ai/pr-monitor-plugin/tree/2ac605edb93916b4cb11e69df06873e8ff77e951) | コメント本文を引用せずに、CI、指摘、競合などを開始元へ通知 | GitHub の `agent-ready` ラベルも操作する。独自の ready 判定を GitHub の必須承認の代用にしない |

## 最小の検証案

1. 親で手順を管理し、あらかじめ分けた作業場所で API と Web の担当を動かす。通常の子と Rex タブの子を比較する。
2. 実装を終えて PR を作成したら、PR の URL と作業場所を記録する。後から届いた指摘は別の短い修正 Workflow に渡し、同一 PR への同時書き込みを避ける。
3. 新しい指摘と最新コミットの CI 失敗だけで修正を開始する。返信済みの指摘は二重処理しない。承認待ちは表示だけにし、人間の判断が必要な場合か、[GitHub のマージ要件](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches)を満たした場合にだけ通知する。マージは人が行う。

端末は Pi 1.10.0、Rex 1.0.1。導入済みの `agents.md`、`workflows.md`、`missions.md` は上記コミットと一致した。
API と Web に各2ステップを置いた例は `action: "validate"` の静的検証を通過したが、起動数は静的に確定できないという警告が出た。
今回の調査ではタブ起動、子の実行、実 PR への操作、他拡張のインストールや併用テストはしていない。
