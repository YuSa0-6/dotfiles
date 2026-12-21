# PR には Architecture と FeatureMap を Artifact で添える

operator は PR を、本文と PR Artifact（`gh pr-artifact`、拡張 `github/gh-pr-artifact`）の図を見て判断する。operator のために作る PR には、次の 2 つを Artifact として必ず公開する。差分を全部読まなくても、何がどこに効き、何がどこまで確かめられたかが分かるようにするため。

## Architecture

- stack-diagram スキルで作る。C4 モデルのうち、その PR の判断に要るレベルを選ぶ。既定はコンテナ図（レベル 2）。新しい外部システムや利用者が増えるときはコンテキスト図（レベル 1）も、1 つのコンテナの中の構造を変えるときはコンポーネント図（レベル 3）を添える。
- PR が触る部分を図の中で分かるようにする（ノードの役割の行か、凡例で「この PR で変わる」と示す）。状態（main / 適用済み / この PR / 別の PR / 計画）も区別する。
- 構成を変えない PR でも、最新の図を載せ、凡例に「この PR で構成の変更なし」と書く。
- PNG を目で確かめてから公開する（stack-diagram の Step 5）。
- 公開: `gh pr-artifact publish <PR> <file>.html#Architecture`。HTML は stack-diagram の出力をそのまま使う（data URI で自己完結している）。

## FeatureMap

利用者から見た機能ごとに、何で確かめ、結果がどうだったかを並べる。形は pstack の feature map（create-verification-skill の references/feature-map-example）にならい、索引と機能ごとの行を持つ。

| 列 | 中身 |
|---|---|
| 機能 / 下位機能 | 利用者の言葉で書く |
| 入口 | URL、画面、コマンドなど、利用者がそこに着く道 |
| 検証の種類 | 形式検証、e2e、単体テスト、見た目の比較、手動 |
| 検証の中身 | 形式検証なら、性質、範囲（境界）、道具。テストならファイルとテスト名 |
| 結果 | PASS / FAIL / 未検証。実行したコマンド、commit SHA、件数 |
| 証拠 | ログ、スクリーンショット、反例へのリンクやパス |

- 形式検証をしていない機能は「未検証（形式）」と書き、理由を添える。反例が出たら、性質を弱めずにそのまま載せる。
- 一度も実行していない検証を PASS と書かない。
- 公開: `gh pr-artifact publish <PR> featuremap.md#FeatureMap`。

## 進め方

- 作るのは PR を作った担当。コーディネーターは、2 つがそろい、中身が差分と実行結果に合っているかを確かめてから、operator にマージの判断を求める。
- この 2 つの Artifact のレビューに限り、Fable（Paseo プロファイル Fable Medium、席は reviewer）に頼んでよい（2026-12-21 operator 許可）。図が実際の構成と合っているか、FeatureMap の PASS が実行結果で裏付けられているかを見てもらう。
- PR 本文の末尾に、2 つの Artifact があることを一文で書く。
