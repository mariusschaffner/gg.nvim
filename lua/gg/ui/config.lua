--- UI configuration: defaults, validation and the effective options.
---
--- Separate from `require("gg").setup()` (the layers' configuration). Like those,
--- this is the only module-level state of the UI ("configured defaults").
local gg = require("gg.gitlab")

local M = {}

--- The default of `window`.
M.WINDOW = "tab"

---@alias gg.ui.Keymap string|string[]|false a key (lhs), several keys, or false to disable the mapping

---@class gg.ui.Keymaps
---@field focus_filter gg.ui.Keymap Table: focus the filter (default "/")
---@field filter_submit gg.ui.Keymap Filter: back to the table, keep the filter (default "<CR>")
---@field filter_clear gg.ui.Keymap Filter: clear the filter, back to the table (default "<Esc><Esc>")
---@field inspect_issue gg.ui.Keymap Table: inspect the issue under the cursor (default "i")
---@field inspect_milestone gg.ui.Keymap Table: inspect its milestone (default "I")
---@field next_tab gg.ui.Keymap Table: Open -> Closed -> All (default "L")
---@field prev_tab gg.ui.Keymap Table: All -> Closed -> Open (default "H")
---@field next_page gg.ui.Keymap Table: next page, wraps to the first; pipelines: load the next page (default "P")
---@field next_milestone gg.ui.Keymap Table: next milestone block (default "]m")
---@field prev_milestone gg.ui.Keymap Table: previous milestone block (default "[m")
---@field refresh gg.ui.Keymap Table: reload from the API (default "R")
---@field close gg.ui.Keymap Table: close the picker (default "q")
---@field next_view gg.ui.Keymap Table: next view, issues -> merge requests (default "<Tab>")
---@field prev_view gg.ui.Keymap Table: previous view (default "<S-Tab>")
---@field inspect_mr gg.ui.Keymap Table: inspect the merge request under the cursor (default { "i", "<CR>" })
---@field inspect_pipeline gg.ui.Keymap Table: inspect the pipeline under the cursor (default "i")
---@field help gg.ui.Keymap Every screen: its keys (default { "?", "g?" }; in a buffer that can be edited only the longer ones)
---@field jump_back gg.ui.Keymap Every screen: the screen below; on the first one, what the window showed before (default "<C-o>")
---@field close_all gg.ui.Keymap Detail: close every view, back to where `:Gitlab` started (default "Q")
---@field detail_next_tab gg.ui.Keymap Detail: next tab (default "<Tab>")
---@field detail_prev_tab gg.ui.Keymap Detail: previous tab (default "<S-Tab>")
---@field open_item gg.ui.Keymap Detail: open the row or card under the cursor (default { "i", "<CR>" })
---@field edit gg.ui.Keymap Detail, Description tab: edit the description in place (default { "i", "ee" })
---@field goto_milestone gg.ui.Keymap Issue detail: open the issue's milestone (default "gm")
---@field goto_mr gg.ui.Keymap Issue detail: open the linked merge request (default "gp")
---@field toggle_detail_split gg.ui.Keymap Issue / merge request detail: split with the merge request / issue, or back to one view (default "gS")
---@field focus_detail_split gg.ui.Keymap Split detail view: to the other half; without a split, the key's own meaning (default { "<C-w>w", "<C-w>j", "<C-w>k" })
---@field goto_pipeline gg.ui.Keymap Merge request detail: open the latest pipeline (default "gp")
---@field toggle_fold gg.ui.Keymap Detail: fold the thread under the cursor / the job log section (default "za")
---@field toggle_all_folds gg.ui.Keymap Detail: fold every thread (default "zA")
---@field log_follow gg.ui.Keymap Pipeline detail: follow the job log (default "F")
---@field log_focus gg.ui.Keymap Pipeline detail: from the graph into the job log (default "<CR>")
---@field graph_back gg.ui.Keymap Pipeline detail: from the job log back to the graph (default "<Esc>")
---@field graph_left gg.ui.Keymap Pipeline detail: previous stage (default "h")
---@field graph_right gg.ui.Keymap Pipeline detail: next stage (default "l")
---@field graph_down gg.ui.Keymap Pipeline detail: next job in the stage (default "j")
---@field graph_up gg.ui.Keymap Pipeline detail: previous job in the stage (default "k")
---@field edit_title gg.ui.Keymap Detail: edit the title (default "et")
---@field toggle_task gg.ui.Keymap Description: toggle the task under the cursor (default "x")
---@field edit_assignees gg.ui.Keymap Issue / merge request: edit the assignees (default "ea")
---@field edit_reviewers gg.ui.Keymap Merge request: edit the reviewers (default "er")
---@field edit_labels gg.ui.Keymap Issue / merge request: edit the labels (default "el")
---@field edit_milestone gg.ui.Keymap Issue / merge request: edit the milestone (default "em")
---@field edit_target_branch gg.ui.Keymap Merge request: edit the target branch (default "eb")
---@field edit_start_date gg.ui.Keymap Issue / milestone: edit the start date (default "es")
---@field edit_due_date gg.ui.Keymap Issue / milestone: edit the due date (default "ed")
---@field toggle_delete_branch gg.ui.Keymap Merge request: toggle deleting the source branch on merge (default "ex")
---@field create_branch gg.ui.Keymap Issue: create a branch for it (default "cb")
---@field create_mr gg.ui.Keymap Issue: create a merge request for it (default "cm")
---@field comment gg.ui.Keymap Activity: write a comment; review: comment on the line, or the selected lines (default "cc")
---@field comment_file gg.ui.Keymap Review: comment on the whole file (default "cf")
---@field pick_thread gg.ui.Keymap Review: go to a thread, picked from those of every file (default "cl")
---@field reply gg.ui.Keymap Activity and review: reply to the thread under the cursor (default "cr")
---@field edit_comment gg.ui.Keymap Activity and review: edit your comment under the cursor (default "ce")
---@field delete_comment gg.ui.Keymap Activity and review: delete your comment under the cursor (default "cd")
---@field toggle_resolved gg.ui.Keymap Activity and review: resolve / unresolve the thread under the cursor (default "cx")
---@field submit gg.ui.Keymap While editing: save / post (default "<C-s>")
---@field submit_resolve gg.ui.Keymap Reply composer: post and resolve the thread (default "<C-r>")
---@field cancel_edit gg.ui.Keymap While editing (normal mode): cancel (default "<Esc>")
---@field actions gg.ui.Keymap Detail: the actions menu (close, reopen, merge, approve, …) (default "a")
---@field retry_job gg.ui.Keymap Pipeline detail, graph: retry the selected job (default "r")
---@field play_job gg.ui.Keymap Pipeline detail, graph: play the selected manual job (default "p")
---@field cancel_job gg.ui.Keymap Pipeline detail, graph: cancel the selected job (default "X")
---@field retry_pipeline gg.ui.Keymap Pipeline detail: retry the failed jobs (default "gR")
---@field cancel_pipeline gg.ui.Keymap Pipeline detail: cancel the pipeline (default "gX")
---@field create gg.ui.Keymap Table: create an issue / a merge request / run a pipeline (default "c")
---@field create_milestone gg.ui.Keymap Issues table: create a milestone (default "C")
---@field create_next_field gg.ui.Keymap Creation popup: next float (default "<Tab>")
---@field create_prev_field gg.ui.Keymap Creation popup: previous float (default "<S-Tab>")
---@field create_cancel gg.ui.Keymap Creation popup (normal mode): cancel (default "<Esc><Esc>")
---@field create_source gg.ui.Keymap New merge request: pick the source branch; run pipeline: pick the branch or tag (default "gB")
---@field create_target gg.ui.Keymap New merge request: pick the target branch (default "gd")
---@field create_start_date gg.ui.Keymap New milestone: set the start date (default "gs")
---@field create_due_date gg.ui.Keymap New milestone: set the due date (default "gd")
---@field next_placeholder gg.ui.Keymap Creation popup: jump to the next `‹placeholder›` (default "<C-n>")
---@field prev_placeholder gg.ui.Keymap Creation popup: jump to the previous `‹placeholder›` (default "<C-p>")
---@field add_variable gg.ui.Keymap Run pipeline: add a variable below the cursor (default "a")
---@field toggle_variable_type gg.ui.Keymap Run pipeline: variable ⇄ file for the line under the cursor (default "t")
---@field fill_variables gg.ui.Keymap Run pipeline: fill in the variables .gitlab-ci.yml declares, with their defaults (default "gd")
---@field review gg.ui.Keymap Merge request detail: open the review (the diff) (default "gd")
---@field next_file gg.ui.Keymap Review: next file (default "gf")
---@field prev_file gg.ui.Keymap Review: previous file (default "[f")
---@field next_hunk gg.ui.Keymap Review: next hunk (default "]h")
---@field prev_hunk gg.ui.Keymap Review: previous hunk (default "[h")
---@field next_thread gg.ui.Keymap Review: next thread or pending comment, on into the next file (default "]c")
---@field prev_thread gg.ui.Keymap Review: previous thread or pending comment, back into the file before (default "[c")
---@field review_focus gg.ui.Keymap Review: the next box: the diff, the threads, the files (opens the files pane of a diff of one file); side by side, between the two boxes; while a comment is written, between it and the diff (default "<Tab>")
---@field pick_file gg.ui.Keymap Review: pick a file from a list (default "f")
---@field toggle_viewed gg.ui.Keymap Review: mark the file viewed / not viewed (default "gx")
---@field toggle_split gg.ui.Keymap Review: side by side ⇄ unified; side by side hides the files and the threads (default "gV")
---@field submit_review gg.ui.Keymap Review: submit the pending comments (default "cs")
---@field toggle_edit gg.ui.Keymap Review: edit the file in the diff (its own buffer, `:w` saves) ⇄ the review's diff again (default "gL")
---@field commit_push gg.ui.Keymap Review: commit the files edited in the diff and push (default "gC")
---@field post_now gg.ui.Keymap Review composer: post the comment at once instead of adding it to the review (default "<C-p>")
---@field toggle_node gg.ui.Keymap Artifacts: open/close the node; on a file, open it (default { "<CR>", "l" })
---@field close_parent gg.ui.Keymap Artifacts: close the parent and move to it (default "h")
---@field fold_open gg.ui.Keymap Artifacts: open the node (default "zo")
---@field fold_close gg.ui.Keymap Artifacts: close the node (default "zc")
---@field fold_close_all gg.ui.Keymap Artifacts: close every node (default "zM")
---@field fold_open_all gg.ui.Keymap Artifacts: open every node, archives only when already listed (default "zR")
---@field download gg.ui.Keymap Artifacts: download the file, folder, artifact or pipeline (default "d")
---@field open_file gg.ui.Keymap Artifacts: open the file in a read-only buffer (default "o")
---@field yank_path gg.ui.Keymap Artifacts: copy the path inside the artifact (default "y")
---@field yank_url gg.ui.Keymap Artifacts: copy the GitLab web URL (default "Y")
---@field tile_left gg.ui.Keymap Dashboard: the tile to the left (default { "h", "<Left>" })
---@field tile_right gg.ui.Keymap Dashboard: the tile to the right (default { "l", "<Right>" })
---@field tile_down gg.ui.Keymap Dashboard: the tile below; among a tile's items, the next one (default { "j", "<Down>" })
---@field tile_up gg.ui.Keymap Dashboard: the tile above; among a tile's items, the one before (default { "k", "<Up>" })
---@field tile_items gg.ui.Keymap Dashboard: into the tile's items, and back out (default "<Tab>")
---@field tile_leave gg.ui.Keymap Dashboard: out of the tile's items (default "<Esc>")
---@field tile_git gg.ui.Keymap Dashboard: the git status of the project (default "s")
---@field todo_done gg.ui.Keymap Dashboard: mark the item's to-dos as done (default "x")
---@field git_stage gg.ui.Keymap Git status: stage the file, section, hunk or selected lines (default "s")
---@field git_unstage gg.ui.Keymap Git status: unstage the file, section, hunk or selected lines (default "u")
---@field git_discard gg.ui.Keymap Git status: discard the change (asks first); drop a stash (default "x")
---@field git_stage_all gg.ui.Keymap Git status: stage everything (default "S")
---@field git_unstage_all gg.ui.Keymap Git status: unstage everything (default "U")
---@field git_inline_diff gg.ui.Keymap Git status: show or hide the file's diff under its row; on a section title, fold the section (default { "<Tab>", "=" })
---@field git_commit gg.ui.Keymap Git status: commit the staged changes (default "cc")
---@field git_amend gg.ui.Keymap Git status: amend the last commit (default "ca")
---@field git_stash gg.ui.Keymap Git status: stash every change (default "Zz")
---@field git_stash_apply gg.ui.Keymap Git status: apply the stash under the cursor (default "Za")
---@field git_stash_drop gg.ui.Keymap Git status: drop the stash under the cursor (default "Zd")
---@field git_stash_rename gg.ui.Keymap Git status: a new message for the stash under the cursor (default "Zr")
---@field git_stash_branch gg.ui.Keymap Git status: a new branch where the stash was made, with it applied (default "Zb")
---@field git_stash_pop gg.ui.Keymap Git status: pop the stash under the cursor (default "Zp")
---@field git_branches gg.ui.Keymap Git status: the branches screen (default "bb")
---@field git_log gg.ui.Keymap Git status and branches: the log (default "l")
---@field git_blame gg.ui.Keymap Git status: blame the file under the cursor (default "B")
---@field git_fetch gg.ui.Keymap Git: fetch (default "f"; in the branches view with `--prune`)
---@field git_cleanup gg.ui.Keymap Git branches: delete the branches merged or whose upstream is gone (asks first) (default "bc")
---@field git_pull gg.ui.Keymap Git: pull, fast-forward only (default "p")
---@field git_push gg.ui.Keymap Git: push the current branch (default "P")
---@field git_log_all gg.ui.Keymap Git log: every branch, or only the current one (default "va")
---@field git_log_order gg.ui.Keymap Git log: the commits by date, or grouped by branch again (default "vo")
---@field git_yank gg.ui.Keymap Git log and blame: copy the commit's sha (default "y")
---@field git_switch gg.ui.Keymap Git branches: switch to the branch (default "<CR>")
---@field git_new_branch gg.ui.Keymap Git status: a new branch from HEAD; branches: from the one under the cursor (default "bn")
---@field git_rename_branch gg.ui.Keymap Git branches: rename the branch (default "br")
---@field git_delete_branch gg.ui.Keymap Git branches: delete the branch (asks first) (default { "bd", "x" })
---@field git_upstream gg.ui.Keymap Git branches: set the branch's upstream (default "bu")
---@field git_compare gg.ui.Keymap Git branches: compare the branch with the current one, since their merge base (default "dc")
---@field git_compare_with gg.ui.Keymap Git log and branches: compare with a branch or tag picked from a list (default "dw")
---@field git_mark gg.ui.Keymap Git log: mark a commit; on another commit: the diff of the two (default "dm")
---@field git_mr gg.ui.Keymap Git status: the branch's merge request (creates one when there is none); log and blame: the merge request of the commit (default "mm")
---@field git_browse gg.ui.Keymap Git status: the branch's merge request in the browser; log and blame: the commit's (default "mb")
---@field git_pipeline gg.ui.Keymap Git status: the branch's latest pipeline (default "mp")
---@field git_rebase gg.ui.Keymap Git log and status: the rebase editor on the commits above the one under the cursor (default "rr")
---@field git_rebase_onto gg.ui.Keymap Git: the rebase editor, the current branch onto another (branches: the one under the cursor) (default "ro")
---@field git_fixup gg.ui.Keymap Git log and status: fold the staged changes into the commit under the cursor (default "rf")
---@field git_reword gg.ui.Keymap Git log and status: reword the commit under the cursor (default "rw")
---@field git_drop gg.ui.Keymap Git log and status: drop the commit under the cursor (asks first) (default "rd")
---@field git_rebase_undo gg.ui.Keymap Git log and status: undo the last rebase (asks first) (default "ru")
---@field git_history_older gg.ui.Keymap A file history's diff: the file's change before this one (default "[c")
---@field git_history_newer gg.ui.Keymap A file history's diff: the file's change after this one (default "]c")
---@field git_rebase_pick gg.ui.Keymap Rebase editor: pick (default "p")
---@field git_rebase_reword gg.ui.Keymap Rebase editor: reword, the message popup (default "r")
---@field git_rebase_squash gg.ui.Keymap Rebase editor: squash into the commit below (default "s")
---@field git_rebase_fixup gg.ui.Keymap Rebase editor: fixup into the commit below (default "f")
---@field git_rebase_drop gg.ui.Keymap Rebase editor: drop; again: pick (default "d")
---@field git_rebase_down gg.ui.Keymap Rebase editor: move the commit down, older (default "J")
---@field git_rebase_up gg.ui.Keymap Rebase editor: move the commit up, newer (default "K")
---@field git_rebase_message gg.ui.Keymap Rebase editor: edit the message of a reword or squash (default "m")
---@field git_rebase_plan_undo gg.ui.Keymap Rebase editor: undo a change of the plan (default "u")
---@field git_rebase_plan_redo gg.ui.Keymap Rebase editor: redo (default "<C-r>")
---@field git_rebase_reset gg.ui.Keymap Rebase editor: reset the plan (asks first) (default "X")
---@field git_rebase_start gg.ui.Keymap Rebase editor: start the rebase (default "S")
---@field merge_ours gg.ui.Keymap Resolving a conflict: take ours for the conflict under the cursor (default "co")
---@field merge_theirs gg.ui.Keymap Resolving a conflict: take theirs (default "ct")
---@field merge_both gg.ui.Keymap Resolving a conflict: take both, ours first (default "cb")
---@field merge_both_reverse gg.ui.Keymap Resolving a conflict: take both, theirs first (default "cB")
---@field merge_none gg.ui.Keymap Resolving a conflict: take neither (default "c0")
---@field merge_base gg.ui.Keymap Resolving a conflict: take the base (default "cm")
---@field merge_ours_file gg.ui.Keymap Resolving conflicts: the whole file as ours, staged (asks first) (default "cO")
---@field merge_theirs_file gg.ui.Keymap Resolving conflicts: the whole file as theirs, staged (asks first) (default "cT")
---@field merge_stage gg.ui.Keymap Resolving conflicts: write the file and mark it resolved (default "gs")
---@field merge_restore gg.ui.Keymap Resolving conflicts: write the file's conflicts again (asks first) (default "gR")
---@field merge_base_box gg.ui.Keymap Resolving conflicts: show or hide the base (default "gb")

---@class gg.ui.ArtifactsConfig
---@field show_expired boolean show expired artifacts (dimmed, not browsable)
---@field confirm_size integer ask before downloading an archive bigger than this to list it (bytes)
---@field download_dir string where `d` saves; files go below `<dir>/gitlab/<project>/<pipeline>/`
---@field open "tab"|"split"|"vsplit" where `o` opens a file
---@field icons boolean file icons from mini.icons or nvim-web-devicons, when installed

---@class gg.ui.GitConfig
---@field commit_body boolean the commit popup and the rebase's message popup have a box for the message's body (without it a body that is there is kept)
---@field offer_merge_request boolean after the first push of a branch without a merge request, offer to create one
---@field log_window "tab"|"current"|"split"|"vsplit"|"float"|nil where `:GG log` opens, when not where `window` says
---@field log_pipelines boolean the log shows each commit's latest pipeline (asks GitLab once per log)
---@field fetch_prune boolean a fetch also removes the remote branches deleted on the remote (`--prune`; the branches view's `f` always does)

---@class gg.ui.SignsText
---@field add string an added line
---@field change string a changed line
---@field delete string lines removed below this one
---@field topdelete string lines removed above the first line
---@field changedelete string a changed line with lines removed below it
---@field untracked string a line of a file git does not track

---@class gg.ui.SignsConfig
---@field enabled boolean git signs in the sign column of every file in a repository
---@field staged boolean also the staged changes (dimmer), until they are committed
---@field untracked boolean the lines of a file git does not track, as added
---@field max_lines integer no signs in a buffer with more lines
---@field priority integer the signs' priority (`:help sign-priority`)
---@field text gg.ui.SignsText the sign of each kind of unstaged change (and of an untracked line)
---@field staged_text gg.ui.SignsText the sign of each kind of staged change

---@class gg.ui.Order
---@field top? fun(a: gg.Issue, b: gg.Issue): boolean issues without a milestone
---@field milestones? fun(a: gg.MilestoneRef, b: gg.MilestoneRef): boolean
---@field issues? fun(a: gg.Issue, b: gg.Issue): boolean issues inside a milestone

---@class gg.ui.Config
---@field limit integer upper bound on the items fetched per state, per view
---@field page_size integer rows per page
---@field filter_debounce_ms integer
---@field keymaps gg.ui.Keymaps
---@field order gg.ui.Order comparators; nil entries use the defaults
---@field pipeline_refresh_ms integer refresh interval of active pipelines in the pipelines tables; 0 = off
---@field pipeline_detail_poll_ms integer refresh interval of an active pipeline in its detail view; 0 = off
---@field job_log_poll_ms integer how often the log of a running job is tailed; 0 = off
---@field user_colors table<string, string> username -> highlight group (e.g. "GitlabUser1")
---@field merge_squash boolean|nil squash when merging; nil: the merge request's own setting
---@field merge_delete_source_branch boolean|nil delete the source branch when merging; nil: the merge request's own setting
---@field detail_split boolean an issue's detail view opens split with its merge request, a merge request's with its issue
---@field window "tab"|"current"|"split"|"vsplit"|"float" where `:GG` and `:Gitlab` open: a tab page of their own, the current window, a split, or over the whole editor
---@field projects string[] folders the dashboard looks for projects in when Neovim was not opened in one ("~/work/gitlab")
---@field confirm_close boolean ask "Close gg?" before `q` on the last screen or `Q` closes the UI
---@field artifacts gg.ui.ArtifactsConfig the artifacts view
---@field git gg.ui.GitConfig the local repository screens (`:GG`) and GitLab
---@field signs gg.ui.SignsConfig git signs in the sign column

local function defaults()
  return {
    limit = 2000,
    page_size = 50,
    filter_debounce_ms = 50,
    keymaps = {
      focus_filter = "/",
      filter_submit = "<CR>",
      filter_clear = "<Esc><Esc>",
      inspect_issue = "i",
      inspect_milestone = "I",
      next_tab = "L",
      prev_tab = "H",
      next_page = "P",
      next_milestone = "]m",
      prev_milestone = "[m",
      refresh = "R",
      close = "q",
      next_view = "<Tab>",
      prev_view = "<S-Tab>",
      inspect_mr = { "i", "<CR>" },
      inspect_pipeline = "i",
      close_all = "Q",
      jump_back = "<C-o>",
      help = { "?", "g?" },
      detail_next_tab = "<Tab>",
      detail_prev_tab = "<S-Tab>",
      open_item = { "i", "<CR>" },
      edit = { "i", "ee" },
      goto_milestone = "gm",
      goto_mr = "gp",
      toggle_detail_split = "gS",
      focus_detail_split = { "<C-w>w", "<C-w>j", "<C-w>k" },
      goto_pipeline = "gp",
      toggle_fold = "za",
      toggle_all_folds = "zA",
      log_follow = "F",
      log_focus = "<CR>",
      graph_back = "<Esc>",
      graph_left = "h",
      graph_right = "l",
      graph_down = "j",
      graph_up = "k",
      edit_title = "et",
      toggle_task = "x",
      edit_assignees = "ea",
      edit_reviewers = "er",
      edit_labels = "el",
      edit_milestone = "em",
      edit_target_branch = "eb",
      edit_start_date = "es",
      edit_due_date = "ed",
      toggle_delete_branch = "ex",
      create_branch = "cb",
      create_mr = "cm",
      comment = "cc",
      comment_file = "cf",
      pick_thread = "cl",
      reply = "cr",
      edit_comment = "ce",
      delete_comment = "cd",
      toggle_resolved = "cx",
      submit = "<C-s>",
      submit_resolve = "<C-r>",
      cancel_edit = "<Esc>",
      actions = "a",
      retry_job = "r",
      play_job = "p",
      cancel_job = "X",
      retry_pipeline = "gR",
      cancel_pipeline = "gX",
      create = "c",
      create_milestone = "C",
      create_next_field = "<Tab>",
      create_prev_field = "<S-Tab>",
      create_cancel = "<Esc><Esc>",
      create_source = "gB",
      create_target = "gd",
      create_start_date = "gs",
      create_due_date = "gd",
      next_placeholder = "<C-n>",
      prev_placeholder = "<C-p>",
      add_variable = "a",
      toggle_variable_type = "t",
      fill_variables = "gd",
      review = "gd",
      next_file = "gf",
      prev_file = "[f",
      next_hunk = "]h",
      prev_hunk = "[h",
      next_thread = "]c",
      prev_thread = "[c",
      review_focus = "<Tab>",
      pick_file = "f",
      toggle_viewed = "gx",
      toggle_split = "gV",
      submit_review = "cs",
      toggle_edit = "gL",
      commit_push = "gC",
      post_now = "<C-p>",
      toggle_node = { "<CR>", "l" },
      close_parent = "h",
      fold_open = "zo",
      fold_close = "zc",
      fold_close_all = "zM",
      fold_open_all = "zR",
      download = "d",
      open_file = "o",
      yank_path = "y",
      yank_url = "Y",
      tile_left = { "h", "<Left>" },
      tile_right = { "l", "<Right>" },
      tile_down = { "j", "<Down>" },
      tile_up = { "k", "<Up>" },
      tile_items = "<Tab>",
      tile_leave = "<Esc>",
      tile_git = "s",
      todo_done = "x",
      git_stage = "s",
      git_unstage = "u",
      git_discard = "x",
      git_stage_all = "S",
      git_unstage_all = "U",
      git_inline_diff = { "<Tab>", "=" },
      git_commit = "cc",
      git_amend = "ca",
      git_stash = "Zz",
      git_stash_apply = "Za",
      git_stash_pop = "Zp",
      git_stash_drop = "Zd",
      git_stash_rename = "Zr",
      git_stash_branch = "Zb",
      git_branches = "bb",
      git_log = "l",
      git_blame = "B",
      git_fetch = "f",
      git_cleanup = "bc",
      git_pull = "p",
      git_push = "P",
      git_log_all = "va",
      git_log_order = "vo",
      git_yank = "y",
      git_switch = "<CR>",
      git_new_branch = "bn",
      git_rename_branch = "br",
      git_delete_branch = { "bd", "x" },
      git_upstream = "bu",
      git_compare = "dc",
      git_compare_with = "dw",
      git_mark = "dm",
      git_mr = "mm",
      git_browse = "mb",
      git_pipeline = "mp",
      git_rebase = "rr",
      git_rebase_onto = "ro",
      git_fixup = "rf",
      git_reword = "rw",
      git_drop = "rd",
      git_rebase_undo = "ru",
      git_history_older = "[c",
      git_history_newer = "]c",
      git_rebase_pick = "p",
      git_rebase_reword = "r",
      git_rebase_squash = "s",
      git_rebase_fixup = "f",
      git_rebase_drop = "d",
      git_rebase_down = "J",
      git_rebase_up = "K",
      git_rebase_message = "m",
      git_rebase_plan_undo = "u",
      git_rebase_plan_redo = "<C-r>",
      git_rebase_reset = "X",
      git_rebase_start = "S",
      merge_ours = "co",
      merge_theirs = "ct",
      merge_both = "cb",
      merge_both_reverse = "cB",
      merge_none = "c0",
      merge_base = "cm",
      merge_ours_file = "cO",
      merge_theirs_file = "cT",
      merge_stage = "gs",
      merge_restore = "gR",
      merge_base_box = "gb",
    },
    order = {},
    pipeline_refresh_ms = 10000,
    pipeline_detail_poll_ms = 4000,
    job_log_poll_ms = 1500,
    detail_split = true,
    confirm_close = false,
    window = M.WINDOW,
    projects = {},
    user_colors = {},
    artifacts = {
      show_expired = false,
      confirm_size = 50 * 1024 * 1024,
      download_dir = "~/Downloads",
      open = "tab",
      icons = false,
    },
    git = {
      commit_body = false,
      offer_merge_request = true,
      log_pipelines = false,
      fetch_prune = false,
    },
    signs = {
      enabled = true,
      staged = true,
      untracked = true,
      max_lines = 40000,
      priority = 6,
      text = {
        add = "+",
        change = "~",
        delete = "_",
        topdelete = "‾",
        changedelete = "^",
        untracked = "┆",
      },
      staged_text = {
        add = "┃",
        change = "┃",
        delete = "_",
        topdelete = "‾",
        changedelete = "~",
        untracked = "┆",
      },
    },
  }
end

local current = defaults()

local function fail(key, msg)
  return gg.errors.new("validation", ("ui.%s: %s"):format(key, msg), { details = { key = key } })
end

local function check_int(v, key, min, max)
  if v ~= nil and (type(v) ~= "number" or math.floor(v) ~= v or v < min or (max and v > max)) then
    return fail(key, ("must be an integer from %d%s"):format(min, max and (" to " .. max) or " up"))
  end
end

local function check_bool(v, key)
  if v ~= nil and type(v) ~= "boolean" then
    return fail(key, "must be true, false or nil (the merge request's own setting)")
  end
end

local function check_fn(v, key)
  if v ~= nil and type(v) ~= "function" then
    return fail(key, "must be a function")
  end
end

local TOP = {
  limit = true,
  page_size = true,
  filter_debounce_ms = true,
  keymaps = true,
  order = true,
  pipeline_refresh_ms = true,
  pipeline_detail_poll_ms = true,
  job_log_poll_ms = true,
  user_colors = true,
  merge_squash = true,
  merge_delete_source_branch = true,
  detail_split = true,
  confirm_close = true,
  window = true,
  projects = true,
  artifacts = true,
  git = true,
  signs = true,
}

local function is_key(v)
  return type(v) == "string" and v ~= ""
end

local function check_keymap(v, key)
  if v == false or is_key(v) then
    return nil
  end
  if type(v) == "table" and #v > 0 and vim.islist(v) then
    for _, lhs in ipairs(v) do
      if not is_key(lhs) then
        return fail(key, "must be a key string, a list of them, or false to disable it")
      end
    end
    return nil
  end
  return fail(key, "must be a key string, a list of them, or false to disable it")
end
local ORDER = { top = true, milestones = true, issues = true }

local OPEN = { tab = true, split = true, vsplit = true }

local function check_artifacts(a)
  if a == nil then
    return nil
  end
  if type(a) ~= "table" then
    return fail("artifacts", "must be a table")
  end
  local known = { show_expired = true, confirm_size = true, download_dir = true, open = true, icons = true }
  for k in pairs(a) do
    if not known[k] then
      return fail("artifacts." .. tostring(k), "unknown option")
    end
  end
  for _, k in ipairs({ "show_expired", "icons" }) do
    if a[k] ~= nil and type(a[k]) ~= "boolean" then
      return fail("artifacts." .. k, "must be true or false")
    end
  end
  if a.download_dir ~= nil and not is_key(a.download_dir) then
    return fail("artifacts.download_dir", "must be a directory path")
  end
  if a.open ~= nil and not OPEN[a.open] then
    return fail("artifacts.open", 'must be "tab", "split" or "vsplit"')
  end
  return check_int(a.confirm_size, "artifacts.confirm_size", 0)
end

local WINDOWS = { float = true, current = true, split = true, vsplit = true, tab = true }

local function check_git(g)
  if g == nil then
    return nil
  end
  if type(g) ~= "table" then
    return fail("git", "must be a table")
  end
  local known = { commit_body = true, offer_merge_request = true, log_pipelines = true, log_window = true, fetch_prune = true }
  for k, v in pairs(g) do
    if not known[k] then
      return fail("git." .. tostring(k), "unknown option")
    end
    if k == "log_window" then
      if not WINDOWS[v] then
        return fail("git.log_window", 'must be "float", "current", "split", "vsplit" or "tab"')
      end
    elseif type(v) ~= "boolean" then
      return fail("git." .. k, "must be true or false")
    end
  end
  return nil
end

local SIGN_KINDS = { add = true, change = true, delete = true, topdelete = true, changedelete = true, untracked = true }

local function check_signs(s)
  if s == nil then
    return nil
  end
  if type(s) ~= "table" then
    return fail("signs", "must be a table")
  end
  local known = { enabled = true, staged = true, untracked = true, max_lines = true, priority = true, text = true, staged_text = true }
  for k in pairs(s) do
    if not known[k] then
      return fail("signs." .. tostring(k), "unknown option")
    end
  end
  for _, k in ipairs({ "enabled", "staged", "untracked" }) do
    if s[k] ~= nil and type(s[k]) ~= "boolean" then
      return fail("signs." .. k, "must be true or false")
    end
  end
  local err = check_int(s.max_lines, "signs.max_lines", 1) or check_int(s.priority, "signs.priority", 0)
  if err then
    return err
  end
  for _, key in ipairs({ "text", "staged_text" }) do
    local t = s[key]
    if t ~= nil then
      if type(t) ~= "table" then
        return fail("signs." .. key, "must be a table")
      end
      for k, v in pairs(t) do
        if not SIGN_KINDS[k] then
          return fail(("signs.%s.%s"):format(key, tostring(k)), "unknown sign")
        end
        -- a sign is one or two cells
        if type(v) ~= "string" or v == "" or vim.fn.strdisplaywidth(v) > 2 then
          return fail(("signs.%s.%s"):format(key, k), "must be a text of one or two cells")
        end
      end
    end
  end
  return nil
end

local function check_projects(p)
  if p == nil then
    return nil
  end
  if type(p) ~= "table" or not vim.islist(p) then
    return fail("projects", "must be a list of folders")
  end
  for i, dir in ipairs(p) do
    if not is_key(dir) then
      return fail(("projects[%d]"):format(i), "must be a folder's path")
    end
  end
end

--- Validate UI options without applying them.
---@param opts any
---@return gg.Error|nil
function M.validate(opts)
  if opts == nil then
    return nil
  end
  if type(opts) ~= "table" then
    return fail("opts", "must be a table")
  end
  for k in pairs(opts) do
    if not TOP[k] then
      return fail(tostring(k), "unknown option")
    end
  end
  local err = check_int(opts.limit, "limit", 1)
    or check_int(opts.page_size, "page_size", 1)
    or check_int(opts.filter_debounce_ms, "filter_debounce_ms", 0, 10000)
    or check_int(opts.pipeline_refresh_ms, "pipeline_refresh_ms", 0, 600000)
    or check_int(opts.pipeline_detail_poll_ms, "pipeline_detail_poll_ms", 0, 600000)
    or check_int(opts.job_log_poll_ms, "job_log_poll_ms", 0, 600000)
    or check_bool(opts.merge_squash, "merge_squash")
    or check_bool(opts.merge_delete_source_branch, "merge_delete_source_branch")
    or (opts.detail_split ~= nil and type(opts.detail_split) ~= "boolean" and fail("detail_split", "must be true or false") or nil)
    or (opts.confirm_close ~= nil and type(opts.confirm_close) ~= "boolean" and fail("confirm_close", "must be true or false") or nil)
    or (opts.window ~= nil and not WINDOWS[opts.window] and fail("window", 'must be "tab", "current", "split", "vsplit" or "float"') or nil)
    or check_projects(opts.projects)
    or check_artifacts(opts.artifacts)
    or check_git(opts.git)
    or check_signs(opts.signs)
  if err then
    return err
  end
  if opts.keymaps ~= nil then
    if type(opts.keymaps) ~= "table" then
      return fail("keymaps", "must be a table")
    end
    local known = defaults().keymaps
    for k, v in pairs(opts.keymaps) do
      if known[k] == nil then
        return fail("keymaps." .. tostring(k), "unknown keymap")
      end
      err = check_keymap(v, "keymaps." .. k)
      if err then
        return err
      end
    end
  end
  if opts.user_colors ~= nil then
    if type(opts.user_colors) ~= "table" then
      return fail("user_colors", "must be a table of username = highlight group")
    end
    for name, group in pairs(opts.user_colors) do
      if not is_key(name) or not is_key(group) then
        return fail("user_colors." .. tostring(name), "must map a username to a highlight group name")
      end
    end
  end
  if opts.order ~= nil then
    if type(opts.order) ~= "table" then
      return fail("order", "must be a table")
    end
    for k, v in pairs(opts.order) do
      if not ORDER[k] then
        return fail("order." .. tostring(k), "unknown option")
      end
      err = check_fn(v, "order." .. k)
      if err then
        return err
      end
    end
  end
  return nil
end

--- Apply UI options over the defaults. On failure the previous options stay.
---@param opts? table see gg.ui.Config
---@return boolean ok
---@return gg.Error|nil err
function M.setup(opts)
  local err = M.validate(opts)
  if err then
    return false, err
  end
  local merged = vim.tbl_deep_extend("force", defaults(), opts or {})
  -- a keymap given as a list replaces the default (no merge by index)
  for k, v in pairs(opts and opts.keymaps or {}) do
    merged.keymaps[k] = v
  end
  -- (nor are the folders merged by index)
  merged.projects = opts and opts.projects or merged.projects
  current = merged
  return true, nil
end

--- The effective UI options (a copy; callbacks are shared).
---@return gg.ui.Config
function M.get()
  return vim.deepcopy(current)
end

return M
