--- A rounded floating window over a scratch buffer.
---
--- A border can carry a left and a right label: `title` + `title_right`,
--- `footer` + `footer_right` (see `gg.ui.lib.border_label`). The two are
--- joined for the window's width, so they are rebuilt whenever it changes;
--- `gg.ui.components.float_group` does that for its members.
local border_label = require("gg.ui.lib.border_label")

local M = {}

---@class gg.ui.FloatSpec
---@field rect gg.ui.Rect
---@field title? string|gg.ui.Chunk[]
---@field footer? string|gg.ui.Chunk[]
---@field title_right? string|gg.ui.Chunk[] a second label at the right end of the top border
---@field footer_right? string|gg.ui.Chunk[] a second label at the right end of the bottom border
---@field label_hl? string the border's highlight group, for the fill between two labels (default "FloatBorder")
---@field enter? boolean focus the window (default false)
---@field buf? integer use this buffer instead of a new scratch buffer
---@field filetype? string
---@field win_opts? table<string, any> window-local options
---@field zindex? integer default 50
---@field focusable? boolean default true
---@field hide? boolean open hidden (default false)
---@field border? string|string[] default "rounded"

---@class gg.ui.Float
---@field win integer
---@field buf integer
---@field scratch? boolean the buffer was made for it

--- A new scratch buffer (not listed). It stays when something else is shown in
--- its window; `close` deletes it with the window.
---@param filetype? string
---@return integer
function M.scratch(filetype)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buftype = "nofile"
  if filetype then
    vim.bo[buf].filetype = filetype
  end
  return buf
end

--- Name the buffer of a box: what a tabline shows while it has the focus.
---@param buf integer
---@param name string
function M.name(buf, name)
  for i = 1, 20 do
    -- (another one may have the name)
    if pcall(vim.api.nvim_buf_set_name, buf, i == 1 and name or ("%s (%d)"):format(name, i)) then
      return
    end
  end
end

-- one border's text: the label alone, or left + fill + right for `width`
local function border_text(left, right, width, hl)
  if right == nil then
    return left
  end
  local chunks = border_label.join(left, right, width, hl)
  return #chunks > 0 and chunks or ""
end

-- the window options that make a window look like a float of ours
local STYLE = {
  "breakindent", "colorcolumn", "concealcursor", "conceallevel", "cursorcolumn", "cursorline", "fillchars", "foldcolumn",
  "foldenable", "foldexpr", "foldlevel", "foldmethod", "foldtext", "linebreak", "list", "number", "relativenumber", "scrolloff",
  "signcolumn", "spell", "statuscolumn", "winhighlight", "wrap",
}

-- what `style = "minimal"` sets again on every buffer that enters the float
local MINIMAL = {
  colorcolumn = "",
  cursorcolumn = false,
  cursorline = false,
  foldcolumn = "0",
  list = false,
  number = false,
  relativenumber = false,
  signcolumn = "auto",
  spell = false,
  statuscolumn = "",
}

-- only ever the float's: its colours, and what "minimal" makes of them
local ALWAYS = { winhighlight = true, fillchars = true }

-- remember what the window is meant to show, and how it looks
local function mark(win, buf)
  local style = {}
  for _, name in ipairs(STYLE) do
    style[name] = vim.api.nvim_get_option_value(name, { win = win })
  end
  vim.w[win].gg_float = { buf = buf, style = style }
end

--- The float's buffer is about to be left: remember how the window looks now,
--- with the options its screen set since.
---@param win integer
function M.leaving(win)
  local own = vim.w[win].gg_float
  if own and vim.api.nvim_win_get_buf(win) == own.buf then
    mark(win, own.buf)
  end
end

--- Show `buf` in a float, with `opts` as its window options. Every buffer a
--- screen puts into its floats goes through here: any other one was brought
--- in by the user (`foreign`).
---@param win integer
---@param buf integer
---@param opts? table<string, any>
function M.show(win, buf, opts)
  vim.w[win].gg_float = { buf = buf, style = {} }
  vim.api.nvim_win_set_buf(win, buf)
  for name, value in pairs(opts or {}) do
    pcall(vim.api.nvim_set_option_value, name, value, { win = win })
  end
  mark(win, buf)
end

--- Is `buf` what the screen shows in float `win`?
---@param win integer
---@param buf integer
---@return boolean
function M.owns(win, buf)
  local own = vim.w[win].gg_float
  return own ~= nil and own.buf == buf
end

--- Put the screen's own buffer back into a float the user opened a file in.
---@param win integer
---@return boolean ok false when that buffer is gone
function M.restore(win)
  local own = vim.w[win].gg_float
  if not own or not vim.api.nvim_buf_is_valid(own.buf) then
    return false
  end
  M.show(win, own.buf, own.style)
  return true
end

--- The buffer in a float that the screen did not put there (`:edit`,
--- `:buffer`, `gf`, `<C-o>`, …), or nil.
---@param win integer
---@return integer|nil
function M.foreign(win)
  local own = vim.api.nvim_win_is_valid(win) and vim.w[win].gg_float
  local buf = own and vim.api.nvim_win_get_buf(win)
  return own and buf ~= own.buf and buf or nil
end

---@class gg.ui.Guest a buffer on its way out of a float
---@field buf integer
---@field view table
---@field style table<string, any> how the float looked before it came
---@field own table<string, any> the window options it brought itself (a filetype plugin's)

--- What `settle` needs to show the user's buffer elsewhere (before the float
--- closes).
---@param win integer
---@return gg.ui.Guest
function M.guest(win)
  local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local style, own = vim.w[win].gg_float.style, {}
  for name, value in pairs(style) do
    local now = vim.api.nvim_get_option_value(name, { win = win })
    if not ALWAYS[name] and now ~= value and now ~= MINIMAL[name] then
      own[name] = now
    end
  end
  return { buf = vim.api.nvim_win_get_buf(win), view = view, style = style, own = own }
end

--- Show a buffer that came out of a float in the current window, looking
--- like any other: Neovim (before 0.13) gives a buffer the window options it
--- had last, so those of the float are taken off again. What a filetype
--- plugin set comes along.
---@param guest gg.ui.Guest
function M.settle(guest)
  if not vim.api.nvim_buf_is_valid(guest.buf) then
    return
  end
  if not pcall(vim.api.nvim_win_set_buf, 0, guest.buf) then
    vim.cmd.sbuffer(guest.buf) -- the window keeps a changed buffer ('nohidden')
  end
  for name, value in pairs(guest.style) do
    local now = vim.api.nvim_get_option_value(name, { win = 0 })
    local want = guest.own[name]
    if want == nil and (ALWAYS[name] or now == value or now == MINIMAL[name]) then
      want = vim.go[name]
    end
    if want ~= nil and want ~= now then
      vim.api.nvim_set_option_value(name, want, { win = 0, scope = "local" })
    end
  end
  vim.fn.winrestview(guest.view)
end

local function win_config(spec)
  local cfg = {
    relative = "editor",
    row = spec.rect.row,
    col = spec.rect.col,
    width = spec.rect.width,
    height = spec.rect.height,
    border = spec.border or "rounded",
    style = "minimal",
    zindex = spec.zindex or 50,
    focusable = spec.focusable ~= false,
    hide = spec.hide == true,
  }
  if spec.title or spec.title_right then
    cfg.title = border_text(spec.title, spec.title_right, spec.rect.width, spec.label_hl)
    cfg.title_pos = "left"
  end
  if spec.footer or spec.footer_right then
    cfg.footer = border_text(spec.footer, spec.footer_right, spec.rect.width, spec.label_hl)
    cfg.footer_pos = "left"
  end
  return cfg
end

--- Open a float.
---@param spec gg.ui.FloatSpec
---@return gg.ui.Float
function M.open(spec)
  local buf = spec.buf or M.scratch(spec.filetype)
  local win = vim.api.nvim_open_win(buf, spec.enter == true, win_config(spec))
  for k, v in pairs(spec.win_opts or {}) do
    vim.api.nvim_set_option_value(k, v, { win = win })
  end
  mark(win, buf)
  return { win = win, buf = buf, scratch = spec.buf == nil }
end

--- Write a document into a buffer: lines, highlights, whole-line backgrounds.
---@param buf integer
---@param d gg.ui.Doc
---@param ns? integer
function M.write(buf, d, ns)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  ns = ns or vim.api.nvim_create_namespace("gg.ui.doc")
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, d.lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(d.line_hls) do
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, h.row, 0, { line_hl_group = h.hl, priority = 10 })
  end
  for _, m in ipairs(d.marks) do
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, m.row, m.col, {
      end_row = m.end_row,
      end_col = m.end_col,
      hl_group = m.hl,
      hl_eol = m.hl_eol,
      priority = m.priority or 100,
      strict = false,
    })
  end
end

--- Close a float `open` made, and delete its buffer when that was new.
---@param f gg.ui.Float
function M.close(f)
  if vim.api.nvim_win_is_valid(f.win) then
    pcall(vim.api.nvim_win_close, f.win, true)
  end
  if f.scratch and vim.api.nvim_buf_is_valid(f.buf) then
    pcall(vim.api.nvim_buf_delete, f.buf, { force = true })
  end
end

--- Move/resize a float and optionally change its title or footer.
---@param win integer
---@param rect gg.ui.Rect
---@param extra? { title?: string|gg.ui.Chunk[], footer?: string|gg.ui.Chunk[], title_right?: string|gg.ui.Chunk[], footer_right?: string|gg.ui.Chunk[], label_hl?: string, hide?: boolean, border?: string|string[], focusable?: boolean }
function M.update(win, rect, extra)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  extra = extra or {}
  local cfg = win_config({
    rect = rect,
    title = extra.title,
    footer = extra.footer,
    title_right = extra.title_right,
    footer_right = extra.footer_right,
    label_hl = extra.label_hl,
    hide = extra.hide,
    border = extra.border,
    focusable = extra.focusable,
  })
  cfg.style = nil -- "minimal" can only be set when the window is created
  cfg.zindex = nil -- keep the window's own
  -- the title and footer stay unless given (a border change would drop them)
  if not (extra.title or extra.title_right) then
    cfg.title = nil
  end
  if not (extra.footer or extra.footer_right) then
    cfg.footer = nil
  end
  vim.api.nvim_win_set_config(win, cfg)
end

--- Hide or show a float (Neovim 0.10 `hide`), keeping everything else.
---@param win integer
---@param hidden boolean
function M.set_hidden(win, hidden)
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_set_config(win, { hide = hidden })
  end
end

--- Set the title and/or footer of a float, keeping its geometry. With
--- `title_right` / `footer_right` the border gets a left and a right label,
--- joined for the window's current width.
---@param win integer
---@param opts { title?: string|gg.ui.Chunk[], footer?: string|gg.ui.Chunk[], title_right?: string|gg.ui.Chunk[], footer_right?: string|gg.ui.Chunk[], label_hl?: string }
function M.set_text(win, opts)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  -- title/footer need the border in the same call
  local cfg = { border = "rounded" }
  local width = vim.api.nvim_win_get_width(win)
  if opts.title or opts.title_right then
    cfg.title = border_text(opts.title, opts.title_right, width, opts.label_hl)
    cfg.title_pos = "left"
  end
  if opts.footer or opts.footer_right then
    cfg.footer = border_text(opts.footer, opts.footer_right, width, opts.label_hl)
    cfg.footer_pos = "left"
  end
  if cfg.title or cfg.footer then
    vim.api.nvim_win_set_config(win, cfg)
  end
end

return M
