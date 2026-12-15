-- OrchLaunch — searchable list.
--
-- The picker answers "choose from these"; this one lets you SEARCH: a floating
-- list with a live query line on top and results underneath, refreshed on every
-- keystroke. Rows carry two columns, so a port shows its name next to what it
-- actually is (`abseil   Abseil C++ Common Libraries`).
--
-- Dependency-free on purpose (plain buffer + `nvim_open_win`, rounded border and
-- title like the nui screens): it has to work on any Neovim, headless included,
-- and it must react to typing without a framework in the middle.
--
--   <CR> accept · <C-n>/<Down>/<Tab> next · <C-p>/<Up>/<S-Tab> previous
--   <C-u> clear the query · <Esc>/<C-c> cancel

local M = {}

local SELECTION_GROUP = "OrchLaunchFinderSelection"
local MIN_WIDTH = 40
local MAX_WIDTH = 110
local MAX_HEIGHT = 18
local LEFT_COLUMN = 26

vim.api.nvim_set_hl(0, SELECTION_GROUP, { link = "PmenuSel", default = true })
vim.api.nvim_set_hl(0, "OrchLaunchFinderPrompt", { link = "Question", default = true })
vim.api.nvim_set_hl(0, "OrchLaunchFinderHint", { link = "Comment", default = true })

--- Shortens `text` to at most `width` display cells.
---@param text string
---@param width integer
---@return string
local function truncate(text, width)
    if width <= 0 then
        return ""
    end
    if vim.fn.strdisplaywidth(text) <= width then
        return text
    end
    local out = ""
    for _, char in ipairs(vim.fn.split(text, "\\zs")) do
        if vim.fn.strdisplaywidth(out .. char) > width - 1 then
            break
        end
        out = out .. char
    end
    return out .. "…"
end

--- Lays out one row: `left` padded to a fixed column, `right` filling the rest.
---
--- Pure and exported so the layout can be asserted without a window.
---@param left string
---@param right string
---@param width integer inner window width
---@return string
function M.format_row(left, right, width)
    left = tostring(left or "")
    right = tostring(right or "")
    local column = math.min(LEFT_COLUMN, math.max(10, width - 12))
    local padding = math.max(2, column - vim.fn.strdisplaywidth(left))
    local head = left .. string.rep(" ", padding)
    local room = width - vim.fn.strdisplaywidth(head)
    if room < 4 then
        return truncate(left, width)
    end
    return head .. truncate(right, room)
end

--- Opens the searchable list.
---@class OrchFinderOptions
---@field title string
---@field source fun(query: string): any[], integer?
---@field format fun(item: any): string, string?
---@field preview? fun(item: any, width: integer): string[]
---@field query? string
---@field initial_index? integer
---@field footer? string | string[]
---@field status? fun(): string
---@field side_preview? boolean
---@field actions? table<string, fun(item: any, query: string, index: integer, close: fun())>
---@field empty? fun(): string
---@field on_refresh? fun()
---@field on_choice? fun(item: any, query: string, index: integer)
---@field on_close? fun()

---@param opts OrchFinderOptions
---@return { close: fun(), refresh: fun() } handle
function M.open(opts)
    opts = opts or {}
    local source = opts.source or function()
        return {}
    end
    local format = opts.format or function(item)
        return tostring(item), ""
    end

    local width = math.max(1, math.min(MAX_WIDTH, math.max(MIN_WIDTH, vim.o.columns - 12), vim.o.columns - 2))
    local side_preview = opts.preview and opts.side_preview and width >= 88
    local preview_rows = opts.preview and not side_preview and 4 or 0
    local footer_rows = type(opts.footer) == "table" and #opts.footer or 1
    local max_rows = math.max(1, math.min(MAX_HEIGHT, vim.o.lines - preview_rows - footer_rows - 7))
    local max_height = max_rows + preview_rows + footer_rows + 1
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    pcall(vim.api.nvim_buf_set_name, buf, ("[orchlaunch] finder %s"):format(buf))
    vim.bo[buf].filetype = "orchlaunch-finder"

    local win = vim.api.nvim_open_win(buf, true, {
        relative = "editor",
        row = math.max(0, math.floor((vim.o.lines - max_height - 2) / 2)),
        col = math.max(0, math.floor((vim.o.columns - width) / 2)),
        width = width,
        height = 1,
        style = "minimal",
        border = "rounded",
        title = " " .. (opts.title or "Search") .. " ",
        title_pos = "center",
        zindex = 70,
    })
    pcall(function()
        vim.wo[win].cursorline = false
        vim.wo[win].wrap = false
        vim.wo[win].winhighlight = "Normal:Normal,FloatBorder:OrchLaunchBorder"
    end)

    local namespace = vim.api.nvim_create_namespace("orchlaunch-finder-selection")
    local chrome = vim.api.nvim_create_namespace("orchlaunch-finder-chrome")
    local state = { items = {}, index = 1, rendering = false, closed = false }

    local function close()
        if state.closed then
            return
        end
        state.closed = true
        if vim.api.nvim_get_current_win() == win then
            vim.cmd.stopinsert()
        end
        if vim.api.nvim_win_is_valid(win) then
            pcall(vim.api.nvim_win_close, win, true)
        end
        if vim.api.nvim_buf_is_valid(buf) then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
        end
    end

    local render

    local function choose()
        local item = state.items[state.index]
        if item ~= nil and opts.on_choice then
            close()
            opts.on_choice(item, state.query, state.index)
        end
    end

    local function move(delta)
        if #state.items == 0 then
            return
        end
        state.index = ((state.index - 1 + delta) % #state.items) + 1
        render()
    end

    render = function(refresh)
        if state.rendering or state.closed or not vim.api.nvim_win_is_valid(win) then
            return
        end
        state.rendering = true

        local query = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
        if refresh or query ~= state.query then
            local items, total = source(query)
            local keep_initial = (state.query == nil or #state.items == 0) and query == (opts.query or "")
            state.items = type(items) == "table" and items or {}
            state.total = total
            if keep_initial then
                state.index = opts.initial_index or 1
            elseif query ~= state.query then
                state.index = 1
            end
            state.index = math.max(1, math.min(state.index, #state.items))
            state.query = query
        end

        local items = state.items
        local inner = vim.api.nvim_win_get_width(win)
        local first = math.max(1, math.min(state.index - math.floor(max_rows / 2), #items - max_rows + 1))
        local list_width = side_preview and math.floor(inner * 0.57) or inner
        local item = items[state.index]
        local rows = {}
        for index = first, math.min(first + max_rows - 1, #items) do
            local left, right = format(items[index])
            rows[#rows + 1] = M.format_row(left, right, list_width)
        end
        if #rows == 0 then
            rows[1] = "  " .. (opts.empty and opts.empty() or "(no matches)")
        end

        local shown = #rows
        if side_preview then
            local details_width = inner - list_width - 3
            local details = item and opts.preview(item, details_width) or {}
            for index = 1, math.min(math.max(shown, #details), max_rows) do
                local line = rows[index] or ""
                local padding = string.rep(" ", math.max(0, list_width - vim.fn.strdisplaywidth(line)))
                rows[index] = line .. padding .. " │ " .. truncate(details[index] or "", details_width)
            end
        end
        vim.api.nvim_buf_set_lines(buf, 1, -1, false, rows)

        vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
        if #items > 0 then
            vim.api.nvim_buf_set_extmark(buf, namespace, state.index - first + 1, 0, {
                end_col = side_preview and #(rows[state.index - first + 1]:match("^(.-) │ ") or "") or nil,
                hl_group = side_preview and SELECTION_GROUP or nil,
                line_hl_group = not side_preview and SELECTION_GROUP or nil,
            })
        end

        local footer = {}
        if opts.preview and item and not side_preview then
            footer[1] = { { "" } }
            for index, line in ipairs(opts.preview(item, inner)) do
                if index >= preview_rows then
                    break
                end
                footer[#footer + 1] = { { truncate(line, inner), "OrchLaunchFinderHint" } }
            end
        end
        local keys = opts.footer or "<CR> accept · <C-n>/<C-p> move · <C-u> clear · <Esc> back"
        for _, line in ipairs(type(keys) == "table" and keys or { keys }) do
            footer[#footer + 1] = { { truncate(line, inner), "OrchLaunchFinderHint" } }
        end

        local position = #items > 0 and ("%d–%d of %d"):format(first, first + shown - 1, #items) or "0"
        if state.total and state.total > #items then
            position = position .. (" (%d matches)"):format(state.total)
        end
        local title = opts.status and opts.status() or opts.title or "Search"
        vim.api.nvim_win_set_config(win, {
            height = 1 + #rows + #footer,
            title = truncate((" %s · %s "):format(title, position), inner),
            title_pos = "center",
        })

        vim.api.nvim_buf_clear_namespace(buf, chrome, 0, -1)
        vim.api.nvim_buf_set_extmark(buf, chrome, 0, 0, {
            virt_text = { { "❯ ", "OrchLaunchFinderPrompt" } },
            virt_text_pos = "inline",
        })
        vim.api.nvim_buf_set_extmark(buf, chrome, #rows, 0, { virt_lines = footer })

        state.rendering = false
    end

    local function set_query(text)
        state.index = 1
        state.rendering = true
        vim.api.nvim_buf_set_lines(buf, 0, 1, false, { text })
        state.rendering = false
        render()
    end

    local map = function(mode, lhs, rhs)
        vim.keymap.set(mode, lhs, rhs, { buffer = buf, nowait = true, silent = true })
    end

    map({ "i", "n" }, "<CR>", choose)
    if opts.on_refresh then
        map({ "i", "n" }, "<C-r>", opts.on_refresh)
    end
    map({ "i", "n" }, "<PageDown>", function()
        move(max_rows)
    end)
    map({ "i", "n" }, "<PageUp>", function()
        move(-max_rows)
    end)
    map({ "i", "n" }, "<C-n>", function()
        move(1)
    end)
    map({ "i", "n" }, "<C-p>", function()
        move(-1)
    end)
    map({ "i", "n" }, "<Down>", function()
        move(1)
    end)
    map({ "i", "n" }, "<Up>", function()
        move(-1)
    end)
    map("i", "<Tab>", function()
        move(1)
    end)
    map("i", "<S-Tab>", function()
        move(-1)
    end)
    map("n", "j", function()
        move(1)
    end)
    map("n", "k", function()
        move(-1)
    end)
    map({ "i", "n" }, "<C-u>", function()
        set_query("")
    end)
    map({ "i", "n" }, "<Esc>", function()
        close()
        if opts.on_close then
            opts.on_close()
        end
    end)
    map({ "i", "n" }, "<C-c>", function()
        close()
        if opts.on_close then
            opts.on_close()
        end
    end)

    for lhs, action in pairs(opts.actions or {}) do
        map({ "i", "n" }, lhs, function()
            action(state.items[state.index], state.query, state.index, close)
        end)
    end

    vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
        buffer = buf,
        callback = function()
            if state.rendering then
                return
            end
            local query = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
            if query ~= state.query then
                render()
            end
        end,
    })

    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { opts.query or "" })
    render()
    vim.api.nvim_set_current_win(win)
    pcall(vim.api.nvim_win_set_cursor, win, { 1, 0 })
    -- `startinsert` is queued: it only takes effect when Neovim returns to the
    -- main loop, so ask again from a scheduled callback (and only if the finder
    -- is still the current window).
    vim.cmd("startinsert!")
    vim.schedule(function()
        if not state.closed and vim.api.nvim_get_current_buf() == buf then
            vim.cmd("startinsert!")
        end
    end)

    return {
        close = close,
        refresh = function()
            render(true)
        end,
    }
end

return M
