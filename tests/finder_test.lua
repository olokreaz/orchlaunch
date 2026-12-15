-- The searchable list: layout, live filtering, selection, choose/cancel.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")

local finder = require("orchlaunch.ui.finder")

-- 1. row layout --------------------------------------------------------------
local row = finder.format_row("abseil", "Abseil C++ Common Libraries", 80)
h.check("the left column is padded", row:find("^abseil%s"), row)
h.contains("the right column follows", row, "Abseil C++ Common Libraries")

local narrow = finder.format_row("abseil", "a very long description that cannot fit at all", 30)
h.check("a narrow row is truncated with an ellipsis", narrow:find("…", 1, true) ~= nil, narrow)
h.check("a narrow row keeps the name", narrow:find("abseil", 1, true) ~= nil, narrow)
h.eq("an empty name still renders the description", finder.format_row("", "desc", 40):find("desc", 1, true) ~= nil, true)
h.eq("a zero-width row is empty", finder.format_row("a", "b", 0), "")

-- 2. opening and rendering ---------------------------------------------------
local calls = {}
local picked
local handle = finder.open({
    title = "test finder",
    source = function(query)
        calls[#calls + 1] = query
        local items = {}
        for _, name in ipairs({ "abseil", "fmt", "sqlite3", "zlib" }) do
            if query == "" or name:find(query, 1, true) then
                items[#items + 1] = { name = name, description = name:upper() }
            end
        end
        return items, #items
    end,
    format = function(item)
        return item.name, item.description
    end,
    on_choice = function(item)
        picked = item
    end,
})

h.check("the finder opens", handle ~= nil and type(handle.close) == "function")
h.eq("the source is asked for the empty query", calls[1], "")

local buf = vim.api.nvim_get_current_buf()
local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
h.eq("the query line starts empty", lines[1], "")
h.eq("every item is listed", #lines - 1, 4)
h.contains("rows show both columns", lines[2], "ABSEIL")

-- 3. typing filters ----------------------------------------------------------
local function type_query(text)
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { text })
    vim.cmd("doautocmd <nomodeline> TextChangedI")
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local filtered = type_query("sq")
h.eq("the filtered query is asked for", calls[#calls], "sq")
h.eq("only the match remains", #filtered - 1, 1)
h.contains("with its description", filtered[2], "SQLITE3")

local none = type_query("zzz")
h.eq("nothing matches", #none - 1, 1)
h.contains("an empty result says so", none[2], "(no matches)")

type_query("")

-- 4. choosing ----------------------------------------------------------------
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
h.check("a choice is delivered", picked ~= nil, vim.inspect(picked))
h.eq("the first item was chosen", picked and picked.name, "abseil")
h.check("the finder window is closed", not vim.api.nvim_buf_is_valid(buf))

-- 5. cancelling --------------------------------------------------------------
local closed = false
local second = finder.open({
    title = "cancel me",
    source = function()
        return { { name = "x" } }, 1
    end,
    format = function(item)
        return item.name, ""
    end,
    on_choice = function() end,
    on_close = function()
        closed = true
    end,
})
h.check("the second finder opens", second ~= nil)
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
h.check("escaping reports a cancel", closed)

-- The highlight moves through results below the visible window.
local many = {}
for index = 1, 200 do
    many[index] = ("package %03d"):format(index)
end
local selected, called = nil, 0
finder.open({
    title = "package browser",
    source = function()
        called = called + 1
        return many
    end,
    initial_index = 198,
    preview = function(item)
        return { "Selected " .. item }
    end,
    on_choice = function(item)
        selected = item
    end,
})
local visible = vim.api.nvim_buf_get_lines(0, 0, -1, false)
h.check("only the visible results are rendered", #visible < #many)
h.contains("the selected result starts in view", table.concat(visible, "\n"), "package 198")
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Down><CR>", true, false, true), "x", false)
h.eq("navigation selects the highlighted result below the first page", selected, "package 199")
h.eq("navigation reuses the query results", called, 1)

h.done("searchable list")
