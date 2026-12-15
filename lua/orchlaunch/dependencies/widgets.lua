-- The workspace composes these reusable surfaces and row renderers. NUI owns
-- window creation and positioning when available; the native fallback draws
-- the same surfaces for installations that omit the optional dependency.
local theme = require("orchlaunch.dependencies.theme")
local M = {}
local api = vim.api
local namespace = api.nvim_create_namespace("orchlaunch-dependency-rows")

function M.span(text, role)
    return { text = tostring(text or ""), role = role }
end

function M.line(text, role)
    return { M.span(text, role) }
end

function M.clip(value, width)
    if width <= 0 then return "" end
    if vim.fn.strdisplaywidth(value) <= width then return value end
    local low, high = 0, vim.fn.strchars(value)
    while low < high do
        local middle = math.floor((low + high + 1) / 2)
        if vim.fn.strdisplaywidth(vim.fn.strcharpart(value, 0, middle)) < width then
            low = middle
        else
            high = middle - 1
        end
    end
    return vim.fn.strcharpart(value, 0, low) .. "…"
end

function M.pad(value, width)
    local clipped = M.clip(value, width)
    return clipped .. string.rep(" ", math.max(0, width - vim.fn.strdisplaywidth(clipped)))
end

function M.wrap(value, width)
    local lines, line = {}, ""
    for word in tostring(value or ""):gmatch("%S+") do
        local joined = line == "" and word or (line .. " " .. word)
        if line ~= "" and vim.fn.strdisplaywidth(joined) > width then
            lines[#lines + 1] = line
            line = word
        else
            line = joined
        end
    end
    if line ~= "" then lines[#lines + 1] = line end
    return lines
end

function M.create(role, focusable, editable)
    local surface = { role = role, focusable = focusable }
    local options = {
        number = false, relativenumber = false, wrap = false, signcolumn = "no",
        foldcolumn = "0", colorcolumn = "", cursorline = false, scrolloff = 0, sidescrolloff = 0, winblend = 0, fillchars = "eob: ",
        winhighlight = ("Normal:%s,NormalNC:%s,EndOfBuffer:%s"):format(
            theme.group(role), theme.group(role), theme.group(role)
        ),
    }
    local has_nui, Popup = pcall(require, "nui.popup")
    if has_nui then
        surface.popup = Popup({
            enter = false, focusable = focusable, zindex = 55,
            relative = "editor", border = "none", position = { row = 0, col = 0 },
            size = { width = 1, height = 1 },
            buf_options = { modifiable = editable == true, swapfile = false },
            win_options = options,
        })
        surface.buf = surface.popup.bufnr
    else
        surface.buf = api.nvim_create_buf(false, true)
    end
    vim.bo[surface.buf].filetype = editable and "orchlaunch-dependency-search" or "orchlaunch-dependencies"
    vim.bo[surface.buf].swapfile = false
    vim.bo[surface.buf].modifiable = editable == true

    function surface:place(box)
        self.box = box
        if not box then
            if self.win and api.nvim_win_is_valid(self.win) then
                if self.popup then self.popup:hide() else api.nvim_win_close(self.win, true) end
            end
            self.win = nil
            return
        end
        if self.popup then
            self.popup:update_layout({
                relative = "editor", position = { row = box.row, col = box.col },
                size = { width = box.width, height = box.height },
            })
            if not self.mounted then
                self.popup:mount()
                self.mounted = true
            elseif not self.popup.winid then
                self.popup:show()
            end
            self.win = self.popup.winid
        else
            local position = vim.tbl_extend("force", box, {
                relative = "editor", style = "minimal", focusable = focusable, zindex = 55,
            })
            if self.win and api.nvim_win_is_valid(self.win) then
                api.nvim_win_set_config(self.win, position)
            else
                self.win = api.nvim_open_win(self.buf, false, position)
                for option, value in pairs(options) do vim.wo[self.win][option] = value end
            end
        end
    end

    function surface:close()
        if self.popup then self.popup:unmount() end
        if api.nvim_buf_is_valid(self.buf) then api.nvim_buf_delete(self.buf, { force = true }) end
    end
    return surface
end

function M.cursor(surface, row)
    api.nvim_win_call(surface.win, function()
        vim.fn.winrestview({ lnum = row, col = 0, topline = 1, leftcol = 0, skipcol = 0 })
    end)
end

function M.draw(surface, rows, selected)
    if not surface.box then return end
    local lines, spans = {}, {}
    local width = surface.box.width
    for num, row in ipairs(rows) do
        local text = ""
        for _, span in ipairs(row) do
            local room = width - vim.fn.strdisplaywidth(text)
            if room <= 0 then break end
            local clean = span.text:gsub("[%c]", " ")
            local value = M.clip(clean, room)
            if span.role and value ~= "" then
                spans[#spans + 1] = { num - 1, #text, #text + #value, span.role }
            end
            text = text .. value
        end
        lines[num] = text
    end

    local buf = surface.buf
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
    if selected and lines[selected] then
        api.nvim_buf_set_extmark(buf, namespace, selected - 1, 0, {
            line_hl_group = theme.group("Selection"), priority = 90,
        })
    end
    for _, span in ipairs(spans) do
        api.nvim_buf_set_extmark(buf, namespace, span[1], span[2], {
            end_col = span[3], hl_group = theme.group(span[4]), priority = 110,
        })
    end
    if surface.win and api.nvim_win_is_valid(surface.win) then
        M.cursor(surface, selected or 1)
    end
end

return M
