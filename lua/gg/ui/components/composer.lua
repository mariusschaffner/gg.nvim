--- A comment composer: a bordered markdown float laid over the Activity tab
--- (docked at its bottom for a new comment, under a thread for a reply, over
--- a comment for an edit). It grows with its text, shows a placeholder while
--- empty and "● unsaved" once changed, and completes `@` mentions.
---
--- `submit` (`<C-s>`) posts, `submit_resolve` (`<C-r>`) posts and resolves
--- (replies to a resolvable thread), `cancel_edit` (`<Esc>` in normal mode)
--- cancels: what was written is only thrown away after asking. The window
--- can be left to look at something else; without anything written that
--- closes it. When its screen goes away under it, the text is put in the
--- unnamed register.
local complete = require("gg.ui.lib.complete")
local keymap = require("gg.ui.lib.keymap")
local hint = require("gg.ui.lib.hint")

local confirm = require("gg.ui.components.confirm")

local M = {}

M.MIN_HEIGHT = 3
M.UNSAVED = 10 -- the cells of the "● unsaved " mark
M.MAX_HEIGHT = 10

---@class gg.ui.ComposerPlace where it is laid over its window
---@field bottom? boolean docked at the bottom (the default)
---@field bufpos? integer below this buffer line (0-based)
---@field over? boolean on that line instead of below it
---@field down? integer this many rows further down

---@class gg.ui.ComposerOpts
---@field win integer the window the composer is laid over
---@field place gg.ui.ComposerPlace|nil
---@field col? integer columns from the window's left edge (default 0)
---@field width integer
---@field text? string seed
---@field title string e.g. "Comment", "Reply to thread"
---@field placeholder? string
---@field keys gg.ui.Keymaps
---@field resolve? boolean offer "post & resolve"
---@field labels? { submit?: string, resolve?: string } footer texts (default "Post", "Post & resolve")
---@field alt? { key: gg.ui.Keymap, desc: string } a second way to submit (`on_submit` gets `alt = true`)
---@field allow_empty? boolean an empty text may be submitted
---@field empty? string the warning for an empty text (default "the comment is empty")
---@field mentions? fun(): gg.ui.Candidate[] usernames to complete after "@"
---@field on_submit fun(text: string, resolve: boolean, done: fun(ok: boolean), alt: boolean)
---@field on_close fun(posted: boolean)
---@field on_height? fun(rows: integer) its height with the border, as it grows
---@field leave? { key: gg.ui.Keymap, run: fun() } a key (normal mode) out of the window
---@field brief? boolean only the ways to submit in the footer (the box around it has the rest)
---@field group? gg.ui.FloatGroup

---@class gg.ui.Composer
---@field win integer
---@field buf integer
---@field closed boolean
local Composer = {}
Composer.__index = Composer

local function lhs(k)
  return keymap.list(k)
end

local function first(k)
  return keymap.first(k)
end

--- Open the composer (it takes the focus, in insert mode).
---@param opts gg.ui.ComposerOpts
---@return gg.ui.Composer
function M.open(opts)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide" -- (deleted by `_finish`: the text outlives the window)
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"
  local seed = opts.text or ""
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(seed, "\n", { plain = true }))
  local self = setmetatable({ buf = buf, opts = opts, seed = seed, closed = false, saving = false }, Composer)
  local cfg = self:_config(M.MIN_HEIGHT)
  cfg.style = "minimal"
  cfg.border = "rounded"
  cfg.zindex = 150
  cfg.title = { { " " .. opts.title .. " ", "GitlabPickerTitle" } }
  cfg.title_pos = "left"
  cfg.footer = self:_footer()
  cfg.footer_pos = "left"
  self.win = vim.api.nvim_open_win(buf, true, cfg)
  vim.api.nvim_set_option_value("winhighlight", "FloatBorder:GitlabDetailBorderEditing,NormalFloat:Normal", { win = self.win })
  vim.api.nvim_set_option_value("wrap", true, { win = self.win })
  vim.api.nvim_set_option_value("linebreak", true, { win = self.win })
  if opts.group then
    opts.group:allow(self.win)
  end
  self.ns = vim.api.nvim_create_namespace("gg.ui.composer")
  local function map(modes, k, fn)
    for _, l in ipairs(lhs(k)) do
      vim.keymap.set(modes, l, fn, { buffer = buf, nowait = true, silent = true })
    end
  end
  map({ "n", "i" }, opts.keys.submit, function()
    self:submit(false)
  end)
  if opts.resolve then
    map({ "n", "i" }, opts.keys.submit_resolve, function()
      self:submit(true)
    end)
  end
  if opts.alt then
    map({ "n", "i" }, opts.alt.key, function()
      self:submit(false, true)
    end)
  end
  map("n", opts.keys.cancel_edit, function()
    self:cancel()
  end)
  if opts.leave then
    map("n", opts.leave.key, opts.leave.run)
  end
  self.augroup = vim.api.nvim_create_augroup(("gg.ui.composer.%d"):format(self.win), { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = self.augroup,
    buffer = buf,
    callback = function(ev)
      self:_changed()
      if ev.event == "TextChangedI" then
        self:_mention()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    group = self.augroup,
    buffer = buf,
    callback = function()
      vim.schedule(function()
        if not self.closed and not self.saving and vim.api.nvim_get_current_win() ~= self.win and not self:unsent() then
          self:_finish(false)
        end
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = self.augroup,
    callback = function(ev)
      local win = tonumber(ev.match)
      if win == self.win or win == self.opts.win then
        vim.schedule(function()
          self:_check()
        end)
      end
    end,
  })
  self:_changed()
  local last = vim.api.nvim_buf_line_count(buf)
  vim.api.nvim_win_set_cursor(self.win, { last, #(vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] or "") })
  vim.cmd("startinsert!")
  return self
end

-- the window config for `height` text rows
---@private
function Composer:_config(height)
  local o = self.opts
  local cfg = { relative = "win", win = o.win, width = math.max(20, o.width - 2), height = height, col = o.col or 0 }
  if o.place and o.place.bufpos then
    -- starts on the line below `bufpos`
    cfg.bufpos = { o.place.bufpos, 0 }
    cfg.row = (o.place.over and 0 or 1) + (o.place.down or 0)
  else
    local wh = vim.api.nvim_win_get_height(o.win)
    cfg.row = math.max(0, wh - height - 2)
  end
  return cfg
end

---@private
function Composer:_footer()
  local o = self.opts
  local labels = o.labels or {}
  local hints = { { key = first(o.keys.submit), desc = labels.submit or "Post" } }
  if o.resolve then
    table.insert(hints, { key = first(o.keys.submit_resolve), desc = labels.resolve or "Post & resolve" })
  end
  if o.alt then
    table.insert(hints, { key = first(o.alt.key), desc = o.alt.desc })
  end
  if o.brief then
    hints = vim.tbl_filter(function(h)
      return h.key ~= nil and h.key ~= first(o.keys.submit_resolve)
    end, hints)
    return hint.chunks(hints, { sep = "  " })
  end
  table.insert(hints, { key = first(o.keys.cancel_edit), desc = "Cancel" })
  local shown = vim.tbl_filter(function(h)
    return h.key ~= nil
  end, hints)
  local room = math.max(20, o.width - 2)
  local fit = hint.fit(shown, room)
  local chunks = hint.chunks(fit)
  local used = 0
  for _, c in ipairs(chunks) do
    used = used + vim.fn.strdisplaywidth(c[1])
  end
  if self.dirty and used + M.UNSAVED <= room then
    table.insert(chunks, { "● unsaved ", "GitlabDetailBorderEditing" })
  end
  return chunks
end

--- Is there text that would be lost? (Not what it was opened with.)
---@return boolean
function Composer:unsent()
  local text = vim.trim(self:text())
  return text ~= "" and text ~= vim.trim(self.seed)
end

--- The focus into the composer.
function Composer:focus()
  if not self.closed and vim.api.nvim_win_is_valid(self.win) then
    vim.api.nvim_set_current_win(self.win)
  end
end

--- Lay the composer over another place (what is under it was drawn again).
---@param win integer
---@param place gg.ui.ComposerPlace
---@param at? { col?: integer, width?: integer }
function Composer:move(win, place, at)
  if self.closed then
    return
  end
  local o = self.opts
  o.win, o.place = win, place
  o.col, o.width = at and at.col or o.col, at and at.width or o.width
  if vim.api.nvim_win_is_valid(self.win) and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_set_config, self.win, self:_config(self.rows or M.MIN_HEIGHT))
  end
end

-- its window, or the one it is laid over, was closed: with neither it ends,
-- the text kept in a register
---@private
function Composer:_check()
  if self.closed or (vim.api.nvim_win_is_valid(self.win) and vim.api.nvim_win_is_valid(self.opts.win)) then
    return
  end
  if vim.api.nvim_buf_is_valid(self.buf) and self:unsent() then
    vim.fn.setreg('"', self:text())
    vim.notify('gg.ui: the comment was not sent; its text is in the register "', vim.log.levels.WARN)
  end
  self:_finish(false)
end

--- The text.
---@return string
function Composer:text()
  return table.concat(vim.api.nvim_buf_get_lines(self.buf, 0, -1, false), "\n")
end

-- grow with the text, the placeholder, the unsaved mark
---@private
function Composer:_changed()
  if self.closed or not vim.api.nvim_win_is_valid(self.win) then
    return
  end
  local text = self:text()
  local n = vim.api.nvim_buf_line_count(self.buf)
  local h = math.max(M.MIN_HEIGHT, math.min(M.MAX_HEIGHT, n))
  if h ~= self.rows then
    self.rows = h
    if self.opts.on_height then
      self.opts.on_height(h + 2)
    end
  end
  local cfg = self:_config(h)
  local dirty = text ~= self.seed
  local footer_changed = dirty ~= self.dirty
  self.dirty = dirty
  if footer_changed then
    cfg.footer = self:_footer()
    cfg.footer_pos = "left"
  end
  pcall(vim.api.nvim_win_set_config, self.win, cfg)
  vim.api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
  if text == "" and self.opts.placeholder then
    vim.api.nvim_buf_set_extmark(self.buf, self.ns, 0, 0, {
      virt_text = { { self.opts.placeholder, "GitlabEditPlaceholder" } },
      virt_text_pos = "overlay",
    })
  end
end

-- "@us" before the cursor: offer the matching usernames
---@private
function Composer:_mention()
  if not self.opts.mentions then
    return
  end
  local row, col = unpack(vim.api.nvim_win_get_cursor(self.win))
  local line = vim.api.nvim_buf_get_lines(self.buf, row - 1, row, false)[1] or ""
  local at, query = line:sub(1, col):match("()@([%w%._%-]*)$")
  if not at then
    return
  end
  local items = complete.match(query, self.opts.mentions())
  self.last_items = items
  if #items > 0 and vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
    vim.fn.complete(at + 1, vim.tbl_map(function(c)
      return { word = c.word, menu = c.menu }
    end, items))
  end
end

---@private
function Composer:_finish(posted)
  if self.closed then
    return
  end
  self.closed = true
  pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
  if self.opts.group then
    self.opts.group:allow(self.win, false)
  end
  vim.cmd("stopinsert")
  if vim.api.nvim_win_is_valid(self.win) then
    pcall(vim.api.nvim_win_close, self.win, true)
  end
  pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  self.opts.on_close(posted)
end

--- Post (and resolve). Empty text is refused unless `allow_empty`.
---@param resolve boolean
---@param alt? boolean submitted with the `alt` key
function Composer:submit(resolve, alt)
  if self.closed or self.saving then
    return
  end
  local text = vim.trim(self:text())
  if text == "" and not self.opts.allow_empty then
    vim.notify("gg.ui: " .. (self.opts.empty or "the comment is empty"), vim.log.levels.WARN)
    return
  end
  self.saving = true
  vim.cmd("stopinsert")
  self.opts.on_submit(text, resolve == true, function(ok)
    self.saving = false
    if ok then
      self:_finish(true)
    end
  end, alt == true)
end

--- Close without posting; asks first when there is text to lose.
function Composer:cancel()
  if self.saving or self.closed then
    return
  elseif not self:unsent() then
    return self:_finish(false)
  end
  confirm.ask("Discard what you wrote?", function()
    self:_finish(false)
  end)
end

return M
