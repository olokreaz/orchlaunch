-- OrchLaunch — keyboard-driven visual picker.
--
-- Single selection point for everything OrchLaunch asks the user to choose
-- (run configurations, CMake profiles/presets, targets, toolchains, external
-- tools). The default backend renders a dependency-free floating window that
-- is driven entirely by the keyboard; `ui.picker = "select"` routes to
-- `vim.ui.select` (telescope/snacks/fzf-lua/dressing) instead.
--
-- This module is the seam for the future visual UI stack: a richer
-- nui.nvim / nui-components picker can be swapped in here without touching
-- the callers (see FUTURES.md).

local options = require("orchlaunch.options")

local M = {}

local PICKER_FILETYPE = "orchlaunch-picker"

---@class OrchPickerEntry
---@field item any
---@field label string

--- Renders the floating list. Pure buffer/window code, no external deps.
---@param entries OrchPickerEntry[]
---@param prompt string
---@param on_choice fun(item: any?, idx: integer?)
local function pick_visual(entries, prompt, on_choice)
    if #entries == 0 then
        on_choice(nil, nil)
        return
    end

    -- Width: longest label (capped), height: item count (capped).
    local width = 0
    for _, entry in ipairs(entries) do
        width = math.max(width, vim.fn.strdisplaywidth(entry.label))
    end
    width = math.min(math.max(width + 4, #prompt + 3), 80)
    local height = math.min(#entries + 2, 16)

    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_option(buf, "filetype", PICKER_FILETYPE)
    vim.api.nvim_buf_set_option(buf, "bufhidden", "wipe")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.tbl_map(function(e) return e.label end, entries))
    vim.api.nvim_buf_set_option(buf, "modifiable", false)

    local row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1)
    local col = math.max(0, math.floor((vim.o.columns - width) / 2))
    local win = vim.api.nvim_open_win(buf, true, {
        relative = "editor",
        row = row,
        col = col,
        width = width,
        height = height,
        style = "minimal",
        border = "rounded",
        title = " " .. prompt .. " ",
        title_pos = "center",
    })
    vim.api.nvim_win_set_option(win, "cursorline", true)
    vim.api.nvim_win_set_option(win, "winhl", "Normal:NormalFloat")
    vim.api.nvim_win_set_cursor(win, { 1, 0 })

    local previous_win = vim.api.nvim_get_current_win()
    local selected = 1
    local done = false

    local function finish(result, idx)
        if done then
            return
        end
        done = true
        pcall(vim.api.nvim_win_close, win, true)
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
        if vim.api.nvim_win_is_valid(previous_win) then
            pcall(vim.api.nvim_set_current_win, previous_win)
        end
        on_choice(result, idx)
    end

    local function move(delta)
        selected = math.max(1, math.min(#entries, selected + delta))
        vim.api.nvim_win_set_cursor(win, { selected, 0 })
    end

    local map = function(keys, fn)
        vim.keymap.set("n", keys, function()
            fn()
        end, { buffer = buf, nowait = true, silent = true })
    end

    map("j", function() move(1) end)
    map("<Down>", function() move(1) end)
    map("<C-n>", function() move(1) end)
    map("k", function() move(-1) end)
    map("<Up>", function() move(-1) end)
    map("<C-p>", function() move(-1) end)
    map("g", function() move(-#entries) end)
    map("G", function() move(#entries) end)
    map("<CR>", function()
        finish(entries[selected].item, selected)
    end)
    map("<Esc>", function()
        finish(nil, nil)
    end)
    map("q", function()
        finish(nil, nil)
    end)
end

--- Selects one of `items` (same signature as `vim.ui.select`).
--- Routes to the visual floating picker (default) or to `vim.ui.select`
--- depending on `ui.picker`.
---@param items any[]
---@param opts? { prompt?: string, format_item?: fun(item: any): string }
---@param on_choice fun(item: any?, idx: integer?)
function M.select(items, opts, on_choice)
    opts = opts or {}
    items = type(items) == "table" and items or {}

    local picker = options.get().ui.picker
    if picker ~= "visual" then
        vim.ui.select(items, { prompt = opts.prompt, format_item = opts.format_item }, on_choice)
        return
    end

    local entries = {}
    for i, item in ipairs(items) do
        local label = opts.format_item and opts.format_item(item)
        if label == nil or label == "" then
            label = type(item) == "string" and item or tostring(item)
        end
        entries[#entries + 1] = { item = item, label = label }
    end
    pick_visual(entries, opts.prompt or "Select:", on_choice)
end

return M
