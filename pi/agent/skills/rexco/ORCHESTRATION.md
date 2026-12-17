# Rex のオーケストレーション設計

Rex コーディネータの改善対象は、サブの能力そのものではなく、親が分担・判断・成果の受け入れを担う手順である。
親がユーザーとの窓口を持ち、サブは独立した担当内で進め方を具体化する。
人間は必要に応じてサブの Window に直接介入できる。

## 何を改善するか

| 捉え方 | 見分け方 |
|---|---|
| 監督型オーケストレーション | 親が担当を割り振り、状態と報告を見て次の操作を決める。`rexco.sh` の `spawn`・`status`・`finish` がその操作を支える。今回の対象。 |
| DAG スケジューリング | 依存を機械に宣言し、先行タスクの完了を条件に後続が自動起動する。Rex コーディネータの現行契約にはない。 |
| メッセージ配送 | 課題が「研究・実装をどう分担するか」でなく「回答を受け取ったか」なら、Pi の `receipt.ts` と `receipt-client.py` の問題。今回、配送自体は変更しない。 |

## 設計に効く用語

上から順に、Rex の使い方や設計を変える度合いが大きい。
外部システムは設計上の比較対象であり、Rex が同じ機能や保証を持つことを意味しない。

| 用語 | 意味と比較対象 | Rex で指示できること |
|---|---|---|
| 監督型委譲（agents as tools） | 親が会話を持ったまま専門家に限定した仕事を任せる。[OpenAI Agents SDK](https://openai.github.io/openai-agents-python/multi_agent/) | 目的・担当・対象外・完了条件を親が指定し、成果は親が受け入れる。 |
| 依存 DAG | タスクを先行・後続の依存関係で結び、依存のないものを並行実行する。[Argo Workflows](https://argo-workflows.readthedocs.io/en/latest/walk-through/dag/) | 未確定な成果を待つタスクは後に回し、独立したタスクだけ同時に起動する。 |
| 承認ゲート（approval gate） | 指定操作を人間が承認するまで止める。[GitHub Actions の必須承認者](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments) | `BLOCKED` のツール承認と `NEEDS_DECISION` の方針判断を別の経路で扱う。 |
| 楽観的並行制御 | 読み取った版と現在の版が一致するときだけ操作する。[Kubernetes の `resourceVersion`](https://kubernetes.io/docs/reference/using-api/api-concepts/#resource-versions) | 質問を読んだときの `rev` を使い、古ければ `status` を取り直す。 |
| 受領確認（acknowledgement） | 配送のどの段階まで確認できたかを区別する。[RabbitMQ の confirms と acknowledgements](https://www.rabbitmq.com/docs/confirms) | Pi の返信 ID と本文の確認を、モデルの理解や作業完了と区別する。 |
| 冪等リトライ | 同じ要求を再実行しても副作用が重複しないことを契約にする。[AWS Builders’ Library](https://aws.amazon.com/builders-library/making-retries-safe-with-idempotent-APIs/) | Rex の返信 ID にその保証を仮定せず、受理不明の返信を再送しない。 |
| 作業ツリーの分離 | 同じリポジトリから複数のチェックアウトを別ディレクトリで扱う。[Git worktree](https://git-scm.com/docs/git-worktree) | 編集タスクごとに `--wt` を使い、親の未コミット変更を前提にしない。 |
| 現況照合（reconciliation） | 期待する状態と観測した状態を突き合わせて、次の操作を決める。[Kubernetes Controller](https://kubernetes.io/docs/concepts/architecture/controller/) | 再開時は記憶を復元するのでなく `status` で現在の Window・保存状態・worktree を確認する。 |
| 会話の移譲（handoff） | 会話を続ける役目を別のエージェントに渡す。[OpenAI Agents SDK の handoffs](https://openai.github.io/openai-agents-python/handoffs/) | サブへの依頼の引き継ぎと、ユーザー窓口をサブに移すことを混同しない。 |

### 隣接分野から何を借りるか

- **CI・ワークフロー:** 依存 DAG と承認ゲートを借りる。Rex に依存スケジューラはなく、並列化の可否は親が判断する。
- **インフラ制御:** 現況照合と楽観的並行制御を借りる。`status` は観測であり、自動で望ましい状態に収束させる常駐コントローラではない。
- **メッセージ配送:** 受領と処理完了を分け、確認を失った場合は再送の安全性を問う。Rex は専用ブローカーではなく、対話端末への入力に冪等性を仮定しない。

見落としやすいのは、**親の通知経路とサブの返信経路が別**なこと、**状態欄の `DONE` と成果の受け入れが別**なこと、**受理不明なら状態欄より保全を優先**すること。

## 研いだ改善依頼

> 親がユーザーとの窓口を持つ監督型オーケストレータとして、Rex の操作手順を整理する。依存のない作業だけを並列化し、各サブに担当・対象外・完了条件を渡す。担当内の具体化はサブが行い、境界が変わる場合だけ親に戻す。`brief.md` の生成、状態の判定順、返信と監視の実装を一次資料にし、実行コードや権限は変えない。
>
> 運用手順を一箇所に残す案と、例外対応を参照文書に分ける案を、独立タスクの回収・Claude の判断待ち・Pi の受理不明で比較する。該当状態から次の操作を選べ、安全条件を読み飛ばしにくい案を採る。

## 採用した配置

[SKILL.md](SKILL.md) で状態別の操作まで完結させ、[FEATURE_MAP.md](FEATURE_MAP.md) には状態の判定根拠・監視実装・検証範囲を置く。
例外対応を別紙に出す案は正常系を短くできるが、判断を誤ったときの影響が大きい二つのケースで参照が増えるため採らない。

引き継ぎの自動化では着手前の指示だけを `rexco spawn` の `brief.md` 生成に移した。
親が決めるタスク固有の依頼は `task.md` に保存し、依存の自動解決や成果の自動受け入れは追加しない。

| 文書をたどるケース | 到達すべき操作 |
|---|---|
| 独立した調査と編集が `DONE` | 編集だけを `--wt` で起動済み。親が報告と差分を確認し、worktree の扱いを人間に聞いてから片付ける。 |
| Claude サブが `NEEDS_DECISION` | 親が人間に聞き、対象 Window への入力を依頼する。`send` や `key` で代用しない。 |
| Pi の返信が受理不明 | `DONE` を含め、状態別の操作より先に保留。再質問・再送・再起動・回収をせず、保存された報告と現況を人間に示す。 |
