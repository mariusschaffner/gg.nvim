-- Guards for the fixed decisions in CLAUDE.md. These scan the source tree, so
-- they cover every module added later without changes here.
local H = require("tests.helpers")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function sources()
  return H.files("lua/gg", "%.lua$")
end

-- Layer of a gg module. Within a client layer (gitlab, git) higher layers may
-- require lower ones (and their own layer); the two clients never require each
-- other. `pure` modules may require only their own group and `gg.diff`.
local GITLAB = { config = 1, transport = 2, rest = 3, graphql = 3, resources = 4, health = 5 }
local GIT = { config = 1, version = 2, runner = 2, resources = 4, health = 5 }
local function classify(mod)
  -- the umbrella: setup and :checkhealth over every layer
  if mod == "gg" or mod == "gg.config" or mod == "gg.health" then return { layer = 9, top = true } end
  if mod == "gg.diff" then return { pure = "shared" } end
  local top, rest = mod:match("^gg%.([%w_]+)%.?(.*)$")
  if top == "core" then return { layer = 0 } end
  if top == "gitlab" or top == "git" then
    if rest == "" then return { layer = 6, client = top } end -- the facade
    local sub = rest:match("^([%w_]+)")
    if sub == "context" or sub == "models" or sub == "parse" or sub == "patch" then return { pure = top .. "." .. sub, client = top } end
    local layer = (top == "gitlab" and GITLAB or GIT)[sub]
    if layer then return { layer = layer, client = top } end
    return { unknown = true }
  end
  -- the UI sits above the facades and talks to the layers only through them
  if top == "ui" then return { layer = 10, ui = true } end
  return { unknown = true }
end

local UI_MAY_REQUIRE = { gg = true, ["gg.gitlab"] = true, ["gg.git"] = true, ["gg.diff"] = true }

-- Code without comment lines (doc comments may show usage like require("gg.gitlab")).
local function code_only(src)
  local out = {}
  for line in (src:gsub("\r", "") .. "\n"):gmatch("([^\n]*)\n") do
    if not line:match("^%s*%-%-") then
      table.insert(out, line)
    end
  end
  return table.concat(out, "\n")
end

local function requires(src)
  local out = {}
  for name in code_only(src):gmatch("require%s*%(?%s*[\"']([%w%._]+)[\"']") do
    table.insert(out, name)
  end
  return out
end

T["every module belongs to a known layer"] = function()
  local bad = {}
  for _, file in ipairs(sources()) do
    if classify(H.module_name(file)).unknown then
      table.insert(bad, file)
    end
  end
  eq(bad, {})
end

T["no module requires a module above it"] = function()
  local bad = {}
  for _, file in ipairs(sources()) do
    local mod = H.module_name(file)
    local me = classify(mod)
    for _, dep in ipairs(requires(H.read(file))) do
      if dep:match("^gg$") or dep:match("^gg%.") then
        local other = classify(dep)
        local ok
        if me.ui then
          ok = UI_MAY_REQUIRE[dep] or other.ui == true
        elseif other.ui then
          ok = false
        elseif me.top then
          ok = true
        elseif me.client and other.client and me.client ~= other.client then
          ok = false
        elseif me.pure then
          ok = other.pure == me.pure or other.pure == "shared"
        elseif other.pure then
          ok = true
        else
          ok = other.layer ~= nil and other.layer <= me.layer and not other.top
        end
        if not ok then
          table.insert(bad, mod .. " -> " .. dep)
        end
      end
    end
  end
  eq(bad, {})
end

T["no blocking calls, shell-outs or git"] = function()
  local banned = {
    { "vim%.wait%s*%(", "vim.wait" },
    { ":wait%s*%(", ":wait()" },
    { "vim%.fn%.system%s*%(", "vim.fn.system" },
    { "vim%.fn%.systemlist%s*%(", "vim.fn.systemlist" },
    { "io%.popen", "io.popen" },
    { "os%.execute", "os.execute" },
    { "vim%.fn%.jobstart", "vim.fn.jobstart" },
    { "{%s*[\"']git[\"']", "git argv" },
    { "vim%.system", "vim.system" },
  }
  -- processes start in two places only: git in gg.git.runner, curl in the
  -- curl backend
  local system_allowed = {
    ["lua/gg/git/runner.lua"] = true,
    ["lua/gg/gitlab/transport/backends/curl.lua"] = true,
  }
  local bad = {}
  for _, file in ipairs(sources()) do
    local src = code_only(H.read(file))
    for _, b in ipairs(banned) do
      if src:find(b[1]) and not (b[2] == "vim.system" and system_allowed[file]) then
        table.insert(bad, file .. ": " .. b[2])
      end
    end
  end
  eq(bad, {})
end

T["every public function has LuaLS annotations"] = function()
  local bad = {}
  for _, file in ipairs(sources()) do
    local lines = vim.split((H.read(file):gsub("\r", "")), "\n", { plain = true })
    for i, line in ipairs(lines) do
      local name = line:match("^function ([%w_]+[.:][%w_]+)%s*%(")
        or line:match("^([%w_]+%.[%w_]+)%s*=%s*function%s*%(")
      if name and not name:match("[.:]_") then
        local prev = lines[i - 1] or ""
        if not prev:match("^%s*%-%-%-") then
          table.insert(bad, ("%s:%d %s"):format(file, i, name))
        end
      end
    end
  end
  eq(bad, {})
end

T["gg is standalone: no references to the old plugin"] = function()
  local bad = {}
  for _, dir in ipairs({ "lua/gg", "tests", "scripts" }) do
    for _, file in ipairs(H.files(dir, "%.lua$")) do
      for n, line in ipairs(vim.split(H.read(file), "\n", { plain = true })) do
        -- built from parts so this test does not match itself
        if line:lower():find("at" .. "las", 1, true) then
          table.insert(bad, ("%s:%d"):format(file, n))
        end
      end
    end
  end
  eq(bad, {})
end

T["pure UI modules do not touch vim.api"] = function()
  local pure = { "lua/gg/ui/lib", "lua/gg/ui/issues/filter.lua", "lua/gg/ui/issues/model.lua",
    "lua/gg/ui/issues/paginate.lua", "lua/gg/ui/issues/columns.lua", "lua/gg/ui/issues/render.lua",
    "lua/gg/ui/components/tabs.lua", "lua/gg/ui/components/columns.lua", "lua/gg/ui/components/grid.lua",
    "lua/gg/ui/components/queue.lua", "lua/gg/ui/components/streams.lua", "lua/gg/ui/runtime/scope.lua",
    "lua/gg/ui/runtime/actions.lua", "lua/gg/ui/runtime/store.lua", "lua/gg/ui/merge_requests/filter.lua", "lua/gg/ui/merge_requests/model.lua",
    "lua/gg/ui/merge_requests/columns.lua", "lua/gg/ui/merge_requests/cells.lua", "lua/gg/ui/merge_requests/state.lua", "lua/gg/ui/merge_requests/render.lua",
    "lua/gg/ui/pipelines/filter.lua", "lua/gg/ui/pipelines/model.lua", "lua/gg/ui/pipelines/columns.lua",
    "lua/gg/ui/pipelines/render.lua", "lua/gg/ui/create/layout.lua", "lua/gg/ui/create/model.lua",
    "lua/gg/ui/create/placeholders.lua", "lua/gg/ui/create/variables.lua", "lua/gg/ui/create/mr.lua",
    "lua/gg/ui/artifacts/zip.lua", "lua/gg/ui/artifacts/expires.lua", "lua/gg/ui/artifacts/model.lua",
    "lua/gg/ui/artifacts/filter.lua", "lua/gg/ui/artifacts/columns.lua", "lua/gg/ui/artifacts/render.lua",
    "lua/gg/ui/artifacts/paths.lua", "lua/gg/ui/diff/model.lua", "lua/gg/ui/diff/render.lua",
    "lua/gg/ui/diff/intraline.lua", "lua/gg/ui/diff/files.lua", "lua/gg/ui/diff/conflict.lua",
    "lua/gg/ui/diff/align.lua", "lua/gg/ui/diff/track.lua", "lua/gg/ui/diff/live.lua",
    "lua/gg/ui/diff/syntax.lua",
    "lua/gg/ui/git/format.lua", "lua/gg/ui/git/graph.lua", "lua/gg/ui/git/hunks.lua",
    "lua/gg/ui/git/commit/render.lua", "lua/gg/ui/git/status/model.lua", "lua/gg/ui/git/status/render.lua",
    "lua/gg/ui/git/log/render.lua", "lua/gg/ui/git/branches/render.lua", "lua/gg/ui/git/blame/render.lua",
    "lua/gg/ui/git/rebase/model.lua", "lua/gg/ui/git/rebase/render.lua", "lua/gg/ui/git/rebase/effect.lua",
    "lua/gg/ui/git/operation/progress.lua",
    "lua/gg/ui/git/signs/model.lua",
    "lua/gg/ui/dashboard/model.lua", "lua/gg/ui/dashboard/render.lua",
    "lua/gg/ui/detail" }
  -- under lua/gg/ui/detail everything but the windows is pure
  local impure = { ["view.lua"] = true, ["init.lua"] = true, ["fields.lua"] = true }
  local bad = {}
  for _, file in ipairs(sources()) do
    for _, prefix in ipairs(pure) do
      if file:sub(1, #prefix) == prefix and not (prefix == "lua/gg/ui/detail" and impure[vim.fs.basename(file)])
        and code_only(H.read(file)):find("vim%.api") then
        table.insert(bad, file)
      end
    end
  end
  eq(bad, {})
end

T["the diff viewer knows nothing about GitLab or git"] = function()
  local allowed = {
    "^gg%.diff$", "^gg%.ui%.diff%.", "^gg%.ui%.lib%.", "^gg%.ui%.components%.", "^gg%.ui%.highlights$",
    "^gg%.ui%.runtime%.",
  }
  local bad = {}
  for _, file in ipairs(H.files("lua/gg/ui/diff", "%.lua$")) do
    for _, dep in ipairs(requires(H.read(file))) do
      local ok = not dep:match("^gg")
      for _, pat in ipairs(allowed) do
        ok = ok or dep:match(pat) ~= nil
      end
      if not ok then
        table.insert(bad, file .. " -> " .. dep)
      end
    end
  end
  eq(bad, {})
end

-- the shared parts of the UI, lowest first: each may require itself and what
-- is before it, never a screen
T["the shared UI parts do not require a screen"] = function()
  local below = {
    lib = { "lib" },
    components = { "components", "lib", "highlights", "config" },
    runtime = { "runtime", "components", "lib", "highlights", "config", "project" },
  }
  local bad = {}
  for part, allowed in pairs(below) do
    for _, file in ipairs(H.files("lua/gg/ui/" .. part, "%.lua$")) do
      for _, dep in ipairs(requires(H.read(file))) do
        local sub = dep:match("^gg%.ui%.([%w_]+)")
        if dep:match("^gg") and not (sub and vim.tbl_contains(allowed, sub)) then
          table.insert(bad, file .. " -> " .. dep)
        end
      end
    end
  end
  table.sort(bad)
  eq(bad, {})
end

T["a view's timers run in its scope"] = function()
  local allowed = {
    ["lua/gg/ui/runtime/scope.lua"] = true,
    ["lua/gg/ui/components/prompt.lua"] = true, -- the debounce of one input
    ["lua/gg/ui/git/signs/init.lua"] = true, -- buffers, not a screen
  }
  local bad = {}
  for _, file in ipairs(H.files("lua/gg/ui", "%.lua$")) do
    local src = code_only(H.read(file))
    if not allowed[file] and (src:find("new_timer", 1, true) or src:find("defer_fn", 1, true)) then
      table.insert(bad, file)
    end
  end
  eq(bad, {})
end

T["only the UI requires gg.ui"] = function()
  local bad = {}
  for _, file in ipairs(sources()) do
    if not file:find("^lua/gg/ui/") then
      for _, dep in ipairs(requires(H.read(file))) do
        if dep:match("^gg%.ui") then
          table.insert(bad, file .. " -> " .. dep)
        end
      end
    end
  end
  eq(bad, {})
end

T["every model declares a gg class"] = function()
  local bad = {}
  -- gid.lua and util.lua are mapper helpers, not models
  local helpers = { ["lua/gg/gitlab/models/gid.lua"] = true, ["lua/gg/gitlab/models/util.lua"] = true }
  for _, file in ipairs(H.files("lua/gg/gitlab/models", "%.lua$")) do
    if not helpers[file] and not H.read(file):find("%-%-%-@class gg%.") then
      table.insert(bad, file)
    end
  end
  eq(bad, {})
end

return T
