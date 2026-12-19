-- A group of floating surfaces with one focus and lifecycle boundary.
local api = vim.api
local surface = require("orchlaunch.ui.surface")
local M = {}

function M.new(opts)
    opts = opts or {}
    local self = {
        panes = {},
        original_win = api.nvim_get_current_win(),
        group = api.nvim_create_augroup("OrchWorkspace" .. tostring(vim.uv.hrtime()), { clear = true }),
        dialogs = 0,
        closed = false,
        started = false,
        placing = false,
    }
    for name, options in pairs(opts.panes or {}) do
        self.panes[name] = (opts.create or surface.create)(options)
    end

    function self:owns(win)
        for name, pane in pairs(self.panes) do
            if pane.win == win and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == pane.buf then
                return name
            end
        end
    end

    function self:focus(name)
        if self.closed then
            return false
        end
        local pane = self.panes[name or self.last_focus]
        if not pane or not pane.focusable or not pane.win or not api.nvim_win_is_valid(pane.win) then
            return false
        end
        self.last_focus = name or self.last_focus
        if api.nvim_win_get_buf(pane.win) ~= pane.buf and api.nvim_buf_is_valid(pane.buf) then
            api.nvim_win_set_buf(pane.win, pane.buf)
        end
        api.nvim_set_current_win(pane.win)
        return true
    end

    function self:place(boxes)
        if self.closed then
            return
        end
        self.placing = true
        for name, pane in pairs(self.panes) do
            pane:place(boxes[name])
        end
        self.placing = false
    end

    function self:draw(name, rows, selected)
        self.panes[name]:draw(rows, selected)
    end

    function self:map(name, mode, keys, callback)
        self.panes[name]:map(mode, keys, callback)
    end

    function self:close(restore)
        if self.closed then
            return
        end
        self.closed = true
        api.nvim_del_augroup_by_id(self.group)
        local destination = api.nvim_get_current_win()
        local was_inside = self:owns(destination)
        for _, pane in pairs(self.panes) do
            pane:close()
        end
        if restore ~= false or was_inside then
            destination = self.original_win
        end
        if api.nvim_win_is_valid(destination) then
            api.nvim_set_current_win(destination)
        end
        if opts.on_close then
            opts.on_close()
        end
    end

    local pending = false
    function self:check_focus()
        if pending or self.closed or not self.started then
            return
        end
        pending = true
        vim.schedule(function()
            pending = false
            if self.closed or self.placing or self.dialogs > 0 then
                return
            end
            local name = self:owns(api.nvim_get_current_win())
            if name then
                if self.panes[name].focusable then
                    self.last_focus = name
                    if opts.on_focus then
                        opts.on_focus(name)
                    end
                else
                    self:focus()
                end
                return
            end
            if opts.can_leave and not opts.can_leave() then
                self:focus()
                return
            end
            if opts.on_blur then
                opts.on_blur()
            else
                self:close(false)
            end
        end)
    end

    -- Keep a workspace alive during vim.ui.input/select or a child modal.
    -- Release is idempotent and restores focus only for an intentional close.
    function self:hold_focus()
        self.dialogs = self.dialogs + 1
        local released = false
        return function(restore)
            if released then
                return
            end
            released = true
            self.dialogs = self.dialogs - 1
            vim.schedule(function()
                if self.closed or self.dialogs > 0 then
                    return
                end
                if restore ~= false then
                    self:focus()
                end
                self:check_focus()
            end)
        end
    end

    function self:dialog(open, args, callback)
        local release = self:hold_focus()
        local forwarded = vim.list_extend({}, args or {})
        forwarded[#forwarded + 1] = function(...)
            local ok, err = pcall(callback, ...)
            release()
            if not ok then
                error(err, 0)
            end
        end
        local ok, err = pcall(open, unpack(forwarded))
        if not ok then
            release()
            error(err, 0)
        end
    end

    function self:input(options, callback)
        return self:input_field({ label = options.prompt, value = options.default }, function(value)
            callback(value)
            return true
        end)
    end

    function self:select(items, options, callback)
        local release = self:hold_focus()
        local ok, picker = pcall(require("orchlaunch.ui.picker").open, items, options, function(item, index, restore)
            local success, err = pcall(callback, item, index)
            release(restore)
            if not success then
                error(err, 0)
            end
        end)
        if not ok then
            release()
            error(picker, 0)
        end
        return picker
    end

    function self:input_field(options, callback)
        local release = self:hold_focus()
        local ok, close = pcall(require("orchlaunch.ui.input").open, options, callback, release)
        if not ok then
            release()
            error(close, 0)
        end
        return close
    end

    function self:start(name)
        self:focus(name)
        self.started = true
    end

    api.nvim_create_autocmd({ "WinEnter", "TabEnter", "BufEnter" }, {
        group = self.group,
        callback = function()
            self:check_focus()
        end,
    })
    api.nvim_create_autocmd("WinClosed", {
        group = self.group,
        callback = function(event)
            if self.placing or self.closed then
                return
            end
            local id = tonumber(event.match)
            for _, pane in pairs(self.panes) do
                if pane.win == id then
                    vim.schedule(function()
                        if not self.closed and pane.win == id then
                            if opts.on_window_closed then
                                opts.on_window_closed()
                            else
                                self:close(false)
                            end
                        end
                    end)
                    return
                end
            end
        end,
    })
    return self
end

return M
