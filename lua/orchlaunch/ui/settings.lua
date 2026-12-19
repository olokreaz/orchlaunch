-- Global configuration browser. Project overrides are edited in .orch as usual.
local global = require("orchlaunch.global")
local surface = require("orchlaunch.ui.surface")
local Workspace = require("orchlaunch.ui.workspace")
local layout = require("orchlaunch.ui.layout")
local M = {}
local entries = {
    { key = "settings", title = "General" },
    { key = "toolchain", title = "Toolchains" },
    { key = "language_engine", title = "Language Engine" },
    { key = "external_tools", title = "External Tools" },
}
local instance

function M.edit(key, name)
    local path, err = global.ensure(key)
    if not path then
        vim.notify(err, vim.log.levels.ERROR)
        return
    end
    vim.cmd.edit(vim.fn.fnameescape(path))
    if name then
        local found = require("orchlaunch.edit").find_entry(vim.api.nvim_get_current_buf(), name, key)
        if found then
            vim.api.nvim_win_set_cursor(0, { found.line + 1, found.col })
        end
    end
end

function M.open()
    if instance and not instance.closed then
        instance:focus("list")
        return instance
    end
    local view = Workspace.new({ panes = { list = {}, details = { focusable = false } } })
    instance = view
    local selected = 1
    local function draw()
        local rows = { surface.line("Global OrchLaunch settings", "Title"), surface.line("") }
        for _, entry in ipairs(entries) do
            rows[#rows + 1] = surface.line(entry.title)
        end
        rows[#rows + 1] = surface.line("")
        rows[#rows + 1] = surface.line("Enter Edit   q Close", "Comment")
        view:draw("list", rows, selected + 2)
        local entry = entries[selected]
        local details = { surface.line(global.path(entry.key), "Title"), surface.line("") }
        local json = require("orchlaunch.config").stringify(global.get(entry.key))
        for _, line in ipairs(vim.split(json, "\n", { plain = true })) do
            details[#details + 1] = surface.line(line)
        end
        view:draw("details", details)
    end
    local function place()
        local box = layout.viewport()
        local panes = layout.split(box, "horizontal", { math.min(36, math.floor(box.width / 2)), { weight = 1 } })
        view:place({ list = panes[1], details = panes[2] })
    end
    for key, delta in pairs({ j = 1, k = -1, ["<Down>"] = 1, ["<Up>"] = -1 }) do
        view:map("list", "n", key, function()
            selected = math.max(1, math.min(#entries, selected + delta))
            draw()
        end)
    end
    view:map("list", "n", "<CR>", function()
        view:close()
        M.edit(entries[selected].key)
    end)
    view:map("list", "n", "q", function()
        view:close()
    end)
    view:map("list", "n", "<Esc>", function()
        view:close()
    end)
    vim.api.nvim_create_autocmd("VimResized", {
        group = view.group,
        callback = function()
            place()
            view:focus("list")
            draw()
        end,
    })
    place()
    draw()
    view:start("list")
    return view
end

return M
