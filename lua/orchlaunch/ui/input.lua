local api = vim.api
local path = require("orchlaunch.completion.path")
local M = {}

local fields = {}
function M.field(buf)
    return fields[buf]
end

function M.open(opts, submit, on_close)
    opts = opts or {}
    local global = require("orchlaunch.options").get().ui.completion or {}
    local completion =
        vim.tbl_extend("force", { enabled = true, auto = false, backend = "native" }, global, opts.completion or {})
    local context = opts.context
    if not context then
        local state = require("orchlaunch.state")
        context = state.is_loaded() and state.context() or { workspace = vim.fn.getcwd(), source_dir = vim.fn.getcwd() }
    end
    context = vim.tbl_extend("force", {}, context, { macro_aliases = completion.variables })
    local path_opts = {
        context = context,
        dialect = opts.dialect or "orch",
        base = opts.base or context.orch_dir,
        kind = opts.kind,
        filename = opts.filename,
        providers = completion.providers,
    }
    local is_path = opts.kind == "directory" or opts.kind == "file" or opts.kind == "path"
    local function resolve(value)
        if opts.resolve then
            return opts.resolve(value)
        end
        if is_path then
            return path.resolve(value, path_opts)
        end
        if opts.kind == "boolean" then
            if value:lower() == "true" or value:lower() == "on" then
                return true
            end
            if value:lower() == "false" or value:lower() == "off" then
                return false
            end
            return nil, "Use true or false"
        end
        if opts.kind == "number" then
            local number = tonumber(value)
            return number, not number and "Enter a number" or nil
        end
        if opts.kind == "json" then
            local ok, decoded = pcall(vim.json.decode, value)
            if ok then
                return decoded
            end
            return nil, "Invalid JSON"
        end
        return value
    end
    local function complete(value)
        if not completion.enabled then
            return {}
        end
        if opts.complete then
            return opts.complete(value)
        end
        if is_path then
            return path.complete(value, path_opts)
        end
        local choices = opts.choices or (opts.kind == "boolean" and { "true", "false" } or {})
        local matches = {}
        for _, choice in ipairs(choices) do
            if type(choice) == "string" and vim.startswith(choice:lower(), value:lower()) then
                matches[#matches + 1] = { word = choice }
            end
        end
        return matches
    end
    local popup = require("orchlaunch.ui.surface").create({
        role = opts.role or "Normal",
        highlight = opts.highlight,
        editable = true,
        zindex = opts.zindex or 75,
        border = "rounded",
        title = " " .. (opts.label or "Value") .. " ",
        footer = " Tab complete   Enter save   Esc cancel ",
        filetype = opts.filetype or "orchlaunch-input",
        win_options = opts.win_options or { wrap = false },
    })
    local group = api.nvim_create_augroup("OrchInput" .. popup.buf, { clear = true })
    local namespace = api.nvim_create_namespace("OrchInput")
    local backend = completion.backend
    local blink
    if backend == "blink" then
        local ok, module = pcall(require, "blink.cmp")
        if ok then require("orchlaunch.completion.ranking").attach_blink() end
        if ok and require("blink.cmp.config").sources.providers.orchlaunch then
            blink = module
        else
            backend = "native"
        end
    end
    fields[popup.buf] = { complete = complete, backend = backend }
    vim.b[popup.buf].completion = backend == "blink" and completion.enabled or false
    local function value()
        return api.nvim_buf_get_lines(popup.buf, 0, 1, false)[1] or ""
    end
    local function preview(error_message)
        if not popup.buf or not api.nvim_buf_is_valid(popup.buf) then
            return
        end
        local resolved, err = resolve(vim.trim(value()))
        err = error_message or err
        local display = type(resolved) == "table" and vim.inspect(resolved)
            or tostring(resolved == nil and "" or resolved)
        api.nvim_buf_set_extmark(popup.buf, namespace, 0, 0, {
            id = 1,
            virt_lines = {
                { { "" } },
                {
                    {
                        err or ("→ " .. display),
                        err and (opts.error_hl or "DiagnosticError") or (opts.preview_hl or "Comment"),
                    },
                },
                { { opts.help or "", opts.preview_hl or "Comment" } },
            },
        })
    end
    local closed = false
    local function close(restore)
        if closed then
            return
        end
        closed = true
        if api.nvim_get_current_win() == popup.win then
            vim.cmd.stopinsert()
        end
        api.nvim_del_augroup_by_id(group)
        fields[popup.buf] = nil
        popup:close()
        if on_close then
            on_close(restore ~= false)
        end
    end
    local function feed(keys)
        api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "in", false)
    end
    local function show_completion()
        if vim.fn.pumvisible() == 1 then
            return feed("<C-n>")
        end
        local cursor = api.nvim_win_get_cursor(popup.win)
        if backend == "blink" then
            if blink.is_visible() then
                blink.select_next()
            else
                blink.show({ providers = { "orchlaunch" } })
            end
            return
        end
        local matches = complete(value():sub(1, cursor[2]))
        if #matches > 0 then
            vim.fn.complete(1, matches)
        end
    end
    popup:map("i", "<Tab>", show_completion)
    popup:map("i", "<C-Space>", show_completion)
    popup:map("i", "<S-Tab>", function()
        if vim.fn.pumvisible() == 1 then
            feed("<C-p>")
        elseif backend == "blink" and blink.is_visible() then
            blink.select_prev()
        end
    end)
    local function accept()
        if vim.fn.pumvisible() == 1 then
            return feed("<C-y>")
        end
        if backend == "blink" and blink.is_visible() then
            blink.select_and_accept()
            return
        end
        if api.nvim_buf_line_count(popup.buf) > 1 then
            return preview("Enter a single path")
        end
        local raw = opts.trim == false and value() or vim.trim(value())
        local resolved, validation = resolve(raw)
        if validation then
            return preview(validation)
        end
        local ok, err = submit(raw, resolved)
        if ok ~= false then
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
        callback = function(event)
            preview()
            if event.event == "TextChangedI" and completion.auto and backend == "native" then
                vim.schedule(function()
                    if
                        not closed
                        and api.nvim_get_current_win() == popup.win
                        and vim.api.nvim_get_mode().mode == "i"
                        and vim.fn.pumvisible() == 0
                    then
                        show_completion()
                    end
                end)
            end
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
    api.nvim_buf_set_lines(popup.buf, 0, -1, false, { tostring(opts.value == nil and "" or opts.value) })
    preview()
    vim.cmd.startinsert({ bang = true })
    return close
end

return M
