-- A folder of cloned projects and the to-dos, merge requests and pipelines
-- GitLab answers with for them (docs/dashboard_design_spec.md). Synthetic
-- data: no real names, hosts or e-mails.
local H = require("tests.helpers")
local MR = require("tests.support.mr_data")
local P = require("tests.support.pipeline_data")

local D = {}

D.HOST = H.TEST_HOST
D.NOW = 1794312000 -- 2026-11-10T12:00:00Z
local DAY = 86400

--- A clone of `project` at `<folder>/<rel>` with one commit `age` seconds old.
---@param folder string
---@param rel string
---@param project string|nil its GitLab project; nil: no remote
---@param opts? { branch?: string, age?: integer, changed?: integer }
---@return string root
function D.clone(folder, rel, project, opts)
  opts = opts or {}
  local root = folder .. "/" .. rel
  vim.fn.mkdir(root, "p")
  H.git(root, { "init", "-q", "-b", "main" })
  H.write(root, "a.txt", { "one" })
  local at = ("%d +0000"):format(D.NOW - (opts.age or 3600))
  H.git(root, { "add", "-A" })
  H.git(root, { "commit", "-q", "-m", "first" }, { env = { GIT_AUTHOR_DATE = at, GIT_COMMITTER_DATE = at } })
  if opts.branch then
    H.git(root, { "switch", "-q", "-c", opts.branch })
  end
  if project then
    H.git(root, { "remote", "add", "origin", ("git@%s:%s.git"):format(D.HOST, project) })
  end
  for i = 1, opts.changed or 0 do
    H.write(root, ("new%d.txt"):format(i), { "x" })
  end
  return root
end

--- The folder: three projects, one of them in a subgroup, and a repository
--- that is not on GitLab. Remove it with `H.rmrf`.
---@return string folder
---@return table<string, string> roots by name
function D.folder()
  local folder = vim.fs.normalize(vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/gl" .. vim.uv.hrtime())
  vim.fn.mkdir(folder, "p")
  return folder,
    {
      api = D.clone(folder, "web/api", "web/api", { branch = "feat/cache", age = 3600, changed = 2 }),
      ops = D.clone(folder, "infra/ops", "infra/ops", { branch = "feat/oci-edge-lb", age = DAY }),
      docs = D.clone(folder, "tools/sub/docs", "tools/sub/docs", { age = 3 * DAY }),
      notes = D.clone(folder, "notes", nil, { age = 5 * DAY }),
    }
end

--- A raw to-do.
---@param id integer
---@param action string
---@param kind "ISSUE"|"MERGEREQUEST"|"COMMIT"
---@param project string
---@param iid integer|nil
---@param title string
---@param at string
function D.todo(id, action, kind, project, iid, title, at)
  local target = { name = title, webUrl = ("https://%s/%s/-/x/%s"):format(D.HOST, project, iid or "sha") }
  if iid then
    target.iid, target.title = tostring(iid), title
  end
  return {
    id = "gid://gitlab/Todo/" .. id,
    action = action,
    body = title,
    state = "pending",
    targetType = kind,
    targetUrl = target.webUrl,
    createdAt = at,
    author = { id = "gid://gitlab/User/2", username = "user-2", name = "Test User 2", avatarUrl = vim.NIL, webUrl = vim.NIL, state = "active" },
    project = { fullPath = project },
    group = vim.NIL,
    target = target,
  }
end

--- The to-dos: a review and a mention in infra/ops, an assignment in
--- tools/sub/docs, one in a project that is not cloned.
function D.todos()
  return {
    D.todo(1, "review_requested", "MERGEREQUEST", "infra/ops", 88, "Rotate Terraform state backend credentials", "2026-11-10T10:00:00Z"),
    D.todo(2, "mentioned", "MERGEREQUEST", "infra/ops", 88, "Rotate Terraform state backend credentials", "2026-11-10T11:00:00Z"),
    D.todo(3, "mentioned", "ISSUE", "infra/ops", 211, "WinRM over HTTPS for newly joined hosts", "2026-11-10T09:00:00Z"),
    D.todo(4, "assigned", "ISSUE", "tools/sub/docs", 7, "Describe the rollback", "2026-11-09T09:00:00Z"),
    D.todo(5, "mentioned", "ISSUE", "platform/charts", 64, "Chart values for the portal", "2026-11-07T09:00:00Z"),
  }
end

---@param nodes table[]
function D.todos_response(nodes)
  return {
    ["repeat"] = true,
    request = { operation = "TodosList" },
    response = { body = { data = { currentUser = { todos = { nodes = nodes, pageInfo = { hasNextPage = false, endCursor = vim.NIL } } } } } },
  }
end

--- The user's open merge requests: !86 in infra/ops, whose pipeline failed,
--- and !87, a draft.
function D.mine_response(nodes)
  return {
    ["repeat"] = true,
    request = { operation = "MergeRequestsListMine", variables = { authored = true, state = "opened" } },
    response = { body = { data = { currentUser = { authored = { nodes = nodes or { MR.nodes()[3], MR.nodes()[2] }, pageInfo = { hasNextPage = false, endCursor = vim.NIL } } } } } },
  }
end

--- Everything GitLab is asked for, each answer as often as needed.
function D.responses()
  return {
    D.todos_response(D.todos()),
    D.mine_response(),
    MR.summaries_response({ MR.nodes()[3], MR.nodes()[2] }),
    {
      ["repeat"] = true,
      request = { operation = "PipelinesListProject" },
      response = { body = { data = { project = { pipelines = { nodes = { P.nodes()[1] }, pageInfo = { hasNextPage = false, endCursor = vim.NIL } } } } } },
    },
  }
end

return D
