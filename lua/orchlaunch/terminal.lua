-- OrchLaunch — the CMake output tool window: nvim's take on CLion's Build pane.
--
-- CMake configure/build/install/test are long, chatty steps whose failure is
-- only diagnosable from the raw output (a vcpkg bootstrap log, a toolchain
-- probe, a compiler banner). They run HERE, in a real pty terminal buffer
-- (`jobstart(..., { term = true })` — the same machinery as `:terminal`), so
-- the output is what a terminal would show: live, coloured, with `\r` progress
-- collapsed, and a real exit code.
--
-- CLion's Build window, translated to nvim:
--   - ONE tool window per session, reused by every step: created on the first
--     step, then it keeps its position, height and `winfixheight`.
--   - it never steals the focus, and the view follows the output tail while you
--     work in another window (CLion auto-scrolls; nvim only does in the current
--     window, in Terminal-mode).
--   - every step gets its OWN terminal buffer, so configure/build/install stay
--     scrollable (a terminal buffer cannot host a second job); the last
--     `MAX_TRANSCRIPTS` are kept and the newest is shown.
--   - the window `winbar` names the step and its result, like the Build panel
--     header, and lists the keys: `q` close, `R` rerun, `<C-c>` stop,
--     `o` quickfix. `i` enters Terminal-mode natively, so a step that asks a
--     question can still be answered.
--   - the notification stays one line; the transcript is the tool window, the
--     parsed diagnostics are the quickfix list.
--
-- `process.run()`/`process.start()` stay the executor for short helper calls
-- whose output the plugin parses, and for headless runs (option
-- `runner.cmake_terminal = false`, or `"auto"` without a UI).

local options = require("orchlaunch.options")

local M = {}

--- Message appended to failure notifications that have a transcript behind them.
M.HINT = "see the CMake output window (:OrchLaunchOutput) and :copen"

local WAIT_INTERVAL_MS = 20
local TIMEOUT_MS = 15 * 60 * 1000
local SPLIT_HEIGHT = 12
local SCROLLBACK = 50000
local TIMEOUT_CODE = 124
local MAX_TRANSCRIPTS = 5
local FOLLOW_INTERVAL_MS = 150

---@class OrchTerminalHandle
---@field buf integer
---@field channel integer
---@field title string
---@field text fun(self: OrchTerminalHandle): string
---@field kill fun(self: OrchTerminalHandle, timeout?: integer): boolean

local state = {
    ---@type integer? tool window shared by every step
    window = nil,
    ---@type integer[] transcripts, oldest first
    buffers = {},
    ---@type OrchTerminalHandle? running step
    current = nil,
    ---@type { spec: OrchProcessSpec, title: string, on_done: fun(result: OrchProcessResult) }?
    last = nil,
    ---@type fun()? supplied by the runner for `R`
    rerun = nil,
    ---@type integer? scroll-follow timer
    follow = nil,
}

-- ============================================================================
-- Availability
-- ============================================================================

--- True when Neovim has a UI that can show the tool window.
---@return boolean
function M.available()
    return #vim.api.nvim_list_uis() > 0
end

--- Whether CMake steps should run in the tool window.
---
--- `runner.cmake_terminal` is `"auto"` (default: only when a UI is attached, so
--- headless scripts and tests keep the captured path), `true` (always) or
--- `false` (never — always capture with `vim.system`).
---@return boolean
function M.enabled()
    local runner = options.get().runner
    local setting = runner and runner.cmake_terminal
    if setting == false then
        return false
    end
    if setting == true then
        return true
    end
    return M.available()
end

-- ============================================================================
-- The tool window
-- ============================================================================

---@param text string
local function set_winbar(text)
    local win = state.window
    if not win or not vim.api.nvim_win_is_valid(win) then
        return
    end
    pcall(function()
        vim.wo[win].winbar = text
    end)
end

--- The window is created once and reused: position, height and focus stay put.
---@return integer? win
local function ensure_window()
    local win = state.window
    if win and vim.api.nvim_win_is_valid(win) then
        return win
    end

    local previous = vim.api.nvim_get_current_win()
    vim.cmd(("botright %dsplit"):format(SPLIT_HEIGHT))
    win = vim.api.nvim_get_current_win()
    if vim.api.nvim_win_is_valid(previous) and previous ~= win then
        vim.api.nvim_set_current_win(previous)
    end

    state.window = win
    pcall(function()
        vim.wo[win].winfixheight = true
        vim.wo[win].number = false
        vim.wo[win].relativenumber = false
        vim.wo[win].signcolumn = "no"
        vim.wo[win].foldcolumn = "0"
        vim.wo[win].list = false
        vim.wo[win].cursorline = false
    end)
    return win
end

--- Moves the tool window's view to the tail unless it is the current window.
---
--- Neovim follows output only in the current window (and only in
--- Terminal-mode); CLion follows unconditionally. While the focus is elsewhere
--- we drive the view; once you move into the window you drive it yourself.
---@param win integer
---@param buf integer
local function follow_tail(win, buf)
    if not vim.api.nvim_win_is_valid(win) or not vim.api.nvim_buf_is_valid(buf) then
        return
    end
    if vim.fn.bufwinid(buf) ~= win or vim.api.nvim_get_current_win() == win then
        return
    end
    pcall(vim.api.nvim_win_set_cursor, win, { vim.api.nvim_buf_line_count(buf), 0 })
end

--- Keeps the view on the output tail while the step runs.
---@param win integer
---@param buf integer
local function start_following(win, buf)
    M.stop_following()
    state.follow = vim.fn.timer_start(FOLLOW_INTERVAL_MS, function()
        follow_tail(win, buf)
    end, { ["repeat"] = -1 })
end

--- Stops the auto-scroll timer.
function M.stop_following()
    if state.follow then
        pcall(vim.fn.timer_stop, state.follow)
        state.follow = nil
    end
end

--- Shows `buf` in the shared tool window without taking the focus.
---@param buf integer
---@return integer? win
function M.show(buf)
    if not buf or not vim.api.nvim_buf_is_valid(buf) then
        return nil
    end
    local win = ensure_window()
    if not win then
        return nil
    end
    if vim.api.nvim_win_get_buf(win) ~= buf then
        local previous = vim.api.nvim_get_current_win()
        vim.api.nvim_win_set_buf(win, buf)
        if vim.api.nvim_win_is_valid(previous) and previous ~= win then
            vim.api.nvim_set_current_win(previous)
        end
    end
    return win
end

--- Hides the tool window; the transcripts stay in their buffers.
---@return boolean hidden
function M.hide()
    local win = state.window
    if not win or not vim.api.nvim_win_is_valid(win) then
        return false
    end
    pcall(vim.api.nvim_win_close, win, true)
    state.window = nil
    return true
end

--- The transcript of the most recent step, when it is still valid.
---@return integer?
function M.buffer()
    for index = #state.buffers, 1, -1 do
        local buf = state.buffers[index]
        if vim.api.nvim_buf_is_valid(buf) then
            return buf
        end
    end
    return nil
end

--- Every kept transcript, oldest first.
---@return integer[]
function M.transcripts()
    local alive = {}
    for _, buf in ipairs(state.buffers) do
        if vim.api.nvim_buf_is_valid(buf) then
            alive[#alive + 1] = buf
        end
    end
    state.buffers = alive
    return alive
end

--- The shared tool window, when it is open.
---@return integer?
function M.window()
    local win = state.window
    if win and vim.api.nvim_win_is_valid(win) then
        return win
    end
    return nil
end

--- Focuses (or reopens) the output of the most recent step.
---@return integer? win
function M.focus()
    local buf = M.buffer()
    if not buf then
        return nil
    end
    return M.show(buf)
end

--- Opens the tool window when it is hidden, hides it when it is open.
---@return boolean visible
function M.toggle()
    if M.window() then
        M.hide()
        return false
    end
    return M.focus() ~= nil
end

-- ============================================================================
-- Step buffers
-- ============================================================================

---@param ok boolean
---@param result OrchProcessResult
---@return string
local function status_text(ok, result)
    if result.timed_out then
        return ("timed out (code %d)"):format(result.code)
    end
    local how = ok and "ok" or "failed"
    if (result.signal or 0) ~= 0 then
        return ("%s (signal %d)"):format(how, result.signal)
    end
    return ("%s (code %d)"):format(how, result.code)
end

---@param label string
---@param status? string
local function set_toolbar(label, status)
    local suffix = status and (" — " .. status) or ""
    set_winbar(
        (" CMake: %s%s   q close · R rerun · <C-c> stop · o quickfix · i input "):format(label, suffix)
    )
end

---@param buf integer
local function attach_keys(buf)
    local map = function(lhs, rhs, desc)
        vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true, desc = desc })
    end

    map("q", function()
        M.hide()
    end, "OrchLaunch: close the output window")

    map("o", function()
        pcall(vim.cmd, "copen")
    end, "OrchLaunch: open the quickfix list")

    map("R", function()
        M.rerun()
    end, "OrchLaunch: rerun the last step")

    map("<C-c>", function()
        -- Prefer the runner's cancel so a step tracked in run_state is cleared
        -- and the user gets the usual "cancelled <step>" message.
        local ok, runner = pcall(require, "orchlaunch.runner")
        if ok and type(runner) == "table" and type(runner.cancel) == "function" and runner.cancel() then
            return
        end
        M.stop()
    end, "OrchLaunch: stop the running step")
end

--- Creates the terminal buffer of one step.
---
--- A terminal buffer cannot host a second job, so every step gets its own; the
--- oldest transcripts beyond `MAX_TRANSCRIPTS` are dropped.
---@param label string
---@return integer buf
local function new_buffer(label)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].scrollback = SCROLLBACK
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    pcall(vim.api.nvim_buf_set_name, buf, ("[orchlaunch] CMake %s #%d"):format(label, buf))
    state.buffers[#state.buffers + 1] = buf

    while #state.buffers > MAX_TRANSCRIPTS do
        local oldest = table.remove(state.buffers, 1)
        if vim.api.nvim_buf_is_valid(oldest) then
            pcall(vim.api.nvim_buf_delete, oldest, { force = true })
        end
    end

    attach_keys(buf)
    return buf
end

--- Buffer text with the blank rows of the terminal screen trimmed off.
---@param buf integer
---@return string
local function buffer_text(buf)
    local lines = vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_lines(buf, 0, -1, false) or {}
    while #lines > 0 and lines[#lines] == "" do
        lines[#lines] = nil
    end
    return table.concat(lines, "\n")
end

--- Turns a terminal job's exit status into the result shape the rest of the
--- plugin expects (`vim.system` semantics: `code` 128+n when killed by signal).
---@param buf integer
---@param code integer
---@param event string
---@return OrchProcessResult
local function build_result(buf, code, event)
    local result = {
        code = code,
        signal = 0,
        stdout = buffer_text(buf),
        stderr = "",
    }
    if event == "signal" then
        result.code = 128 + code
        result.signal = code
    end
    return result
end

-- ============================================================================
-- Running a step
-- ============================================================================

--- Registers what `R` in the tool window should rerun.
---@param fn fun()
function M.set_rerun(fn)
    state.rerun = fn
end

--- Reruns the last step, like CLion's Rerun button.
---@return boolean started
function M.rerun()
    if state.current then
        return false
    end
    if state.rerun then
        state.rerun()
        return true
    end
    if not state.last then
        return false
    end
    local last = state.last
    M.start(last.spec, last.title, last.on_done)
    return true
end

--- Stops the running step (the `<C-c>` key in the tool window).
---@return boolean stopped
function M.stop()
    local handle = state.current
    if not handle then
        return false
    end
    return handle:kill()
end

--- Starts `spec` in a new terminal buffer of the tool window.
---
--- `on_done` receives the completed result (stdout = the full transcript).
--- Returns nil when the step cannot be started at all (no terminal support,
--- `jobstart` refused, unknown program), so callers fall back to `process`.
---@param spec OrchProcessSpec
---@param title string
---@param on_done? fun(result: OrchProcessResult)
---@return OrchTerminalHandle? handle
function M.start(spec, title, on_done)
    local cmd = { spec.program }
    for _, arg in ipairs(spec.args or {}) do
        cmd[#cmd + 1] = tostring(arg)
    end

    local buf
    local channel
    local ok, err = pcall(function()
        local previous = vim.api.nvim_get_current_win()

        buf = new_buffer(title)
        local win = M.show(buf)
        if win then
            -- The job is bound to the buffer current in its window.
            vim.api.nvim_set_current_win(win)
        end

        local started = vim.fn.jobstart(cmd, {
            term = true,
            cwd = spec.cwd,
            env = (spec.env and next(spec.env) ~= nil) and spec.env or nil,
            on_exit = function(_, code, event)
                -- The transcript can only be read on the main loop.
                vim.schedule(function()
                    M.stop_following()
                    local result = build_result(buf, code, event)
                    state.current = nil
                    -- Leave the reader at the end of the output, like the Build
                    -- panel does after a build finishes.
                    if state.window then
                        follow_tail(state.window, buf)
                    end
                    set_toolbar(title, status_text(code == 0 and event ~= "signal", result))
                    if on_done then
                        on_done(result)
                    end
                end)
            end,
        })

        if vim.api.nvim_win_is_valid(previous) and previous ~= vim.api.nvim_get_current_win() then
            vim.api.nvim_set_current_win(previous)
        end

        if started <= 0 then
            error(("jobstart refused %q"):format(spec.program))
        end
        channel = started
    end)

    if not ok then
        if type(buf) == "number" and vim.api.nvim_buf_is_valid(buf) then
            for index, kept in ipairs(state.buffers) do
                if kept == buf then
                    table.remove(state.buffers, index)
                    break
                end
            end
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
        end
        M.last_error = tostring(err)
        return nil
    end

    local handle = {
        buf = buf,
        channel = channel,
        title = title,
        text = function(self)
            return buffer_text(self.buf)
        end,
        kill = function(self, _timeout)
            return pcall(vim.fn.jobstop, self.channel)
        end,
    }

    state.current = handle
    state.last = { spec = spec, title = title, on_done = on_done }
    set_toolbar(title)
    if state.window then
        start_following(state.window, buf)
    end

    return handle
end

--- Runs `spec` in the tool window and waits for it to finish.
---
--- Waits with `vim.wait`, so the window keeps scrolling while the step runs.
---@param spec OrchProcessSpec
---@return OrchProcessResult? result nil when the step could not be started
function M.run(spec, title)
    local completed
    local handle = M.start(spec, title, function(result)
        completed = result
    end)
    if not handle then
        return nil
    end

    local timeout = spec.timeout or TIMEOUT_MS
    local waited = pcall(vim.wait, timeout, function()
        return completed ~= nil
    end, WAIT_INTERVAL_MS)

    if not waited then
        -- Fast event context: `vim.wait` refuses to run there, block instead.
        pcall(vim.fn.jobwait, { handle.channel }, timeout)
    end

    if not completed then
        handle:kill()
        pcall(vim.fn.jobwait, { handle.channel }, 2000)
        completed = {
            code = TIMEOUT_CODE,
            signal = 0,
            stdout = handle:text(),
            stderr = "",
            timed_out = true,
        }
    end

    return completed
end

return M
