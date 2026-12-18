-- OrchLaunch — CMake build/configure/install/test steps.
--
-- Runs CMake steps synchronously or asynchronously, reports their result in
-- the quickfix list, and tracks the one cancellable step. Re-exported by
-- `orchlaunch.runner`, so existing callers are unchanged.

local cmake = require("orchlaunch.cmake")
local profiles = require("orchlaunch.profiles")
local integrations = require("orchlaunch.integrations")
local notify = require("orchlaunch.notify").notify
local process = require("orchlaunch.process")
local terminal = require("orchlaunch.terminal")
local M = {}

local WARN = vim.log.levels.WARN
local ERROR = vim.log.levels.ERROR
local DEFAULT_TIMEOUT_MS = 15 * 60 * 1000


local run_state = require("orchlaunch.runner.state")


--- Reports a completed CMake step in the quickfix list.
---
--- `in_terminal` only changes where the failure DETAIL goes: a terminal step
--- keeps its transcript in the terminal buffer, so the notification names the
--- reason in one line instead of pasting the whole log into a toast.
---@param label string
---@param spec OrchProcessSpec
---@param result OrchProcessResult
---@param in_terminal? boolean
---@return boolean
local function report_cmake_result(label, spec, result, in_terminal, ctx)
    -- Compiler diagnostics go to the standard quickfix list; trouble.nvim,
    -- snacks.nvim and `:copen` render it without any OrchLaunch-specific UI.
    local output = process.combined(result)
    local qf_cwd = label == "configure" and spec.cwd or ctx.binary_dir
    integrations.quickfix((("OrchLaunch: CMake %s"):format(label)), output, qf_cwd)

    if not process.succeeded(result) then
        local status = (result.signal or 0) ~= 0 and (("signal %d"):format(result.signal))
            or (("code %d"):format(result.code))
        if result.timed_out then
            status = "timed out"
        end

        local summary = process.summary(result)
        local message = ("CMake %s failed with %s"):format(label, status)
        if summary ~= "" then
            message = message .. ": " .. summary
        end
        if in_terminal then
            message = message .. " (" .. terminal.HINT .. ")"
        end
        notify(message, ERROR)
        return false
    end

    return true
end

local function check_context(ctx)
    if not profiles.current(ctx) then
        notify("CMake profile changed during operation", WARN)
        return false
    end
    local status, errors = profiles.inspect(ctx)
    if status == "Conflict" or status == "Unavailable" then
        notify(table.concat(errors, "\n"), ERROR)
        return false
    end
    return true
end

local running_status = { configure = "Configuring", build = "Building", clean = "Building", install = "Building", test = "Testing" }

local function finish_step(label, spec, result, in_terminal, ctx)
    local ok = report_cmake_result(label, spec, result, in_terminal, ctx)
    if result.cancelled then
        profiles.mark(ctx, "Cancelled")
        return false
    end
    if not ok then
        profiles.mark(ctx, "Failed", process.summary(result))
        return false
    end
    profiles.mark(ctx, nil)
    if not profiles.current(ctx) then return false end
    if label == "configure" then
        cmake.refresh_targets()
        vim.api.nvim_exec_autocmds("User", { pattern = "OrchLaunchCMakeSynced", modeline = false })
    end
    return true
end

--- Runs a CMake step spec synchronously, in the tool window when configured.
---@param label string
---@param spec OrchProcessSpec
---@return boolean
local function run_cmake_spec(label, spec, ctx)
    ctx = ctx or cmake.resolve_profile()
    if not check_context(ctx) then return false end
    profiles.mark(ctx, running_status[label])
    spec.timeout = spec.timeout or DEFAULT_TIMEOUT_MS

    if terminal.enabled() then
        -- `R` in the output window repeats this step (CLion's Rerun).
        terminal.set_rerun(function()
            run_cmake_spec(label, spec, ctx)
        end)
        local result = terminal.run(spec, label)
        if result then
            return finish_step(label, spec, result, true, ctx)
        end
    end

    return finish_step(label, spec, process.run(spec), false, ctx)
end

--- Runs a process asynchronously and delivers the result on the main loop.
---@param spec OrchProcessSpec
---@param label string
---@param on_done fun(result: OrchProcessResult)
local function start_async(spec, label, on_done)
    local finished = false
    local job

    local function finish(result)
        if finished then
            return
        end
        finished = true
        vim.schedule(function()
            if run_state.was_cancelled(job) then result.cancelled = true; result.code = -1 end
            run_state.clear_if(job)
            on_done(result)
        end)
    end

    spec.timeout = spec.timeout or DEFAULT_TIMEOUT_MS
    job = process.start(spec, finish)
    if not finished then
        run_state.set(job, label)
    end
end

--- Runs a CMake step asynchronously, in the tool window when configured.
---@param label string
---@param spec OrchProcessSpec
---@param on_done fun(ok: boolean)
local function run_cmake_spec_async(label, spec, on_done, ctx)
    ctx = ctx or cmake.resolve_profile()
    if not check_context(ctx) then on_done(false); return end
    profiles.mark(ctx, running_status[label])
    spec.timeout = spec.timeout or DEFAULT_TIMEOUT_MS

    if terminal.enabled() then
        local finished = false
        local job
        -- `R` in the output window repeats this step (CLion's Rerun).
        terminal.set_rerun(function()
            run_cmake_spec_async(label, spec, on_done, ctx)
        end)
        local started = terminal.start(spec, label, function(result)
            if finished then
                return
            end
            finished = true
            if run_state.was_cancelled(job) then result.cancelled = true; result.code = -1 end
            run_state.clear_if(job)
            on_done(finish_step(label, spec, result, true, ctx))
        end)
        if started then
            job = started
            if not finished then
                run_state.set(job, label)
            end
            return
        end
    end

    start_async(spec, label, function(result)
        on_done(finish_step(label, spec, result, false, ctx))
    end)
end

--- Cancels the most recently started asynchronous build/tool step.
---@return boolean cancelled
function M.cancel()
    local job, label = run_state.get()
    if not job then
        notify("no build or tool step is running", WARN)
        return false
    end
    run_state.cancel_job(job)
    local ok = pcall(job.kill, job, 15)
    if ok then
        notify(("cancelled %s"):format(label or "process"), WARN)
    else
        notify("failed to cancel the running process", ERROR)
    end
    return ok
end

local function prepare_configure(ctx)
    if not check_context(ctx) then return false end
    cmake.prepare_file_api(ctx.binary_dir)
    return true
end

--- Configures (and optionally builds/installs) the project before launch.
---@param step "build" | "install"
---@param target? string
---@return boolean
local function run_cmake_step(step, target, ctx)
    ctx = ctx or cmake.resolve_profile()
    if not prepare_configure(ctx) then return false end
    if not run_cmake_spec("configure", cmake.configure_spec(ctx)) then
        return false
    end

    if not run_cmake_spec("build", cmake.build_spec(target, ctx)) then
        return false
    end

    if step == "install" then
        if not run_cmake_spec("install", cmake.install_spec(ctx)) then
            return false
        end
    end

    return true
end

--- Asynchronous version of `run_cmake_step`.
---@param step "build" | "install"
---@param target? string
---@param on_done fun(ok: boolean)
local function run_cmake_step_async(step, target, on_done, ctx)
    ctx = ctx or cmake.resolve_profile()
    if not prepare_configure(ctx) then
        on_done(false)
        return
    end
    run_cmake_spec_async("configure", cmake.configure_spec(ctx), function(ok)
        if not ok or not profiles.current(ctx) then
            on_done(false)
            return
        end
        run_cmake_spec_async("build", cmake.build_spec(target, ctx), function(built)
            if not profiles.current(ctx) then
                on_done(false)
                return
            end
            if not built or step ~= "install" then
                on_done(built)
                return
            end
            run_cmake_spec_async("install", cmake.install_spec(ctx), on_done)
        end)
    end)
end

--- Runs only the CMake configure step.
---@return boolean
function M.configure()
    local ctx = cmake.resolve_profile()
    if not prepare_configure(ctx) then return false end
    local ok = run_cmake_spec("configure", cmake.configure_spec(ctx))
    if ok then
        notify("CMake configure finished")
    end
    return ok
end

--- Builds the project (optionally a single target) and reports diagnostics in
--- the quickfix list.
---@param target? string
---@return boolean
function M.build(target)
    local ok = run_cmake_step("build", target)
    if ok then
        notify(target and ("build finished: " .. target) or "build finished")
    end
    return ok
end

--- Removes build outputs through the build tool's `clean` target.
---@return boolean
function M.clean()
    if not run_cmake_spec("clean", cmake.build_spec("clean")) then
        return false
    end
    notify("clean finished")
    return true
end

--- Clean + full configure/build (CLion's Rebuild).
---@param target? string
---@return boolean
function M.rebuild(target)
    if not M.clean() then
        return false
    end
    local ok = run_cmake_step("build", target)
    if ok then
        notify(target and ("rebuild finished: " .. target) or "rebuild finished")
    end
    return ok
end

--- Configure, build and install.
---@param target? string
---@return boolean
function M.install(target)
    local ok = run_cmake_step("install", target)
    if ok then
        notify("install finished")
    end
    return ok
end

--- Configure, build and run the project's CTest suite.
---@return boolean
function M.test()
    local ctx = cmake.resolve_profile()
    if not prepare_configure(ctx) then return false end
    if not run_cmake_spec("configure", cmake.configure_spec(ctx)) then
        return false
    end
    if not run_cmake_spec("build", cmake.build_spec(nil, ctx)) then
        return false
    end
    if not run_cmake_spec("test", cmake.test_spec(ctx)) then
        return false
    end
    notify("tests finished")
    return true
end

--- @param cb? fun(ok: boolean)
--- @return boolean ok
function M.configure_async(cb)
    local ctx = cmake.resolve_profile()
    if not prepare_configure(ctx) then
        if cb then cb(false) end
        return false
    end
    run_cmake_spec_async("configure", cmake.configure_spec(ctx), function(ok)
        ok = ok and profiles.current(ctx)
        if ok then
            notify("CMake configure finished")
        end
        if cb then
            cb(ok)
        end
    end)
    return true
end

--- @param target? string
--- @param cb? fun(ok: boolean)
--- @return boolean ok
function M.build_async(target, cb)
    run_cmake_step_async("build", target, function(ok)
        if ok then
            notify(target and ("build finished: " .. target) or "build finished")
        end
        if cb then
            cb(ok)
        end
    end)
    return true
end

--- @param cb? fun(ok: boolean)
--- @return boolean ok
function M.clean_async(cb)
    run_cmake_spec_async("clean", cmake.build_spec("clean"), function(ok)
        if ok then
            notify("clean finished")
        end
        if cb then
            cb(ok)
        end
    end)
    return true
end

--- @param target? string
--- @param cb? fun(ok: boolean)
--- @return boolean ok
function M.rebuild_async(target, cb)
    local ctx = cmake.resolve_profile()
    run_cmake_spec_async("clean", cmake.build_spec("clean", ctx), function(cleaned)
        if not cleaned or not profiles.current(ctx) then
            if cb then
                cb(false)
            end
            return
        end
        run_cmake_step_async("build", target, function(ok)
            if ok then
                notify(target and ("rebuild finished: " .. target) or "rebuild finished")
            end
            if cb then
                cb(ok)
            end
        end, ctx)
    end)
    return true
end

--- @param target? string
--- @param cb? fun(ok: boolean)
--- @return boolean ok
function M.install_async(target, cb)
    run_cmake_step_async("install", target, function(ok)
        if ok then
            notify("install finished")
        end
        if cb then
            cb(ok)
        end
    end)
    return true
end

--- @param cb? fun(ok: boolean)
--- @return boolean ok
function M.test_async(cb)
    local ctx = cmake.resolve_profile()
    if not prepare_configure(ctx) then
        if cb then cb(false) end
        return false
    end
    run_cmake_spec_async("configure", cmake.configure_spec(ctx), function(configured)
        if not configured or not profiles.current(ctx) then
            if cb then
                cb(false)
            end
            return
        end
        run_cmake_spec_async("build", cmake.build_spec(nil, ctx), function(built)
            if not built or not profiles.current(ctx) then
                if cb then
                    cb(false)
                end
                return
            end
            run_cmake_spec_async("test", cmake.test_spec(ctx), function(ok)
                ok = ok and profiles.current(ctx)
                if ok then
                    notify("tests finished")
                end
                if cb then
                    cb(ok)
                end
            end)
        end)
    end)
    return true
end

-- Used by the before-launch steps in runner.lua.
M.run_cmake_step = run_cmake_step
M.run_cmake_step_async = run_cmake_step_async
M.start_async = start_async

return M
