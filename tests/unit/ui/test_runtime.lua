-- The core every screen is built on: scopes (requests, timers, redraws),
-- actions (keys and hints from one list), the store the screens share.
local H = require("tests.helpers")
local X = require("tests.support.detail_data")
local actions = require("gg.ui.runtime.actions")
local config = require("gg.ui.config")
local detail = require("gg.ui.detail")
local list_view = require("gg.ui.runtime.list_view")
local scope = require("gg.ui.runtime.scope")
local stack = require("gg.ui.runtime.stack")
local store = require("gg.ui.runtime.store")
local task = require("gg.core.task")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

-- a task that settles when told
local function pending()
  local settle
  local t = task.new(function(resolve)
    settle = resolve
  end)
  return t, settle
end

-- scopes ----------------------------------------------------------------------

T["scope: a request answers while it is current, and only then"] = function()
  local s, got = scope.new(), {}
  local function done(v)
    table.insert(got, v)
  end
  local a, settle_a = pending()
  s:run("load", a, done)
  eq(s:busy("load"), true)
  local b, settle_b = pending()
  s:run("load", b, done)
  eq(a:is_cancelled(), true)
  settle_b("b")
  H.flush()
  eq({ got, s:busy("load") }, { { "b" }, false })
  -- answered, but replaced before its callback ran
  local c, settle_c = pending()
  s:run("load", c, done)
  settle_c("late")
  s:cancel("load")
  H.flush()
  eq(got, { "b" })
  settle_a("a")
  -- closing cancels what is under way, and what comes after
  local d = pending()
  s:run("load", d, done)
  s:close()
  eq(d:is_cancelled(), true)
  local e = pending()
  s:run("load", e, done)
  eq({ e:is_cancelled(), s:busy("load") }, { true, false })
end

T["scope: many invalidations are one redraw; a covered view waits"] = function()
  local draws = 0
  local s = scope.new(function()
    draws = draws + 1
  end)
  s:invalidate()
  s:invalidate()
  eq(draws, 0)
  H.flush()
  eq(draws, 1)
  -- drawn now: nothing is left to draw
  s:invalidate()
  s:redraw()
  H.flush()
  eq(draws, 2)
  s:suspend()
  s:invalidate()
  H.flush()
  eq(draws, 2)
  s:resume()
  eq(draws, 3)
  s:invalidate()
  s:close()
  H.flush()
  eq(draws, 3)
end

T["scope: timers pause while covered and end with it"] = function()
  local s, ticks, once = scope.new(), 0, 0
  s:every("tick", 5, function()
    ticks = ticks + 1
  end)
  s:every("off", 0, function() end)
  eq({ s:ticking("tick"), s:ticking("off") }, { true, false })
  H.wait_for(function()
    return ticks >= 2
  end)
  s:suspend()
  local at = ticks
  H.flush(30)
  eq({ ticks, s:ticking("tick") }, { at, true })
  s:resume()
  H.wait_for(function()
    return ticks > at
  end)
  -- asked again: one run, for the last one
  for _ = 1, 3 do
    s:after("once", 5, function()
      once = once + 1
    end)
  end
  H.wait_for(function()
    return once > 0
  end)
  H.flush(20)
  eq({ once, s:ticking("once") }, { 1, false })
  s:close()
  at = ticks
  H.flush(20)
  eq({ ticks, s:ticking("tick") }, { at, false })
end

T["scope: those inside follow; what waits runs once when shown"] = function()
  local outer, log = scope.new(), {}
  local inner = outer:child()
  outer:suspend()
  eq(inner.suspended, true)
  eq(outer:child().suspended, true)
  for i = 1, 2 do
    inner:when_shown("x", function()
      table.insert(log, i)
    end)
  end
  eq(log, {})
  outer:resume()
  eq(log, { 2 })
  inner:when_shown("x", function()
    table.insert(log, "now")
  end)
  eq(log, { 2, "now" })
  inner:defer(function()
    table.insert(log, "closed")
  end)
  local guarded = inner:guard(function()
    table.insert(log, "guarded")
  end)
  guarded()
  outer:close()
  guarded()
  eq(log, { 2, "now", "guarded", "closed" })
  eq(inner.closed, true)
end

-- actions ---------------------------------------------------------------------

T["actions: keys and hints come from one list"] = function()
  local ran = {}
  local list = {
    { key = "a", desc = "A", hint = "Do a", run = function(v)
      table.insert(ran, v.name)
    end },
    { key = { "left", "right" }, desc = "Move", hint = "Move", run = function(_, i)
      table.insert(ran, i)
    end },
    { key = "off", desc = "Off", hint = "Off", run = function() end },
    { key = "b", desc = "B", hint = function(v, where)
      return where == "row" and v.name or nil
    end, when = function(v)
      return v.ok
    end, run = function()
      table.insert(ran, "b")
    end },
    { lhs = "V", desc = "Select", hint = "Select" },
    { key = "c", tab = "two", desc = "C", hint = "In two", visual = function(_, x, y)
      table.insert(ran, { x, y })
    end },
  }
  local keys = { a = { "i", "<CR>" }, left = "h", right = "l", off = false, b = "b", c = "c" }
  local view = { name = "v", ok = false }
  local function shown(where, tab)
    return vim.tbl_map(function(h)
      return h.key .. " " .. h.desc
    end, actions.hints(list, view, keys, where, tab))
  end
  eq(shown("row", "one"), { "i Do a", "h/l Move", "V Select" })
  view.ok = 1 -- anything true
  eq(shown("row", "two"), { "c In two", "i Do a", "h/l Move", "b v", "V Select" }) -- the tab's own first
  eq(shown("other", "one"), { "i Do a", "h/l Move", "V Select" })
  local maps = actions.maps(list, view, keys)
  eq(
    vim.tbl_map(function(m)
      return m.lhs .. (m.visual and "x" or "")
    end, maps),
    { "i", "<CR>", "h", "l", "b", "cx" }
  )
  view.ok = false
  for _, m in ipairs(maps) do
    m.fn(1, 2) -- `b` does not apply: nothing happens
  end
  eq(ran, { "v", "v", 1, 2, { 1, 2 } })
  eq(actions.pick(list, keys, { { "b", "Bee" }, { "off", "Off" }, { "V", "Lines" } }), { { key = "b", desc = "Bee" }, { key = "V", desc = "Lines" } })
  eq(pcall(actions.pick, list, keys, { { "nope", "x" } }), false)
end

T["actions: two-step keys are menus"] = function()
  local ran, opened = {}, {}
  local function act(key, hint, visual)
    return {
      key = key,
      menu = "Rebase",
      desc = key .. " it",
      hint = hint,
      run = function()
        table.insert(ran, key)
      end,
      visual = visual,
    }
  end
  local list = {
    { key = "open", desc = "Open", hint = "Open", run = function() end },
    act("reword", "Reword"),
    act("drop", function(_, where)
      return where == "row" and "Drop" or nil
    end),
    act("direct", "Direct"),
    act("lines", nil, function(_, first, last)
      table.insert(ran, { first, last })
    end),
  }
  local keys = { open = "<CR>", reword = "rw", drop = { "rd", "x" }, direct = "w", lines = "r<C-l>" }
  -- one hint for the menu, where its first action is
  local function shown(where)
    return vim.tbl_map(function(h)
      return h.key .. " " .. h.desc
    end, actions.hints(list, {}, keys, where))
  end
  eq(shown("row"), { "<CR> Open", "r Rebase…", "w Direct" })
  eq(actions.pick(list, keys, { { "drop", "Drop" }, { "reword", "Reword" }, { "reword", "Now", full = true } }), { { key = "r", desc = "Rebase…" }, { key = "rw", desc = "Now" } })
  -- its first key opens it, in normal and in visual mode; the rest is direct
  local maps = actions.maps(list, {}, keys, function(...)
    table.insert(opened, { ... })
  end)
  eq(
    vim.tbl_map(function(m)
      return m.lhs .. (m.visual and " x" or "") .. " " .. m.desc
    end, maps),
    { "<CR> Open", "r Rebase…", "x drop it", "w direct it", "r x Rebase…" }
  )
  maps[2].fn()
  maps[5].fn(3, 5)
  eq(opened, { { "r" }, { "r", 3, 5 } })
  local set = { list = list, view = {}, where = function()
    return "elsewhere"
  end }
  local title, entries = actions.menu({ set }, keys, "r")
  eq(title, "Rebase")
  eq(
    vim.tbl_map(function(e)
      return { e.key, e.desc, e.enabled }
    end, entries),
    { { "w", "Reword", true }, { "d", "drop it", false }, { "<C-l>", "lines it", true } }
  )
  entries[1].keys[1][2]()
  local _, on_lines = actions.menu({ set }, keys, "r", { first = 3, last = 5 })
  eq(#on_lines, 1)
  on_lines[1].keys[1][2]()
  eq(ran, { "reword", { 3, 5 } })
  -- the help: every key, by menu
  local help = vim.tbl_map(function(s)
    return s.title .. ": " .. table.concat(vim.tbl_map(function(e)
      return e.key
    end, s.entries), " ")
  end, actions.help({ set }, keys))
  eq(help, { "Keys: <CR> w", "Rebase: rw rd r<C-l>" })
end

T["menu: two keys typed quickly work like one; help runs what is pressed"] = function()
  local keys_of = require("gg.ui.runtime.keys")
  local menu = require("gg.ui.components.menu")
  local ran = {}
  local function act(key, visual)
    return {
      key = key,
      menu = key ~= "one" and "Rebase" or nil,
      desc = key .. " it",
      run = function()
        table.insert(ran, key)
      end,
      visual = visual,
    }
  end
  local view = {}
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "b", "c" })
  vim.api.nvim_win_set_buf(0, buf)
  local win = vim.api.nvim_get_current_win()
  local ctx = {
    keys = { one = "o", reword = "rw", drop = "rd", help = "?" },
    title = "test",
  }
  local list = { act("one"), act("reword"), act("drop", function(_, first, last)
    table.insert(ran, { first, last })
  end), keys_of.help_action(function()
    return ctx
  end) }
  ctx.sets = function()
    return { { list = list, view = view } }
  end
  keys_of.bind(ctx, buf, list, view)
  local function press(k)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
  end
  press("rw")
  eq({ ran, menu.current(), vim.api.nvim_get_current_win() }, { { "reword" }, nil, win })
  -- slowly: the menu is there in between, and any way out leaves it
  press("r")
  eq(menu.current().title, "Rebase")
  eq(vim.bo.filetype, "gg_ui_menu")
  press("<Esc>")
  eq({ menu.current(), vim.api.nvim_get_current_win() }, { nil, win })
  -- the selected lines
  press("Vjrd")
  eq(ran[2], { 1, 2 })
  eq(vim.fn.mode(), "n")
  -- the help: a direct key, and the way into a menu
  press("?")
  eq(menu.current().title, "Help · test")
  press("o")
  eq(ran[3], "one")
  press("?rd")
  eq(ran[4], "drop")
  -- leaving the menu for another window closes it and stays there
  press("r")
  vim.cmd("noautocmd wincmd p")
  vim.cmd("wincmd p")
  vim.api.nvim_set_current_win(win)
  H.flush()
  eq({ menu.current(), vim.api.nvim_get_current_win() }, { nil, win })
  vim.cmd("enew")
end

T["actions: every key a view names is an option"] = function()
  local keymaps = config.get().keymaps
  local lists = {}
  for _, mod in ipairs({
    "gg.ui.detail.issue.view",
    "gg.ui.detail.merge_request.view",
    "gg.ui.detail.milestone.view",
    "gg.ui.detail.pipeline.view",
    "gg.ui.git.status.view",
    "gg.ui.git.log.view",
    "gg.ui.git.branches.view",
    "gg.ui.git.rebase.view",
    "gg.ui.git.blame.view",
  }) do
    lists[mod] = require(mod).ACTIONS
  end
  lists["pipeline log"] = require("gg.ui.detail.pipeline.view").LOG_ACTIONS
  lists["activity"] = require("gg.ui.detail.activity.view").actions("activity")
  local bad = {}
  for name, list in pairs(lists) do
    for _, a in ipairs(list) do
      for _, key in ipairs(type(a.key) == "table" and a.key or { a.key }) do
        if keymaps[key] == nil then
          table.insert(bad, name .. ": " .. tostring(key))
        end
      end
    end
  end
  eq(bad, {})
end

-- the store -------------------------------------------------------------------

local HOST = "gitlab.example.com"

local function mr(over)
  return vim.tbl_extend("force", { iid = 1, project = "a/b", title = "one", updated_at = "2026-11-06T10:00:00Z" }, over or {})
end

T["store: a list refresh does not erase what a detail query knows"] = function()
  local st = store.new()
  st:put("merge_request", HOST, mr({ description = "long", subscribed = true, milestone = { id = 3, title = "m", issue_stats = { total = 2, closed = 1 } } }))
  local rows = st:put_rows("merge_request", HOST, { mr({ title = "two", updated_at = "2026-11-06T10:00:05Z", milestone = { id = 3, title = "m" } }) })
  eq({ rows[1].title, rows[1].description, rows[1].subscribed }, { "two", "long", true })
  eq(rows[1].milestone.issue_stats.total, 2)
  local item, full = st:get("merge_request", HOST, { iid = 1, project = "a/b" })
  eq({ item.title, full }, { "two", true })
  -- a value that is gone is gone, but only in answers that have the field
  st:put("merge_request", HOST, mr({ updated_at = "2026-11-06T10:01:00Z" }))
  item = st:get("merge_request", HOST, mr())
  eq({ item.description, item.milestone }, { nil, nil })
  -- another project's !1, and another host's, are others
  eq({ st:get("merge_request", HOST, { iid = 1, project = "c/d" }) }, { nil, false })
  eq({ st:get("merge_request", "other.example.com", mr()) }, { nil, false })
end

T["store: an older answer changes nothing, the answer to a write always does"] = function()
  local st = store.new()
  st:put("merge_request", HOST, mr({ title = "new", updated_at = "2026-11-06T12:00:00.500+02:00" }))
  eq(st:put("merge_request", HOST, mr({ title = "old", updated_at = "2026-11-06T09:59:59Z" }), "row").title, "new")
  eq(st:put("merge_request", HOST, mr({ title = "same second", updated_at = "2026-11-06T10:00:00Z" }), "row").title, "same second")
  eq(st:put("merge_request", HOST, mr({ title = "written", updated_at = "2026-11-06T09:00:00Z" }), "write").title, "written")
end

T["store: who hears of an item and of a change"] = function()
  local st, log = store.new(), {}
  local function sub(name, kinds)
    local s = scope.new()
    st:subscribe(s, {
      kinds = kinds,
      on_put = function(kind, item)
        table.insert(log, ("%s: %s %s"):format(name, kind, item.title))
      end,
      on_change = function(k)
        table.insert(log, ("%s: %s"):format(name, table.concat(vim.fn.sort(vim.tbl_keys(k)), "+")))
      end,
    })
    return s
  end
  local a, b, c = sub("a"), sub("b", { "merge_request" }), sub("c", { "issue" })
  st:put("merge_request", HOST, mr(), "full", a)
  eq(log, { "b: merge_request one" })
  log = {}
  -- covered: an item at once, a change once it is shown again
  b:suspend()
  st:put("merge_request", HOST, mr())
  st:changed("merge_request")
  st:changed("merge_request")
  eq(log, { "a: merge_request one", "b: merge_request one", "a: merge_request", "a: merge_request" })
  log = {}
  b:resume()
  eq(log, { "b: merge_request" })
  log = {}
  a:close()
  b:close()
  st:changed("issue", c)
  st:changed("issue")
  eq(log, { "c: issue" })
end

-- the list view ---------------------------------------------------------------

T["list view: only the lines that differ are rewritten"] = function()
  local function rendered(over)
    return vim.tbl_extend("force", {
      lines = { "head", "one", "two" },
      marks = { { row = 1, col = 0, end_col = 1, hl = "A" } },
      virt_lines = {},
      rows = { [2] = { id = 1 }, [3] = { id = 2 } },
      selectable = { 2, 3 },
    }, over or {})
  end
  local function id(row)
    return row.id
  end
  local old = rendered()
  eq(list_view.changed_lines(old, rendered(), id), {})
  eq(list_view.changed_lines(old, rendered({ lines = { "head", "one", "2" } }), id), { 3 })
  eq(list_view.changed_lines(old, rendered({ marks = { { row = 1, col = 0, end_col = 1, hl = "B" } } }), id), { 2 })
  -- other rows: the table is drawn anew
  eq(list_view.changed_lines(old, rendered({ rows = { [2] = { id = 2 }, [3] = { id = 1 } } }), id), nil)
  eq(list_view.changed_lines(old, rendered({ lines = { "head", "one" }, selectable = { 2 } }), id), nil)
  eq(list_view.changed_lines(old, rendered({ virt_lines = { { row = 1, chunks = { { "x", "A" } } } } }), id), nil)
end

-- end to end ------------------------------------------------------------------

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local saved = {}

local E = MiniTest.new_set({
  hooks = {
    pre_case = function()
      config.setup({ detail_split = false })
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify }
      vim.o.columns, vim.o.lines = 170, 50
      vim.notify = function() end
    end,
    post_case = function()
      vim.o.columns, vim.o.lines, vim.notify = saved.columns, saved.lines, saved.notify
      config.setup()
      H.reset()
    end,
  },
})
T["end to end"] = E

E["an edit in the detail view shows in the table under it"] = function()
  local D = require("tests.support.mr_data")
  local fake = H.fake()
  fake:add(D.all())
  local v = require("gg.ui.merge_requests.view").open({ host = D.HOST, project = D.PROJECT, config = config.get() })
  H.wait_for(function()
    return v.status == "ready" and not v.pending.opened and not v.pending.merged and not v.pending.closed
  end)
  local before = #fake:requests()
  local item = vim.deepcopy(v.items[1])
  item.title, item.updated_at = "A better title", nil
  -- a screen above has the answer to its change
  v.shell.stack.store:put("merge_request", D.HOST, item, "write")
  H.flush()
  eq(text(v.table_float.buf):find("A better title", 1, true) ~= nil, true)
  local lists = vim.tbl_filter(function(r)
    return r.operation == "MergeRequestsListProject"
  end, vim.list_slice(fake:requests(), before + 1))
  eq(#lists, 0) -- without reading the list again
  -- merged: it leaves the open tab at once
  local open = v.model.counts.opened
  item = vim.tbl_extend("force", item, { state = "merged" })
  v.shell.stack.store:put("merge_request", D.HOST, item, "write")
  H.flush()
  eq(v.model.counts.opened, open - 1)
  eq(text(v.table_float.buf):find("A better title", 1, true), nil)
  v:close()
end

E["a merge request opened again is there at once, then loads again"] = function()
  local fake = H.fake()
  fake:add(X.open_mr_responses())
  local s = stack.new()
  local ctx = { stack = s, cfg = config.get(), host = X.HOST, project = X.PROJECT, today = X.TODAY }
  -- a screen below, so the stack stays
  local host = require("gg.ui.runtime.host")
  s:push(function(st)
    return host.new({ stack = st, cfg = config.get(), name = "below" }).screen
  end)
  detail.merge_request(ctx, { iid = X.MR_IID })
  local side = function()
    return text(s:top().group.members.sidebar.buf)
  end
  H.wait_for(function()
    return side():find("pending", 1, true) ~= nil or side():find("approved", 1, true) ~= nil
  end)
  local shown = text(s:top().group.members.content.buf)
  eq(shown:find("Loading", 1, true), nil)
  local header = text(s:top().group.members.header.buf)
  keys("q")
  eq(s:depth(), 1)
  -- GitLab does not answer any more: all of it is what was known
  fake:reset()
  fake:add(vim.tbl_map(function(r)
    r = vim.deepcopy(r)
    r.response.delay = 5000
    return r
  end, X.open_mr_responses()))
  detail.merge_request(ctx, { iid = X.MR_IID })
  eq(text(s:top().group.members.content.buf), shown)
  eq(text(s:top().group.members.header.buf), header)
  s:close()
end

T["actions: a menu leaves out what does not apply; Vim's own first keys open none"] = function()
  local acts = require("gg.ui.runtime.actions")
  local function act(key, hint)
    return { key = key, menu = "Comment", hide = true, desc = key, hint = hint, run = function() end }
  end
  local list = {
    act("reply", function()
      return nil
    end),
    act("comment", function()
      return "Comment"
    end),
  }
  local keys_ = { reply = "cr", comment = "cc" }
  local title, entries = acts.menu({ { list = list, view = {} } }, keys_, "c")
  eq(title, "Comment")
  eq(vim.tbl_map(function(e)
    return { e.key, e.hidden == true, #e.keys }
  end, entries), { { "r", true, 1 }, { "c", false, 1 } }) -- (its key still says why)
  -- set to "gc" by the user: that key, and `gg` stays Vim's
  local lhs = vim.tbl_map(function(m)
    return m.lhs
  end, acts.maps(list, {}, { reply = "gc", comment = "cc" }, function() end))
  eq(lhs, { "gc", "c" })
end

return T
