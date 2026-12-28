# gg.nvim

A git and GitLab client for Neovim. Two client layers, `gg.gitlab` (the GitLab
API) and `gg.git` (the local repository), plus an optional UI layer (`gg.ui`)
built on top of both. The client layers have no user commands and no UI; the
only commands are `:checkhealth gg` and the UI's `:GG` and `:Gitlab` (in
`plugin/gg.lua`). `require("gg")` configures every layer
(`setup({ gitlab = ..., git = ..., log = ... })`) and re-exports what they share.

for any reference, the old plugin is at C:/Users/marius.schaffner/Documents/work/github/atlas.nvim/

## Fixed decisions

Do not change these without asking me.

- **Neovim >= 0.11.** (0.10 loses the output of processes under load.) Use only built-in APIs (`vim.system`, `vim.json`, `vim.uv`).
- **HTTP via `curl` through `vim.system`.** No plenary, no runtime dependencies.
- **GraphQL-first for reads.** REST for binary downloads, job logs, and anything
  GraphQL doesn't cover. The choice of backend is internal to each resource module,
  and callers never see it.
- **Async.** Every request returns a Task that can be cancelled, used with a
  callback, or awaited inside a coroutine. No blocking calls (`vim.wait`,
  `:wait()` on `vim.system`) outside of tests.
- **Tests.** mini.test, run headless. The command is `make test`.
- **Types.** LuaLS annotations on every public function and every model.

## Architecture

```
lua/gg/
  init.lua            umbrella: setup, version, and the shared task/errors/diff
  config.lua          setup(): validates every part, then applies gitlab, git, log
  health.lua          :checkhealth gg (requirements + each layer's report)
  core/               task (async), errors, log, redact (shared by every layer)
  diff.lua            unified diff parse/split (pure, shared)
  gitlab/             the GitLab API layer
    init.lua          facade; the ONLY stable surface of the layer
    config.lua        defaults, schema, validation (the `gitlab` part)
    health.lua        its :checkhealth section
    transport/        http, auth, pagination, ratelimit
      backends/       curl (real), fake (replays fixtures)
    graphql/          client + queries/*.graphql (queries as files, not Lua strings)
    rest/             client
    context/          parse remote URLs -> host + project path (pure, no git calls)
    models/           domain objects + mappers from raw JSON (pure)
    resources/        one module per resource (issues, merge_requests, milestones,
                      pipelines, jobs, artifacts, registry, labels, users, notes ...)
  git/                the local git layer (see "Git layer" below)
    init.lua          facade; the ONLY stable surface of the layer
    config.lua        defaults, schema, validation (the `git` part)
    health.lua        its :checkhealth section
    runner.lua        the ONLY module that starts git (vim.system): flags, env,
                      error mapping, timeouts, cancel, streaming, write queue
    version.lua       `git version`, MIN = 2.30
    parse/            pure parsers: status, log, refs, stash, blame, remotes,
                      rebase (the todo gg writes, the state of a rebase),
                      operation (a merge, cherry-pick or revert in progress),
                      unmerged (`ls-files -u`: the paths in conflict),
                      numstat (`--raw --numstat`: the files of a commit
                      or a diff, with their line counts)
    patch.lua         pure: patches that stage/unstage/discard hunks and lines
    resources/        repo, status, diff, log, refs, stage, commit, remote,
                      stash, blame, show, rebase, merge (start one; the
                      paths it would leave in conflict), operation (whatever is in
                      progress: state, continue, skip, abort),
                      conflict (unmerged paths: versions, take a side,
                      restore)
  ui/                 optional UI layer (see "UI layer" below)
    lib/              pure helpers: display-width text, line builder, dates, hints
    components/       reusable UI pieces: layout, floats, prompt, list buffer, tabs,
                      frame (the ordinary window the screens live in),
                      menu (key menus and the help), select
                      (the filtered list every choice is made in)
    runtime/          what every screen is built on (see "UI runtime" below):
                      scope, actions, store (pure); stack (the screens),
                      host (a detail view's windows), picker (the shell of the
                      tables), list_view (what every table does), edit
                      (runner of a change), editing (its glue)
    issues/           issues picker: filter, model, paginate, columns, render (pure) + view
    merge_requests/   merge requests picker view (same split)
    pipelines/        pipelines picker view (same split; also mounted in the MR detail view)
    artifacts/        a pipeline's artifacts: zip, expires, model, filter, columns,
                      render, paths (pure), fs (async disk helpers) + view
    create/           creation popups: popup (windows), defs/* (one definition per
                      view: issue, merge_request, milestone, pipeline), ref_picker,
                      refs, variables_view; pure: layout, model, placeholders,
                      variables, mr
    diff/             the diff viewer for any source: model, render, intraline,
                      files (tree), conflict (markers), align (the merge
                      layout's rows), track (line numbers across two
                      versions), live (the diff laid out over a buffer),
                      syntax (treesitter's colours of a text)
                      pure; merge (the merge layout: a conflicted file's
                      sides and its own buffer); editor (the edit mode:
                      the file's own buffer in the diff box); viewed =
                      stored marks; view (the screen,
                      driven by a gg.ui.diff.Spec); knows nothing about GitLab/git
    detail/           detail views: header/sidebar (pure), activity/,
                      issue/, milestone/, merge_request/, pipeline/ (pure parts + view),
                      split/ (an issue above its merge request on one screen:
                      resolve = which partner, pure; view = the screen),
                      review/ (the merge request diff on gg.ui.diff: source,
                      annotations, threads, position, thread_list, submit; view =
                      the GitLab adapter: comments, drafts, the threads' cards);
                      editing: fields.lua (glue), edits.lua (pure payloads);
                      components text_edit, field_edit, composer, confirm
    dashboard/        the projects cloned below a folder, a tile each (`:Gitlab`
                      outside a repository, `:GG dashboard`): scan (async, the
                      repositories on disk), model (the inbox, order, filter,
                      places) and render (pure), view
    git/              the local repository screens (:GG): init (entry points,
                      :GG subcommands), act (run a change, notices), remote
                      (fetch/pull/push), source (git as a gg.ui.diff source),
                      compare (commits selected in visual mode, a branch
                      against the current one: their diff),
                      resolve (git as the source of the merge layout:
                      the files in conflict),
                      gitlab (the repository's GitLab project: branch MR and
                      pipeline, MR of a commit, MR after a push, MR checkout,
                      the files of an MR in conflict and resolving them),
                      upstream (the commits not pushed / not pulled),
                      status/, log/, branches/, blame/, commit/ (pure
                      model/render + view each; the commit popup is a
                      ui/create popup, its body only with the option
                      `git.commit_body`, with a read-only
                      pane of the changes), rebase/ (init:
                      entry points and quick actions; view: the rebase
                      editor and its pane of what changes; model,
                      render, effect (the commit a row ends up in, the
                      dropped changes, where git may stop) pure),
                      operation/ (init:
                      continue, skip, abort of whatever is in progress;
                      progress pure: its rows in the status), signs/ (the
                      git signs in the sign column: model pure; init:
                      attaches file buffers, watches the git directory),
                      format, graph (the commit graph), hunks (the compact
                      diff) (pure)
    init.lua          setup, open (the picker; `:Gitlab`)
    config.lua        the UI options (`require("gg.ui").setup()`)
    highlights.lua    every highlight group (`default = true` links)
    project.lua       which GitLab project a picker shows, its local clone;
                      current branch, push
plugin/gg.lua         registers :GG and :Gitlab (lazy; loads gg.ui only when run)
                      and the git signs' autocmds (they load gg.ui.git.signs
                      with the first file read)
tests/
  fixtures/rest/      recorded, sanitized responses
  fixtures/graphql/
  fixtures/git/       recorded git output, one directory per command
  support/            synthetic UI test data and helpers (select, server)
  unit/
docs/v2/              PLAN.md (the 2.0 checklist), MIGRATION.md
CHANGELOG.md
```

### Dependency direction

```
gg (init, config, health) -> gg.gitlab.*, gg.git.*, gg.core
gg.gitlab: init -> resources -> (graphql | rest) -> transport -> config -> core
           resources -> models     models and context are pure (+ gg.diff)
gg.git:    init -> resources -> (runner | version) -> config -> core
           resources -> parse, patch   parse and patch are pure (+ gg.diff)
gg.gitlab.* and gg.git.* never require each other; both may use gg.core, gg.diff
gg.diff is pure and depends on nothing
```

Nothing may require a module above it. The `init.lua` files only re-export.
`gg.gitlab` never shells out to `git`; consumers pass in remote URLs.
`gg.git` never talks HTTP. Processes start in two places only: git in
`gg.git.runner`, curl in the curl backend. `tests/unit/test_architecture.lua`
enforces this.

### Git layer

- Every call takes the repository root first (`gg.git.repo.root(path)`) and
  returns a Task; errors are normalized like the GitLab layer's.
- `runner.lua` runs every command with `--no-pager -c core.quotepath=false
  -c color.ui=never`, `LC_ALL=C`, `GIT_TERMINAL_PROMPT=0` and
  `GIT_EDITOR=false`; reads add `GIT_OPTIONAL_LOCKS=0`. Local writes
  (`write = true`) are queued per repository. Remote commands (`remote =
  true`) run without a terminal, so they never prompt: missing credentials
  are an `auth` error. Timeouts come from `git.timeout` and, for remote
  commands and commands that run hooks, `git.remote_timeout`.
- Error kinds from git's output: `not_a_repo`, `not_found`, `conflict`,
  `auth`, `network`, `timeout`, else `git`; `details` = args, code, stderr,
  stdout (redacted).
- Output is parsed from machine formats only (`status --porcelain=v2 -z`,
  `log -z` with `%x1f` fields, `for-each-ref` with `%00`, `blame
  --porcelain`), never from human output. Diffs go through `gg.diff.split`.
- Names that look like options are rejected; paths always follow `--`.
- `log` has `list` (one page: skip + per_page) and `list_all` (streamed,
  required limit), like the GitLab pagination rule.

### UI layer

```
gg.ui.* -> gg, gg.gitlab, gg.git, gg.diff (facades) only
nothing outside gg.ui requires gg.ui
```

- `gg.ui` is a consumer of the layers: it requires only their facades and
  `gg.ui.*`, never resources/graphql/transport directly. Consumers only see
  mapped models.
- Its options live in `require("gg.ui").setup()`, separate from
  `require("gg").setup()`.
- The UI never runs git itself: everything goes through `gg.git`
  (`lua/gg/ui/project.lua` finds the GitLab project from the `origin`
  remote, reads the current branch and pushes a branch after the user
  confirms; `ui/git` is the local repository's screens).
- Layering inside the UI: `ui/lib` <- `ui/components` <- `ui/runtime` <- the
  screens; none requires what is after it (enforced by
  `test_architecture.lua`).
- `ui/lib`, `scope`, `actions` and `store` under `ui/runtime`, the pure parts of the pickers (`filter`, `model`, `columns`,
  `render`, and `paginate` / `cells` / `state`) under `ui/issues`,
  `ui/merge_requests` and `ui/pipelines`, `tabs`, `columns`, `grid`,
  `queue` and `streams` under `ui/components`, `model`, `render`, `intraline`, `files`,
  `conflict`, `align`, `track`, `live` and `syntax` under `ui/diff`, everything under `ui/detail` except `view.lua`,
  `init.lua` and `fields.lua`,
  `layout`, `model`, `placeholders`, `variables` and `mr` under
  `ui/create`, the pure parts of `ui/artifacts` (zip, expires, model,
  filter, columns, render, paths), `model` and `render` of `ui/dashboard`,
  and `format`, `graph`, `hunks`, the
  `model` / `render` modules under `ui/git`, `ui/git/rebase/effect` and
  `ui/git/operation/progress`
  do not touch `vim.api` (the list is enforced by
  `test_architecture.lua`); they are tested headless without windows.
- Every change to GitLab from a detail view goes through `ui/runtime/edit.lua`
  (`edit.run`: notice, request, apply or roll back, redraw). The answer is
  `put` into the stack's store, so every screen shows it at once, and then
  `stack:changed(kind, scope)` makes the other screens load again.
- Creation popups (`gg.ui.create.*`) are one generic popup
  (`ui/create/popup.lua`) driven by a definition per view (`ui/create/defs`).
  It has its own submit state in the body's border instead of `edit.run`,
  and calls `stack:changed(kind)` like the detail views.
- A float border can carry a left and a right label (`title_right`,
  `footer_right` in `ui/components/float.lua`); `float_group` rebuilds them
  on resize and focus changes.
- The diff viewer (`gg.ui.diff`) shows one file's diff at a time, unified or
  side by side, with a files tree. A source opens it with a spec (`load`,
  `content`, `sides`, `annotations`, `actions`, `pane`, ...; see
  `ui/diff/view.lua`); the viewer requires only `gg.diff`, `ui/lib`,
  `ui/components`, `ui/runtime` and `ui/highlights` (enforced by
  `test_architecture.lua`). A conflicted file (status "U") of a source
  with `spec.merge` is shown in the merge layout instead
  (`ui/diff/merge.lua`): the sides on top, the file's own buffer below
  as the result; `ui/git/resolve.lua` is its git source.
  A source with `spec.edit` can show the file's own buffer in the diff
  box instead (`ui/diff/editor.lua`, `gL`): the diff is drawn around it
  as extmarks (`ui/diff/live.lua`); lines changed in the buffer are
  pending until committed. The review's `gC` commits and pushes them.
  A source's `spec.annotations` (the review's threads) are cards in a box
  beside the diff, level with their lines: `render.render_beside` puts
  empty rows (kind "filler") in the diff where two would overlap. Without
  room for the box, and side by side, the lines have a mark and the card
  of the line under the cursor is laid over the code. Keys on an annotation
  go through `View:active()`, so they work from its line and its card.
- The review (`gg.ui.detail.review`, `gd` in the merge request view) is the
  GitLab source of the diff viewer. The diff text and line numbers always
  come from GitLab (`gg.gitlab.mr_changes.diffs_all` + `gg.diff.parse`), so
  comment positions match; unchanged lines come from `gg.gitlab.files.raw`
  at the head SHA. Comments are draft notes (`gg.gitlab.reviews.*`) until
  the review is submitted. A composer gets its place from a *slot*
  (`threads.slot`): rows kept free among the cards, which grow with it.
  One that has text is never closed behind the user's back: what would do
  so asks `host:held()` first.
- The git screens (`gg.ui.git`) are a stack of their own with the status
  at the bottom (`:GG`). Changes run through `ui/git/act.lua` (`act.run`:
  the task, a notice only when there is something to say, git's message on
  failure) and then `stack:changed("git")`; the status reloads whenever it
  is on top again, after a write and on focus.
- Git and GitLab meet only in `gg.ui` (`ui/git/gitlab.lua`): the project is
  the remote that points to a configured host; without one the git screens
  stay silent about GitLab. The review reads files from the local
  repository when it has the commit (`git show`), else from GitLab.
- A screen's context (`gg.ui.DetailCtx`) carries the project's local
  repository as `root`: a path, `false` (not cloned here) or nil (not known:
  the working directory's). Local work goes through it
  (`project.clone(ctx.root)`, `cwd = ctx.root`), never through `getcwd()`.
- Screens stack: the picker is the bottom of a `ui/runtime/stack` (or on the
  dashboard's); detail
  views are pushed on it (`gg.ui.detail.*`) and reach other screens only
  through it (`q` back, `Q` close all; keys call `stack:back` / `stack:quit`,
  code calls `pop` / `close`). A covered screen is hidden and its
  scope is suspended. An issue or merge request is pushed as a split
  screen (`ui/detail/split/view.lua`): one or two detail views, each in
  its own area (`host` `area`), their float groups linked
  (`float_group:link`) and held by one `ui/components/group_set`.
- A stack lives in a **frame** (`ui/components/frame.lua`): an ordinary
  window with an empty buffer named `gg://…`; the screens' boxes are floats
  laid out over it. `stack:area()` is where a screen draws (never the whole
  editor); the frame says when its window moved, was left behind or closed,
  and the stack relays it to the top screen. What opens a file goes through
  `stack:leave(fn)`. Where frames open: the option `window` (default a tab),
  a command's modifiers, or `"float"`: no frame, the screens cover the editor
  and close when the focus leaves them. The tests run with "float" unless
  `GG_TEST_WINDOW=tab`; the frame has its own (`test_frame.lua`).
- Colours come only from highlight groups defined with `default = true`.
- Key hints are always written `[<key>] <description>`.

### UI runtime

- **Scope** (`ui/runtime/scope.lua`). Everything a view starts belongs to its
  scope: `scope:run(name, task, done)` for reads (a newer one of the same
  name replaces it; `done` never runs for a replaced or closed one, so no
  "still open?" checks), `scope:every` / `scope:after` for timers (never
  `vim.defer_fn` or a uv timer in a view, enforced), `scope:guard(fn)` for
  other callbacks. Data that arrived is drawn with `scope:invalidate()` (once
  per tick, later while covered); what the user just did is drawn now. Writes
  do not run in the scope: they go on when the view closes.
- **Actions** (`ui/runtime/actions.lua`). A view's keys are a list `ACTIONS`:
  key option, description, hint, menu, `when`, `run`. The keymaps
  (`ui/runtime/keys.lua`), the footer's hints, the menus and the help all come
  from it; never map a key in a view by hand. An option of two keys (`"rw"`)
  is reached through the menu its first key opens, one of a single key is
  mapped directly. New actions join a group (`r` rebase, `b` branches, `c`
  commit / create / comment, `Z` stash, `d` compare, `v` view, `m` merge request, `e`
  edit) rather than take a new single key.
- **Store** (`ui/runtime/store.lua`). One per stack (`stack.store`), never
  global: the newest version of every issue, merge request, milestone and
  pipeline. A list's answer never erases what a detail query knows (`KEEP`).
  Items are shared: copy one before changing it.
- **List view** (`ui/runtime/list_view.lua`). A picker table is a definition
  (`list_view.define`) with `load` and `output`; selection, tabs, filter,
  pages, redraws and keys are the list view's.

## Conventions

- **Config.** `require("gg").setup({ gitlab, git, log })`. Every part is
  validated before any is applied; gg 1.x top-level keys are a validation
  error that names their new place.
- **Errors.** Never throw across the public API. Return a normalized error with
  `kind`, `status`, `message` and `details`. Kinds: `auth`, `forbidden`,
  `not_found`, `validation`, `rate_limited`, `timeout`, `network`, `graphql`,
  `unknown`, and for git `git`, `not_a_repo`, `conflict`.
- **GraphQL errors.** An HTTP 200 with an `errors` array is an error.
  Partial data plus errors must be handled explicitly, not silently dropped.
- **Pagination.** Resources expose a single-page call (returns items + cursor)
  and an iterator / collect-all with a required upper limit. Nothing may silently
  return only the first page.
- **Projects.** Accept a full path or a numeric ID. Always URL-encode paths.
- **Multi-host.** Every call resolves its host explicitly. No global "current host".
- **Large payloads.** Artifacts and logs stream to a file path or a callback.
  Never buffer them whole in Lua.
- **Secrets.** Tokens never appear in logs, error messages, fixtures or test
  output. Redact them.
- **State.** No global mutable state beyond configured defaults. (Runtime
  bookkeeping is allowed: the task owners table, the git write queue, the
  git version last seen, the frames open in windows.)
- **Models.** Consumers only ever see mapped models, never raw API JSON.

## Testing

- No real network calls in tests. The fake backend replays fixtures.
- Fixtures come from real API responses and are sanitized: tokens, emails,
  internal hostnames and personal names are replaced.
- Every resource has tests for success, pagination and error mapping.
- Git: parsers are tested on recorded output (`tests/fixtures/git`), and
  resources against real git in temporary repositories (`H.git_repo()`;
  each test creates and removes its own; no system or global git config).
- Run `make test` after every change. A task isn't done until the suite is green.

## Working rules

- The old plugin is a reference for **required behavior**, not for implementation.
  Do not copy its code.
- Check GitLab API behavior against the official docs (docs.gitlab.com),
  not against memory.
- Ask before: adding a dependency, changing a public signature, deleting anything
  not on an approved list, or deviating from this file.
