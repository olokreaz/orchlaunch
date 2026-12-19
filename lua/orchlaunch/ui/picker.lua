-- Common selection UI. Workspace dialogs always use the visual picker, while
-- top-level commands retain the explicitly configured vim.ui.select backend.
local api = vim.api
local surface = require("orchlaunch.ui.surface")
local layout = require("orchlaunch.ui.layout")
local M = {}

local function label_of(item, opts)
    local label = opts.format_item and opts.format_item(item)
    return label and label ~= "" and tostring(label) or tostring(item)
end

local function wrapped(text, width)
    local rows = {}
    for _, line in ipairs(vim.split(tostring(text or ""), "\n", { plain = true })) do
        if line == "" then
            rows[#rows + 1] = surface.line("")
        else
            for _, value in ipairs(surface.wrap(line, width)) do
                rows[#rows + 1] = surface.line(value)
            end
        end
    end
    return rows
end

--- Open an internal modal picker. The third callback argument indicates
--- whether focus should be restored to the parent after dismissal.
function M.open(items, opts, on_choice)
    opts, items = opts or {}, items or {}
    if #items == 0 then
        on_choice(nil, nil, true)
        return
    end
    local entries, longest = {}, 0
    local selected, query, preview_scroll = 1, "", 1
    for index, item in ipairs(items) do
        local label = label_of(item, opts)
        entries[index] = { item = item, index = index, label = label }
        longest = math.max(longest, vim.fn.strdisplaywidth(label))
        if opts.initial ~= nil and vim.deep_equal(item, opts.initial) then
            selected = index
        end
    end

    local panes = {
        list = {
            filetype = "orchlaunch-picker",
            title = " " .. (opts.prompt or "Select") .. " ",
            footer = " / Filter  Enter  Esc ",
            zindex = 70,
        },
    }
    panes.details = { title = " Details ", footer = " Ctrl-d/u Scroll ", focusable = false, zindex = 70 }
    local view, done, visible = nil, false, entries
    local function finish(entry, restore)
        if done then
            return
        end
        done = true
        view:close(restore)
        on_choice(entry and entry.item, entry and entry.index, restore ~= false)
    end
    view = require("orchlaunch.ui.workspace").new({
        panes = panes,
        on_blur = function()
            finish(nil, false)
        end,
        on_window_closed = function()
            finish(nil, false)
        end,
        on_close = function()
            if not done then
                done = true
                on_choice(nil, nil, false)
            end
        end,
    })
    local function place()
        local viewport = layout.viewport()
        local usable_width = math.max(1, math.min(viewport.width - 4, math.max(36, math.floor(viewport.width * 0.82))))
        local usable_height =
            math.max(1, math.min(viewport.height - 4, math.max(5, math.floor(viewport.height * 0.78))))
        local list_width = math.min(
            usable_width,
            math.max(30, math.min(60, math.max(longest + 4, vim.fn.strdisplaywidth(opts.prompt or "") + 4)))
        )
        local has_preview = opts.preview ~= nil or longest > list_width
        local list_height = math.min(math.max(1, #entries), 12, usable_height)
        local width, height = list_width, list_height
        local side = has_preview and usable_width >= 76
        if has_preview then
            if side then
                width = math.min(usable_width, math.max(78, math.min(112, list_width + 50)))
                height = math.min(usable_height, math.max(6, list_height))
            else
                width = math.min(usable_width, math.max(36, list_width))
                height = math.min(usable_height, math.max(6, list_height + 5))
            end
        end
        local box = {
            row = viewport.row + math.max(0, math.floor((viewport.height - height - 2) / 2)),
            col = viewport.col + math.max(0, math.floor((viewport.width - width - 2) / 2)),
            width = width,
            height = height,
        }
        local boxes = { list = box }
        if has_preview and side then
            local first = math.min(list_width, math.floor((width - 2) * 0.53))
            boxes.list = vim.tbl_extend("force", box, { width = first })
            boxes.details = vim.tbl_extend("force", box, { col = box.col + first + 2, width = width - first - 2 })
        elseif has_preview and height >= 5 then
            local first = math.min(list_height, math.max(1, math.floor((height - 2) * 0.55)))
            boxes.list = vim.tbl_extend("force", box, { height = first })
            boxes.details = vim.tbl_extend("force", box, { row = box.row + first + 2, height = height - first - 2 })
        end
        view:place(boxes)
    end
    local function redraw()
        if view.closed then
            return
        end
        selected = math.max(1, math.min(selected, math.max(1, #visible)))
        local rows = {}
        for _, entry in ipairs(visible) do
            rows[#rows + 1] = surface.line(entry.label)
        end
        if #rows == 0 then
            rows[1] = surface.line("No matches", "Comment")
        end
        view:draw("list", rows, #visible > 0 and selected or nil)
        if view.panes.details and view.panes.details.box then
            local entry = visible[selected]
            local content = {}
            if entry then
                local detail = entry.label
                if opts.preview then
                    local ok, value = pcall(opts.preview, entry.item)
                    if ok then
                        detail = value or entry.label
                    else
                        detail = "Unable to preview: " .. tostring(value)
                    end
                end
                if type(detail) == "table" then
                    detail = table.concat(detail, "\n")
                end
                content = wrapped(detail or entry.label, view.panes.details.box.width)
            end
            local height = view.panes.details.box.height
            preview_scroll = math.max(1, math.min(preview_scroll, math.max(1, #content - height + 1)))
            view:draw("details", vim.list_slice(content, preview_scroll, preview_scroll + height - 1))
        end
    end
    local function move(delta)
        selected = math.max(1, math.min(#visible, selected + delta))
        preview_scroll = 1
        redraw()
    end
    for key, delta in pairs({
        j = 1,
        k = -1,
        ["<Down>"] = 1,
        ["<Up>"] = -1,
        ["<C-n>"] = 1,
        ["<C-p>"] = -1,
        g = -#entries,
        G = #entries,
        ["<Tab>"] = 1,
        ["<S-Tab>"] = -1,
    }) do
        view:map("list", "n", key, function()
            move(delta)
        end)
    end
    view:map("list", "n", "<CR>", function()
        if visible[selected] then
            finish(visible[selected], true)
        end
    end)
    for _, key in ipairs({ "q", "<Esc>" }) do
        view:map("list", "n", key, function()
            finish(nil, true)
        end)
    end
    for key, delta in pairs({ ["<C-d>"] = 3, ["<C-u>"] = -3 }) do
        view:map("list", "n", key, function()
            preview_scroll = preview_scroll + delta
            redraw()
        end)
    end
    view:map("list", "n", "/", function()
        view:input_field({ label = "Filter choices", value = query }, function(value)
            query = value
            visible = vim.tbl_filter(function(entry)
                return entry.label:lower():find(query:lower(), 1, true) ~= nil
            end, entries)
            selected, preview_scroll = 1, 1
            redraw()
            return true
        end)
    end)
    api.nvim_create_autocmd("VimResized", {
        group = view.group,
        callback = function()
            place()
            if view.dialogs == 0 then
                view:focus("list")
            end
            redraw()
        end,
    })
    place()
    redraw()
    view:start("list")
    return view
end

function M.select(items, opts, on_choice)
    opts = opts or {}
    items = type(items) == "table" and items or {}
    if require("orchlaunch.options").get().ui.picker == "select" then
        return vim.ui.select(items, { prompt = opts.prompt, format_item = opts.format_item }, on_choice)
    end
    return M.open(items, opts, on_choice)
end

return M
