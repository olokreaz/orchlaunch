local h = require("harness")
local orch = require("orchlaunch")
local state = require("orchlaunch.state")
local global = require("orchlaunch.global")
local options = require("orchlaunch.options")
local engine = require("orchlaunch.language_engine")
local root = h.tempdir()
local folder = root .. "/global"
orch.setup({
    root = root,
    global_config_dir = folder,
    silent = true,
    ui = { edit_window = "split" },
    language_engine = { cpp = { sync = false, fallback_flags = { "setup" } } },
})
h.eq("global settings command available without project", vim.fn.exists(":OrchLaunchSettings"), 2)
h.eq("global directory configurable", global.directory(), folder)
h.eq(
    "global language engine save",
    global.save(
        "language_engine",
        { cpp = { sync = true, fallback_flags = { "-std=c++23", "-Wall" }, inlay_hints = true } }
    ),
    true
)
h.eq("global settings work without project", engine.resolve("cpp").sync, true)
h.eq("global array replaces setup array", engine.resolve("cpp").fallback_flags, { "-std=c++23", "-Wall" })
h.eq(
    "global toolchain save",
    global.save(
        "toolchain",
        { toolchains = { { name = "Clang", cmake = "bin/cmake", c = "clang", cxx = "clang++", debugger = "lldb" } } }
    ),
    true
)
h.eq(
    "global external tools save",
    global.save("external_tools", { tools = { { name = "Generate", program = "bin/tool" } } }),
    true
)
h.eq("global settings save", global.save("settings", { runner = { cmake_terminal = false }, ui = { edit = { window = "tab" } } }), true)
options.reload_global()
h.eq("global option applied", options.get().runner.cmake_terminal, false)
h.eq("global canonical option overrides setup alias", options.get().ui.edit.window, "tab")
h.eq("public config follows reload", orch.config.ui.edit.window, "tab")
orch.create_project(root .. "/project")
state.add_cmake_profile({ name = "Dev", toolchain = "Clang" })
h.eq("global toolchain resolved in project", require("orchlaunch.cmake").cmake_program(), folder .. "/bin/cmake")
h.eq(
    "global external program resolved from its own file",
    require("orchlaunch.tool_spec").build(state.external_tool("Generate")).program,
    folder .. "/bin/tool"
)
state.add_toolchain({ name = "Clang", debugger = "gdb" })
h.eq("project toolchain overrides field", state.toolchain("Clang").debugger, "gdb")
h.eq("inherited compiler preserved", state.toolchain("Clang").cxx, "clang++")
state.save()
h.eq(
    "global toolchains not copied to project",
    vim.json.decode(h.read(state.orch_dir() .. "/toolchain.json")).toolchains,
    { { name = "Clang", debugger = "gdb" } }
)
h.eq(
    "global tools not copied to project",
    vim.json.decode(h.read(state.orch_dir() .. "/external_tools.json")).tools,
    {}
)
h.write(state.orch_dir() .. "/language_engine.json", '{"cpp":{"inlay_hints":false,"fallback_flags":[]}}')
h.write(state.orch_dir() .. "/settings.json", '{"runner":{"cmake_terminal":true}}')
h.check("project overrides reload", state.reload_if_changed())
h.eq("project false overrides global true", engine.resolve("cpp").inlay_hints, false)
h.eq("project clears array", engine.resolve("cpp").fallback_flags, {})
h.eq("project settings override global", options.get().runner.cmake_terminal, true)
orch.create_project(root .. "/other")
h.eq("other project inherits global", engine.resolve("cpp").inlay_hints, true)
h.eq("global applies in second project", state.toolchain("Clang").debugger, "lldb")
h.eq("project settings do not leak", options.get().runner.cmake_terminal, false)
local snapshot = global.get("language_engine")
h.write(global.path("language_engine"), '{"cpp":{"sync":false}}')
h.eq("stale global write refused", global.save("language_engine", snapshot), false)
global.reload()
h.eq("external global edit recognized", engine.resolve("cpp").sync, false)
h.write(global.path("settings"), '{"runner":{"cmake_terminal":true}}')
global.get("settings")
h.check("reload detects changes even after a prior read", global.reload())
options.reload_global()
h.eq("global option updated after prior read", options.get().runner.cmake_terminal, true)
h.eq("unchanged global data does not reload twice", global.reload(), false)
local view = require("orchlaunch.ui.settings").open()
h.check("global settings workspace opens", view.panes.list.win ~= nil)
view:close()
h.done("global configuration inheritance")
