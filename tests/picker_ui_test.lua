-- Keyboard-driven visual picker (default `ui.picker = "visual"`):
-- floating window, formatted labels, j/k navigation, Enter selects,
-- Esc/q cancels, empty lists call back immediately with nil.
-- The `select` backend routing is exercised last.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")

local picker = require("orchlaunch.ui.picker")

local function find_picker_win()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "orchlaunch-picker" then
            return win
        end
    end
    return nil
end

local function feed(keys)
    vim.fn.feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt")
    vim.wait(80)
end

-- ---- 1. opens a floating window with formatted labels -------------------------
local picked, picked_idx = "unset", nil
picker.select({ { name = "alpha" }, { name = "beta" }, { name = "gamma" } }, {
    prompt = "Pick one:",
    format_item = function(item)
        return item.name
    end,
}, function(choice, idx)
    picked = choice and choice.name or nil
    picked_idx = idx
end)
vim.wait(100)
local win = find_picker_win()
h.check("picker opens a floating window", win ~= nil)
if win then
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
    h.eq("labels are rendered in order", table.concat(lines, ","), "alpha,beta,gamma")
    local title = vim.api.nvim_win_get_config(win).title
    if type(title) == "table" then
        local parts = {}
        for _, t in ipairs(title) do
            parts[#parts + 1] = t[1] or ""
        end
        title = table.concat(parts)
    end
    h.check(
        "prompt is shown in the window title",
        type(title) == "string" and title:find("Pick one", 1, true) ~= nil,
        vim.inspect(title)
    )
    h.eq("the first item is highlighted", vim.api.nvim_win_get_cursor(win)[1], 1)

    -- ---- 2. j moves down, <CR> selects the highlighted item ---------------------
    feed("j")
    h.eq("j moves to the second row", vim.api.nvim_win_get_cursor(win)[1], 2)
    feed("j")
    h.eq("j moves to the third row", vim.api.nvim_win_get_cursor(win)[1], 3)
    feed("k")
    h.eq("k moves back up", vim.api.nvim_win_get_cursor(win)[1], 2)
    feed("<CR>")
    vim.wait(100)
    h.eq("Enter returns the highlighted item", picked, "beta")
    h.eq("the one-based index is passed through", picked_idx, 2)
    h.check("the window closes after selection", find_picker_win() == nil)
end

-- ---- 3. Esc cancels -----------------------------------------------------------
picked = "unset"
picker.select({ "one", "two" }, { prompt = "Cancel?" }, function(choice)
    picked = choice
end)
vim.wait(100)
h.check("second picker opens", find_picker_win() ~= nil)
feed("<Esc>")
vim.wait(100)
h.eq("Esc cancels with nil", picked, nil)
h.check("the window closes on cancel", find_picker_win() == nil)

-- ---- 4. q cancels too ---------------------------------------------------------
picked = "unset"
picker.select({ "one" }, { prompt = "Quit?" }, function(choice)
    picked = choice
end)
vim.wait(100)
feed("q")
vim.wait(100)
h.eq("q cancels with nil", picked, nil)

-- ---- 5. empty lists call back immediately --------------------------------------
local empty = "unset"
picker.select({}, { prompt = "Empty:" }, function(choice)
    empty = choice
end)
h.eq("empty list calls back with nil", empty, nil)
h.check("no window opens for an empty list", find_picker_win() == nil)

-- Long entries remain readable in a compact responsive preview.
local long = "/tmp/" .. string.rep("nested folder/", 12) .. "project"
local picked_long, picked_long_idx
vim.o.columns, vim.o.lines = 120, 40
local modal = picker.open({ "First", long, "Third" }, {
    prompt = "Choose source",
    initial = long,
}, function(choice, idx)
    picked_long, picked_long_idx = choice, idx
end)
h.check("long label has a preview pane", modal.panes.details.win ~= nil)
h.check("picker is a compact modal", modal.panes.list.box.width + modal.panes.details.box.width < vim.o.columns)
h.eq("initial selection honors current value", vim.api.nvim_win_get_cursor(modal.panes.list.win)[1], 2)
local wrapped = require("orchlaunch.ui.surface").wrap(long, 25)
h.eq("preview wrapping preserves the complete path including spaces", table.concat(wrapped), long)
vim.o.columns, vim.o.lines = 60, 20
vim.api.nvim_exec_autocmds("VimResized", {})
h.check("narrow viewport stacks the preview below the list", modal.panes.details.box.row > modal.panes.list.box.row)
h.check("narrow picker keeps focus", vim.api.nvim_get_current_win() == modal.panes.list.win)
feed("/")
local input = vim.api.nvim_get_current_buf()
h.eq("filter opens the shared input", vim.bo[input].filetype, "orchlaunch-input")
vim.cmd.stopinsert()
vim.api.nvim_buf_set_lines(input, 0, -1, false, { "Third" })
for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(input, "n")) do
    if mapping.lhs == "<CR>" then
        mapping.callback()
    end
end
vim.wait(100)
h.eq("filter reduces matching entries", vim.api.nvim_buf_get_lines(modal.panes.list.buf, 0, -1, false), { "Third" })
feed("<CR>")
h.eq("filtered selection returns original item", picked_long, "Third")
h.eq("filtered selection returns original index", picked_long_idx, 3)

-- ---- 6. ui.picker = "select" routes to vim.ui.select --------------------------
require("orchlaunch.options").setup({ ui = { picker = "select" } })
local routed, routed_cb_args
local original_select = vim.ui.select
vim.ui.select = function(items, opts, cb)
    routed = { items = items, prompt = opts.prompt }
    cb(items[2], 2)
end
local chosen
picker.select({ "a", "b" }, { prompt = "P:" }, function(choice, idx)
    chosen = { choice, idx }
end)
h.eq("select backend forwards the prompt", routed.prompt, "P:")
h.eq("select backend returns the item", chosen[1], "b")
h.eq("select backend returns the index", chosen[2], 2)
vim.ui.select = original_select

h.done("keyboard visual picker")
