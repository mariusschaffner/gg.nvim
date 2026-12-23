--- gg.ui.diff: the diff viewer, for any source of diffs.
---
--- A source (a merge request's review, the git index, a commit) opens it
--- with a `gg.ui.diff.Spec`: how to load the files, the file content behind
--- the unchanged lines, its own annotations, keys and panes. The viewer
--- itself knows nothing about GitLab or git; it requires only `gg.diff`,
--- `gg.ui.lib`, `gg.ui.components`, `gg.ui.highlights` and the detail screen
--- host (`gg.ui.runtime.host`, `editing`, `edit`).
---
--- Pure parts (tested without windows): `model` (files, rows, pairs),
--- `render`, `intraline`, `files` (the files pane). `viewed` stores the
--- viewed marks; `view` is the screen.
local M = {}

--- Open a diff viewer on the screen stack of `ctx`.
---@param ctx gg.ui.DetailCtx
---@param spec gg.ui.diff.Spec
---@return gg.ui.DiffView
function M.open(ctx, spec)
  return require("gg.ui.diff.view").open(ctx, spec)
end

return M
