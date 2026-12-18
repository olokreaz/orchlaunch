local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")
local state = require("orchlaunch.state")
local cmake = require("orchlaunch.cmake")
local profiles = require("orchlaunch.profiles")
local root = h.tempdir()
require("orchlaunch").create_project(root)
state.add_cmake_profile({ name = "Debug", build_dir = "${workspace}/debug", build_type = "Debug" })
state.add_cmake_profile({ name = "Release", build_dir = "${workspace}/release", build_type = "Release" })
state.save()
local captured = cmake.resolve_profile()
local runner = require("orchlaunch.runner.state")
runner.set({}, "build")
h.eq("activation blocked by active job", profiles.activate("Release"), false)
runner.clear()
h.eq("activation changes existing selection", profiles.activate("Release"), true)
h.eq("active profile saved", state.active_cmake_profile(), "Release")
h.eq("old operation context invalidated", profiles.current(captured), false)
state.reload()
h.eq("activation survives reload", state.active_cmake_profile(), "Release")
h.write(root .. "/debug/CMakeCache.txt", "CMAKE_HOME_DIRECTORY:INTERNAL=/somewhere/else\n")
h.eq("incompatible cache status", profiles.inspect(captured), "Conflict")
h.eq("activation refuses incompatible cache", profiles.activate("Debug"), false)
h.eq("failed activation preserves current profile", state.active_cmake_profile(), "Release")
local process = require("orchlaunch.process")
local original_start = process.start
local calls, finish = {}, nil
process.start = function(spec, cb)
    calls[#calls + 1] = spec
    finish = cb
    return { kill = function() end }
end
local completed
require("orchlaunch.runner").build_async(nil, function(ok)
    completed = ok
end)
h.eq("one configure step started", #calls, 1)
h.eq("activation blocked during configure", profiles.activate("Debug"), false)
-- A low-level state change can still occur on external edits/reload.
state.set_active_cmake_profile("Debug")
finish({ code = 0, stdout = "", stderr = "" })
vim.wait(1000, function()
    return completed ~= nil
end)
h.eq("changed context aborts chain", completed, false)
h.eq("no build started in another profile", #calls, 1)
process.start = original_start
h.done("profile activation")
