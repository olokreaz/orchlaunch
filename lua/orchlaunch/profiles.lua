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

local function status_key(ctx)
    return table.concat(
        { ctx.variables.workspace, ctx.profile.name or "", ctx.binary_dir, ctx.configuration or "" },
        "\0"
    )
end

local results = {}
function M.mark(ctx, status, message)
    local key = status_key(ctx)
    results[key] = status and { status = status, errors = message and { message } or {} } or nil
    if state.is_loaded() and state.root() == ctx.variables.workspace then
        vim.api.nvim_exec_autocmds("User", { pattern = "OrchLaunchProfileStatus", modeline = false })
    end
end

local function mtime(path)
    local stat = vim.uv.fs_stat(path)
    return stat and (stat.mtime.sec + stat.mtime.nsec / 1e9) or 0
end

function M.inspect(ctx)
    local errors = vim.deepcopy(ctx.errors)
    if #errors > 0 then
        return "Unavailable", errors
    end
    local cache = M.cache(ctx)
    local result = results[status_key(ctx)]
    if not cache then
        if result then
            return result.status, result.errors
        end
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
    if
        cache.CMAKE_CONFIGURATION_TYPES
        and cache.CMAKE_CONFIGURATION_TYPES ~= ""
        and ctx.configuration
        and ctx.configuration ~= ""
        and not vim.tbl_contains(vim.split(cache.CMAKE_CONFIGURATION_TYPES, ";", { plain = true }), ctx.configuration)
    then
        conflict("Configuration is absent from the existing CMake cache")
    end
    if #errors > 0 then
        return "Conflict", errors
    end
    if result then
        return result.status, result.errors
    end
    local newest = 0
    for _, index in
        ipairs(vim.fn.glob(vim.fs.joinpath(ctx.binary_dir, ".cmake/api/v1/reply/index-*.json"), false, true))
    do
        newest = math.max(newest, mtime(index))
    end
    if newest == 0 then
        return "Needs configure", { "No CMake File API reply" }
    end
    if mtime(vim.fs.joinpath(ctx.source_dir, "CMakeLists.txt")) > newest then
        return "Needs configure", { "CMakeLists.txt changed since configure" }
    end
    return "Ready", {}
end

-- CMake records the configured target system and compiler versions in generated
-- .cmake files. Read their literal values for display without executing them.
function M.metadata(ctx)
    local cache = M.cache(ctx) or {}
    local out = {
        generator = cache.CMAKE_GENERATOR or ctx.generator,
        architecture = ctx.architecture or cache.CMAKE_SYSTEM_PROCESSOR,
        compilers = {},
        versions = {},
        compile_commands = vim.fn.filereadable(vim.fs.joinpath(ctx.binary_dir, "compile_commands.json")) == 1,
        ctest = vim.fn.filereadable(vim.fs.joinpath(ctx.binary_dir, "CTestTestfile.cmake")) == 1,
    }
    local function read_setting(pattern, key)
        local latest, time
        for _, path in ipairs(vim.fn.glob(vim.fs.joinpath(ctx.binary_dir, "CMakeFiles", "*", pattern), false, true)) do
            local modified = mtime(path)
            if not time or modified > time then
                latest, time = path, modified
            end
        end
        if not latest then
            return nil
        end
        local file = io.open(latest, "r")
        if not file then
            return nil
        end
        local value = file:read("*a"):match("set%(" .. key .. '%s+"([^"\n]*)"%)')
        file:close()
        return value and value ~= "" and value or nil
    end
    out.architecture = out.architecture or read_setting("CMakeSystem.cmake", "CMAKE_SYSTEM_PROCESSOR")
    for _, language in ipairs({ "C", "CXX" }) do
        out.compilers[language] = cache["CMAKE_" .. language .. "_COMPILER"] or ctx.compilers[language]
        out.versions[language] =
            read_setting("CMake" .. language .. "Compiler.cmake", "CMAKE_" .. language .. "_COMPILER_VERSION")
    end
    return out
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
    local now = cmake.resolve_profile(state.cmake_settings())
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
    local ok, err = state.save_cmake()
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
