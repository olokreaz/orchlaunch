local api = vim.api
local theme = require("orchlaunch.dependencies.theme")
local M = {}

function M.open(item, submit)
    local popup = require("nui.popup")({
        enter = true,
        relative = "editor",
        zindex = 65,
        position = "50%",
        size = { width = math.min(100, vim.o.columns - 6), height = 4 },
        border = {
            style = "rounded",
            text = { top = " " .. item.label .. " ", bottom = " Tab complete   Enter save   Esc cancel " },
        },
        buf_options = { buftype = "nofile", bufhidden = "wipe" },
        win_options = {
            wrap = false, winhighlight = "Normal:" .. theme.group("Details") .. ",FloatBorder:" .. theme.group("Title"),
        },
    })
    local namespace = api.nvim_create_namespace("OrchDependencyPath")
    local function value()
        return api.nvim_buf_get_lines(popup.bufnr, 0, 1, false)[1] or ""
    end
    local function preview(error_message)
        if not popup.bufnr or not api.nvim_buf_is_valid(popup.bufnr) then return end
        local path, err = item.path.resolve(vim.trim(value()))
        err = error_message or err
        api.nvim_buf_set_extmark(popup.bufnr, namespace, 0, 0, {
            id = 1,
            virt_lines = {
                { { "" } },
                { { err or ("→ " .. path), theme.group(err and "Broken" or "Muted") } },
                { { "Clear the field to restore the default.", theme.group("Muted") } },
            },
        })
    end
    local closed = false
    local function close()
        if closed then return end
        closed = true
        vim.cmd.stopinsert()
        popup:unmount()
    end
    local function feed(keys)
        api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "in", false)
    end
    popup:map("i", "<Tab>", function()
        if vim.fn.pumvisible() == 1 then return feed("<C-n>") end
        local cursor = api.nvim_win_get_cursor(popup.winid)
        local matches = item.path.complete(value():sub(1, cursor[2]))
        if #matches > 0 then vim.fn.complete(1, matches) end
    end)
    popup:map("i", "<S-Tab>", function()
        if vim.fn.pumvisible() == 1 then feed("<C-p>") end
    end)
    local function accept()
        if vim.fn.pumvisible() == 1 then return feed("<C-y>") end
        if api.nvim_buf_line_count(popup.bufnr) > 1 then return preview("Enter a single path") end
        local ok, err = submit(vim.trim(value()))
        if ok then close() else preview(err) end
    end
    for _, mode in ipairs({ "i", "n" }) do
        popup:map(mode, "<CR>", accept)
        popup:map(mode, "<Esc>", close)
    end
    popup:on({ "TextChanged", "TextChangedI", "TextChangedP" }, function() preview() end)
    popup:on("BufLeave", close, { once = true })
    popup:mount()
    api.nvim_buf_set_lines(popup.bufnr, 0, -1, false, { item.value or "" })
    preview()
    vim.cmd.startinsert({ bang = true })
    return close
end

return M
