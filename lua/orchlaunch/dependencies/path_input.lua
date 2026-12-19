local api = vim.api
local theme = require("orchlaunch.dependencies.theme")
local M = {}

function M.open(item, submit, on_close)
    local popup = require("orchlaunch.ui.surface").create({
        role = "Details",
        highlight = theme.group,
        editable = true,
        zindex = 65,
        border = "rounded",
        title = " " .. item.label .. " ",
        footer = " Tab complete   Enter save   Esc cancel ",
        filetype = "orchlaunch-dependency-path",
        win_options = {
            wrap = false,
            winhighlight = "Normal:" .. theme.group("Details") .. ",FloatBorder:" .. theme.group("Title"),
        },
    })
    local group = api.nvim_create_augroup("OrchDependencyPath" .. popup.buf, { clear = true })
    local namespace = api.nvim_create_namespace("OrchDependencyPath")
    local function value()
        return api.nvim_buf_get_lines(popup.buf, 0, 1, false)[1] or ""
    end
    local function preview(error_message)
        if not popup.buf or not api.nvim_buf_is_valid(popup.buf) then
            return
        end
        local path, err = item.path.resolve(vim.trim(value()))
        err = error_message or err
        api.nvim_buf_set_extmark(popup.buf, namespace, 0, 0, {
            id = 1,
            virt_lines = {
                { { "" } },
                { { err or ("→ " .. path), theme.group(err and "Broken" or "Muted") } },
                { { "Clear the field to restore the default.", theme.group("Muted") } },
            },
        })
    end
    local closed = false
    local function close(restore)
        if closed then
            return
        end
        closed = true
        vim.cmd.stopinsert()
        api.nvim_del_augroup_by_id(group)
        popup:close()
        if on_close then
            on_close(restore ~= false)
        end
    end
    local function feed(keys)
        api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "in", false)
    end
    popup:map("i", "<Tab>", function()
        if vim.fn.pumvisible() == 1 then
            return feed("<C-n>")
        end
        local cursor = api.nvim_win_get_cursor(popup.win)
        local matches = item.path.complete(value():sub(1, cursor[2]))
        if #matches > 0 then
            vim.fn.complete(1, matches)
        end
    end)
    popup:map("i", "<S-Tab>", function()
        if vim.fn.pumvisible() == 1 then
            feed("<C-p>")
        end
    end)
    local function accept()
        if vim.fn.pumvisible() == 1 then
            return feed("<C-y>")
        end
        if api.nvim_buf_line_count(popup.buf) > 1 then
            return preview("Enter a single path")
        end
        local ok, err = submit(vim.trim(value()))
        if ok then
            close()
        else
            preview(err)
        end
    end
    for _, mode in ipairs({ "i", "n" }) do
        popup:map(mode, "<CR>", accept)
        popup:map(mode, "<Esc>", close)
    end
    api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
        group = group,
        buffer = popup.buf,
        callback = function()
            preview()
        end,
    })
    api.nvim_create_autocmd("BufLeave", {
        group = group,
        buffer = popup.buf,
        once = true,
        callback = function()
            vim.schedule(function()
                close(false)
            end)
        end,
    })
    local width = math.max(1, math.min(100, vim.o.columns - 6))
    popup:place({
        row = math.max(0, math.floor((vim.o.lines - 6) / 2)),
        col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
        width = width,
        height = 4,
    })
    api.nvim_set_current_win(popup.win)
    api.nvim_buf_set_lines(popup.buf, 0, -1, false, { item.value or "" })
    preview()
    vim.cmd.startinsert({ bang = true })
    return close
end

return M
