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

-- >>> leaf >>>
-- Managed by `leaf rex install`; `leaf rex uninstall` removes it.
-- plugin: f49552ee7f638a32
-- leaf 未導入のマシンでも後続の require("harness") まで読み込みを止めない。
local leaf_ok, leaf_err = pcall(function()
  local home = os.getenv("HOME")
  dofile(home .. "/.config/rex/plugins/leaf/init.lua").setup({ bin = { home .. "/.local/bin/leaf" } })
end)
if not leaf_ok then rex.log("warn", "leaf plugin not loaded: " .. tostring(leaf_err)) end
-- open: document classic
-- <<< leaf <<<

require("harness")
