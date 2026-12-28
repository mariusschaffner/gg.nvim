--- The editing glue the detail views share: a text edited in place (a
--- description), a field edited in an overlay (a title, a date) or chosen
--- from a list (people, labels, a milestone, a branch), the lists to choose
--- from loaded once per view, and cursor hints. Every
--- change goes through `gg.ui.runtime.edit.run`.
local chooser = require("gg.ui.components.select")
local composer = require("gg.ui.components.composer")
local edit = require("gg.ui.runtime.edit")
local field_edit = require("gg.ui.components.field_edit")
local text_edit = require("gg.ui.components.text_edit")

local M = {}

--- Is something being edited? Then it says so; a comment being written gets
--- the focus back.
---@param h gg.ui.DetailHost
---@return boolean
function M.busy(h)
  if not h.editing then
    return false
  end
  if not h:held() then
    edit.refuse("Finish the current edit first")
  end
  return true
end

---@class gg.ui.TextEditing
---@field what string "description"
---@field load? fun(cb: fun(text: string|nil, err: gg.Error|nil)) fetch the current text first (else `text`)
---@field text? string
---@field cursor? integer line to start on
---@field save fun(text: string): gg.Task
---@field apply fun(result: any)
---@field changed? fun()
---@field render fun()

--- Edit a text in place in the host's content window.
---@param h gg.ui.DetailHost
---@param opts gg.ui.TextEditing
function M.text(h, opts)
  if M.busy(h) then
    return
  end
  local function start(text)
    if h.closed or h.editing then
      return
    end
    h:begin_edit({ kind = "text" })
    text_edit.open({
      win = h.content_float.win,
      text = text,
      cursor = opts.cursor,
      keys = h.keys,
      on_save = function(new, done)
        if new == text then
          vim.notify(("gg.ui: %s unchanged"):format(opts.what:gsub("^%l", string.upper)), vim.log.levels.INFO)
          return done(true)
        end
        edit.run({
          what = opts.what,
          task = function()
            return opts.save(new)
          end,
          apply = opts.apply,
          changed = opts.changed,
          alive = h.alive,
          done = function(_, err)
            done(err == nil)
          end,
        })
      end,
      on_close = function()
        h:end_edit()
        opts.render()
      end,
    })
  end
  if opts.load then
    opts.load(function(text, err)
      if err then
        return edit.refuse(("Cannot edit the %s: %s"):format(opts.what, err.message or tostring(err)))
      end
      start(text or "")
    end)
  else
    start(opts.text or "")
  end
end

---@class gg.ui.FieldEditing
---@field what string "labels"
---@field id? string the sidebar field drawn as being edited
---@field pane "header"|"content"|"sidebar"
---@field region string
---@field text string the current value as text
---@field parse fun(text: string): any, string|nil the payload, or nil and why not
---@field unchanged? fun(text: string): boolean nothing to send
---@field save fun(payload: any): gg.Task
---@field apply fun(result: any)
---@field changed? fun()
---@field render fun()

--- Edit a field in an overlay laid over its region.
---@param h gg.ui.DetailHost
---@param opts gg.ui.FieldEditing
function M.field(h, opts)
  if M.busy(h) then
    return
  end
  local pos = h:region_pos(opts.pane, opts.region)
  if not pos then
    return edit.refuse(("The %s field is not visible"):format(opts.what))
  end
  h:begin_edit({ kind = "field", id = opts.id })
  opts.render()
  return field_edit.open({
    row = pos.row,
    col = pos.col,
    width = pos.width,
    limit = pos.limit,
    text = opts.text,
    keys = h.keys,
    group = h.group,
    on_save = function(text, done)
      if opts.unchanged and opts.unchanged(text) then
        vim.notify(("gg.ui: %s unchanged"):format(opts.what:gsub("^%l", string.upper)), vim.log.levels.INFO)
        return done(true)
      end
      local payload, why = opts.parse(text)
      if payload == nil then
        edit.refuse(why or ("Invalid %s"):format(opts.what))
        return done(false)
      end
      edit.run({
        what = opts.what,
        task = function()
          return opts.save(payload)
        end,
        apply = opts.apply,
        changed = opts.changed,
        alive = h.alive,
        done = function(_, err)
          done(err == nil)
        end,
      })
    end,
    on_close = function()
      h:end_edit()
      opts.render()
    end,
  })
end

M.CHOICE_MIN_WIDTH = 20 -- a narrower field still gets a picker this wide

---@class gg.ui.ChoiceEditing
---@field what string "labels"
---@field title string the picker's title ("Labels")
---@field id? string the sidebar field drawn as being edited
---@field pane "header"|"content"|"sidebar"
---@field region string
---@field load fun(query: string, cb: fun(items: any[]))
---@field line fun(item: any): string, gg.ui.SelectMark[]|nil
---@field key fun(item: any): string
---@field multi? boolean
---@field selected? any[] the items ticked at first (`multi`)
---@field current? string the key of the current value
---@field fit? boolean
---@field payload fun(picked: any): any, string|nil the payload, or nil and why not
---@field unchanged? fun(picked: any): boolean nothing to send
---@field save fun(payload: any): gg.Task
---@field apply fun(result: any)
---@field changed? fun()
---@field render fun()

--- Choose a field's value from a filtered list laid over its region (see
--- `gg.ui.components.select`).
---@param h gg.ui.DetailHost
---@param opts gg.ui.ChoiceEditing
function M.choice(h, opts)
  if M.busy(h) then
    return
  end
  local pos = h:region_pos(opts.pane, opts.region)
  if not pos then
    return edit.refuse(("The %s field is not visible"):format(opts.what))
  end
  -- as wide as the field, the prompt's text on the field's; a field near
  -- the pane's right edge moves the picker left
  local width = math.max(M.CHOICE_MIN_WIDTH, pos.width + 2)
  local col = pos.col - 1
  if pos.limit then
    col = math.min(col, pos.limit + 1 - width)
  end
  h:begin_edit({ kind = "choice", id = opts.id })
  opts.render()
  return chooser.open({
    title = opts.title,
    row = pos.row - 1,
    col = math.max(0, col),
    width = width,
    min_width = M.CHOICE_MIN_WIDTH,
    group = h.group,
    load = opts.load,
    line = opts.line,
    key = opts.key,
    text = opts.key,
    multi = opts.multi,
    selected = opts.selected,
    current = opts.current,
    fit = opts.fit,
    on_pick = function(picked)
      if h.closed then
        return
      end
      if opts.unchanged and opts.unchanged(picked) then
        vim.notify(("gg.ui: %s unchanged"):format(opts.what:gsub("^%l", string.upper)), vim.log.levels.INFO)
        return
      end
      local payload, why = opts.payload(picked)
      if payload == nil then
        return edit.refuse(why or ("Invalid %s"):format(opts.what))
      end
      edit.run({
        what = opts.what,
        task = function()
          return opts.save(payload)
        end,
        apply = opts.apply,
        changed = opts.changed,
        -- the list is gone by now: redraw with the result
        render = opts.render,
        alive = h.alive,
      })
    end,
    on_close = function()
      if h.closed then
        return
      end
      h:end_edit()
      opts.render()
    end,
  })
end

---@class gg.ui.Source
---@field get fun(self: gg.ui.Source, cb: fun(items: any[]|nil, err: gg.Error|nil))

--- A list loaded once (on first use) and reused, e.g. the project's labels.
---@param load fun(): gg.Task resolves with `{ items }` or a list
---@return gg.ui.Source
function M.source(load)
  local items, waiting, loading = nil, {}, false
  local src = {}
  function src.get(_, cb)
    if items then
      return cb(items)
    end
    table.insert(waiting, cb)
    if loading then
      return
    end
    loading = true
    load():on_done(function(res, err)
      loading = false
      if not err then
        items = res and res.items or res or {}
      end
      local w = waiting
      waiting = {}
      for _, f in ipairs(w) do
        f(items, err)
      end
    end)
  end
  return src
end

---@class gg.ui.Composing
---@field what string "comment", "reply"
---@field busy? string
---@field success? string|false
---@field title string
---@field placeholder? string
---@field text? string seed
---@field place? gg.ui.ComposerPlace
---@field win? integer the window `place` is in (default: the content window)
---@field col? integer
---@field width? integer
---@field resolve? boolean offer "post & resolve"
---@field labels? { submit?: string, resolve?: string }
---@field alt? { key: gg.ui.Keymap, desc: string, busy?: string, success?: string }
---@field allow_empty? boolean
---@field mentions? fun(): gg.ui.Candidate[]
---@field post fun(text: string, resolve: boolean, alt: boolean): gg.Task
---@field apply fun(result: any, alt: boolean)
---@field render fun()
---@field on_height? fun(rows: integer)
---@field leave? { key: gg.ui.Keymap, run: fun() }
---@field brief? boolean

--- Write a comment in a composer laid over the host's content window; the
--- request runs through `edit.run`.
---@param h gg.ui.DetailHost
---@param o gg.ui.Composing
---@return gg.ui.Composer|nil
function M.compose(h, o)
  if M.busy(h) then
    return
  end
  h:begin_edit({ kind = "composer" })
  local c = composer.open({
    win = o.win or h.content_float.win,
    place = o.place,
    col = o.col,
    width = o.width or h:content_width(),
    text = o.text,
    title = o.title,
    placeholder = o.placeholder,
    keys = h.keys,
    resolve = o.resolve,
    labels = o.labels,
    alt = o.alt,
    allow_empty = o.allow_empty,
    mentions = o.mentions,
    on_height = o.on_height,
    leave = o.leave,
    brief = o.brief,
    group = h.group,
    on_submit = function(text, resolve, done, alt)
      edit.run({
        what = o.what,
        busy = alt and o.alt and o.alt.busy or o.busy,
        success = alt and o.alt and o.alt.success or o.success,
        task = function()
          return o.post(text, resolve, alt)
        end,
        alive = h.alive,
        apply = function(res)
          o.apply(res, alt)
        end,
        done = function(_, err)
          done(err == nil)
        end,
      })
    end,
    on_close = function()
      h:end_edit()
      o.render()
    end,
  })
  if h.editing then
    h.editing.composer = c
  end
  return c
end

---@class gg.ui.CursorHintOpts
---@field win fun(): integer|nil the window showing the buffer (default: the content window, while `tab` is shown)
---@field show? fun(win: integer): boolean draw now (e.g. only while the window has the focus)

--- Show `text(info)` right-aligned on the cursor line of tab `tab` (e.g.
--- "[x] toggle" on a task), redrawn as the cursor moves. When `text` also
--- returns a place (`{ lnum, col }`, e.g. a comment's bottom border) the
--- chunks are laid over the text there instead. With `opts`, `tab` is any
--- buffer key of the host shown in `opts.win()`.
---@param h gg.ui.DetailHost
---@param tab string
---@param text fun(info: table, lnum: integer, rows: table<integer, table>): gg.ui.Chunk[]|nil, { lnum: integer, col: integer }|nil
---@param opts? gg.ui.CursorHintOpts
---@return fun() draw redraw now
function M.cursor_hint(h, tab, text, opts)
  local buf = h:buf(tab)
  local ns = vim.api.nvim_create_namespace("gg.ui.detail.cursor_hint")
  local function draw()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    if h.closed or h.editing or (not opts and h.active ~= tab) then
      return
    end
    local win = opts and opts.win() or h.content_float.win
    if not (win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf) then
      return
    end
    if opts and opts.show and not opts.show(win) then
      return
    end
    local lnum = vim.api.nvim_win_get_cursor(win)[1]
    local d = h.docs[buf]
    local info = d and d.rows[lnum]
    if not info then
      return
    end
    local chunks, at = text(info, lnum, d and d.rows or {})
    if chunks and at then
      pcall(vim.api.nvim_buf_set_extmark, buf, ns, at.lnum - 1, at.col, { virt_text = chunks, virt_text_pos = "overlay" })
    elseif chunks then
      pcall(vim.api.nvim_buf_set_extmark, buf, ns, lnum - 1, 0, { virt_text = chunks, virt_text_pos = "right_align" })
    end
  end
  vim.api.nvim_create_autocmd("CursorMoved", { group = h.augroup, buffer = buf, callback = draw })
  return draw
end

return M
