local h = require("harness")
local api = vim.api
local workspace = require("orchlaunch.ui.workspace")
local surface = require("orchlaunch.ui.surface")

local layout = require("orchlaunch.ui.layout")
local columns = layout.split(
    { row = 2, col = 3, width = 100, height = 20 },
    "horizontal",
    { 20, { weight = 2 }, { weight = 1 } }
)
h.eq("fixed rail width", columns[1].width, 20)
h.eq("weighted content widths", { columns[2].width, columns[3].width }, { 53, 27 })
h.eq("remaining track starts after previous tracks", columns[3].col, 76)
local rows = layout.split(columns[2], "vertical", { 2, { weight = 1 }, 3 })
h.eq(
    "nested vertical tracks retain column and width",
    { rows[2].col, rows[2].width, rows[2].row, rows[2].height },
    { 23, 53, 4, 15 }
)

local function path_dialog(label)
    require("orchlaunch.dependencies.theme").apply()
    local editor = api.nvim_get_current_win()
    local ui = workspace.new({ panes = { list = { backend = "native" } } })
    ui:place({ list = { row = 1, col = 1, width = 25, height = 5 } })
    ui:start("list")
    local item = {
        label = "Path",
        value = "some/path",
        path = {
            resolve = function(value)
                return value
            end,
            complete = function()
                return {}
            end,
        },
    }
    local release = ui:hold_focus()
    local close = require("orchlaunch.dependencies.path_input").open(item, function()
        return true
    end, release)
    h.eq(label .. " path editor takes focus", vim.bo.filetype, "orchlaunch-dependency-path")
    close()
    h.check(
        label .. " closing path editor restores workspace",
        vim.wait(200, function()
            return api.nvim_get_current_win() == ui.panes.list.win
        end)
    )
    release = ui:hold_focus()
    require("orchlaunch.dependencies.path_input").open(item, function()
        return true
    end, release)
    api.nvim_set_current_win(editor)
    h.check(
        label .. " external focus dismisses path editor and clean workspace",
        vim.wait(200, function()
            return ui.closed
        end)
    )
    h.eq(label .. " editor retains focus", api.nvim_get_current_win(), editor)
end
path_dialog("initial backend")

local deps = vim.env.ORCHLAUNCH_DEPS
if deps and vim.fn.isdirectory(deps .. "/nui.nvim") == 1 then
    vim.opt.rtp:append(deps .. "/nui.nvim")
end
local backends = { "native" }
if pcall(require, "nui.popup") then
    backends[#backends + 1] = "nui"
    path_dialog("NUI")
end
for _, backend in ipairs(backends) do
    local original = api.nvim_get_current_win()
    vim.cmd.vsplit()
    local external = api.nvim_get_current_win()
    api.nvim_set_current_win(original)
    local dirty = false
    local ui = workspace.new({
        panes = { list = { backend = backend }, details = { backend = backend }, hidden = { backend = backend } },
        can_leave = function()
            return not dirty
        end,
    })
    ui:place({
        list = { row = 1, col = 1, width = 25, height = 5 },
        details = { row = 1, col = 26, width = 25, height = 5 },
    })
    ui:draw("list", { surface.line("One", "Normal"), surface.line("Two", "Normal") }, 1)
    ui:start("list")
    h.eq(backend .. " opens focused pane", api.nvim_get_current_win(), ui.panes.list.win)
    h.eq(backend .. " renders rows", api.nvim_buf_get_lines(ui.panes.list.buf, 0, -1, false), { "One", "Two" })
    api.nvim_set_current_win(ui.panes.details.win)
    h.check(
        backend .. " internal focus retained",
        vim.wait(200, function()
            return ui.last_focus == "details"
        end)
    )
    dirty = true
    api.nvim_set_current_win(external)
    h.check(
        backend .. " dirty workspace restores focus",
        vim.wait(200, function()
            return api.nvim_get_current_win() == ui.panes.details.win
        end)
    )
    h.check(backend .. " dirty workspace stays open", not ui.closed)
    dirty = false
    local callback
    ui:dialog(function(_, done)
        callback = done
        api.nvim_set_current_win(external)
    end, { {} }, function() end)
    vim.wait(50, function()
        return ui.closed
    end)
    h.check(backend .. " child dialog can take focus", not ui.closed)
    callback(nil)
    h.check(
        backend .. " closing dialog restores focus",
        vim.wait(200, function()
            return api.nvim_get_current_win() == ui.panes.details.win
        end)
    )
    local selected, selected_idx
    local child = ui:select({ "First", "Second" }, {
        prompt = "Choose",
        preview = function(item)
            return { item .. " preview", "Long path: /" .. string.rep("folder/", 24) }
        end,
    }, function(item, index)
        selected, selected_idx = item, index
    end)
    h.check(backend .. " internal selector is open", child and child.panes.list.win ~= nil)
    h.check(backend .. " internal selector has preview", child.panes.details.win ~= nil)
    h.check(backend .. " parent keeps focus boundary", ui.dialogs == 1 and not ui.closed)
    vim.fn.feedkeys("j", "xt")
    vim.wait(40)
    h.check(
        backend .. " preview follows selection",
        table
            .concat(api.nvim_buf_get_lines(child.panes.details.buf, 0, -1, false), "\n")
            :find("Second preview", 1, true) ~= nil
    )
    vim.fn.feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "xt")
    h.check(
        backend .. " selector restores parent focus",
        vim.wait(300, function()
            return selected == "Second" and selected_idx == 2 and api.nvim_get_current_win() == ui.panes.details.win
        end)
    )
    child = ui:select({ "A", "B" }, { prompt = "Cancel by leaving" }, function() end)
    api.nvim_set_current_win(external)
    h.check(
        backend .. " child closes on external focus",
        vim.wait(300, function()
            return child.closed
        end)
    )
    h.check(
        backend .. " clean workspace closes on leaving",
        vim.wait(200, function()
            return ui.closed
        end)
    )
    h.eq(backend .. " external destination keeps focus", api.nvim_get_current_win(), external)
    for _, pane in pairs(ui.panes) do
        h.check(backend .. " deletes buffer", not api.nvim_buf_is_valid(pane.buf))
    end
    api.nvim_win_close(external, true)
end
h.done("shared UI workspace focus")
