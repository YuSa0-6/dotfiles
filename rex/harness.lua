-- hq ハーネスの Rex 側 UI。
-- cmd+; 質問カード一覧から判断を返す / cmd+' .harness/docs や SPEC・RESULT を右ペインの leaf で表示する。
-- 状態はすべて ~/workspace/hq の bin/hq が持つ。ここはカードを読んで hq を呼ぶだけ。

---@class HarnessCard
---@field id string
---@field kind "SHIP_READY"|"SPEC_REJECTED"|"ESCALATED"|"PIPELINE_ERROR"
---@field lane "readonly"|"fast"|"deep"
---@field repo string 絶対パス
---@field worktree string readonly レーンでは空
---@field branch string
---@field spec string 正本 SPEC.md の絶対パス
---@field result string
---@field summary string
---@field created_at string

---@class RexActionContext
---@field session_id string?
---@field block_id string?
---@field client_id string?

local HOME = os.getenv("HOME")
local HQ_DIR = os.getenv("HQ_DIR") or (HOME .. "/workspace/hq")
local HQ_BIN = HQ_DIR .. "/bin/hq"
local WORKSPACES_ROOT = os.getenv("WORKSPACES_ROOT") or (HOME .. "/workspace/github.com")

local KIND_ICON = {
  SHIP_READY = "star",
  SPEC_REJECTED = "document",
  ESCALATED = "person",
  PIPELINE_ERROR = "gear",
}

---hq のサブコマンドを実行し、標準出力の JSON を返す。
---@param args string[]
---@return any
local function hq_json(args)
  local argv = { HQ_BIN }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local r, err = rex.exec(argv, { timeout = 10 })
  if r == nil then error("hq: " .. tostring(err), 0) end
  if not r.ok then error("hq " .. args[1] .. ": " .. r.stderr, 0) end
  local v, derr = rex.json.decode(r.stdout)
  if v == nil then error("hq " .. args[1] .. ": " .. tostring(derr), 0) end
  return v
end

---$WORKSPACES_ROOT/ を省いた <org>/<repo> 表記にする。
---@param path string
---@return string
local function short_repo(path)
  local prefix = WORKSPACES_ROOT .. "/"
  if path:sub(1, #prefix) == prefix then return path:sub(#prefix + 1) end
  return path
end

---@param path string
---@return string
local function dirname(path)
  return (path:match("^(.*)/[^/]*$")) or "."
end

local LEAF_LABEL = "harness-leaf"

---セッション内の既存 Leaf ペインを閉じる。開くたびにペインが増えないようにするため。
---@param ctx RexActionContext
---@return table<string, boolean> closed 閉じたブロック ID の集合
local function close_leaf_panes(ctx)
  local list, err = rex.session.list_blocks{}
  if list == nil then error("list_blocks: " .. tostring(err), 0) end
  local closed = {}
  for _, b in ipairs(list.blocks) do
    if b.label == LEAF_LABEL then
      local _, cerr = rex.call("block.close", { session_id = ctx.session_id, block_id = b.block_id })
      if cerr ~= nil then error("block.close: " .. tostring(cerr), 0) end
      closed[b.block_id] = true
    end
  end
  return closed
end

---leaf を右ペインにタイル表示する（左 Coordinator・右 Leaf）。sh -c を避け hq leaf 経由で cwd を決める。
---@param ctx RexActionContext
---@param cwd string
---@param leaf_args string[]
---@param keep_focus boolean true なら左の Coordinator にカーソルを残す
local function open_leaf_right(ctx, cwd, leaf_args, keep_focus)
  local closed = close_leaf_panes(ctx)
  local command = { HQ_BIN, "leaf", cwd }
  for _, a in ipairs(leaf_args) do command[#command + 1] = a end
  -- Leaf ペインから呼ばれた場合は分割元が今閉じたので、アクティブウィンドウのフォーカス中ブロックを分割する。
  local anchor = ctx.block_id
  if anchor ~= nil and closed[anchor] then anchor = nil end
  local r, err = rex.session.new_split{
    anchor_id = anchor,
    direction = "horizontal",
    side = "after",
    focus = not keep_focus,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = command, shell = "none", cwd = cwd },
    },
  }
  if r == nil then error("leaf: " .. tostring(err), 0) end
  local _, lerr = rex.session.set_block_label{ block_id = r.block_ids[1], label = LEAF_LABEL }
  if lerr ~= nil then rex.log("warn", "harness: set_block_label: " .. tostring(lerr)) end
end

---@param id string
---@param action "merge"|"abort"
local function resolve(id, action)
  local r, err = rex.exec({ HQ_BIN, "resolve", id, action }, { timeout = 25 })
  if r == nil then error("hq resolve: " .. tostring(err), 0) end
  if not r.ok then error("hq resolve " .. action .. ": " .. r.stderr, 0) end
end

rex.action{
  name = "harness_inbox",
  title = "Harness: 質問カード…",
  category = "Harness",
  keywords = "hq harness card inbox merge review revise abort",
  ---@param ctx RexActionContext
  run = function(ctx, _)
    ---@type HarnessCard[]
    local cards = hq_json({ "cards" })
    if #cards == 0 then
      rex.ui.pick{ title = "未処理の質問カードはありません", items = {} }
      return
    end

    local items = {}
    local by_id = {}
    for _, c in ipairs(cards) do
      by_id[c.id] = c
      items[#items + 1] = {
        id = c.id,
        title = c.kind .. "  " .. c.id,
        subtitle = short_repo(c.repo) .. " — " .. c.summary,
        detail = c.lane,
        icon = KIND_ICON[c.kind],
      }
    end
    local id = rex.ui.pick{ title = "質問カード", placeholder = "カードを絞り込む", items = items }
    if id == nil then return end
    local card = by_id[id]

    local choice = rex.ui.pick{
      title = card.kind .. "  " .. card.id,
      items = {
        { id = "merge", title = "1. Merge & Cleanup", icon = "branch" },
        { id = "review", title = "2. Leaf Review (Diff)", icon = "code" },
        { id = "plan", title = "3. Leaf Plan (SPEC添削)", icon = "document" },
        { id = "revise", title = "4. Revise & Retry", icon = "clock" },
        { id = "abort", title = "5. Abort & Drop", icon = "tag" },
      },
    }
    if choice == nil then return end

    if choice == "merge" or choice == "abort" then
      resolve(card.id, choice)
    elseif choice == "review" then
      if card.worktree == "" then error("このカードには Worktree がありません", 0) end
      open_leaf_right(ctx, card.worktree, { "review", "--branch" }, false)
    elseif choice == "plan" then
      open_leaf_right(ctx, dirname(card.spec), { "plan", card.spec }, false)
    elseif choice == "revise" then
      local note = rex.ui.input{
        title = "Revise: SPEC.md に追記する決定メモ",
        placeholder = "例: エラー時は 404 ではなく 422 を返す",
        confirm = "追記して再実行",
      }
      if note == nil then return end
      -- revise は旧タブの終了待ちと再 spawn を含み 30 秒制限を超えうるので切り離す。
      local _, err = rex.exec.start({ HQ_BIN, "resolve", card.id, "revise", note }, {
        detach = true,
        env = { REX_SESSION = ctx.session_id },
      })
      if err ~= nil then error("hq resolve revise: " .. tostring(err), 0) end
    end
  end,
}

rex.action{
  name = "harness_docs",
  title = "Harness: 図解・SPEC・RESULT を開く…",
  category = "Harness",
  keywords = "hq harness docs mermaid spec result leaf",
  ---@param ctx RexActionContext
  run = function(ctx, _)
    ---@type string[]
    local paths = hq_json({ "docs" })
    local items = {}
    for _, p in ipairs(paths) do
      local rel = p:sub(#HQ_DIR + 2)
      items[#items + 1] = { id = p, title = rel, icon = "document" }
    end
    local path = rex.ui.pick{ title = "Harness docs", placeholder = "ファイルを絞り込む", items = items }
    if path == nil then return end
    open_leaf_right(ctx, dirname(path), { "open", path }, true)
  end,
}

rex.bind("cmd+;", "harness_inbox")
rex.bind("cmd+'", "harness_docs")

-- rex do から実物の関数を検証できるように返す。init.lua の require は戻り値を使わない。
return { open_leaf_right = open_leaf_right }
