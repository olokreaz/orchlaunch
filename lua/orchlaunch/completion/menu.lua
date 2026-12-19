-- Optional C/C++ presentation for Blink. Other sources and filetypes keep
-- the user's existing drawing configuration.
local M = {}
local installed = setmetatable({}, { __mode = "k" })
local original_windows = setmetatable({}, { __mode = "k" })
local draw_policies = setmetatable({}, { __mode = "k" })
local cpp = { c = true, cpp = true, objc = true, objcpp = true, cuda = true }
local category_names = {
    project_symbols = "Project",
    local_variables = "Local",
    class_members = "Member",
    standard_library = "STL",
    external_libraries = "External",
}

local function policy(ctx)
    local buf = ctx.bufnr or vim.api.nvim_get_current_buf()
    if not vim.api.nvim_buf_is_valid(buf) or not cpp[vim.bo[buf].filetype] then
        return nil
    end
    local completion = require("orchlaunch.language_engine").resolve("cpp", buf).completion
    local menu = completion and completion.menu
    return completion and completion.enabled and menu and menu.enabled ~= false and menu or nil
end

local function drawing_policy(ctx)
    if draw_policies[ctx] == nil then
        draw_policies[ctx] = policy(ctx) or false
    end
    return draw_policies[ctx] or nil
end

function M.widths(options, available)
    local width = math.max(1, available - 4)
    local function percent(value, fallback)
        return math.max(1, math.min(100, tonumber(value) or fallback))
    end
    local minimum = math.min(width, math.max(12, math.floor(available * percent(options.width_percent, 25) / 100)))
    local maximum =
        math.max(minimum, math.min(width, math.floor(available * percent(options.max_width_percent, 65) / 100)))
    return minimum, maximum
end

local function available_width(ctx)
    if not ctx.bufnr or ctx.bufnr == vim.api.nvim_get_current_buf() then
        return vim.api.nvim_win_get_width(0)
    end
    local win = vim.fn.bufwinid(ctx.bufnr)
    return win ~= -1 and vim.api.nvim_win_get_width(win) or vim.api.nvim_win_get_width(0)
end

function M.describe(item, kind)
    if item.client_name ~= "clangd" then
        return ""
    end
    local parts, seen = {}, {}
    local function add(value)
        if type(value) == "string" then
            value = vim.trim(value:gsub("[\r\n]", " "))
            if value ~= "" and not seen[value] then
                parts[#parts + 1], seen[value] = value, true
            end
        end
    end
    add(item.detail)
    add(kind)
    add(category_names[item._orchlaunch_category])
    add(item._orchlaunch_namespace)
    add(item._orchlaunch_header or (type(item.labelDetails) == "table" and item.labelDetails.description))
    return table.concat(parts, "  ·  ")
end

local function resize(ctx, options)
    local menu = package.loaded["blink.cmp.completion.windows.menu"]
    local window = menu and menu.win
    if not window or not window.config then
        return
    end
    if not original_windows[window] then
        original_windows[window] = { min = window.config.min_width, max = window.config.max_width }
    end
    local old = original_windows[window]
    if options then
        window.config.min_width, window.config.max_width = M.widths(options, available_width(ctx))
    else
        window.config.min_width, window.config.max_width = old.min, old.max
    end
end

function M.attach(cfg)
    local draw = cfg.completion and cfg.completion.menu and cfg.completion.menu.draw
    if not draw or installed[draw] == draw.columns then
        return
    end
    local previous = draw.columns
    draw.components.orchlaunch_info = {
        width = {
            max = function(ctx)
                local options = drawing_policy(ctx)
                if not options then
                    return 30
                end
                local _, maximum = M.widths(options, available_width(ctx))
                return math.max(6, math.floor(maximum * 0.55))
            end,
        },
        text = function(ctx)
            return M.describe(ctx.item, ctx.kind)
        end,
        highlight = "BlinkCmpLabelDescription",
    }
    -- Keep the configured label renderer/highlights, limiting its length when
    -- our additional column is present so details remain visible.
    local label = draw.components.label
    if label and not installed[draw] then
        label.width = label.width or {}
        local previous_max = label.width.max
        label.width.max = function(ctx)
            local existing = previous_max
            if type(previous_max) == "function" then
                existing = previous_max(ctx)
            end
            local options = drawing_policy(ctx)
            if not options or options.details == false then
                return existing
            end
            local _, maximum = M.widths(options, available_width(ctx))
            return math.max(4, math.floor(maximum * 0.45) - 5)
        end
    end
    draw.columns = function(ctx)
        local columns = type(previous) == "function" and previous(ctx) or previous
        local options = policy(ctx)
        draw_policies[ctx] = options or false
        resize(ctx, options)
        if not options or options.details == false then
            return columns
        end
        local result = vim.deepcopy(columns)
        result[#result + 1] = { "orchlaunch_info" }
        return result
    end
    installed[draw] = draw.columns

    vim.api.nvim_create_autocmd("WinResized", {
        group = vim.api.nvim_create_augroup("OrchLaunchCompletionMenu", { clear = true }),
        callback = function()
            local menu = package.loaded["blink.cmp.completion.windows.menu"]
            if menu and menu.context and #menu.items > 0 and menu.win:is_open() then
                local options = policy(menu.context)
                if options then
                    menu.renderer:draw(menu.context, menu.win:get_buf(), menu.items)
                    menu.update_position()
                end
            end
        end,
    })
end

return M
