local H = require("tests.helpers")
local version = require("gg.git.version")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { post_case = H.reset } })

T["parse"] = function()
  eq(version.parse("git version 2.43.0\n"), { major = 2, minor = 43, patch = 0, text = "2.43.0" })
  eq(version.parse("git version 2.39.3 (Apple Git-146)").text, "2.39.3")
  eq(version.parse("git version 2.45.1.windows.1"), { major = 2, minor = 45, patch = 1, text = "2.45.1.windows.1" })
  eq(version.parse("2.30"), { major = 2, minor = 30, patch = 0, text = "2.30" })
  eq(version.parse("nonsense"), nil)
  eq(version.parse(nil), nil)
end

T["compare and supported"] = function()
  local p = version.parse
  eq(version.compare(p("2.30.1"), p("2.30.0")) > 0, true)
  eq(version.compare(p("2.29.9"), p("2.30")) < 0, true)
  eq(version.compare(p("3.0"), p("2.99")) > 0, true)
  eq(version.supported(p("2.30.0")), true)
  eq(version.supported(p("2.29.2")), false)
end

T["check runs git and remembers the result per executable"] = function()
  local v = H.await(version.check())
  eq(type(v.major), "number")
  eq(version.known(), v)
  require("gg").setup({ git = { cmd = "gg-no-such-git-binary" }, log = { level = "off" } })
  eq(version.known(), nil)
  local _, err = H.await(version.check())
  eq(err.kind, "git")
end

return T
