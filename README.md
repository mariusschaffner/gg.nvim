# gg.nvim

A git and GitLab client for Neovim.

gg has three layers, each usable on its own:

- **`gg.gitlab`** talks to GitLab's GraphQL and REST APIs and returns plain Lua tables with GitLab's own field names.
  It has no UI and no user commands; plugins build their interface on top of it.
- **`gg.git`** runs `git` asynchronously and returns parsed status, diffs, logs and refs.
- **`gg.ui`** (optional) is the interface on top of both: `:GG` for the local repository (status, staging by hunk
  and line, commit, log, branches, blame; see [below](#local-repository-gg)) and `:Gitlab`, an issues picker grouped
  by milestone, with merge requests and pipelines views one `<Tab>` away (see [below](#issues-picker-gitlab)). The
  two meet where it helps: the branch's merge request and pipeline in the status, a merge request after the first
  push, the merge request of a commit in the log and blame, checking a merge request out.

- **Async.** Every call returns a Task. Use it with a callback, await it in a coroutine, or cancel it.
- **Never throws.** Failures are normalized errors with a `kind`: `auth`, `forbidden`, `not_found`, `validation`,
  `rate_limited`, `timeout`, `network`, `graphql` or `unknown`, and for git `git`, `not_a_repo` or `conflict`.
- **Multi-host.** Every call names its host, and tokens are configured per host.
- **Explicit pagination.** Each list has a single-page call (with a cursor) and a collect-all call with a required
  limit. Nothing is cut off silently.
- **Safe with tokens.** The token reaches curl through stdin and is never sent to other hosts on redirects. It is
  redacted from errors and logs.
- **No dependencies.** It needs Neovim 0.11+, `curl` for GitLab and `git` 2.30+ for the git layer.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "mariusschaffner/gg.nvim",
  config = function()
    require("gg").setup({
      gitlab = {
        hosts = {
          ["gitlab.example.com"] = { token = function() return os.getenv("GITLAB_WORK_TOKEN") end },
        },
      },
    })
  end,
}
```

Then run `:checkhealth gg`.

## Setup

One call configures every layer. `gitlab.hosts` is the only thing you must set to use GitLab. There is no default
instance, and gg sends requests only to the hosts you list (gitlab.com included: list it if you use it).

```lua
require("gg").setup({
  gitlab = {
    hosts = {
      ["gitlab.example.com"] = {
        token = "...", -- or a function returning the token; or set GITLAB_TOKEN
        -- optional:
        -- base_url = "https://gitlab.example.com/gitlab", -- default https://<host>; may include a relative root
        -- aliases = { "ssh.gitlab.example.com" },         -- other names, e.g. an SSH host
      },
    },
  },
})
```

Everything else is optional and has a default:

```lua
require("gg").setup({
  gitlab = {
    hosts = { ... },
    timeout = { connect = 10, total = 60, stall = 30 },  -- seconds
    retry = { max_attempts = 3, base_delay_ms = 500, max_delay_ms = 30000, max_retry_after_s = 60 },
  },
  git = { cmd = "git", timeout = 30, remote_timeout = 0 }, -- seconds; 0 = no limit
  log = { level = "warn" },                                -- shared; written to stdpath("log")/gg.log
})
```

Tokens are looked up per request: first the host's `token`, then `GITLAB_TOKEN`, and otherwise none (public data
only). A call to a host that isn't in `gitlab.hosts` fails with a `validation` error. `setup` returns `true`, or
`false, err` when an option is invalid. Coming from gg 1.x? See [MIGRATION.md](docs/v2/MIGRATION.md).

## Usage

```lua
local gg, gitlab = require("gg"), require("gg.gitlab")

-- which project does this remote point to? (gg.gitlab never runs git; pass the URL in)
local repo = gitlab.context.parse("git@gitlab.example.com:group/sub/repo.git", { hosts = gitlab.config.hosts() })

-- with a callback
gitlab.issues.list({ host = repo.host, project = repo.project, state = "opened" }, { per_page = 20 })
  :on_done(function(page, err)
    if err then
      return vim.notify(tostring(err), vim.log.levels.ERROR)
    end
    for _, issue in ipairs(page.items) do
      print(issue.iid, issue.title, issue.state)
    end
  end)

-- in a coroutine
local t = gg.task.run(function()
  local mr, err = gitlab.merge_requests.get({ host = repo.host, project = repo.project, iid = 42 }):await()
  if err then
    return nil, err
  end
  local checks = gitlab.mr_checks.get({ host = repo.host, project = repo.project, iid = 42 }):await()
  return { mr = mr, mergeable = checks and checks.mergeable }
end)
t:on_done(function(result, err) end)
t:cancel() -- cancels the request in flight
```

## Local repository (`:GG`)

`:GG` opens the status of the repository of the current buffer (or of the current directory): the branch and its
upstream (`↑2 ↓1`), HEAD, then the conflicts, untracked, unstaged and staged files, the stashes and the last commits
(drawn as a graph, filling the window). The key hints at the bottom show only what works on the row under the cursor.

gg lives in an ordinary window, by default in a tab of its own (`window = "tab"`; `:vertical GG` once): put a file
beside it, `:edit` over it and come back with `<C-o>`. Keys that belong together start with the same letter: `r`
(rebase), `b` (branches), `Z` (stash), `m` (merge request) and so on open a small menu, the second key runs the action.
`?` lists every key of a screen. See `:help gg-ui-windows` and `:help gg-ui-menus`.

- `<Tab>` (or `=`) shows a file's diff under its row, with line numbers and the changed words marked; on a
  section's title it folds the section.
- `s` / `u` / `x` stage, unstage or discard the file under the cursor, every file of a section (on its header), a hunk
  of a file's inline diff, or the lines selected in visual mode. `S` / `U` stage or unstage everything.
- `cc` commits in a popup like the creation popups: the one-line commit message (with its length) and below it the
  staged files and their diffs. `ca` amends, starting from the last commit's subject (its body is kept).
  `require("gg.ui").setup({ git = { commit_body = true } })` adds a box for the message's body.
- `<CR>` opens the diff viewer of the review on the unstaged or staged changes, a stash or a commit; it stages and
  discards hunks and lines too. `o` edits the file.
- `Zz` stashes the file, the selected files or a section (`Za` / `Zp` / `Zd` apply / pop / drop a stash, `Zb` a branch from it, `Zr` renames it), `bb` the branches (`dc` compares one with the current branch, `dw` with any other, `bc` deletes the merged and gone ones), `l` the log (on a file: its history), `B` blame, `f` / `p` / `P` fetch, pull
  (fast-forward) and push (with `-u` to `origin` for a new branch; a branch that diverged after a rebase is
  force-pushed after asking, with a lease).

Rebasing is visual: `rr` on a commit in the log or `ro` on a branch opens the rebase editor, one
row per commit with its action (pick, reword, squash, fixup, drop; `J` / `K` move it), drawn as the history it makes.
Messages are written in the commit popup before `S` starts it, so git never opens an editor. A conflict stops it: the
status shows the rebase's progress, `cc` continues, `s` / `x` skip or abort. Without the editor, on a commit, `rf` folds
the staged changes into it, `rw` rewords it, `rd` drops it; `ru` undoes the last rebase. See `:help gg-ui-git-rebase`.

Conflicts are resolved in the diff viewer: `<CR>` on a conflict in the status (or `:GG resolve`) shows the file with
ours and theirs side by side on top and the file's own buffer below, kept level. `co` / `ct` / `cb` take ours, theirs
or both for the conflict under the cursor, `]h` / `[h` move between conflicts, `gs` writes the file and marks it
resolved, `cO` / `cT` take a whole side, `gR` writes the conflicts again. See `:help gg-ui-git-resolve`.

The log draws the commit graph, each branch in its own colour with its label beside it (`va` or `:GG log --all` for every branch, `vo` by date). `:GG log [rev] [file]` (`:GG log %`: the current file's history across renames, `[c` / `]c` stepping through its changes), `:GG branches`, `:GG blame` (a gitsigns-like blame column beside the file; again to close it), `:GG diff [--staged | rev | a..b]`, `:GG commit`, `:GG resolve` and `:GG rebase <branch> | -i <commit>` open a screen
directly; `:GG continue | skip | abort` go on with whatever stopped (a rebase, merge, cherry-pick or revert, also shown in the status), `:GG rebase undo` undoes the last rebase; `:GG fetch`, `:GG pull`, `:GG push` and `:GG stash [message]` run without one; `:GG gitlab` is `:Gitlab`, `:GG dashboard` the projects of a folder.
Nothing runs in a terminal: git never prompts, missing credentials are an error. See `:help gg-ui-git`.

When a remote of the repository is a project on a configured GitLab host, the screens use it
(`:help gg-ui-git-gitlab`):

- the status header shows the current branch's merge request and pipeline; `mm` opens the merge request (or the new
  merge request popup), `mp` the pipeline, `mb` the merge request in the browser;
- the first push of a branch offers to create its merge request;
- `mm` / `mb` in the log and the blame open the merge request that contains the commit under the cursor;
- `require("gg.ui").setup({ git = { log_pipelines = true } })` shows each commit's pipeline in the log;
- `a` in a merge request checks it out locally (its branch, or `mr-<iid>` for a fork), rebases it locally onto its
  target (first in the menu when it needs a rebase), and its review reads the files from the local repository when it
  has the commit.

## Dashboard

Open Neovim in the folder you clone your projects to and run `:Gitlab`: every project below it is a tile with its
branch, changes, recent commits and pipeline, and with what waits for you there (failed pipelines, review requests,
mentions, assignments, your open merge requests). Only what is cloned is shown, not every project you are a member of;
what waits elsewhere is in one last tile.

`h` `j` `k` `l` move, `i` opens the project's tables, `s` its git status, `<Tab>` goes into a tile's items (`i` opens
one, `x` marks its to-dos as done), `/` filters by name, `q` in what you opened comes back. Inside a repository
`:Gitlab` shows that project directly; `:GG dashboard` opens the dashboard from there with

```lua
require("gg.ui").setup({ projects = { "~/work/gitlab" } })
```

See `:help gg-ui-dashboard`.

## Issues picker (`:Gitlab`)

`:Gitlab` opens a picker (in a tab of its own) with a live filter and the project's issues, grouped by milestone (top-level
issues first, then each milestone with its due date and real progress). `:Gitlab group/project` (or
`host/group/project`) picks the project; without an argument it uses the `origin` remote of the current directory (or of
the current file's repository). Outside a repository it opens the [dashboard](#dashboard).

```lua
require("gg.ui").setup({
  limit = 2000,    -- issues fetched per state; tabs, filter and pages work locally
  page_size = 50,  -- P cycles through the pages
  keymaps = { refresh = "R", close = "q" }, -- false disables a key
})
```

Keys: `/` filter (`~label %milestone @user #iid text`), `L`/`H` Open/Closed/All, `P` next page, `]m`/`[m` milestones,
`i`/`I` open the issue/milestone detail view, `R` reload, `q` close. `:help gg-ui` has the details and the highlight groups.

`<Tab>` switches the same windows to the project's merge requests: one line each with branches, reviewers, assignee,
the head pipeline's stages, the diff size and a badge with its state (approved, waiting for review, open threads,
conflict, …). The rows show at once; pipeline, diff and state cells fill in afterwards
(batched, cached while the picker is open). `i`/`<CR>` opens the merge request;
`require("gg.ui").open({ view = "merge_requests" })` starts there. See `:help gg-ui-mrs`.

`<Tab>` again shows the pipelines: status, id, ref, stages, linked MR, source, short SHA and start time,
with All/Running/Failed/Passed tabs. Active pipelines update in place every 10 s (`pipeline_refresh_ms`, `0` = off);
`P` loads the next 50. `i` opens the pipeline. See `:help gg-ui-pipelines`.

Detail views open over the picker and over each other; `q` goes back, `Q` closes everything:
- **Issue**: description (markdown, task progress), activity (comments and events by day), assignees, labels,
  milestone, dates, related branches and merge requests. `gm` opens the milestone, `gp` the merge request.
- **Milestone**: a date strip with the today marker, description, its issues and merge requests as tables, and
  progress by workflow label (`WF:Doing` / `WF:Done`).
- **Merge request**: a readiness strip (pipeline, conflicts, review, threads, draft), description with cards for the
  issues it closes, activity, changes, commits and its pipelines (live). `gp` opens the newest pipeline. Files in
  conflict with the target branch have a badge in the changes (found in your local clone, git 2.38+); `i` on one asks
  whether to merge the target or rebase onto it, opens the conflicts, and offers to push once they are resolved.
- **Review** (`gd` in a merge request): the diff one file at a time, its threads as cards beside the lines they are
  on (in a narrow window: a mark, and the card of the line under the cursor). `c` is the menu for comments, on a line
  as on its card: `cc` comments on a line or a visual selection, `cf` on the whole file, `cr` replies, `cx` resolves;
  comments are pending until `cs` submits the review (comment, approve or request changes). `za` / `zA` expand
  unchanged lines, `gx` marks a file viewed.
- **Pipeline**: the stage/job graph and the selected job's log, tailed live while it runs (`F` follows).

They also edit what they show (`:help gg-ui-edit`): `i` edits a description in place, `et` / `ea` / `er` / `el` /
`em` / `eb` / `es` / `ed` edit title and dates in an overlay and choose people, labels, milestone and target branch
from a filtered list laid over the field,
the Activity tab takes comments, replies, edits and resolves threads, `a` closes / reopens, approves and merges, the
pipeline view retries, plays and cancels jobs, and an issue creates its branch (`cb`) or merge request (`cm`).

See `:help gg-ui-detail`.

## Pagination

```lua
-- one page; pass page.next_cursor back as opts.cursor
local page = gitlab.labels.list(args, { per_page = 100 })

-- collect pages up to a limit; truncated = true when more existed
gitlab.labels.list_all(args, { limit = 500, on_page = function(items) end })
  :on_done(function(res, err) --[[ res.items, res.truncated ]] end)
```

## GitLab resources

| Module | Functions |
|---|---|
| `gg.gitlab.issues` | `list`, `list_all`, `get`, `by_iids`, `create`, `update` |
| `gg.gitlab.work_items` | `dates`, `update_dates` |
| `gg.gitlab.merge_requests` | `list`, `list_all`, `get`, `by_iids`, `summaries`, `related_to_issue[_all]`, `for_commit[_all]`, `create`, `update`, `merge` |
| `gg.gitlab.mr_changes` | `commits[_all]`, `diffs[_all]`, `diffstat`, `versions[_all]`, `latest_version` |
| `gg.gitlab.mr_checks` | `get` |
| `gg.gitlab.notes` | `discussions[_all]`, `list`, `list_all`, `add`, `reply`, `edit`, `delete`, `set_resolved` |
| `gg.gitlab.reviews` | `reviewers`, `drafts[_all]`, `create_draft`, `edit_draft`, `delete_draft`, `discard_drafts`, `publish`, `approve` |
| `gg.gitlab.milestones` | `list`, `list_all`, `get`, `issues[_all]`, `merge_requests[_all]`, `create`, `update` |
| `gg.gitlab.labels` | `list`, `list_all` |
| `gg.gitlab.users` | `current`, `project_members[_all]` |
| `gg.gitlab.branches` | `list`, `list_all`, `related_to_issue[_all]`, `get`, `create` |
| `gg.gitlab.tags` | `list`, `list_all` |
| `gg.gitlab.projects` | `search`, `search_all`, `get` |
| `gg.gitlab.todos` | `list`, `list_all`, `mark_done` |
| `gg.gitlab.pipelines` | `list`, `list_all`, `get`, `graph`, `retry`, `cancel`, `create`, `config_variables` |
| `gg.gitlab.jobs` | `list`, `list_all`, `get`, `trace` (streamed), `retry`, `cancel`, `play` |
| `gg.gitlab.files` | `raw` (a file at a ref, streamed) |
| `gg.gitlab.artifacts` | `download`, `download_file`, `download_ref`, `download_ref_file` (all streamed) |
| `gg.gitlab.registry` | `repositories[_all]`, `tags[_all]`, `tag` |

Every function takes `args` with an explicit `host`. `project` is a full path or a numeric ID. `:help gg` documents
each function's arguments and results; the LuaLS annotations in `lua/gg/gitlab/models/` list every model field.

## Git

`gg.git` runs `git` (2.30+) asynchronously and parses its output. Every call takes the repository root first:

```lua
local gg, git = require("gg"), require("gg.git")
git.task.run(function()
  local root, err = git.repo.root(vim.fn.expand("%:p")):await()
  if not root then return nil, err end
  local status = git.status.get(root):await()     -- branch, upstream, ahead/behind, entries
  local sections = git.diff.worktree(root):await() -- one section per file; gg.diff.parse(section.diff) for hunks
  -- stage lines 3..4 of the first hunk of the first file
  git.stage.hunks(root, sections[1], { { hunk = gg.diff.parse(sections[1].diff)[1], first = 3, last = 4 } }, "stage"):await()
  return git.commit.create(root, "Fix the thing"):await()
end)
```

Output never depends on the user's git configuration (no pager, no colour, `LC_ALL=C`), git never prompts or opens
an editor (missing credentials fail with an `auth` error), reads never take the index lock, and writes to one
repository run one at a time.

| Module | Functions |
|---|---|
| `gg.git.repo` | `root`, `git_dir`, `head`, `remotes`, `remote_url` |
| `gg.git.status` | `get` |
| `gg.git.diff` | `worktree`, `index`, `revs`, `commit` |
| `gg.git.log` | `list` (one page), `list_all` (streamed, required limit), `get` |
| `gg.git.refs` | `list`, `current`, `default`, `create`, `delete`, `rename`, `switch`, `set_upstream` |
| `gg.git.stage` | `add`, `intent`, `reset`, `discard`, `clean`, `apply`, `hunks` (hunks and single lines) |
| `gg.git.commit` | `create` (also amend), `message` |
| `gg.git.merge` | `start` (a conflict is a result, not an error), `conflicts` (the paths a merge would leave in conflict, without doing it) |
| `gg.git.operation` | `state` (a rebase, merge, cherry-pick or revert in progress), `continue`, `skip`, `abort` |
| `gg.git.conflict` | `list` (the paths in conflict), `versions` (base, ours, theirs), `take` (one side whole), `remove`, `restore` (write the conflicts again), `style` |
| `gg.git.rebase` | `range`, `start` (from a plan; no editor), `continue`, `skip`, `abort`, `state`, `undo_target`, `undo`, `fixup` |
| `gg.git.remote` | `fetch` (also of given refspecs), `pull` (fast-forward by default), `push`, `delete_branch` |
| `gg.git.stash` | `list`, `push`, `apply`, `pop`, `drop`, `branch`, `rename` |
| `gg.git.blame` | `file` (also of an unsaved buffer) |
| `gg.git.show` | `file` (at a revision or in the index) |

`gg.git.run` and `gg.git.stream` run any other git command the same way.

## Errors

```lua
gitlab.issues.get({ host = h, project = p, iid = 999 }):on_done(function(issue, err)
  if err and err.kind == "not_found" then ... end
  -- err = { kind, status, message, details }; tostring(err) is readable
end)
```

A GraphQL response with an `errors` array is a `graphql` error. Any data that came with it is in
`err.details.partial`, and is never returned as a success.

A failed git command is a `not_a_repo`, `not_found`, `conflict` (merge conflicts, a patch that does not apply, a
rejected push), `auth`, `network`, `timeout` or `git` error; `err.details` holds the arguments, the exit code and
git's output.

## Testing your plugin

`gg.gitlab.testing.fake_backend` replays recorded responses, so your tests never touch the network:

```lua
local fake = require("gg.gitlab").testing.fake_backend.new({ root = "tests/fixtures" })
fake:load("graphql/issues/get.json")
require("gg").setup({
  gitlab = { hosts = { ["gitlab.example.com"] = { token = "test" } }, transport = { backend = fake } },
})
-- call gg.gitlab, then inspect fake:requests()
```

See `:help gg-testing` for the fixture format.

## Development

```sh
make test                                        # whole suite, headless (mini.test)
make test-file FILE=tests/unit/gitlab/resources/test_issues.lua
```

Tests never call the network. Fixtures under `tests/fixtures/` are sanitized real responses; see
`tests/fixtures/README.md` and `scripts/sanitize_fixture.lua`.
