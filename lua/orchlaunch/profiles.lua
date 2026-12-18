-- CMake profile lifecycle and build-directory inspection shared by the picker
-- and by the profile matrix.
local state = require("orchlaunch.state")
local cmake = require("orchlaunch.cmake")
local notify = require("orchlaunch.notify").notify
local M = {}

local function canonical(path)
    if not path or path == "" then
        return nil
    end
    local real = vim.uv.fs_realpath(path)
    if real then
        return real
    end
    local parent = vim.fs.dirname(path)
    if parent == path then
        return vim.fs.normalize(path)
    end
    return vim.fs.joinpath(canonical(parent), vim.fs.basename(path))
end
M.canonical = canonical

function M.cache(ctx)
    local file = io.open(vim.fs.joinpath(ctx.binary_dir, "CMakeCache.txt"), "r")
    if not file then
        return nil
    end
    local values = {}
    for line in file:lines() do
        local key, value = line:match("^([^#/:][^:]*):[^=]+=(.*)$")
        if key then
            values[key] = value
        end
    end
    file:close()
    return values
end

local function compiler_path(command)
    local path = vim.fn.exepath(command or "")
    return path ~= "" and canonical(path) or nil
end

function M.inspect(ctx)
    local errors = vim.deepcopy(ctx.errors)
    if #errors > 0 then
        return "Unavailable", errors
    end
    local cache = M.cache(ctx)
    if not cache then
        return "New", {}
    end
    local function conflict(message)
        errors[#errors + 1] = message
    end
    if cache.CMAKE_HOME_DIRECTORY and canonical(cache.CMAKE_HOME_DIRECTORY) ~= canonical(ctx.source_dir) then
        conflict("Build directory belongs to another source project")
    end
    if ctx.generator and cache.CMAKE_GENERATOR and ctx.generator ~= cache.CMAKE_GENERATOR then
        conflict("Generator differs from existing CMake cache")
    end
    for language, command in pairs(ctx.compilers) do
        local cached = cache["CMAKE_" .. language .. "_COMPILER"]
        local requested = compiler_path(command)
        local actual = cached and compiler_path(cached)
        if actual and requested and actual ~= requested then
            conflict(language .. " compiler differs from existing CMake cache")
        end
    end
    if
        not cache.CMAKE_CONFIGURATION_TYPES
        and ctx.configuration
        and cache.CMAKE_BUILD_TYPE
        and cache.CMAKE_BUILD_TYPE ~= ""
        and ctx.configuration ~= cache.CMAKE_BUILD_TYPE
    then
        conflict("Build configuration differs from existing CMake cache")
    end
    if #errors > 0 then
        return "Conflict", errors
    end
    return "Ready", {}
end

function M.busy()
    local runner = require("orchlaunch.runner.state")
    local job, label = runner.get()
    if job then
        return label or "process"
    end
    if runner.running_terminal() then
        return "running program"
    end
    local dap = package.loaded.dap
    if dap and dap.session and dap.session() then
        return "debug session"
    end
end

-- Capture the operation's context, including the project and configuration.
-- Reloads or external edits may change the active profile during async work.
function M.current(ctx)
    if not state.is_loaded() or state.root() ~= ctx.variables.workspace then
        return false
    end
    local now = cmake.resolve_profile()
    return vim.deep_equal(now.profile, ctx.profile)
        and now.source_dir == ctx.source_dir
        and now.binary_dir == ctx.binary_dir
        and now.configuration == ctx.configuration
        and vim.deep_equal(now.toolchain, ctx.toolchain)
        and vim.deep_equal(now.presets, ctx.presets)
end

function M.activate(name)
    if not state.cmake_profile(name) then
        return false, "CMake profile not found: " .. tostring(name)
    end
    if state.active_cmake_profile() == name then
        return true
    end
    local busy = M.busy()
    if busy then
        return false, "Finish or cancel " .. busy .. " before switching profiles"
    end
    local ctx = cmake.resolve_profile(name)
    local status, errors = M.inspect(ctx)
    if status == "Conflict" or status == "Unavailable" then
        return false, table.concat(errors, "\n")
    end
    local previous = state.active_cmake_profile()
    state.set_active_cmake_profile(name)
    local ok, err = state.save()
    if not ok then
        state.set_active_cmake_profile(previous)
        return false, err
    end
    cmake.refresh_targets()
    vim.api.nvim_exec_autocmds("User", { pattern = "OrchLaunchCMakeSynced", modeline = false })
    vim.api.nvim_exec_autocmds("User", { pattern = "OrchLaunchProfileChanged", modeline = false })
    notify("active CMake profile: " .. name)
    return true
end

function M.select(name)
    local ok, err = M.activate(name)
    if not ok then
        notify(err, vim.log.levels.ERROR)
    end
    return ok
end

return M
