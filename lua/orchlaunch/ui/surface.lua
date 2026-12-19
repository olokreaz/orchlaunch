-- Reusable floating surfaces and styled row rendering.
local M = {}
local api = vim.api
local namespace = api.nvim_create_namespace("orchlaunch-ui-rows")

function M.span(text, role)
    return { text = tostring(text or ""), role = role }
end

function M.line(text, role)
    return { M.span(text, role) }
end

function M.clip(value, width)
    if width <= 0 then
        return ""
    end
    if vim.fn.strdisplaywidth(value) <= width then
        return value
    end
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
    width = math.max(1, width)
    local lines, remaining = {}, tostring(value or "")
    while vim.fn.strdisplaywidth(remaining) > width do
        local low, high = 1, vim.fn.strchars(remaining)
        while low < high do
            local middle = math.floor((low + high + 1) / 2)
            if vim.fn.strdisplaywidth(vim.fn.strcharpart(remaining, 0, middle)) <= width then
                low = middle
            else
                high = middle - 1
            end
        end
        local part = vim.fn.strcharpart(remaining, 0, low)
        local boundary = part:match("^.*()%s")
        if boundary and boundary > 1 then
            part = part:sub(1, boundary)
        end
        lines[#lines + 1] = part
        remaining = remaining:sub(#part + 1)
    end
    if remaining ~= "" then
        lines[#lines + 1] = remaining
    end
    return lines
end

function M.create(opts)
    opts = opts or {}
    local role, focusable, editable = opts.role or "Normal", opts.focusable ~= false, opts.editable == true
    local group = opts.highlight or function(name)
        return name == "Selection" and "Visual" or name
    end
    local surface = { role = role, focusable = focusable, highlight = group }
    local options = {
        number = false,
        relativenumber = false,
        wrap = false,
        signcolumn = "no",
        foldcolumn = "0",
        colorcolumn = "",
        cursorline = false,
        scrolloff = 0,
        sidescrolloff = 0,
        winblend = 0,
        fillchars = "eob: ",
        winhighlight = ("Normal:%s,NormalNC:%s,EndOfBuffer:%s"):format(group(role), group(role), group(role)),
    }
    options = vim.tbl_extend("force", options, opts.win_options or {})
    local zindex = opts.zindex or 55
    local has_nui, Popup = false, nil
    if opts.backend ~= "native" then
        has_nui, Popup = pcall(require, "nui.popup")
    end
    local border = opts.border or ((opts.title or opts.footer) and "rounded" or "none")
    if has_nui then
        surface.popup = Popup({
            enter = false,
            focusable = focusable,
            zindex = zindex,
            relative = "editor",
            border = opts.title and { style = border, text = { top = opts.title, bottom = opts.footer } } or border,
            position = { row = 0, col = 0 },
            size = { width = 1, height = 1 },
            buf_options = { modifiable = editable == true, swapfile = false },
            win_options = options,
        })
        surface.buf = surface.popup.bufnr
    else
        surface.buf = api.nvim_create_buf(false, true)
    end
    vim.bo[surface.buf].filetype = opts.filetype or "orchlaunch-ui"
    vim.bo[surface.buf].swapfile = false
    vim.bo[surface.buf].modifiable = editable == true

    function surface:place(box)
        self.box = box
        if not box then
            if self.win and api.nvim_win_is_valid(self.win) then
                if self.popup then
                    self.popup:hide()
                else
                    api.nvim_win_close(self.win, true)
                end
            end
            self.win = nil
            return
        end
        if self.popup then
            self.popup:update_layout({
                relative = "editor",
                position = { row = box.row, col = box.col },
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
                relative = "editor",
                style = "minimal",
                focusable = focusable,
                zindex = zindex,
                border = border,
                title = opts.title,
                footer = opts.footer,
            })
            if self.win and api.nvim_win_is_valid(self.win) then
                api.nvim_win_set_config(self.win, position)
            else
                self.win = api.nvim_open_win(self.buf, false, position)
                for option, value in pairs(options) do
                    vim.wo[self.win][option] = value
                end
            end
        end
    end

    function surface:draw(rows, selected)
        M.draw(self, rows, selected)
    end

    function surface:map(mode, keys, callback)
        vim.keymap.set(mode, keys, callback, { buffer = self.buf, silent = true, nowait = true })
    end

    function surface:close()
        if self.closed then
            return
        end
        self.closed = true
        if self.popup then
            self.popup:unmount()
        end
        if self.win and api.nvim_win_is_valid(self.win) then
            api.nvim_win_close(self.win, true)
        end
        if api.nvim_buf_is_valid(self.buf) then
            api.nvim_buf_delete(self.buf, { force = true })
        end
        self.win, self.box = nil, nil
    end
    return surface
end

function M.cursor(surface, row)
    api.nvim_win_call(surface.win, function()
        vim.fn.winrestview({ lnum = row, col = 0, topline = 1, leftcol = 0, skipcol = 0 })
    end)
end

function M.draw(surface, rows, selected)
    if not surface.box or surface.closed then
        return
    end
    local lines, spans = {}, {}
    local width = surface.box.width
    for num, row in ipairs(rows) do
        local text = ""
        for _, span in ipairs(row) do
            local room = width - vim.fn.strdisplaywidth(text)
            if room <= 0 then
                break
            end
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
    local modifiable = vim.bo[buf].modifiable
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = modifiable
    api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
    if selected and lines[selected] then
        api.nvim_buf_set_extmark(buf, namespace, selected - 1, 0, {
            line_hl_group = surface.highlight("Selection"),
            priority = 90,
        })
    end
    for _, span in ipairs(spans) do
        api.nvim_buf_set_extmark(buf, namespace, span[1], span[2], {
            end_col = span[3],
            hl_group = surface.highlight(span[4]),
            priority = 110,
        })
    end
    if surface.win and api.nvim_win_is_valid(surface.win) then
        M.cursor(surface, selected or 1)
    end
end

return M
