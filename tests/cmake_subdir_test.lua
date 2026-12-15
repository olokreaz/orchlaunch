-- .orch lives in the project root, but CMake source + presets live in a
-- subdirectory named by the profile's `source_dir`.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
require("harness")

local function eq(a, b, msg)
    if vim.inspect(a) ~= vim.inspect(b) then
        error(("FAIL: %s (got %s, want %s)"):format(msg, vim.inspect(a), vim.inspect(b)), 2)
    end
    print("PASS  " .. msg)
end

local function write(path, content)
    local f = assert(io.open(path, "w"))
    f:write(content)
    f:close()
end

local root = vim.fn.tempname()
vim.fn.delete(root, "rf")
vim.fn.mkdir(root .. "/boo", "p")

write(root .. "/boo/CMakeLists.txt", "cmake_minimum_required(VERSION 3.15)\nproject(demo C)\n")
write(root .. "/boo/CMakePresets.json", [[
{
  "version": 6,
  "configurePresets": [
    { "name": "boo-debug", "generator": "Ninja", "binaryDir": "${sourceDir}/build/debug" }
  ]
}
]])

local orch = require("orchlaunch")
local state = require("orchlaunch.state")
local config = require("orchlaunch.config")
local cmake = require("orchlaunch.cmake")

orch.create_project(root)
state.add_toolchain(config.toolchain({ name = "Gcc", type = "system", cmake = "cmake", c = "gcc", cxx = "g++", debugger = "gdb" }))

state.add_cmake_profile({
    name = "Boo",
    configure_preset = "boo-debug",
})
state.set_active_cmake_profile("Boo")
state.set_cmake_source_dir("${workspace}/boo")
state.save()

eq(state.cmake_source_dir(), root .. "/boo", "source_dir resolves under the workspace")
eq(cmake.source_dir(), root .. "/boo", "cmake source dir follows the profile")

local discovered = state.presets()
assert(discovered, "presets discovered from the subdirectory")
eq(discovered.configure[1].name, "boo-debug", "preset comes from the subdirectory")

eq(cmake.binary_dir(), root .. "/boo/build/debug", "binaryDir is relative to the subdirectory")

local spec = cmake.configure_spec()
eq(spec.cwd, root .. "/boo", "configure runs in the subdirectory")
eq(spec.program, "cmake", "cmake program")
eq(spec.args[1], "--preset", "configure uses --preset")
eq(spec.args[2], "boo-debug", "configure uses the subdirectory preset")

eq(state.sync_cmake_profiles(), 1, "import sees the subdirectory preset")

state.reload()
eq(state.cmake_source_dir_raw(), "${workspace}/boo", "source_dir persists at [cmake] level")
eq(state.cmake_profile("Boo").source_dir, nil, "profile no longer carries source_dir")

state.set_runtime("cmake_targets", { { name = "demo" } })
state.set_runtime("cmake_source_dir", root .. "/boo")
assert(cmake.targets() ~= nil, "targets visible for the loaded CMake project")
state.set_cmake_source_dir("${workspace}")
eq(cmake.targets(), nil, "changing the CMake project drops stale targets")

-- Create two independent profiles through the normal command. Both projects
-- define a preset with the same name, so preset lookup must follow the source.
vim.fn.mkdir(root .. "/app", "p")
vim.fn.mkdir(root .. "/tools", "p")
for _, folder in ipairs({ "app", "tools" }) do
    write(root .. "/" .. folder .. "/CMakeLists.txt",
        "cmake_minimum_required(VERSION 3.15)\nproject(" .. folder .. " LANGUAGES NONE)\n"
        .. "add_custom_target(" .. folder .. "_target)\n")
    write(root .. "/" .. folder .. "/CMakePresets.json", [[
{
  "version": 6,
  "configurePresets": [
    { "name": "dev", "generator": "Ninja", "binaryDir": "${sourceDir}/out" }
  ]
}
]])
end

local original_picker = vim.ui.input
local select = require("orchlaunch.select")
local original_profile_select = select.select_cmake_profile
require("orchlaunch.commands").register()
local inputs = { "App", root .. "/app/CMakeLists.txt", "Tools", "${workspace}/tools" }
vim.ui.input = function(_, callback)
    callback(table.remove(inputs, 1))
end
vim.cmd.OrchLaunchNew("cmake_profile")
vim.cmd.OrchLaunchNew("cmake_profile")
vim.ui.input = original_picker
vim.cmd("enew!")

eq(state.cmake_profile("App").source_dir, root .. "/app/CMakeLists.txt", "creation stores the selected CMakeLists.txt")
eq(state.cmake_profile("Tools").source_dir, "${workspace}/tools", "creation accepts a source directory")
eq(state.cmake_source_dir(state.cmake_profile("Boo")), root, "old profiles still inherit the workspace source")

state.set_active_cmake_profile("App")
eq(cmake.source_dir(), root .. "/app", "a CMakeLists.txt path resolves to its containing directory")
eq(cmake.configure_spec().args[2], root .. "/app", "manual configure passes the profile source to -S")
eq(cmake.binary_dir(), root .. "/app/build", "manual profiles get separate default build directories")
eq(state.sync_cmake_profiles(), 1, "imports the app dev preset")
state.set_active_cmake_profile("dev")
eq(cmake.configure_spec().cwd, root .. "/app", "the app preset runs in its own project")
eq(cmake.binary_dir(), root .. "/app/out", "the app preset uses the app build tree")

state.set_active_cmake_profile("Tools")
eq(state.sync_cmake_profiles(), 1, "imports the same preset name from the tools project")
eq(state.sync_cmake_profiles(), 0, "does not import the tools preset twice")
state.set_active_cmake_profile("dev (configure)")
eq(cmake.configure_spec().cwd, root .. "/tools", "the tools preset runs in its own project")
eq(cmake.binary_dir(), root .. "/tools/out", "the tools preset uses the tools build tree")
eq(require("orchlaunch.vcpkg").path(), root .. "/tools/vcpkg.json", "vcpkg follows the explicit profile source")

if vim.fn.executable("cmake") == 1 and vim.fn.executable("ninja") == 1 then
    local function configured_target(profile, name)
        state.set_active_cmake_profile(profile)
        local targets, result = cmake.load_targets()
        assert(targets, result and result.stderr)
        assert(vim.iter(targets):any(function(target) return target.name == name end), vim.inspect(targets))
    end
    configured_target("dev", "app_target")
    configured_target("dev (configure)", "tools_target")
    configured_target("dev", "app_target")
    print("PASS  real configure finds different targets in the two source trees")
    state.add_cmake_profile({
        name = "Wrong build tree",
        source_dir = "${workspace}/tools",
        build_dir = "${workspace}/app/out",
    })
    state.set_active_cmake_profile("Wrong build tree")
    eq(cmake.targets(), nil, "a File API reply from a different source tree is ignored")
end

state.set_active_cmake_profile("dev")
select.select_cmake_profile = function(opts)
    opts.on_select(state.cmake_profile("Tools"))
end
vim.ui.input = function(_, callback)
    callback(root .. "/tools/CMakeLists.txt")
end
vim.cmd.OrchLaunchCMakeProject()
vim.ui.input = original_picker
select.select_cmake_profile = original_profile_select

state.reload()
eq(state.active_cmake_profile(), "dev", "changing another profile does not activate it")
eq(state.cmake_profile("Tools").source_dir, root .. "/tools/CMakeLists.txt", "the source command persists only the selected profile")
eq(state.cmake_profile("App").source_dir, root .. "/app/CMakeLists.txt", "the other profile keeps its source")

-- A configure callback from the previous profile must never publish targets
-- for the newly selected source tree.
local process = require("orchlaunch.process")
local terminal = require("orchlaunch.terminal")
local start, enabled = process.start, terminal.enabled
local deliver
terminal.enabled = function() return false end
process.start = function(_, callback)
    deliver = callback
    return {}
end
local finished, stale_targets, stale_result
cmake.load_targets_async(function(targets, result)
    stale_targets, stale_result, finished = targets, result, true
end)
state.set_active_cmake_profile("dev (configure)")
deliver({ code = 0, stdout = "", stderr = "" })
assert(vim.wait(1000, function() return finished end))
process.start, terminal.enabled = start, enabled
eq(stale_targets, nil, "a completed configure does not publish targets after switching profiles")
eq(stale_result.stderr, "CMake profile changed while configure was running", "stale configure reports the profile change")

print("\nALL PASS: subdirectory source")
