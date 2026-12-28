--- Highlight groups of the UI. Every group is defined with `default = true`
--- (the tints of a diff: only where the user has none, `define_tints`)
--- and linked to a standard group, so colourschemes and users can override it.
--- Label groups (`GitlabLabel_<hex>`) are created on demand from GitLab's
--- label colours.
local M = {}

--- { name, link } in definition order.
M.LINKS = {
  { "GitlabPickerBorder", "FloatBorder" },
  { "GitlabPickerBorderActive", "Function" },
  { "GitlabPickerTitle", "FloatTitle" },
  { "GitlabPickerFooter", "Comment" },
  -- a ticked item of a multiple choice (gg.ui.components.select)
  { "GitlabSelectTick", "DiagnosticOk" },
  { "GitlabPickerPrompt", "Function" },
  { "GitlabTab", "Comment" },
  { "GitlabTabActive", "PmenuSel" },
  { "GitlabColumnHeader", "Title" },
  { "GitlabTableBorder", "NonText" },
  { "GitlabSeparator", "NonText" },
  { "GitlabMilestoneEdge", "NonText" },
  { "GitlabMilestoneEdgeActive", "Function" },
  { "GitlabMilestoneName", "Special" },
  { "GitlabMilestoneTitle", "Bold" },
  { "GitlabDueSoon", "DiagnosticWarn" },
  { "GitlabDueOverdue", "DiagnosticError" },
  { "GitlabProgressDone", "DiagnosticOk" },
  { "GitlabProgressTodo", "NonText" },
  { "GitlabProgressText", "Comment" },
  { "GitlabIid", "Comment" },
  { "GitlabUnassigned", "NonText" },
  { "GitlabEmpty", "NonText" },
  { "GitlabStateOpened", "DiagnosticOk" },
  { "GitlabStateClosed", "Statement" },
  { "GitlabCursorMark", "Function" },
  { "GitlabCursorLine", "CursorLine" },
  { "GitlabLabelFallback", "Comment" },
  -- merge requests
  { "GitlabDraft", "Comment" },
  { "GitlabBranchSource", "Statement" },
  { "GitlabBranchTarget", "Comment" },
  { "GitlabPipelineSuccess", "DiagnosticOk" },
  { "GitlabPipelineFailed", "DiagnosticError" },
  { "GitlabPipelineRunning", "DiagnosticWarn" },
  { "GitlabPipelinePending", "Comment" },
  { "GitlabPipelineManual", "Comment" },
  { "GitlabPipelineCanceled", "Comment" },
  { "GitlabPipelineSkipped", "NonText" },
  -- the same green and red as the pipeline icons; foreground only (Diff*
  -- groups carry a background)
  { "GitlabDiffAdd", "GitlabPipelineSuccess" },
  { "GitlabDiffDelete", "GitlabPipelineFailed" },
  -- the review: the line numbers (the tints: `DIFF_TINTS`)
  { "GitlabDiffLineNr", "LineNr" },
  { "GitlabDiffHunk", "GitlabDetailDim" },
  { "GitlabDiffGap", "GitlabDetailDim" },
  { "GitlabDiffViewed", "DiagnosticOk" },
  { "GitlabDiffCurrent", "Function" },
  -- the edit mode: lines changed in the buffer and not committed yet
  { "GitlabDiffPending", "GitlabPipelineRunning" },
  { "GitlabDiffPendingLine", "DiffChange" },
  -- resolving conflicts: the sides, the base, the markers, the conflict
  -- under the cursor, filler rows and the files' marks
  { "GitlabMergeOurs", "DiffChange" },
  { "GitlabMergeTheirs", "DiffAdd" },
  { "GitlabMergeBase", "DiffText" },
  { "GitlabMergeOursSign", "GitlabPipelineRunning" },
  { "GitlabMergeTheirsSign", "GitlabPipelineSuccess" },
  { "GitlabMergeCurrent", "Visual" },
  { "GitlabMergeMarker", "GitlabDetailDim" },
  { "GitlabMergeFiller", "NonText" },
  { "GitlabMergeResolved", "DiagnosticOk" },
  -- the blame column (gitsigns-like)
  { "GitlabBlameAuthor", "Normal" },
  { "GitlabBlameDate", "Normal" },
  { "GitlabBlameSummary", "Comment" },
  { "GitlabBlameCurrent", "CursorLine" },
  { "GitlabMergeConflict", "DiagnosticError" },
  -- the dashboard: why something is in the inbox, the bars of the commits
  -- per day, what the filter found in a project's name
  { "GitlabInboxFailed", "DiagnosticError" },
  { "GitlabInboxReview", "Function" },
  { "GitlabInboxMention", "Special" },
  { "GitlabInboxApproved", "DiagnosticOk" },
  { "GitlabInboxAssigned", "Statement" },
  { "GitlabInboxTodo", "DiagnosticWarn" },
  { "GitlabInboxYours", "Comment" },
  { "GitlabDashboardActivity", "DiagnosticOk" },
  { "GitlabDashboardMatch", "Search" },
  -- pipelines
  { "GitlabRefDefault", "Special" },
  { "GitlabRefTag", "Constant" },
  { "GitlabSha", "DiagnosticWarn" },
  { "GitlabPipelineSource", "Comment" },
  { "GitlabPipelineSourceSchedule", "DiagnosticWarn" },
  -- detail views; dimmed text is plain gray (Comment's colour, never italic)
  { "GitlabDetailBorder", "GitlabTableBorder" },
  -- while something is edited: its box border and its sidebar label
  { "GitlabDetailBorderEditing", "DiagnosticWarn" },
  { "GitlabDetailLabelEditing", "DiagnosticWarn" },
  { "GitlabFieldEdit", "NormalFloat" },
  { "GitlabEditPlaceholder", "GitlabDetailDim" },
  { "GitlabDetailTabActive", "GitlabPickerTitle" }, -- like the picker's " Table " title
  { "GitlabDetailBreadcrumb", "GitlabDetailDim" },
  { "GitlabDetailRef", "DiagnosticWarn" },
  { "GitlabDetailMeta", "GitlabDetailDim" },
  { "GitlabDetailLabel", "GitlabDetailDim" },
  { "GitlabDetailMuted", "GitlabDetailDim" },
  { "GitlabDetailDivider", "NonText" },
  { "GitlabDetailAccent", "Function" },
  { "GitlabDetailHashtag", "DiagnosticWarn" },
  { "GitlabDetailDate", "Constant" },
  { "GitlabDetailError", "DiagnosticError" },
  { "GitlabDetailPositive", "DiagnosticOk" },
  { "GitlabDetailTab", "GitlabDetailDim" },
  { "GitlabMilestoneRef", "Special" },
  { "GitlabTaskOpen", "DiagnosticWarn" },
  { "GitlabTaskDone", "DiagnosticOk" },
  { "GitlabTaskDoneText", "GitlabDetailDim" },
  { "GitlabProgressDoing", "Constant" },
  { "GitlabChipFallback", "Visual" },
  { "GitlabCard", "CursorLine" },
  { "GitlabStateMerged", "Constant" },
  -- the activity timeline
  { "GitlabTimelineDay", "Title" },
  { "GitlabTimelineRule", "NonText" },
  { "GitlabTimelineTime", "GitlabDetailDim" },
  { "GitlabTimelineIcon", "GitlabDetailDim" },
  { "GitlabTimelineVerb", "GitlabDetailDim" },
  { "GitlabTimelineRef", "Special" },
  { "GitlabTimelineGuide", "NonText" },
  { "GitlabTimelineMore", "GitlabDetailDim" },
  -- comment boxes: an author's border takes the author's colour
  { "GitlabCommentBorder", "GitlabDetailBorder" },
  { "GitlabBadgeYou", "DiagnosticInfo" },
  { "GitlabBadgeResolved", "DiagnosticOk" },
  { "GitlabBadgeUnresolved", "DiagnosticWarn" },
  { "GitlabBadgeContext", "Special" },
  { "GitlabBadgePending", "DiagnosticWarn" },
  { "GitlabBadgeOutdated", "GitlabDetailDim" },
  { "GitlabReaction", "GitlabDetailDim" },
  -- a review's threads: how one stands (its card, its line to the code)
  { "GitlabThreadUnresolved", "GitlabBadgeUnresolved" },
  { "GitlabThreadResolved", "GitlabBadgeResolved" },
  { "GitlabThreadPending", "DiagnosticInfo" },
  { "GitlabThreadPlain", "GitlabDetailDim" },
  -- strips (merge readiness, milestone dates)
  { "GitlabStripDone", "DiagnosticOk" },
  { "GitlabStripPending", "DiagnosticWarn" },
  { "GitlabStripFailed", "DiagnosticError" },
  { "GitlabStripRule", "NonText" },
  { "GitlabStripMuted", "GitlabDetailDim" },
  { "GitlabStripMerged", "Constant" },
  { "GitlabTimelineBar", "Special" },
  { "GitlabTimelineOverdue", "DiagnosticError" },
  -- commits
  { "GitlabCommitFeat", "DiagnosticOk" },
  { "GitlabCommitFix", "DiagnosticWarn" },
  { "GitlabCommitTest", "DiagnosticWarn" },
  { "GitlabCommitMerge", "Constant" },
  { "GitlabCommitDocs", "Function" },
  { "GitlabCommitRefactor", "Special" },
  { "GitlabCommitRevert", "DiagnosticError" },
  { "GitlabCommitOther", "GitlabDetailDim" },
  -- pipeline graph and job log
  { "GitlabGraphBorder", "NonText" },
  { "GitlabGraphSelected", "Function" },
  { "GitlabGraphMore", "GitlabDetailDim" },
  { "GitlabGraphStage", "Title" },
  { "GitlabLogError", "DiagnosticError" },
  { "GitlabLogWarn", "DiagnosticWarn" },
  { "GitlabLogInfo", "Function" },
  { "GitlabLogOk", "DiagnosticOk" },
  { "GitlabLogSection", "Function" },
  { "GitlabLogErrorLine", "DiffDelete" },
  { "GitlabLogWarnLine", "DiffChange" },
  { "GitlabLogTail", "Special" },
  { "GitlabBadgeFollow", "DiagnosticOk" },
  { "GitlabAnsiBlack", "GitlabDetailDim" },
  { "GitlabAnsiRed", "DiagnosticError" },
  { "GitlabAnsiGreen", "DiagnosticOk" },
  { "GitlabAnsiYellow", "DiagnosticWarn" },
  { "GitlabAnsiBlue", "Function" },
  { "GitlabAnsiMagenta", "Constant" },
  { "GitlabAnsiCyan", "Special" },
  { "GitlabAnsiWhite", "Normal" },
  -- local git: status letters, sections, branches
  { "GitlabGitAdded", "DiagnosticOk" },
  { "GitlabGitDeleted", "DiagnosticError" },
  { "GitlabGitModified", "DiagnosticWarn" },
  { "GitlabGitRenamed", "Function" },
  { "GitlabGitConflict", "DiagnosticError" },
  { "GitlabGitUntracked", "GitlabDetailDim" },
  { "GitlabGitSection", "Title" },
  { "GitlabGitHead", "Function" },
  { "GitlabGitMarked", "DiagnosticWarn" },
  { "GitlabGitRemote", "Comment" },
  { "GitlabGitAhead", "DiagnosticWarn" },
  { "GitlabGitBehind", "DiagnosticInfo" },
  { "GitlabGitAuthor", "Special" },
  -- an inline diff in the status: the function a hunk is in, its rule
  { "GitlabGitHunkSection", "Function" },
  { "GitlabGitHunkRule", "NonText" },
  -- the commit graph: a lane no branch names is muted (the others:
  -- `LANE_COLORS`)
  { "GitlabGitGraphLine", "Comment" },
  { "GitlabGitGraphAhead", "GitlabGitAhead" },
  { "GitlabGitGraphBehind", "GitlabGitBehind" },
  { "GitlabGitLogRule", "NonText" },
  -- the rebase editor's actions and the rebase in progress
  { "GitlabGitRebasePick", "Normal" },
  { "GitlabGitRebaseReword", "Function" },
  { "GitlabGitRebaseSquash", "Constant" },
  { "GitlabGitRebaseMoved", "DiagnosticWarn" },
  { "GitlabGitRebaseDone", "GitlabDetailDim" },
  { "GitlabGitRebaseStopped", "DiagnosticError" },
  { "GitlabGitRebaseWarn", "DiagnosticWarn" },
  -- git signs in the sign column (|gg-ui-git-signs|): Neovim's diff colours
  { "GitlabGitSignAdd", "Added" },
  { "GitlabGitSignChange", "Changed" },
  { "GitlabGitSignDelete", "Removed" },
  { "GitlabGitSignTopDelete", "GitlabGitSignDelete" },
  { "GitlabGitSignChangeDelete", "GitlabGitSignChange" },
  { "GitlabGitSignUntracked", "GitlabGitSignAdd" },
  -- creation popups: the title float's border per kind, keys, submit label
  { "GitlabCreateIssue", "Function" },
  { "GitlabCreateMR", "Statement" },
  { "GitlabCreateMilestone", "Special" },
  { "GitlabCreatePipeline", "DiagnosticOk" },
  { "GitlabCreateCommit", "Constant" },
  { "GitlabCreateCountLong", "DiagnosticWarn" },
  { "GitlabCreateCountTooLong", "DiagnosticError" },
  { "GitlabCreateKey", "DiagnosticWarn" },
  { "GitlabCreateSubmit", "DiagnosticOk" },
  { "GitlabCreateError", "DiagnosticError" },
  { "GitlabCreateHint", "GitlabDetailDim" },
  { "GitlabCreateDim", "GitlabDetailDim" },
  -- one colour per user (a stable hash picks the group), see gg.ui.lib.user_hl
  { "GitlabUser1", "Function" },
  { "GitlabUser2", "Special" },
  { "GitlabUser3", "Constant" },
  { "GitlabUser4", "Statement" },
  { "GitlabUser5", "String" },
  { "GitlabUser6", "Type" },
  { "GitlabUser7", "Identifier" },
  { "GitlabUser8", "PreProc" },
  { "GitlabCommentBorder1", "GitlabUser1" },
  { "GitlabCommentBorder2", "GitlabUser2" },
  { "GitlabCommentBorder3", "GitlabUser3" },
  { "GitlabCommentBorder4", "GitlabUser4" },
  { "GitlabCommentBorder5", "GitlabUser5" },
  { "GitlabCommentBorder6", "GitlabUser6" },
  { "GitlabCommentBorder7", "GitlabUser7" },
  { "GitlabCommentBorder8", "GitlabUser8" },
}
--- Pills: { name, group whose text colour becomes the background }.
M.PILLS = {
  { "GitlabPillOpened", "DiagnosticOk" },
  { "GitlabPillClosed", "Constant" },
  { "GitlabPillMerged", "Constant" },
  { "GitlabPillDraft", "Comment" },
  { "GitlabPillDeclined", "DiagnosticError" },
  { "GitlabPillActive", "DiagnosticOk" },
  { "GitlabPillUpcoming", "Function" },
  { "GitlabPillOverdue", "DiagnosticError" },
  { "GitlabPillRunning", "Special" },
  { "GitlabPillPending", "DiagnosticWarn" },
  { "GitlabPillPassed", "DiagnosticOk" },
  { "GitlabPillFailed", "DiagnosticError" },
  { "GitlabPillCanceled", "Comment" },
  { "GitlabPillManual", "DiagnosticWarn" },
  -- the state badge of the merge requests table
  { "GitlabPillApproved", "DiagnosticOk" },
  { "GitlabPillConflict", "DiagnosticError" },
  { "GitlabPillChanges", "DiagnosticError" },
  { "GitlabPillThreads", "DiagnosticWarn" },
  { "GitlabPillReview", "Function" },
  { "GitlabPillBlocked", "DiagnosticWarn" },
  { "GitlabPillOpen", "Comment" },
  { "GitlabChipFeat", "DiagnosticOk" },
  { "GitlabChipFix", "DiagnosticWarn" },
  { "GitlabChipTest", "DiagnosticWarn" },
  { "GitlabChipMerge", "Constant" },
  { "GitlabChipDocs", "Function" },
  { "GitlabChipRefactor", "Special" },
  { "GitlabChipRevert", "DiagnosticError" },
  { "GitlabChipOther", "Comment" },
  { "GitlabCommentAvatar", "Function" },
}

--- { name, source } groups that take only the source's text colour: no
--- background, no bold or italic (the artifacts tree).
M.FOREGROUND = {
  { "GitlabTreeGuide", "NonText" },
  { "GitlabTreeChevron", "Function" },
  { "GitlabArtifactJob", "Comment" },
  { "GitlabArtifactKept", "DiagnosticOk" },
  { "GitlabArtifactExpiring", "DiagnosticWarn" },
  { "GitlabFileMarkdown", "String" },
  { "GitlabFileData", "DiagnosticWarn" },
  { "GitlabFileSecurity", "DiagnosticError" },
  { "GitlabFileArchive", "Statement" },
  { "GitlabFileCode", "Special" },
  { "GitlabFileEnv", "Type" },
}

local function resolved(name)
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return ok and hl or {}
end

--- Where the lane colours of the commit graph (`GitlabGitGraph1` … `6`) come
--- from: the first six that can be told apart in the colourscheme.
M.LANE_COLORS = {
  "Function",
  "DiagnosticWarn",
  "DiagnosticOk",
  "Special",
  "Constant",
  "DiagnosticInfo",
  "Statement",
  "DiagnosticError",
  "Identifier",
  "Type",
  "PreProc",
  "DiagnosticHint",
}
--- Two colours closer than this (in RGB, 0 to 441) look the same.
M.LANE_DISTANCE = 35

--- The lanes of the commit graph (`GitlabGitGraph<name>`): each has a label
--- group (`GitlabGitLabel<name>`: the lane's colour on a tint of it) and one
--- for what is checked out (`GitlabGitLabelHead<name>`: filled with it).
M.LANES = { "1", "2", "3", "4", "5", "6", "Ahead", "Behind", "Line" }

--- Staged git signs: { name, the unstaged sign's group }. Their colour is
--- the unstaged one halfway to the background.
M.STAGED_SIGNS = {
  { "GitlabGitSignStagedAdd", "GitlabGitSignAdd" },
  { "GitlabGitSignStagedChange", "GitlabGitSignChange" },
  { "GitlabGitSignStagedDelete", "GitlabGitSignDelete" },
  { "GitlabGitSignStagedTopDelete", "GitlabGitSignTopDelete" },
  { "GitlabGitSignStagedChangeDelete", "GitlabGitSignChangeDelete" },
  { "GitlabGitSignStagedUntracked", "GitlabGitSignUntracked" },
}

--- `fg` moved `share` (0..1) of the way to `bg` (24-bit colours).
---@param fg integer
---@param bg integer
---@param share number
---@return integer
function M.blend(fg, bg, share)
  local out = 0
  for shift = 16, 0, -8 do
    local a = math.floor(fg / 2 ^ shift) % 256
    local b = math.floor(bg / 2 ^ shift) % 256
    out = out * 256 + math.floor(a + (b - a) * share + 0.5)
  end
  return out
end

--- A background in the hue of `color`: `share` (0..1) of it on `bg`. Text
--- colours are pale on a dark background and dark on a light one, and as
--- they are they would hardly show their hue: the colour is taken at half
--- lightness, on a light background a little darker (green would get lost).
---@param color integer
---@param bg integer
---@param share number
---@return integer
function M.tint(color, bg, share)
  local function channels(c)
    return { math.floor(c / 65536) % 256, math.floor(c / 256) % 256, c % 256 }
  end
  local c, b = channels(color), channels(bg)
  local max, min = math.max(c[1], c[2], c[3]), math.min(c[1], c[2], c[3])
  if max == min then
    return M.blend(bg, color, share)
  end
  local lightness = 0.299 * b[1] + 0.587 * b[2] + 0.114 * b[3] > 127 and 0.36 or 0.5
  local saturation = (max - min) / (255 - math.abs(max + min - 255))
  local chroma = saturation * (1 - math.abs(2 * lightness - 1))
  local full = 0
  for i = 1, 3 do
    local v = lightness + chroma * ((c[i] - min) / (max - min) - 0.5)
    full = full * 256 + math.floor(255 * v + 0.5)
  end
  return M.blend(bg, full, share)
end

--- The backgrounds of a diff: { name, the group whose text colour it is a
--- tint of, how much of it, the group that gives its colours in a terminal
--- without `termguicolors` }. Backgrounds only, so the code keeps its
--- syntax colours.
M.DIFF_TINTS = {
  { "GitlabDiffAddLine", "GitlabDiffAdd", 0.17, "DiffAdd" },
  { "GitlabDiffDeleteLine", "GitlabDiffDelete", 0.17, "DiffDelete" },
  -- the words that differ inside a replaced line
  { "GitlabDiffAddText", "GitlabDiffAdd", 0.35, "DiffText" },
  { "GitlabDiffDeleteText", "GitlabDiffDelete", 0.35, "DiffText" },
  -- a thread's card, and the head of the one the cursor is on
  { "GitlabThreadCard", "Comment", 0.12, "CursorLine" },
  { "GitlabThreadActive", "Comment", 0.28, "Visual" },
}

-- what `define_tints` gave each group, to tell its own from a user's
-- (Neovim forgets a group's `default` when Normal changes)
local tints = {}

local function current(name)
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name })
  hl = ok and hl or {}
  hl.default = nil
  return hl
end

-- the tints of a diff; those defined here before are made again (their
-- colours are computed, not linked: they do not follow a new background)
local function define_tints()
  local bg = resolved("Normal").bg or (vim.o.background == "light" and 0xffffff or 0x000000)
  for _, t in ipairs(M.DIFF_TINTS) do
    local name, terminal = t[1], resolved(t[4])
    local now = current(name)
    local ours = next(now) == nil or vim.deep_equal(now, tints[name])
    if ours then
      local fg = resolved(t[2]).fg
      vim.api.nvim_set_hl(0, name, fg and {
        bg = M.tint(fg, bg, t[3]),
        ctermfg = terminal.ctermfg,
        ctermbg = terminal.ctermbg,
        cterm = terminal.cterm,
      } or { link = t[4] })
      tints[name] = current(name)
    end
  end
end

local function distance(a, b)
  local sum = 0
  for shift = 0, 16, 8 do
    local d = math.floor(a / 2 ^ shift) % 256 - math.floor(b / 2 ^ shift) % 256
    sum = sum + d * d
  end
  return math.sqrt(sum)
end

--- The groups of the six lane colours: those of `LANE_COLORS` that differ
--- from each other, from plain text and from the muted lanes; again from
--- the first when a colourscheme has fewer.
---@return string[]
function M.lane_groups()
  local out, seen = {}, {}
  for _, name in ipairs({ "Normal", "Comment" }) do
    table.insert(seen, resolved(name).fg)
  end
  for _, name in ipairs(M.LANE_COLORS) do
    local fg = resolved(name).fg
    local ok = fg ~= nil and #out < 6
    for _, other in ipairs(ok and seen or {}) do
      ok = ok and distance(fg, other) >= M.LANE_DISTANCE
    end
    if ok then
      table.insert(out, name)
      table.insert(seen, fg)
    end
  end
  local distinct = #out
  if distinct == 0 then
    return vim.list_slice(M.LANE_COLORS, 1, 6)
  end
  for i = distinct + 1, 6 do
    out[i] = out[(i - 1) % distinct + 1]
  end
  return out
end

--- Define (or re-define after a colourscheme change) every UI group.
function M.define()
  -- `Bold` is not a standard group; create it only when missing
  vim.api.nvim_set_hl(0, "Bold", { bold = true, default = true })
  for _, pair in ipairs(M.LINKS) do
    vim.api.nvim_set_hl(0, pair[1], { link = pair[2], default = true })
  end
  define_tints()
  -- Normal's text colour only: its background would cover the row highlight
  local normal_fg = resolved("Normal").fg
  vim.api.nvim_set_hl(0, "GitlabIssueTitle", { fg = normal_fg, default = true })
  vim.api.nvim_set_hl(0, "GitlabDue", { fg = normal_fg, default = true })
  -- hints: the key ("[I]") in blue and bold, the description in plain gray
  local key = { fg = resolved("Function").fg, bold = true, default = true }
  vim.api.nvim_set_hl(0, "GitlabHintKey", key)
  vim.api.nvim_set_hl(0, "GitlabHintText", { fg = resolved("Comment").fg, default = true })
  -- layered over a GitlabUserN group for the signed-in user
  vim.api.nvim_set_hl(0, "GitlabCurrentUser", { bold = true, default = true })
  -- detail views: plain gray for dimmed text, bright text and bold names
  vim.api.nvim_set_hl(0, "GitlabDetailDim", { fg = resolved("Comment").fg, default = true })
  -- what is not there yet: "write a new comment…", "+ link branch"
  vim.api.nvim_set_hl(0, "GitlabDetailPlaceholder", { fg = resolved("Comment").fg, italic = true, default = true })
  vim.api.nvim_set_hl(0, "GitlabDetailTitle", { fg = normal_fg, bold = true, default = true })
  vim.api.nvim_set_hl(0, "GitlabDetailValue", { fg = normal_fg, default = true })
  vim.api.nvim_set_hl(0, "GitlabTimelineActor", { fg = normal_fg, bold = true, default = true })
  vim.api.nvim_set_hl(0, "GitlabTimelineObject", { fg = normal_fg, default = true })
  vim.api.nvim_set_hl(0, "GitlabAnsiBold", { bold = true, default = true })
  -- creation popups: the title in Title's colour, bold; placeholders italic
  vim.api.nvim_set_hl(0, "GitlabCreateTitle", { fg = resolved("Title").fg or normal_fg, bold = true, default = true })
  vim.api.nvim_set_hl(0, "GitlabCreatePlaceholder", { fg = resolved("Comment").fg, italic = true, default = true })
  -- pills and type chips: the colour as background (reverse video)
  for _, p in ipairs(M.PILLS) do
    vim.api.nvim_set_hl(0, p[1], { fg = resolved(p[2]).fg, reverse = true, bold = true, default = true })
  end
  -- the artifacts tree: text colours only (a colourscheme may give the
  -- source groups a background); bold folders and pipeline ids,
  -- struck-through expired artifacts
  for _, p in ipairs(M.FOREGROUND) do
    vim.api.nvim_set_hl(0, p[1], { fg = resolved(p[2]).fg, default = true })
  end
  vim.api.nvim_set_hl(0, "GitlabTreeDir", { fg = resolved("Directory").fg, bold = true, default = true })
  vim.api.nvim_set_hl(0, "GitlabTreeRoot", { fg = normal_fg, bold = true, default = true })
  vim.api.nvim_set_hl(0, "GitlabArtifactExpired", { fg = resolved("NonText").fg, strikethrough = true, default = true })
  -- a dropped commit in the rebase editor
  vim.api.nvim_set_hl(0, "GitlabGitRebaseDrop", { fg = resolved("DiagnosticError").fg, strikethrough = true, default = true })
  -- the table hides the cursor; blend = 100 makes it invisible
  vim.api.nvim_set_hl(0, "GitlabHiddenCursor", { blend = 100, nocombine = true, default = true })
  -- staged git signs: the unstaged colour, dimmed towards the background
  local bg = resolved("Normal").bg or (vim.o.background == "light" and 0xffffff or 0x000000)
  for i, name in ipairs(M.lane_groups()) do
    vim.api.nvim_set_hl(0, "GitlabGitGraph" .. i, { link = name, default = true })
  end
  -- the labels of the commit graph: their lane's colour, on a tint of it
  local function label(name, from)
    local fg = resolved(from).fg
    if fg then
      vim.api.nvim_set_hl(0, name, { fg = fg, bg = M.blend(fg, bg, 0.8), default = true })
    else
      vim.api.nvim_set_hl(0, name, { link = from, default = true })
    end
    return fg
  end
  for _, lane in ipairs(M.LANES) do
    local fg = label("GitlabGitLabel" .. lane, "GitlabGitGraph" .. lane)
    vim.api.nvim_set_hl(0, "GitlabGitLabelHead" .. lane, { fg = fg, reverse = true, bold = true, default = true })
  end
  label("GitlabGitLabelRemote", "GitlabGitRemote")
  label("GitlabGitLabelTag", "GitlabRefTag")
  for _, p in ipairs(M.STAGED_SIGNS) do
    local fg = resolved(p[2]).fg
    if fg then
      vim.api.nvim_set_hl(0, p[1], { fg = M.blend(fg, bg, 0.5), default = true })
    else
      vim.api.nvim_set_hl(0, p[1], { link = p[2], default = true })
    end
  end
end

--- Define the groups now and again on every `ColorScheme`; the tints of a
--- diff also when 'background' changes (Neovim's own colours have no
--- `ColorScheme` event then).
function M.setup()
  M.define()
  local group = vim.api.nvim_create_augroup("gg.ui.highlights", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      M.define()
    end,
  })
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "background",
    callback = define_tints,
  })
end

--- The highlight group for a label colour ("#RRGGBB"), created on demand.
--- Invalid or missing colours fall back to `GitlabLabelFallback`.
---@param color string|nil
---@return string
function M.label(color)
  local hex = type(color) == "string" and color:match("^#(%x%x%x%x%x%x)$")
  if not hex then
    local short = type(color) == "string" and color:match("^#(%x%x%x)$")
    if not short then
      return "GitlabLabelFallback"
    end
    hex = short:gsub("(%x)", "%1%1")
  end
  hex = hex:lower()
  local name = "GitlabLabel_" .. hex
  vim.api.nvim_set_hl(0, name, { fg = "#" .. hex, default = true })
  return name
end

--- The chip group for a label colour ("#RRGGBB"): the colour as background
--- and black or white text, whichever reads better. Created on demand;
--- invalid colours fall back to `GitlabChipFallback`.
---@param color string|nil
---@return string
function M.chip(color)
  local hex = type(color) == "string" and color:match("^#(%x%x%x%x%x%x)$")
  if not hex then
    local short = type(color) == "string" and color:match("^#(%x%x%x)$")
    if not short then
      return "GitlabChipFallback"
    end
    hex = short:gsub("(%x)", "%1%1")
  end
  hex = hex:lower()
  local r, g, b = tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
  local luma = 0.299 * r + 0.587 * g + 0.114 * b
  local name = "GitlabChip_" .. hex
  vim.api.nvim_set_hl(0, name, { bg = "#" .. hex, fg = luma > 150 and "#000000" or "#ffffff", default = true })
  return name
end

return M
