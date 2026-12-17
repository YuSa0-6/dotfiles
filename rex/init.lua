-- Rex configuration
-- docs: https://www.superlogical.com/rex/docs/customize/config
-- check: rex config check
--
-- フォント・テーマ・パディングなどの見た目はRexのSettings画面で設定する。
-- ここではキーバインド・キーモード・カスタムアクションのみ管理する。
-- デフォルトのショートカットはGhostty系のため、必要になったものだけ追加する。
--
-- 例:
-- rex.bind("cmd+e", "pane.zoom")
-- rex.bind("shift+cmd+d", "pane.split", { direction = "down" })

-- cmd+enter は Coding CLI のチャット送信に使う（既定の pane.split.auto を外す）
rex.unbind("cmd+enter", "pane.split.auto")

-- Leaf の表示状態で dotfiles が書き換わらないよう、生成された読み込みブロックは使わない。
local home = os.getenv("HOME")
local installed, leaf = pcall(dofile, home .. "/.config/rex/plugins/leaf/init.lua")
if installed then
  local bin = home .. "/.local/bin/leaf"
  leaf.setup({ bin = { bin } })
  rex.action{
    name = "leaf_left",
    title = "Leaf: Open Left Half",
    category = "Leaf",
    args = { target = "string?" },
    run = function(ctx, args)
      if ctx.server or not ctx.block_id then error("ローカルのペインを選択してください") end
      local info = rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id })
      local options = { command = { bin, "open", args.target }, cwd = info and info.foreground and info.foreground.cwd }
      local _, err = rex.session.new_split{
        anchor_id = ctx.block_id, direction = "horizontal", side = "before", ratio = 0.5, focus = false,
        layout = { block = { flavor = "com.superlogical.terminal.shell", label = "Leaf", options = options } },
      }
      if err then error(tostring(err)) end
    end,
  }
end
