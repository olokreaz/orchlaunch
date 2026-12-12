local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
require("harness")

local function write(path, content)
    local f = assert(io.open(path, "w"))
    f:write(content)
    f:close()
end

local function eq(a, b, msg)
    if vim.inspect(a) ~= vim.inspect(b) then
        error(("FAIL: %s (got %s, want %s)"):format(msg, vim.inspect(a), vim.inspect(b)), 2)
    end
    print("PASS  " .. msg)
end

local root = vim.fn.tempname()
vim.fn.delete(root, "rf")
vim.fn.mkdir(root, "p")
write(root .. "/CMakePresets.json", [[
{
  "version": 6,
  "configurePresets": [
    { "name": "debug", "generator": "Ninja", "binaryDir": "${sourceDir}/build/debug", "cacheVariables": { "CMAKE_BUILD_TYPE": "Debug" } },
    { "name": "release", "generator": "Ninja", "binaryDir": "${sourceDir}/build/release" },
    { "name": "hidden-base", "hidden": true }
  ],
  "buildPresets": [
    { "name": "debug-build", "configurePreset": "debug", "configuration": "Debug" },
    { "name": "release-build", "configurePreset": "release" }
  ]
}
]])

local orch = require("orchlaunch")
local state = require("orchlaunch.state")
local cmake = require("orchlaunch.cmake")

orch.create_project(root)

-- Import presets
local added = state.sync_cmake_profiles()
eq(added, 4, "imported 4 profiles (2 configure + 2 build)")
eq(#state.cmake_profiles(), 4, "four profiles")

local debug = state.cmake_profile("debug")
eq(debug.kind, "configure", "debug is a configure profile")
eq(debug.configure_preset, "debug", "configure preset set")

local debug_build = state.cmake_profile("debug-build")
eq(debug_build.kind, "build", "debug-build is a build profile")
eq(debug_build.build_preset, "debug-build", "build preset set")
eq(debug_build.configure_preset, "debug", "build profile knows its configure preset")

-- Second import adds nothing
eq(state.sync_cmake_profiles(), 0, "second import is a no-op")

-- Imported profiles stay inert until one is marked active
eq(state.active_cmake_profile(), nil, "nothing active right after import")
eq(state.cmake_settings(), {}, "no active profile -> empty settings")

-- Set active
state.set_active_cmake_profile("debug")
eq(state.cmake_settings().name, "debug", "active profile becomes effective")
eq(cmake.binary_dir(), root .. "/build/debug", "binary_dir from configure preset")

-- Switching the active profile
state.set_active_cmake_profile("release")
eq(state.active_cmake_profile(), "release", "active switched")
eq(cmake.binary_dir(), root .. "/build/release", "binary_dir follows active")

-- Save / reload keeps kind and the active marker
state.save()
state.reload()
eq(state.cmake_profile("debug").kind, "configure", "kind persisted")
eq(state.active_cmake_profile(), "release", "active persisted")

-- Preset-derived profiles are read-only: they are imported from the preset
-- JSON files and cannot be edited (or created) through the editor.

state.reload()
local reloaded = state.cmake_profile("debug")
eq(reloaded.kind, "configure", "kind survives reload")
eq(reloaded.configure_preset, "debug", "configure preset survives reload")

-- displayName becomes the profile name; preset keys keep the real names ------
local root2 = vim.fn.tempname()
vim.fn.delete(root2, "rf")
vim.fn.mkdir(root2 .. "/proj", "p")
write(root2 .. "/proj/CMakePresets.json", [[
{
  "version": 6,
  "configurePresets": [
    { "name": "debug", "displayName": "Debug (Ninja)", "generator": "Ninja" },
    { "name": "release", "generator": "Ninja" },
    { "name": "macros", "displayName": "Build for ${sourceDirName}" }
  ],
  "buildPresets": [
    { "name": "debug-build", "displayName": "Debug (Ninja)", "configurePreset": "debug" }
  ]
}
]])

require("orchlaunch").create_project(root2)
state.set_cmake_source_dir("${workspace}/proj")
eq(state.sync_cmake_profiles(), 4, "imported every subdirectory preset")

local named = state.cmake_profile("Debug (Ninja)")
assert(named, "profile is named after the preset displayName")
eq(named.configure_preset, "debug", "displayName profile keeps the real preset name")
assert(state.cmake_profile("debug") == nil, "the preset name is not used when a displayName exists")

local named_build = state.cmake_profile("Debug (Ninja) (build)")
assert(named_build, "a colliding build preset is disambiguated with its kind")
eq(named_build.build_preset, "debug-build", "disambiguated build profile keeps its preset")
eq(named_build.configure_preset, "debug", "disambiguated build profile resolves its configure preset")

eq(state.cmake_profile("release").configure_preset, "release", "a preset without displayName keeps its name")
eq(state.cmake_profile("Build for proj").configure_preset, "macros", "displayName macros are expanded")

eq(state.sync_cmake_profiles(), 0, "displayName import is idempotent (matched by preset, not by name)")

-- A later displayName edit does not rename or duplicate an imported profile.
write(root2 .. "/proj/CMakePresets.json", [[
{
  "version": 6,
  "configurePresets": [
    { "name": "debug", "displayName": "Debug", "generator": "Ninja" },
    { "name": "release", "generator": "Ninja" },
    { "name": "macros", "displayName": "Build for ${sourceDirName}" }
  ],
  "buildPresets": [
    { "name": "debug-build", "displayName": "Debug (Ninja)", "configurePreset": "debug" }
  ]
}
]])
state.refresh_presets()
eq(state.sync_cmake_profiles(), 0, "a renamed displayName adds no profile")
eq(state.cmake_profile("Debug") == nil, true, "the existing profile is not renamed")

print("\nALL PASS: preset sync")
