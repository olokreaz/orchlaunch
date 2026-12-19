local h = require("harness")
local api = vim.api
local root = h.tempdir()
local orch = require("orchlaunch")
orch.setup({ root = root, silent = true, ui = { picker = "select" } })
orch.create_project(root)
h.write(
    root .. "/CMakePresets.json",
    vim.json.encode({
        version = 6,
        configurePresets = {
            {
                name = "linux-debug",
                generator = "Ninja",
                binaryDir = "${sourceDir}/out/debug",
                cacheVariables = { CMAKE_BUILD_TYPE = { type = "STRING", value = "Debug" } },
            },
            {
                name = "linux-release",
                generator = "Ninja",
                binaryDir = "${sourceDir}/out/release",
                cacheVariables = { CMAKE_BUILD_TYPE = "Release" },
            },
        },
        buildPresets = {
            { name = "base-debug", hidden = true, configurePreset = "linux-debug" },
            { name = "build-a", inherits = "base-debug", targets = { "app" }, jobs = 4 },
            { name = "build-b", configurePreset = "linux-release", targets = { "tests" } },
        },
    })
)
local function content(pane)
    return table.concat(api.nvim_buf_get_lines(pane.buf, 0, -1, false), "\n")
end
local function press(pane, key)
    local lhs = key == "<Tab>" and "<Tab>" or key
    for _, mapping in ipairs(api.nvim_buf_get_keymap(pane.buf, "n")) do
        if mapping.lhs == lhs then
            mapping.callback()
            vim.wait(40)
            return
        end
    end
    error("No mapping for " .. key)
end
local function active_picker()
    for _, win in ipairs(api.nvim_list_wins()) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "orchlaunch-picker" then
            return win
        end
    end
end
-- Explicit external backend still applies to standalone commands, but
-- embedded workspace selections must never call vim.ui.select.
vim.ui.select = function()
    error("workspace called external selector")
end
vim.o.columns, vim.o.lines = 120, 40
local view = require("orchlaunch.ui.presets").open(root)
local filtered = view.session:rows("build", nil, "linux-release")
h.eq("filter by configure preset", filtered[1].raw.name, "build-b")
h.eq(
    "resolved inherited configure link",
    view.session:rows("build", nil, "build-a")[1].summary.configure,
    "linux-debug"
)
press(view.panes.list, "<Tab>")
press(view.panes.details, "<Tab>")
-- nav: all files, two root documents, configure, build
for _ = 1, 4 do
    press(view.panes.nav, "j")
end
press(view.panes.nav, "<CR>")
h.contains("build list includes configure association", content(view.panes.list), "linux-debug")
h.contains("build list distinguishes configuration", content(view.panes.list), "Release")
-- row 1 is hidden base; move to visible build-a
press(view.panes.list, "j")
local details = content(view.panes.details)
h.contains("right preview pins inherited configure", details, "Configure: linux-debug")
h.contains("right preview pins build type", details, "Configuration: Debug")
h.contains("right preview pins build directory", details, "out/debug")
h.contains("right preview shows targets", details, "app")
press(view.panes.list, "j")
h.contains("right preview follows selection", content(view.panes.details), "Configure: linux-release")
-- Enter details focuses configurePreset as first editable field.
press(view.panes.list, "<CR>")
press(view.panes.details, "<CR>")
local select_win = active_picker()
h.check("configure selector opens shared modal despite external backend", select_win ~= nil)
h.check("parent stays alive while choosing", not view.closed and view.dialogs == 1)
local select_buf = api.nvim_win_get_buf(select_win)
local select_text = table.concat(api.nvim_buf_get_lines(select_buf, 0, -1, false), "\n")
h.contains("configure picker labels include build types", select_text, "Debug")
h.eq("current configure preset preselected", api.nvim_win_get_cursor(select_win)[1], 2)
press({ buf = select_buf }, "k")
press({ buf = select_buf }, "<CR>")
h.check(
    "parent regains focus after selector",
    vim.wait(300, function()
        return api.nvim_get_current_win() == view.panes.details.win
    end)
)
h.eq(
    "configure selection edits draft only",
    view.session:rows("build", nil, "build-b")[1].raw.configurePreset,
    "linux-debug"
)
h.contains("preview updates after editing", content(view.panes.details), "Configure: linux-debug")
h.eq(
    "saved document unchanged until Apply",
    vim.json.decode(h.read(root .. "/CMakePresets.json")).buildPresets[3].configurePreset,
    "linux-release"
)
press(view.panes.details, "j")
press(view.panes.details, "<CR>")
local configuration_win = active_picker()
h.check("configuration also opens shared selector", configuration_win ~= nil)
local configuration_buf = api.nvim_win_get_buf(configuration_win)
h.eq("effective build type is preselected", api.nvim_win_get_cursor(configuration_win)[1], 1)
press({ buf = configuration_buf }, "j")
press({ buf = configuration_buf }, "<CR>")
h.eq(
    "configuration selection updates staged value",
    view.session:rows("build", nil, "build-b")[1].raw.configuration,
    "Release"
)
h.contains("right preview updates build configuration", content(view.panes.details), "Configuration: Release")
view:close()
h.done("build preset previews and internal selectors")
