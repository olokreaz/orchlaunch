local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")
local root = h.tempdir()
require("orchlaunch").create_project(root)
local state = require("orchlaunch.state")
state.add_toolchain({ name = "Clang", c = "clang", cxx = "clang++" })
state.add_cmake_profile({
    name = "Debug",
    build_type = "Debug",
    toolchain = "Clang",
    build_dir = "${workspace}/debug",
    generator = "Ninja",
})
state.add_cmake_profile({
    name = "Release",
    build_type = "Release",
    toolchain = "Clang",
    build_dir = "${workspace}/release",
    generator = "Ninja",
})
state.add_cmake_profile({
    name = "Release alternate",
    build_type = "Release",
    toolchain = "Clang",
    build_dir = "${workspace}/release2",
    generator = "Ninja",
})
state.add_cmake_profile({
    name = "Other",
    source_dir = "${workspace}/other",
    build_type = "Debug",
    toolchain = "Clang",
    generator = "Ninja",
})
state.save()
local model = require("orchlaunch.profile_matrix")
local matrix = model.build(root)
h.eq("one row groups matching build axes", #matrix.rows, 1)
h.eq("duplicate profiles remain selectable", #matrix.rows[1].cells.Release, 2)
h.eq("active profile displayed", matrix.rows[1].cells.Debug[1].active, true)
h.eq("empty cell represented", matrix.rows[1].cells.RelWithDebInfo, nil)
h.eq("filter selects matching profile names", #model.build(root, "alternate").rows[1].cells.Release, 1)
h.eq("all sources preserve project boundaries", #model.build(nil).rows, 2)
local ui = require("orchlaunch.ui.profile_matrix")
vim.o.columns = 140
vim.o.lines = 35
local view = ui.open()
h.eq("matrix buffer filetype", vim.bo[view.buf].filetype, "orchlaunch-build-profiles")
local lines = table.concat(vim.api.nvim_buf_get_lines(view.buf, 0, -1, false), "\n")
h.contains("active marker", lines, "● New")
h.contains("wide layout shows duplicate cell", lines, "2 profiles")
view.column = 2
view.render()
local _, config, cell = view.selected()
h.eq("move selects Release column", config, "Release")
h.eq("selected cell holds both profiles", #cell, 2)
view.query = "no-match"
view.render(true)
h.contains(
    "empty filter status",
    table.concat(vim.api.nvim_buf_get_lines(view.buf, 0, -1, false), "\n"),
    "No matching profiles"
)
view.close()
h.check("window closed", not vim.api.nvim_win_is_valid(view.win))
vim.o.columns = 65
local narrow = ui.open()
h.contains(
    "narrow list retains configurations",
    table.concat(vim.api.nvim_buf_get_lines(narrow.buf, 0, -1, false), "\n"),
    "Release"
)
narrow.close()
h.done("profile matrix")
