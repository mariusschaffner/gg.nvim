# Git log, branches and blame — UI spec

All three are screens pushed on the git stack (`q` back). They use the
detail host: a header float and one content box.

## Log (`l` in the status view, `:GG log [rev]`, `:GG log --all`)

- **Border:** `git › log` on the left; the revision (`HEAD`, `main..topic`,
  `all branches`) on the right.
- **Header:** the branch line of the status view.
- **Rows:**

  ```
   ◌──── working tree  ·······  2 staged · 1 unstaged
   ○─┬── main ↑3       1a2b3c4  Merge branch 'topic'     Test User   2h
   │ ●── topic         5d6e7f8  The topic's commit       Test User   3h
   ● │                 9a0b1c2  A commit on main         Test User   4h
   ●─╯                 3d4e5f6  Where the topic started  Test User   5h
  ```

  the commit graph, the label column, short sha (yellow), the subject, the
  author and the age on the right. Merge commits are dim.
- **Labels** (`format.labels`): a branch's name in its lane's colour on a
  tint of it, tied to the commit by a line (`graph.leader`: it passes under
  the lanes to the right; a corner there becomes a tee); the branch checked
  out filled, with `↑n`; remote branches dim, tags in the tag colour. The
  order is: checked out, local, remote or merged, tags, a remote's HEAD.
  The newest commit of a merged branch that no ref names any more has the
  name from the merge's message (`graph.merged`), in its lane's colour
  without a tint. The column is
  as wide as the widest labels, at most 24 cells: a long name is cut in the
  middle, the labels that do not fit are left out. When it would leave
  less than 30 cells for the subjects there is no column and the labels come
  before the subject.
- **Working tree:** when something is changed, in a log that starts at HEAD
  or shows every branch: a row in HEAD's lane, dashed (`┆`) down to HEAD,
  with the number of files. `<CR>` opens the diff of the unstaged changes
  (of the staged ones when there are no others).
- **Order:** git's topological order (a branch's commits together); `o`
  switches to `--date-order` and back, and the border says `by date`. By
  date, a line separates the days (`Yesterday`, `Last 7 days`, `Last 30
  days`, then the months); the lanes go on through it. The cursor stays on
  its commit when it is on the first page.
- **Graph** (`gg.ui.git.graph`, pure): children before their
  parents (`git log --topo-order --parents`, or `--date-order`; for a log of paths the parents are
  rewritten to the listed commits). Each lane is a column waiting for a
  commit; lanes keep their column, so a branch is a straight line. `●` a
  commit, `○` a merge; a merge's other parent opens a lane (`╮`/`╭`) or
  joins the lane already waiting for it (`┤`/`├`); children of one commit
  join it (`╯`/`╰`); where the horizontal line goes on past a lane that
  joins or branches, that lane gets a tee (`┴`/`┬`), so `○─┬─╯` is a merge
  whose second parent opens a lane while another lane joins it further
  out; a lane crossing a horizontal line passes over it (`○─│─╮`), and
  only a merge joining a lane that goes on is a cross (`┼`). A lane
  has one colour, commits and lines (`GitlabGitGraph1..6`, in turn, not one
  of a lane beside it); the parts of one branch have the same. A lane that a
  merge opens is muted (`GitlabGitGraphLine`) when neither a ref nor the
  merge's message names it, until a branch names a commit on it. At most 12 lanes; a wider row ends with `…`.
  The graph is padded so the shas line up. A lane whose commit is not
  loaded yet goes on to the last row; the next page continues it.
- **Upstream** (`gg.ui.git.upstream` reads `<upstream>..HEAD` and
  `HEAD..<upstream>`; `graph.upstream` lays them out): in a log of HEAD the
  history both sides share keeps lane 1, the commits not pushed branch
  away from it (`GitlabGitGraphAhead`, even when the history is linear),
  and the commits not pulled come first, at the top, in a dashed lane
  (`◌`, `┆`, `┄`, dimmed subject, `GitlabGitGraphBehind`) that ends in
  HEAD's row (`●┄╯`): a picture of what a pull brings in, not of their
  parents. In a log of every branch the current one keeps lane 1, every
  branch its own colour, and the commits not pulled are only marked `◌`; a log of another revision or of paths does neither.

  ```
      ◌── origin/main  1a2b3c4  Their commit
    ●┄┴── main ↑1      5d6e7f8  My commit, not pushed
  ●─╯                  9a0b1c2  Where the two split
  ```
- **Paging:** 100 commits at a time; the last row says `[P] more` while there
  are more; `P` loads the next page below.
- **Keys:** `<CR>` / `i` the diff viewer on the commit (its own changes,
  against its first parent); `y` copies the full sha; `a` every branch
  (`--all`: local and remote branches, tags), again only the revision shown
  before; `o` by date or by branch; `b` branches; `gm` / `gx` the commit's merge request; `R` reload.
- **Footer hints** follow the row: on a commit `[i] Diff • [y] Copy the sha`
  (`• [gm] Merge request` with a GitLab project), on the last row `[i] More`,
  then `[P] More` while there are more, `[a] All branches` (`Current
  branch`), `[b] Branches`. The cursor starts on the first commit.

## Branches (`b`, `:GG branches`)

- **Sections:** `Local` (current branch first, marked `●`), `Remote`,
  `Tags`.
- **Local rows:** name, upstream with `↑n ↓m` / `gone`, subject, age.
- **Keys:**

  | Key | Action |
  |---|---|
  | `<CR>` | switch to the branch (a remote branch: create the local tracking branch) |
  | `n` | new branch from the row (asks for the name), and switch to it |
  | `r` | rename (local) |
  | `x` | delete (local, asks first; an unmerged one asks again to force) |
  | `u` | set the upstream (a choice of remote branches) |
  | `l` | log of the row |

- **Footer hints** follow the row: the current branch `[n] New from here •
  [r] Rename • [u] Upstream • [l] Log`; another local branch adds `[<CR>]
  Switch` and `[x] Delete`; a remote branch `[<CR>] Switch • [n] New from
  here • [x] Delete • [l] Log`; a tag `[<CR>] Check out • [n] New from here
  • [l] Log`; a section header `[n] New branch • [za] Fold`.

## Blame (`:GG blame`)

- The current buffer's file, at its current text (unsaved changes count as
  `Not committed yet`).
- **Rows:** `1a2b3c4 Test User  2h │ <line text>` — one line per file line;
  consecutive lines of the same commit show the commit only on the first.
  Each commit gets a stable colour from the user palette.
- The cursor starts on the buffer's cursor line.
- **Keys:** `<CR>` / `i` the diff viewer on the line's commit; `y` copies its
  sha; `R` reload.
