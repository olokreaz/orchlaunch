local h = require("harness")
local Editor = require("orchlaunch.preset_editor")
local root = h.tempdir()
h.require_tool("cmake")
h.require_tool("ninja")
h.write(
    root .. "/CMakeLists.txt",
    [[
cmake_minimum_required(VERSION 3.20)
project(PresetEditor C)
add_executable(hello main.c)
enable_testing()
add_test(NAME hello COMMAND hello)
install(TARGETS hello DESTINATION bin)
include(CPack)
]]
)
h.write(root .. "/main.c", "int main(void) { return 0; }\n")
local session = Editor.new(root)
local project, user = session.graph.project_file, session.graph.user_file
h.eq("document initially absent", vim.fn.filereadable(project), 0)
h.eq(
    "stage configure creation",
    session:add(project, "configure", {
        name = "dev",
        generator = "Ninja",
        binaryDir = "${sourceDir}/out/dev",
        cacheVariables = { CMAKE_BUILD_TYPE = "Debug" },
    }),
    true
)
h.eq("stage build in user file", session:add(user, "build", { name = "dev-build", configurePreset = "dev" }), true)
h.eq("stage test in user file", session:add(user, "test", { name = "dev-test", configurePreset = "dev" }), true)
local major, minor = vim.fn.system({ "cmake", "--version" }):match("cmake version (%d+)%.(%d+)")
local supports_workflow = tonumber(major) > 3 or (tonumber(major) == 3 and tonumber(minor) >= 25)
if supports_workflow then
    h.eq("set document version 6", session:set_version(user, 6), true)
    h.eq("stage package preset", session:add(user, "package", {name = "dev-package", configurePreset = "dev", generators = {"TGZ"}}), true)
    h.eq("stage workflow preset", session:add(user, "workflow", {name = "dev-workflow", steps = {
        {type = "configure", name = "dev"},
        {type = "build", name = "dev-build"},
        {type = "test", name = "dev-test"},
        {type = "package", name = "dev-package"},
    }}), true)
end
h.eq("preview does not create files", vim.fn.filereadable(user), 0)
h.contains("preview includes new file", table.concat(session:preview(), "\n"), "dev-build")
local configure = session:rows("configure")[1]
h.eq("edit configure path", session:edit(configure, "binaryDir", "${sourceDir}/out/debug"), true)
configure = session:rows("configure")[1]
h.eq("rename updates references", session:edit(configure, "name", "debug"), true)
h.eq("cross-document build reference updated", session:rows("build")[1].raw.configurePreset, "debug")
h.eq("referenced preset cannot be deleted", session:remove(session:rows("configure")[1]), false)
h.eq("clone is editable", session:clone(session:rows("configure")[1], user, "local"), true)
local local_row = session:rows("configure", user)[1]
h.eq("remove unreferenced clone", session:remove(local_row), true)
h.eq("save validates with real CMake", session:apply(), true)
h.eq("both source documents created", vim.fn.filereadable(project) + vim.fn.filereadable(user), 2)
h.eq(
    "original path expression saved",
    vim.json.decode(h.read(project)).configurePresets[1].binaryDir,
    "${sourceDir}/out/debug"
)
local reopened = Editor.new(root)
local run_kinds = { "configure", "build", "test" }
if supports_workflow then vim.list_extend(run_kinds, { "package", "workflow" }) end
for _, kind in ipairs(run_kinds) do
    local done
    h.eq(
        "run " .. kind .. " preset",
        reopened:run(reopened:rows(kind)[1], function(result)
            done = result
        end),
        true
    )
    h.check(
        kind .. " completes",
        vim.wait(15000, function()
            return done ~= nil
        end)
    )
    h.eq(kind .. " exits successfully", done and done.code, 0)
end
h.eq("binary created by selected preset", vim.fn.filereadable(root .. "/out/debug/hello"), 1)
h.eq("staged invalid generator", reopened:edit(reopened:rows("configure")[1], "generator", "Invalid Generator"), true)
local before = h.read(project)
h.eq("CMake rejects invalid draft", reopened:apply(), false)
h.eq("failed validation restores original document", h.read(project), before)
reopened:reload()
h.eq("stage unsupported CMake field", reopened:edit(reopened:rows("configure")[1], "invalidField", "invalid"), true)
h.eq("CMake rejects unsupported field and rolls back", reopened:apply(), false)
h.eq("rollback restores disk bytes", h.read(project), before)
reopened:reload()
h.eq("external edit conflict staged", reopened:edit(reopened:rows("configure")[1], "displayName", "New"), true)
h.write(project, before .. "\n")
h.eq("external edit prevents apply", reopened:apply(), false)
h.eq("external edit preserved", h.read(project), before .. "\n")
local orch = require("orchlaunch")
orch.create_project(root)
local view = require("orchlaunch.ui.presets").open(root)
h.check("preset workspace opens", view.panes.list.win ~= nil)
h.contains(
    "preset UI displays configure entry",
    table.concat(vim.api.nvim_buf_get_lines(view.panes.list.buf, 0, -1, false), "\n"),
    "debug"
)
for _, size in ipairs({ {120, 40}, {60, 20} }) do
    vim.o.columns, vim.o.lines = size[1], size[2]
    vim.api.nvim_exec_autocmds("VimResized", {})
    h.check("workspace fits " .. size[1] .. " columns", vim.api.nvim_win_is_valid(view.panes.list.win)
        and vim.api.nvim_win_get_width(view.panes.list.win) <= size[1])
end
view:close()
h.done("preset editor workflow")
