# dotfiles

[mise](https://mise.jdx.dev/)で管理する設定ファイルです。

管理対象：

- Claude Codeの設定・テーマ
- piの設定（`pi/agent/settings.json`は存在時に`~/workspace/pi-dotfiles`も読み込む）
- Grok CLI（`config.toml`）
- Rex（`init.lua`）
- Zed（`settings.json`・`keymap.json`・`AGENTS.md`。会話履歴・埋め込み・プロンプトは除外）
- Antigravity CLI（agyの`settings.json`。会話履歴・プラグインの状態は除外）
- Zsh
- Neovim
- mise（グローバルのツール設定）
- Git（`config`・`ignore`）
- Homebrew（`Brewfile`）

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

## Rex

`rex/init.lua`を`~/.config/rex/init.lua`へ配置します。キーバインド・キーモード・カスタムアクションのみを管理し、フォント・テーマなどの見た目はRexのSettings画面で設定します。`rex config check`で読み込みを確認できます。

テーマはCatppuccin（ライトはLatte、ダークはMocha）を使います。`rex/themes/`のファイルを、RexのSettingsのテーマ設定からImport Theme Fileで読み込みます。

新しいマシンでは`rex terminfo setup`を一度実行し、`xterm-rex`のterminfoとssh guardを入れます（ssh guardは`~/.ssh/config`に`Include`を追記します）。

### Leaf を左半分に開く

Rex の `Cmd+Shift+P` → `Leaf: Open Left Half` で、手元のペインを左右に二分します。フォーカスは右に残ります。
Rex 内の親 Pi では、`watch_rexco` に登録した担当の判断待ち・異常だけを会話に通知します。進捗・完了は Rex で確認します。
次のコマンドで現在のディレクトリか、この会話に登録した未回収の `rexco spawn --wt` の作業場所を選べます。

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
