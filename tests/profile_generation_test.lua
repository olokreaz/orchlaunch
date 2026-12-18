local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")
local root = h.tempdir()
require("orchlaunch").create_project(root)
local state = require("orchlaunch.state")
local model = require("orchlaunch.profile_matrix")
state.add_toolchain({ name = "Clang", c = "clang", cxx = "clang++" })
state.add_toolchain({ name = "GCC", c = "gcc", cxx = "g++" })
state.save()
local opts =
    { source = root, toolchains = { "Clang", "GCC" }, configurations = { "Debug", "Release" }, generator = "Ninja" }
local rows = model.generate(opts)
h.eq("cartesian product creates four rows", #rows, 4)
h.eq("preview does not mutate profiles", #state.cmake_profiles(), 0)
h.eq("portable source persisted", rows[1].profile.source_dir, "${workspace}")
h.eq("new profile status", rows[1].status, "Create")
h.eq("batch applies", model.apply(rows), true)
h.eq("four records saved", #state.cmake_profiles(), 4)
state.reload()
h.eq("four records survive reload", #state.cmake_profiles(), 4)
local repeat_rows = model.generate(opts)
for _, row in ipairs(repeat_rows) do
    h.eq("idempotent " .. row.profile.name, row.status, "Existing")
end
h.eq("idempotent apply", model.apply(repeat_rows), true)
h.eq("no duplicates", #state.cmake_profiles(), 4)
local collision = model.clone("Clang-Debug")
collision[1].profile.build_dir = state.cmake_profile("GCC-Debug").build_dir
h.eq("incompatible path rejected", model.apply(collision), false)
h.eq("failed batch preserves profiles", #state.cmake_profiles(), 4)
local clone = model.clone("Clang-Debug")
h.eq("clone saves", model.apply(clone), true)
h.eq("clone preserves configuration", state.cmake_profile(clone[1].profile.name).build_type, "Debug")
h.eq("remove active requires replacement", model.remove("Clang-Debug"), false)
h.eq("remove active with replacement", model.remove("Clang-Debug", "GCC-Release"), true)
h.eq("replacement becomes active", state.active_cmake_profile(), "GCC-Release")
h.check("removed profile absent", not state.cmake_profile("Clang-Debug"))
local old = vim.deepcopy(state.cmake())
local original_save = state.save_cmake
state.save_cmake = function()
    return false, "disk conflict"
end
h.eq("save failure propagated", model.apply(model.clone("GCC-Release")), false)
h.eq("save failure rolls back collection", state.cmake(), old)
state.save_cmake = original_save
local ui = require("orchlaunch.ui.profile_generation").open(opts)
h.eq("preview filetype", vim.bo[ui.buf].filetype, "orchlaunch-profile-preview")
h.contains(
    "preview renders profile names",
    table.concat(vim.api.nvim_buf_get_lines(ui.buf, 0, -1, false), "\n"),
    "Clang-Debug"
)
vim.api.nvim_win_close(ui.win, true)
h.done("profile generation")
