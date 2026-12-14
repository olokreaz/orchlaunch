-- OrchLaunch — action menus.
--
-- Where `ui.picker` answers "choose one of these", this answers "do something":
-- a list of actions rendered with nui.nvim's `Menu` (a real floating popup with
-- a border, a title, per-entry `run` callbacks and menu-local keys), plus an
-- `Input` helper for short text prompts.
--
-- nui.nvim is optional. When it is not installed (or a headless run cannot show
-- a popup), the same menu is rendered through `orchlaunch.ui.picker`, so every
-- screen built on top of this module works either way — callers never test for
-- nui themselves.

local options = require("orchlaunch.options")
local picker = require("orchlaunch.ui.picker")

local M = {}

local INFO = vim.log.levels.INFO
local WARN = vim.log.levels.WARN
local ERROR = vim.log.levels.ERROR

---@class OrchMenuItem
---@field label string Entry text.
---@field hint? string Dimmed suffix (state, key, current value).
---@field run? fun() Called on <CR>/click; the menu is closed first.
---@field separator? boolean Render as a section separator instead of an action.

---@class OrchMenuOptions
---@field title string Border title.
---@field items OrchMenuItem[]
---@field footer? string Border footer (keys/help line).
---@field width? integer
---@field keymaps? table<string, fun(item: OrchMenuItem?)> Menu-local normal-mode keys.
---@field on_close? fun()
---@field empty? string Message when there is nothing to show.

--- Whether nui.nvim can render the menu.
---@return boolean
function M.available()
    local ok, nui = pcall(require, "nui.menu")
    return ok and type(nui) == "table"
end

--- Which renderer `M.open` will use: `"nui"` or `"picker"`.
---@return "nui" | "picker"
function M.backend()
    return M.available() and "nui" or "picker"
end

---@param item OrchMenuItem
---@return string
local function label_of(item)
    if item.hint == nil or item.hint == "" then
        return item.label
    end
    return ("%s  %s"):format(item.label, item.hint)
end

---@param opts OrchMenuOptions
---@return any? handle nui menu object, or the chosen item for the picker
local function open_nui(opts)
    local Menu = require("nui.menu")

    local lines = {}
    local by_id = {}
    for index, item in ipairs(opts.items) do
        if item.separator then
            lines[#lines + 1] = Menu.separator(" " .. (item.label or ""))
        else
            local id = tostring(index)
            by_id[id] = item
            lines[#lines + 1] = Menu.item(label_of(item), { id = id, item = item })
        end
    end

    local width = opts.width or 64
    local menu = Menu({
        position = "50%",
        size = { width = width, height = math.min(#lines, 18) },
        border = {
            style = "rounded",
            text = {
                top = (" %s "):format(opts.title or "OrchLaunch"),
                bottom = opts.footer and (" %s "):format(opts.footer) or nil,
            },
        },
        win_options = { winhighlight = "Normal:Normal,FloatBorder:OrchLaunchBorder" },
    }, {
        lines = lines,
        max_width = width,
        keymap = {
            close = { "q", "<Esc>" },
            focus_next = { "j", "<Down>", "<Tab>" },
            focus_prev = { "k", "<Up>", "<S-Tab>" },
        },
        on_submit = function(node)
            local item = node and by_id[node.id]
            if item and item.run then
                pcall(item.run)
            end
        end,
        on_close = opts.on_close,
    })

    for lhs, handler in pairs(opts.keymaps or {}) do
        menu:map("n", lhs, function()
            local node = menu.tree:get_node()
            local item = node and by_id[node.id]
            pcall(handler, item, menu)
        end, { noremap = true, nowait = true })
    end

    menu:mount()
    return menu
end

---@param opts OrchMenuOptions
---@return any? handle chosen item (picker) or nil
local function open_picker(opts)
    local items = {}
    for _, item in ipairs(opts.items) do
        if not item.separator then
            items[#items + 1] = item
        end
    end
    if #items == 0 then
        return nil
    end

    picker.select(items, {
        prompt = opts.title or "OrchLaunch",
        format_item = label_of,
    }, function(choice)
        if choice then
            if choice.run then
                pcall(choice.run)
            end
        elseif opts.on_close then
            pcall(opts.on_close)
        end
    end)
    return nil
end

--- Opens an action menu.
---@param opts OrchMenuOptions
---@return any? handle nui menu (call `:unmount()` in tests) or nil
function M.open(opts)
    opts = opts or {}
    local items = {}
    for _, item in ipairs(opts.items or {}) do
        if type(item) == "table" and type(item.label) == "string" then
            items[#items + 1] = item
        end
    end
    if #items == 0 then
        vim.notify("[orchlaunch] " .. (opts.empty or "nothing to show"), WARN)
        return nil
    end

    opts.items = items
    if M.backend() == "nui" then
        local ok, handle = pcall(open_nui, opts)
        if ok then
            return handle
        end
        vim.notify(("[orchlaunch] nui menu failed (%s); using the picker"):format(tostring(handle)), WARN)
    end
    return open_picker(opts)
end

--- Asks for a short text value.
---
--- Uses nui's `Input` when available, `vim.ui.input` otherwise (dressing,
--- snacks, telescope and friends plug into that).
---@param opts { title: string, prompt: string, default?: string, on_submit: fun(value: string?) }
function M.input(opts)
    opts = opts or {}
    local handler = opts.on_submit or function() end

    -- nui fires `on_close` on unmount, including after a submit; answer once.
    local answered = false
    local function on_submit(value)
        if answered then
            return
        end
        answered = true
        handler(value)
    end

    if M.available() then
        local Input = require("nui.input")
        local ok, input = pcall(function()
            return Input({
                position = "50%",
                size = { width = 48 },
                border = {
                    style = "rounded",
                    text = { top = (" %s "):format(opts.title or "OrchLaunch"), bottom = " <CR> accept · <Esc> cancel " },
                },
            }, {
                prompt = (opts.prompt or "value") .. ": ",
                default_value = opts.default or "",
                on_submit = function(value)
                    on_submit(value)
                end,
                on_close = function()
                    on_submit(nil)
                end,
            })
        end)
        if ok and input then
            input:mount()
            return input
        end
    end

    vim.ui.input({ prompt = (opts.prompt or "value") .. ": ", default = opts.default or "" }, on_submit)
    return nil
end

--- Notifications with the plugin prefix, so screens do not each re-implement it.
---@param message string
---@param level? integer
function M.notify(message, level)
    vim.notify("[orchlaunch] " .. message, level or INFO)
end

M.levels = { info = INFO, warn = WARN, error = ERROR }

--- Parses a comma/space separated feature list.
---@param text? string
---@return string[]
function M.parse_list(text)
    local out = {}
    for value in (text or ""):gmatch("[^,%s]+") do
        out[#out + 1] = value
    end
    return out
end

--- Whether this session can show popups at all (nui or `vim.ui`).
---@return boolean
function M.usable()
    return M.available() or options.get().ui.picker ~= nil
end

return M
