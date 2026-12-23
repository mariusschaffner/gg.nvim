--- What one stack of screens knows about GitLab: one copy of every issue,
--- merge request, milestone and pipeline, shared by the screens. A store
--- lives as long as its stack (`stack.store`); there is no global one. Pure.
---
--- Two things travel through it:
---
---   * Items. A screen that gets a newer version of an item `put`s it; every
---     screen that shows the item hears of it at once (`on_put`), also one
---     that is covered. A list's query returns less than a detail query, so
---     an item is merged, never replaced: a list refresh cannot erase the
---     description the detail view loaded (`KEEP`), and an answer older than
---     what is known changes nothing (the answer to a write is the newest).
---   * Changes. `changed(kind, source)` says that something of `kind` is
---     different on the server in ways the item alone does not show (a new
---     issue, a merge that closed one): the subscribers load again
---     (`on_change`), a covered one when it is shown again, the screen that
---     made the change (`source`) not at all.
---
--- `remember` / `recall` keep what else a screen loaded about an item, so
--- opening it again shows it at once while the new answer is on its way.
local date = require("gg.ui.lib.date")

local M = {}

---@alias gg.ui.StoreKind "issue"|"merge_request"|"milestone"|"pipeline"

-- what identifies an item within its project ("milestone", "pipeline": the
-- id is unique on the whole instance)
local ID = { issue = "iid", merge_request = "iid", milestone = "id", pipeline = "id" }
local GLOBAL_ID = { milestone = true, pipeline = true }

--- Fields a kind's answer does not have, by where it comes from: "row" (a
--- list) or "full" (a detail query, an update). They keep their value.
M.KEEP = {
  issue = { row = { "description", "subscribed", "weight" }, full = { "weight" } },
  merge_request = { row = { "description", "subscribed" }, full = {} },
  milestone = { row = { "description", "expired", "group", "project", "created_at", "updated_at" }, full = { "issue_stats" } },
  pipeline = { row = {}, full = { "tag", "ref_path" } },
}

---@class gg.ui.StoreEntry
---@field item table
---@field full boolean a detail query's answer is in
---@field parts table<string, any>

---@class gg.ui.StoreSubscriber
---@field scope gg.ui.Scope
---@field kinds table<string, true>|nil nil: every kind
---@field on_put? fun(kind: string, item: table, key: string)
---@field on_change? fun(kinds: table<string, true>)
---@field pending? table<string, true> kinds changed while the subscriber was covered

---@class gg.ui.Store
---@field private _entries table<string, gg.ui.StoreEntry>
---@field private _subs gg.ui.StoreSubscriber[]
local Store = {}
Store.__index = Store

--- An empty store.
---@return gg.ui.Store
function M.new()
  return setmetatable({ _entries = {}, _subs = {} }, Store)
end

--- The key of `item` on `host`, or nil when it cannot be told apart from
--- others (no id, or no project for a kind numbered per project).
---@param kind gg.ui.StoreKind
---@param host string|nil
---@param item table
---@return string|nil
function M.key(kind, host, item)
  local id = item[ID[kind]]
  if not id or not host then
    return nil
  end
  if GLOBAL_ID[kind] then
    return table.concat({ kind, host, tostring(id) }, "|")
  end
  if not item.project then
    return nil
  end
  return table.concat({ kind, host, tostring(item.project), tostring(id) }, "|")
end

-- `new` over `old`: a new table, neither is changed
local function merge(kind, old, new, from)
  local out = {}
  for k, v in pairs(new) do
    out[k] = v
  end
  for _, field in ipairs(M.KEEP[kind][from == "row" and "row" or "full"]) do
    if out[field] == nil then
      out[field] = old[field]
    end
  end
  -- a milestone's progress comes with GraphQL answers only
  local a, b = old.milestone, out.milestone
  if a and b and a.id == b.id and a.issue_stats and not b.issue_stats then
    out.milestone = vim.tbl_extend("force", b, { issue_stats = a.issue_stats })
  end
  return out
end

local function older(new, old)
  local a, b = date.parse_time(new.updated_at), date.parse_time(old.updated_at)
  return a ~= nil and b ~= nil and a < b
end

---@private
function Store:_put(kind, host, item, from)
  local key = M.key(kind, host, item)
  if not key then
    return item, nil
  end
  local e = self._entries[key]
  if not e then
    e = { item = item, full = false, parts = {} }
    self._entries[key] = e
  elseif from == "write" or not older(item, e.item) then
    e.item = merge(kind, e.item, item, from)
  end
  e.full = e.full or from ~= "row"
  return e.item, key
end

-- the subscribers still open
---@private
function Store:_open()
  self._subs = vim.tbl_filter(function(s)
    return not s.scope.closed
  end, self._subs)
  return self._subs
end

--- Take in a newer version of an item and tell the screens that show it.
--- Items are shared: whoever wants to change one copies it first.
---@param kind gg.ui.StoreKind
---@param host string
---@param item table a mapped model
---@param from? "row"|"full"|"write" a list, a detail query (default), or the answer to a change
---@param source? gg.ui.Scope the screen it comes from: not told
---@return table item merged with what was known
function Store:put(kind, host, item, from, source)
  local merged, key = self:_put(kind, host, item, from or "full")
  if key then
    for _, s in ipairs(self:_open()) do
      if s.on_put and s.scope ~= source and (not s.kinds or s.kinds[kind]) then
        s.on_put(kind, merged, key)
      end
    end
  end
  return merged
end

--- Take in a list's items, without telling anyone: the list draws them.
---@param kind gg.ui.StoreKind
---@param host string
---@param items table[]
---@return table[] items merged with what was known, in the same order
function Store:put_rows(kind, host, items)
  local out = {}
  for i, item in ipairs(items) do
    out[i] = self:_put(kind, host, item, "row")
  end
  return out
end

--- What is known of an item: any table with its id and project.
---@param kind gg.ui.StoreKind
---@param host string
---@param item table
---@return table|nil item
---@return boolean full a detail query's answer is in
function Store:get(kind, host, item)
  local key = M.key(kind, host, item)
  local e = key and self._entries[key]
  if not e then
    return nil, false
  end
  return e.item, e.full
end

--- Keep `value` as `part` of an item ("commits", …) for `recall`.
---@param kind gg.ui.StoreKind
---@param host string
---@param item table
---@param part string
---@param value any
function Store:remember(kind, host, item, part, value)
  local key = M.key(kind, host, item)
  if not key then
    return
  end
  self._entries[key] = self._entries[key] or { item = item, full = false, parts = {} }
  self._entries[key].parts[part] = value
end

--- What was kept as `part` of an item, or nil.
---@param kind gg.ui.StoreKind
---@param host string
---@param item table
---@param part string
---@return any
function Store:recall(kind, host, item, part)
  local key = M.key(kind, host, item)
  local e = key and self._entries[key]
  return e and e.parts[part] or nil
end

--- Hear of items and changes until `scope` closes.
---@param scope gg.ui.Scope
---@param opts { kinds?: string[], on_put?: fun(kind: string, item: table, key: string), on_change?: fun(kinds: table<string, true>) }
function Store:subscribe(scope, opts)
  local kinds
  if opts.kinds then
    kinds = {}
    for _, k in ipairs(opts.kinds) do
      kinds[k] = true
    end
  end
  table.insert(self._subs, { scope = scope, kinds = kinds, on_put = opts.on_put, on_change = opts.on_change })
end

--- Something of `kind` changed on the server (or, "git", in the repository):
--- the subscribers load again, a covered one once it is shown again.
---@param kind string
---@param source? gg.ui.Scope the screen that made the change: not told
function Store:changed(kind, source)
  for _, s in ipairs(self:_open()) do
    if s.on_change and s.scope ~= source and (not s.kinds or s.kinds[kind]) then
      s.pending = s.pending or {}
      s.pending[kind] = true
      s.scope:when_shown("store:" .. tostring(s), function()
        local kinds = s.pending
        s.pending = nil
        if kinds then
          s.on_change(kinds)
        end
      end)
    end
  end
end

return M
