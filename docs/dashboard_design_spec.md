# Dashboard — UI spec

The projects the user works on, on one screen: what is going on in each
clone, and what waits for the user in it. `:Gitlab` opens it when there is
no single project to show.

Shared foundation: `docs/detail_views_design_spec.md` (gray borders, hints
`[<key>] <description>`), the UI runtime (scope, actions, stack).

## Which projects

- The **clones** below a folder, not the user's memberships on GitLab: a
  project somebody only inherited access to is not cloned, so it is not
  here.
- A clone's project is what its remote points to (`origin` first), never its
  folder's name.
- The scan goes 5 folders deep, not into a repository, a hidden folder or
  `node_modules`, and stops after 3000 folders (a notice says so).
- A repository that is not on a configured GitLab host has a tile too, with
  git's part only.

## When it opens

`:Gitlab` without a project:

1. The working directory is in a repository: that project's tables, no
   dashboard.
2. It is not, but the current file is in one (or the window shows a git
   screen): that project's tables. `:GG` decides the same way.
3. Neither: the dashboard of the working directory. When no repository is
   below it, the folders of the option `projects` are searched; without
   those it says what to do.

`:GG dashboard` always opens it: outside a repository as in 3, inside one
with the folders of `projects` (a notice when that is not set).

## Layout

```
╭ [/] Filter ───────────────────────────────────────────────────────────────╮
│❯ Filter projects by name                                                  │
╰───────────────────────────────────────────────────────────────────────────╯
╭─ api ──────────────────────────  1  ─╮ ╭─ ops ────────────────────────  4  ─╮
│ feat/lookup-cache       5 changed ↑2 │ │ feat/oci-edge-lb    2 changed ↑1   │
│ ▁▁▂▁▃▁▁▁▅▇▆▄▇▆  last commit 50m  ✓ ✗ │ │ ▁▂▁▄▆▁▁▃▅▂▇▅▁▆  last commit 2h  ✓  │
│                                      │ │                                    │
│ failed   !57   Cache layer for proj… │ │ review   !88   Rotate Terraform s… │
│                                      │ │ mention  #211  WinRM over HTTPS f… │
│                                      │ │ yours    !86   OCI load balancer … │
╰─ [i] Open • [s] Git status ──────────╯ ╰─────────────────────── +1 more ────╯
```

- **Name:** the last part of the project's path. Two projects of the same
  name have their group after it, two clones of one project their folder.
  The filter looks at the names.
- **Tile:** name and number of items in the border (red: something failed,
  blue: something waits, gray: only the user's own merge requests); branch,
  changed files, commits ahead and behind; commits per day of the last 14
  days on this branch, age of the last one, stages of the branch's latest
  pipeline; the 3 most urgent items, the rest counted (`+1 more`).
- **Order:** failed pipelines first, then projects where something waits,
  then by last commit.
- **Other projects:** the items of projects that are not cloned here share
  one tile at the end. It takes the rest of the last row, or a row.
- **Columns:** as many as fit with at least 44 cells each, at most 3. The
  wall scrolls; the selected tile is always in view.

## Inbox

One item for everything there is about an issue or a merge request, with its
most urgent reason:

| Word | From |
|---|---|
| `failed` | a failed-pipeline to-do; the head pipeline of one of the user's merge requests |
| `conflict` | a cannot-be-merged to-do; one of the user's merge requests in conflict |
| `changes` | a reviewer requested changes |
| `review` | review or approval requested |
| `mention` | mentioned, addressed |
| `approved` | a reviewer approved |
| `reviewed` | a review without a verdict |
| `assigned` | assigned |
| `to-do` | any other to-do |
| `yours` | an open merge request of the user; waits for nobody |

The source is GitLab's **to-do list** (docs.gitlab.com, `user/todos`,
`api/todos`) plus the user's open merge requests. Not "merge requests I
review": GitLab keeps a reviewer on a merge request after the review, while
the to-do goes away once they have acted. GitLab counts any comment, label or
assignee change as acting, so a merge request left after one comment is gone
from here until somebody asks again. `changes`, `approved` and `reviewed`
need GitLab 19; before, such a merge request is `yours`.

## Loading

Each step is drawn as it arrives: the folders, then git per repository (4 at
a time), then per GitLab host the to-dos and merge requests, and one pipeline
per project. Git is read again whenever the dashboard is shown again and when
Neovim gets the focus; GitLab then only after 60 seconds, after a change made
in a screen above, and on `R`. The commits behind (`↓`) are those of the last
fetch: the dashboard never fetches. When GitLab does not answer, git's part
stays and a line above the tiles says why.

## Keys

| Key | Option | Action |
|---|---|---|
| `h` `j` `k` `l`, arrows | `tile_left` … | to the next tile; in a tile's items `j` / `k` go through them |
| `gg` / `G` | | first / last tile |
| `i`, `<CR>` | `open_item` | the project's tables; on an item its detail view (a commit, an epic: the browser) |
| `s` | `tile_git` | the project's git status |
| `<Tab>` | `tile_items` | into the tile's items, and back (`<Esc>`) |
| `x` | `todo_done` | mark the item's to-dos as done |
| `/` | `focus_filter` | filter by name: every word must be in it; `<CR>` to the tiles, `<Esc><Esc>` clears |
| `R` | `refresh` | search the folders and ask GitLab again |
| `q` / `Q` | `close` / `close_all` | close |

What opens from here is on the same stack: `q` comes back.

## The clone of a project

A screen knows the local repository of its project as `root` in its context:
a path, `false` (not cloned here) or nil (nobody looked: the working
directory's). The new merge request's branch, "run pipeline", checking out,
rebasing and resolving a merge request, and the review's local files all use
it. So Neovim's working directory never changes, and no screen reads the
branch of one project, or writes to it, while it shows another.
`:Gitlab group/project` finds out whether the working directory is a clone of
that project.
