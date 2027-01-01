# dotfiles

[mise](https://mise.jdx.dev/)で管理する設定ファイルです。

管理対象：

- Claude Codeの設定・テーマ・pstackの役割ごとのモデル設定（`rules/pstack-models.md`）・PRに添えるArtifactの決まり（`rules/pr-artifacts.md`）
- piの設定
- Grok CLI（`config.toml`）
- Rex（`init.lua`）
- Paseo（`config.json`のプロバイダー定義・プロファイル・共通の指示。認証情報は除外）
- Zed（`settings.json`・`keymap.json`・`AGENTS.md`。会話履歴・埋め込み・プロンプトは除外）
- Antigravity CLI（agyの`settings.json`。会話履歴・プラグインの状態は除外）
- Zsh
- Neovim
- mise（グローバルのツール設定）
- Git（`config`・`ignore`・push 前の検査のフック）
- Homebrew（`Brewfile`）
- 自作のコマンド（`bin/`。`check-pr-artifacts`は、PRに添えるArtifactが決まりどおりかを調べる）

## miseでセットアップ

[mise](https://mise.jdx.dev/getting-started.html)をインストールし、GitHubからセットアップ内容を確認します。

```sh
mise bootstrap --from https://github.com/YuSa0-6/dotfiles.git --dry-run
```

確認後、設定を取得して適用します。

```sh
mise bootstrap --from https://github.com/YuSa0-6/dotfiles.git
```

Homebrewのパッケージは`brew bundle --file=Brewfile`で入れます。

取得済みのリポジトリでは、次のコマンドで確認・適用できます。

```sh
mise bootstrap --dry-run
mise bootstrap
mise bootstrap status
```

認証情報、セッション、履歴、キャッシュ、ローカル権限、生成ファイルは意図的に管理対象から除外しています。

このリポジトリは公開しているので、push の前に`mise run leaks`で、履歴に秘密情報が入っていないかを[betterleaks](https://github.com/betterleaks/betterleaks)で調べます。

コミットと push の前には、git フックが同じ検査を自動で実行します。フックは[hk](https://hk.jdx.dev/)が管理し、内容は`hk.pkl`にあります。コミット前はステージしたファイルを、push 前は push するコミットを調べ、秘密情報が見つかると止めます。クローンした直後に一度、`mise install && mise x -- hk install --mise`でフックを登録します。

## push 前の秘密情報の検査

このMacのどのリポジトリから push しても、push 先にまだないコミットをbetterleaksで調べ、検出があれば push を止めます。検査できなかったとき（betterleaksがない、設定を読めない、push 先の ref を読めない）も止めます。

- `git/config`の`[hook "betterleaks"]`が、`git/hooks/pre-push-betterleaks`を呼びます。設定ファイルに書くフックなので、リポジトリの`.git/hooks`や`core.hooksPath`（huskyなど）と並んで動き、置き換えません。
- 調べるコミットは、`git ls-remote`で push 先のブランチとタグを読んで決めます。push 済みの古い検出では止まりません。
- リポジトリの最上位に`.betterleaks.toml`と`.betterleaksignore`があれば使います。どちらもbetterleaks 2系の形式で書きます。1系の形式の`.betterleaks.toml`は読めずに止まり、1系の形式の`.betterleaksignore`は効きません。

**git 2.54以上が要ります。** 古いgitは設定を黙って無視するので、検査なしで push できてしまいます。macOSの`/usr/bin/git`（2.50.1）がこれに当たります。gitを内蔵するアプリは、そのgitの版で決まります。

次の場合も検査を通りません。

- `git push --no-verify`
- マージコミットの中だけで足した内容（コンフリクトの解消など）、コミットとタグのメッセージ、64 MiBを超えるファイル、Git LFSの実体

### 導入

```sh
brew bundle --file=Brewfile   # 新しい git を入れる
exec zsh -l                   # PATH を読み直す
git --version                 # 2.54 以上になっているか
git hook list pre-push        # betterleaks が出るか（リポジトリの中で実行する）
```

`~/.config/git/config`は`mise bootstrap`がsymlinkにします。betterleaksは`mise/config.toml`で入ります。開いたままのアプリやエージェントは、起動し直すまで古いgitを使うことがあります。

### 止まったとき

検出したコミット、ファイル、規則、fingerprintが出ます。値は伏せます。

- 本物の秘密情報なら、まずその値を無効にします。次に`git rebase -i`などで、履歴のコミットから消します。後のコミットで消しても、履歴に残るので止まります。
- 誤検知なら、表示されたfingerprintをリポジトリの`.betterleaksignore`に1行で足します。

### 戻し方

```sh
git config hook.betterleaks.enabled false   # このリポジトリだけ止める
```

すべてのリポジトリで止めるには、`git/config`の`[hook "betterleaks"]`の3行を消します。

### テスト

```sh
git/tests/pre-push-betterleaks.sh
WITHOUT_HOOK=1 git/tests/pre-push-betterleaks.sh   # フックを外すと「止まる」テストが失敗する
```

別の場所のgitで試すときは`GIT_BIN`にパスを渡します。

## PR の Artifact の検査

`check-pr-artifacts`は、PRにArchitectureとFeatureMapのArtifactがあり、どちらもheadのコミットに結び付き、インフラを変えるPRにはC4のレベル1の図もあり、FeatureMapのPASSの行に実行したコマンドとSHAがあるかを調べます。読むだけで、Artifactは書き換えません。調べる項目と書式は`check-pr-artifacts --help`、作る理由と時点は`claude/rules/pr-artifacts.md`にあります。

```sh
check-pr-artifacts OWNER/REPO 123                                        # 公開済みのもの
check-pr-artifacts OWNER/REPO 123 --files Architecture.html featuremap.md  # 公開する前のファイル（レベル 1 の図は --context）
bin/tests/check-pr-artifacts.py                                          # テスト
```

## Rex

`rex/init.lua`を`~/.config/rex/init.lua`へ配置します。キーバインド・キーモード・カスタムアクションのみを管理し、フォント・テーマなどの見た目はRexのSettings画面で設定します。`rex config check`で読み込みを確認できます。

テーマはCatppuccin（ライトはLatte、ダークはMocha）を使います。`rex/themes/`のファイルを、RexのSettingsのテーマ設定からImport Theme Fileで読み込みます。

新しいマシンでは`rex terminfo setup`を一度実行し、`xterm-rex`のterminfoとssh guardを入れます（ssh guardは`~/.ssh/config`に`Include`を追記します）。

### Leaf を左半分に開く

Rex の `Cmd+Shift+P` → `Leaf: Open Left Half` で、手元のペインを左右に二分します。フォーカスは右に残ります。
Rex 内の Pi では、次のコマンドで現在のディレクトリの内容を開けます。

| コマンド | 左に開くもの |
|---|---|
| `/leaf` | 分岐点から作業中の変更までの差分 |
| `/leaf review` | 同じ差分のレビュー画面 |
| `/leaf plan docs/plan.md` | Markdown の計画レビュー |
| `/leaf open README.md` | ファイルの閲覧画面 |

レビューは `S` で判定し、左のペインに残った結果を必要に応じてコピーします。判定は自動送信しません。
詳しくは [Leaf と Rex の使い方](pi/docs/leaf-rex.md) を参照してください。

`~/.local/bin/leaf` の導入後、Rex のパレットを追加・更新するには次を実行します。
読み込みはこのリポジトリの `rex/init.lua` が担うため、Leaf が生成する設定は別ファイルに出します。

```sh
REX_CONFIG="$HOME/.config/rex/leaf.lua" leaf rex install
```

## Antigravity CLI

agyは保存時に`settings.json`を置き換えるため、symlinkではなくcopyで配置します。agy側で設定を変えたら`mise dotfiles add --changed`でリポジトリに取り込みます。差分は`mise dotfiles status`で確認できます。

## Paseo

`~/.paseo/config.json`はPaseoアプリも書き換えるうえ、パスワードやプラグインレジストリの認証情報も同じファイルに入ります。そのためsymlinkにせず、公開する部分と非公開の部分に分けて管理します。

- 公開する部分：`paseo/config.public.json`（プロバイダー定義、ツール設定、プロファイル、全エージェント共通の指示）
- 非公開の部分：`~/.config/dotfiles-private/paseo/config.private.json`（`daemon.auth`・`daemon.mcpServer`・`pluginRegistries`・`plugins`・プロバイダーの`env`。認証情報と、外のクライアントに開く設定やプラグインの導入先のようにマシンごとに違うものが入る）。場所は環境変数`PASEO_PRIVATE_CONFIG`で変えられます。

```sh
mise run paseo:diff   # 実機の設定と合成結果の差分を見る
mise run paseo:apply  # 2つを合成して ~/.paseo/config.json に書く（直前の内容は config.json.bak に残る）
mise run paseo:pull   # アプリで変えた設定を2つに分けて取り込む
```

`paseo:apply`のあとは`paseo reload`で読み込み直します。動いているエージェントは起動時の設定のままなので、反映するには起動し直します。アプリで設定を変えたら、`paseo:apply`の前に`paseo:pull`で取り込みます。前回の`paseo:apply`か`paseo:pull`のあとで実機の設定が変わっていると、`paseo:apply`は書き込まずに止まります。アプリでの変更を捨てて上書きするときは`paseo/sync.sh apply --force`を使います。

Opusのプロファイルは、別名の`opus`を指定して最新版を使います。Claude Codeを更新すると中身のモデルが変わることがあります。SonnetとFableのプロファイルは版を固定しています。`agents.providers.claude.additionalModels`の`opus`は、Paseoの選択肢にxhighを出すために置いています。同じ場所のOpus 5.6とSonnet 5.6は、Paseoの内蔵のモデル一覧に入るまでの手当てです。内蔵の一覧に入ったら消します。Paseo 0.22.3より前の版は、Opus 5.6で動いていても画面に「Opus 5」と表示します。

Paseoは、ACPでつなぐプロバイダー（DevinとGrok）に共通の指示とプロファイルのシステムプロンプトを渡しません。Devinには、`paseo:apply`が共通の指示とDevinのプロファイルの役割を`~/.config/devin/AGENTS.md`にも書いて届けます。このファイルはPaseoを通さずに使うDevinにも効きます。役割の段落は、依頼文が役割の名前を指定したときだけ適用するよう書いてあります。Grokには配っていません。

プロファイルはpstackの役割ごとの席に合わせてあり、`~/.claude/rules/pstack-models.md`と対応します。Coordinator・Agy Coordinator・Sonnet Mediumには対応する席がなく、Paseoで仕事を分けるときに使います。Review AstraとReview Sonnetは、`paseo-team-review`スキルが観点ごとのレビューを配る席です。プロファイルのシステムプロンプトと「When to use」には、特定のプロジェクトや組織の内容を書きません。それらは各リポジトリの`AGENTS.md`に書きます。

自作のプラグインは`paseo/plugins/`に置きます。`worker-label`は、エージェントが自分とは別のワークスペースで担当を起動したときに、そのワークスペースへ「ワーカー」ラベルを付けます。同じワークスペースで動く担当には付けません。Paseoはこのフォルダを直接読むので、worktreeではなくmainのチェックアウトから入れます。設定に導入先のパスが加わるため、続けて`paseo:pull`で取り込みます。

```bash
paseo plugin install "$PWD/paseo/plugins/worker-label"
mise run paseo:pull
```
