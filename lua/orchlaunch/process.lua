-- OrchLaunch — external process execution built on `vim.system`.
--
-- Programs and arguments are always passed as separate list entries; nothing
-- is ever concatenated into a shell string.

local M = {}

--- @param program string
--- @return boolean
function M.executable(program)
    if type(program) ~= "string" or program == "" then
        return false
    end
    return vim.fn.executable(program) == 1
end

--- Builds the argv list for a spec, applying `sudo` when requested.
---@param spec OrchProcessSpec
---@return string[]
local function build_command(spec)
    assert(type(spec.program) == "string" and spec.program ~= "", "[orchlaunch] process requires `program`")

    local cmd = { spec.program }
    for _, arg in ipairs(spec.args or {}) do
        cmd[#cmd + 1] = tostring(arg)
    end

    if spec.sudo then
        if not M.executable("sudo") then
            error("[orchlaunch] sudo requested but is not available")
        end
        table.insert(cmd, 1, "sudo")
        table.insert(cmd, 2, "--")
    end

    return cmd
end

--- Builds the argv list for a spec, applying `sudo` when requested.
---@param spec OrchProcessSpec
---@return string[]
function M.command(spec)
    return build_command(spec)
end

--- Builds `vim.system` options from a spec.
---@param spec OrchProcessSpec
---@return vim.SystemOpts
local function build_options(spec)
    local opts = { text = true }

    if spec.cwd and spec.cwd ~= "" then
        opts.cwd = spec.cwd
    end

    if spec.env and next(spec.env) ~= nil then
        opts.env = spec.env
    end

    if spec.inherit_env == false then
        opts.clear_env = true
    end

    if type(spec.timeout) == "number" and spec.timeout > 0 then
        opts.timeout = spec.timeout
    end

    return opts
end

--- True when a process completed successfully (exit code 0, no signal).
---@param result? OrchProcessResult
---@return boolean
function M.succeeded(result)
    return result ~= nil and result.code == 0 and (result.signal or 0) == 0
end

--- Everything a finished step printed, in one string.
---
--- Terminal steps merge both streams into `stdout`, captured steps keep them
--- apart; concatenating them keeps every consumer (quickfix, summaries,
--- logs) working for either executor.
---@param result? { stdout?: string, stderr?: string }
---@return string
function M.combined(result)
    if not result then
        return ""
    end
    -- Not `ipairs({ result.stdout, result.stderr })`: a nil first element ends
    -- the iteration and silently drops the other stream.
    local parts = {}
    if type(result.stdout) == "string" and result.stdout ~= "" then
        parts[#parts + 1] = result.stdout
    end
    if type(result.stderr) == "string" and result.stderr ~= "" then
        parts[#parts + 1] = result.stderr
    end
    return table.concat(parts, "\n")
end

local SUMMARY_LIMIT = 300

--- One-line, human-readable reason a step failed.
---
--- Notifications must stay short: the whole transcript lives in the terminal
--- buffer and the quickfix list. The body of the first `CMake Error` block is
--- the line worth showing (e.g. `vcpkg install failed. See logs for more
--- information: ...`); otherwise the last non-empty line is used.
---@param result? { stdout?: string, stderr?: string }
---@return string
function M.summary(result)
    local lines = vim.split(M.combined(result), "\n", { plain = true, trimempty = true })
    if #lines == 0 then
        return ""
    end

    local text = ""
    for index, line in ipairs(lines) do
        local current = vim.trim(line)
        if current:find("^CMake Error") then
            local following = lines[index + 1] and vim.trim(lines[index + 1]) or ""
            -- `CMake Error at <file>:<line> (message):` is followed by the body.
            text = (current:find("(message):", 1, true) and following ~= "") and following or current
            break
        end
    end

    if text == "" then
        text = vim.trim(lines[#lines])
    end
    -- Drop CMake's own trailing status lines, they carry no detail.
    if text:find("^%-%- ") or text:find("errors occurred!$") then
        text = ""
    end

    if #text > SUMMARY_LIMIT then
        text = text:sub(1, SUMMARY_LIMIT - 3) .. "…"
    end
    return text
end

--- Turns the error `vim.system` raised for a failed spawn into a short,
--- human-readable message, without Neovim's internal "vim/_core/system:NNN:"
--- prefix.
---@param program? string
---@param err any
---@return string
function M.describe_spawn_error(program, err)
    local name = program or "process"
    local text = tostring(err)
    if text:find("ENOENT", 1, true) then
        return ("%s: command not found (is it installed and in PATH?)"):format(name)
    end
    if text:find("EACCES", 1, true) then
        return ("%s: permission denied (is the file executable?)"):format(name)
    end
    text = text:gsub("^[%w_%./]+:%d+:%s*", "")
    return ("%s: %s"):format(name, text)
end

--- Starts a process asynchronously.
---
--- A missing executable makes `vim.system` raise ENOENT. Convert that into a
--- normal completed result instead of leaking a Lua traceback into commands and
--- autocommands.
---@param spec OrchProcessSpec
---@param on_exit? fun(result: vim.SystemCompleted)
---@return vim.SystemObj
function M.start(spec, on_exit)
    local ok, result = pcall(function()
        return vim.system(build_command(spec), build_options(spec), on_exit)
    end)
    if ok then
        return result
    end

    local failure = {
        code = 127,
        signal = 0,
        stdout = "",
        stderr = M.describe_spawn_error(spec.program, result),
    }
    if on_exit then
        vim.schedule(function()
            on_exit(failure)
        end)
    end

    return {
        wait = function()
            return failure
        end,
        kill = function()
            return true
        end,
    }
end

--- Runs a process synchronously and returns its result.
---@param spec OrchProcessSpec
---@return OrchProcessResult
function M.run(spec)
    local object = M.start(spec)
    local completed = object:wait()

    return {
        code = completed.code,
        signal = completed.signal,
        stdout = completed.stdout,
        stderr = completed.stderr,
    }
end

return M
