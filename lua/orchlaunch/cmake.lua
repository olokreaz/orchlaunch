-- OrchLaunch — CMake command construction.
--
-- Turns the project CMake settings (and the selected CMake presets) into
-- process specs for configure, build, install and test, and resolves CMake
-- targets to executables. Programs and arguments are always kept separate.

local config = require("orchlaunch.config")
local presets = require("orchlaunch.presets")
local process = require("orchlaunch.process")
local state = require("orchlaunch.state")
local terminal = require("orchlaunch.terminal")

local M = {}

--- File API query client directory name. Must be stable so the reply is
--- preserved between runs.
local FILE_API_CLIENT = "client-orchlaunch"

-- ============================================================================
-- Settings helpers
-- ============================================================================

---@return OrchCMakeSettings
local function settings()
    return state.cmake_settings() or {}
end

--- The toolchain to build with: the configured one, else the first defined.
---@return OrchToolchain?
function M.toolchain()
    local configured = settings().toolchain
    if configured and configured ~= "" then
        local toolchain = state.toolchain(configured)
        if toolchain then
            return toolchain
        end
    end

    return state.toolchains().toolchains[1]
end

--- Resolves the CTest executable from the active profile/toolchain, falling
--- back to the `ctest` next to a configured CMake binary and then to `PATH`.
---@return string
function M.ctest_program()
    local opts = settings()
    local configured = opts.ctest
    if (configured == nil or configured == "") and type(opts.definitions) == "table" then
        configured = opts.definitions.CMAKE_CTEST_COMMAND
    end
    if type(configured) == "string" and configured ~= "" then
        return state.resolve_tool(configured) or configured
    end

    local cmake_program = M.cmake_program()
    if config.is_absolute(cmake_program) or cmake_program:find("[/\\]") then
        local sibling = vim.fs.joinpath(vim.fs.dirname(cmake_program), "ctest")
        if vim.fn.executable(sibling) == 1 then
            return sibling
        end
    end
    return "ctest"
end

---@return string
function M.cmake_program()
    local toolchain = M.toolchain()
    if toolchain and toolchain.cmake and toolchain.cmake ~= "" then
        return state.resolve_tool(toolchain.cmake) or "cmake"
    end
    return "cmake"
end

---@param kind string
---@return string?
function M.preset_name(kind)
    local name = settings()[kind .. "_preset"]
    if name == nil or name == "" then
        return nil
    end
    return name
end

---@param kind string
---@return table?
function M.resolved(kind)
    local discovered = state.presets()
    local name = M.preset_name(kind)
    if not discovered or not name then
        return nil
    end
    return presets.resolve(discovered, kind, name)
end

-- ============================================================================
-- Directories
-- ============================================================================

---@return string
function M.source_dir()
    return state.cmake_source_dir()
end

---@param preset table?
---@param name? string
---@return table
local function preset_context(preset, name)
    local source = M.source_dir()
    local env = vim.fn.environ()

    return {
        source_dir = source,
        source_parent_dir = vim.fs.dirname(source),
        source_dir_name = vim.fs.basename(source),
        file_dir = (preset and preset._file_dir) or source,
        preset_name = name,
        host_system_name = (vim.uv.os_uname().sysname),
        env = env,
        penv = env,
    }
end

--- The build directory: the configure preset's `binaryDir`, else the manual
--- `build_dir`, else `<source>/build`.
---@return string
function M.binary_dir()
    local name = M.preset_name("configure")
    local resolved = M.resolved("configure")

    if resolved and type(resolved.binaryDir) == "string" and resolved.binaryDir ~= "" then
        local expanded = presets.expand(resolved.binaryDir, preset_context(resolved, name))
        if type(expanded) == "string" then
            if not config.is_absolute(expanded) then
                expanded = vim.fs.joinpath(M.source_dir(), expanded)
            end
            return vim.fs.normalize(expanded)
        end
    end

    return state.resolve_path(settings().build_dir) or vim.fs.joinpath(M.source_dir(), "build")
end

---@return string?
function M.install_dir()
    return state.resolve_path(settings().install_dir)
end

-- ============================================================================
-- Spec helpers
-- ============================================================================

---@param argv string[]
---@param cwd string
---@param env? OrchEnvironment
---@return OrchProcessSpec
local function spec_from(argv, cwd, env)
    local args = {}
    for index = 2, #argv do
        args[#args + 1] = argv[index]
    end

    return {
        program = argv[1],
        args = args,
        cwd = cwd,
        env = env,
        inherit_env = true,
        sudo = false,
    }
end

--- Environment contributed by the active toolchain (resolved like any other
--- environment block).
---@return OrchEnvironment
function M.toolchain_environment()
    local toolchain = M.toolchain()
    return state.resolve_environment(toolchain and toolchain.environment or {})
end

--- Environment contributed by the active CMake profile. Launch configurations
--- need it too, not just the CMake subprocesses.
---@return OrchEnvironment
function M.profile_environment()
    return state.resolve_environment(settings().environment or {})
end

--- @param resolved table?
--- @return OrchEnvironment
local function preset_environment(resolved)
    local out = {}
    for key, value in pairs(M.toolchain_environment()) do
        out[key] = tostring(value)
    end
    for key, value in pairs(settings().environment or {}) do
        out[key] = tostring(value)
    end

    if resolved and type(resolved.environment) == "table" then
        local parent_env = vim.fn.environ()
        local ctx = preset_context(resolved, M.preset_name("configure"))
        local environment = resolved.environment
        local cache, resolving = {}, {}

        local resolve
        resolve = function(key)
            if cache[key] ~= nil then
                return cache[key]
            end
            if resolving[key] then
                -- CMake rejects cyclic preset environment references. Avoid
                -- recursing forever if the user selects such a preset anyway.
                return ""
            end

            local value = environment[key]
            if value == nil then
                return parent_env[key]
            end

            resolving[key] = true
            local expand_ctx = vim.tbl_extend("force", {}, ctx, {
                env = setmetatable({}, {
                    __index = function(_, name)
                        if environment[name] ~= nil then
                            return resolve(name)
                        end
                        return parent_env[name]
                    end,
                }),
                penv = parent_env,
            })
            local expanded = presets.expand(tostring(value), expand_ctx)
            resolving[key] = nil
            cache[key] = expanded
            return expanded
        end

        for key in pairs(environment) do
            out[key] = resolve(key)
        end
    end

    return state.resolve_environment(out)
end

--- @param defined table<string, string>
--- @return string[]
local function definition_args(defined)
    local keys = {}
    for key in pairs(defined or {}) do
        keys[#keys + 1] = key
    end
    table.sort(keys)

    local args = {}
    for _, key in ipairs(keys) do
        args[#args + 1] = "-D" .. key .. "=" .. tostring(defined[key])
    end
    return args
end

-- ============================================================================
-- Configure
-- ============================================================================

---@return OrchProcessSpec
function M.configure_spec()
    local opts = settings()
    local name = M.preset_name("configure")
    local resolved = M.resolved("configure")
    local argv = { M.cmake_program() }

    if name and resolved then
        argv[#argv + 1] = "--preset"
        argv[#argv + 1] = name
        for _, arg in ipairs(presets.toolchain_args(resolved, M.toolchain(), state.resolve_tool, state.resolve_path)) do
            argv[#argv + 1] = arg
        end
    else
        argv[#argv + 1] = "-S"
        argv[#argv + 1] = M.source_dir()
        argv[#argv + 1] = "-B"
        argv[#argv + 1] = M.binary_dir()

        for _, arg in ipairs(presets.toolchain_args(nil, M.toolchain(), state.resolve_tool, state.resolve_path)) do
            argv[#argv + 1] = arg
        end
        if opts.generator and opts.generator ~= "" then
            argv[#argv + 1] = "-G"
            argv[#argv + 1] = opts.generator
        end
        if opts.build_type and opts.build_type ~= "" then
            argv[#argv + 1] = "-DCMAKE_BUILD_TYPE=" .. opts.build_type
        end
        for _, arg in ipairs(definition_args(opts.definitions)) do
            argv[#argv + 1] = arg
        end
    end

    for _, arg in ipairs(state.resolve_list(opts.configure_args)) do
        argv[#argv + 1] = arg
    end

    return spec_from(argv, M.source_dir(), preset_environment(resolved))
end

-- ============================================================================
-- Build
-- ============================================================================

---@param target? string
---@return OrchProcessSpec
function M.build_spec(target)
    local opts = settings()
    local name = M.preset_name("build")
    local argv = { M.cmake_program() }

    if name then
        argv[#argv + 1] = "--build"
        argv[#argv + 1] = "--preset"
        argv[#argv + 1] = name
    else
        argv[#argv + 1] = "--build"
        argv[#argv + 1] = M.binary_dir()
        if opts.build_type and opts.build_type ~= "" then
            argv[#argv + 1] = "--config"
            argv[#argv + 1] = opts.build_type
        end
    end

    if target and target ~= "" then
        argv[#argv + 1] = "--target"
        argv[#argv + 1] = target
    end

    for _, arg in ipairs(state.resolve_list(opts.build_args)) do
        argv[#argv + 1] = arg
    end

    return spec_from(argv, M.source_dir(), preset_environment(M.resolved("configure")))
end

-- ============================================================================
-- Install
-- ============================================================================

---@return OrchProcessSpec
function M.install_spec()
    local opts = settings()
    local argv = { M.cmake_program(), "--install", M.binary_dir() }

    if opts.build_type and opts.build_type ~= "" then
        argv[#argv + 1] = "--config"
        argv[#argv + 1] = opts.build_type
    end

    local install_dir = M.install_dir()
    if install_dir then
        argv[#argv + 1] = "--prefix"
        argv[#argv + 1] = install_dir
    end

    for _, arg in ipairs(state.resolve_list(opts.install_args)) do
        argv[#argv + 1] = arg
    end

    return spec_from(argv, M.source_dir(), preset_environment(M.resolved("configure")))
end

-- ============================================================================
-- Test
-- ============================================================================

---@return OrchProcessSpec
function M.test_spec()
    local opts = settings()
    local name = M.preset_name("test")
    local argv

    if name then
        argv = { M.ctest_program(), "--preset", name }
    else
        argv = { M.ctest_program(), "--test-dir", M.binary_dir() }
        if opts.build_type and opts.build_type ~= "" then
            argv[#argv + 1] = "-C"
            argv[#argv + 1] = opts.build_type
        end
    end

    -- ctest resolves presets from the working directory, and presets live in
    -- the source directory; `--test-dir` (non-preset mode) points at the build.
    return spec_from(argv, M.source_dir(), preset_environment(M.resolved("test")))
end

-- ============================================================================
-- File API — target discovery
-- ============================================================================

---@param path string
---@return table?
local function read_json_file(path)
    local file = io.open(path, "r")
    if not file then
        return nil
    end

    local content = file:read("*a")
    file:close()

    local ok, data = pcall(vim.json.decode, content)
    if not ok or type(data) ~= "table" then
        return nil
    end

    return data
end

---@param pattern string
---@return string?
local function newest_file(pattern)
    local files = vim.fn.glob(pattern, false, true)
    local best, best_time = nil, -1

    for _, file in ipairs(files) do
        local time = vim.fn.getftime(file)
        if time > best_time then
            best, best_time = file, time
        end
    end

    return best
end

--- Requests codemodel and toolchains replies from the File API on the next
--- configure. The toolchains reply carries the compiler paths used to
--- reconstruct compile commands for clangd.
---@param binary_dir string
function M.prepare_file_api(binary_dir)
    local query_dir = vim.fs.joinpath(binary_dir, ".cmake", "api", "v1", "query", FILE_API_CLIENT)
    vim.fn.mkdir(query_dir, "p")

    local query = vim.fs.joinpath(query_dir, "codemodel-v2")
    if vim.fn.filereadable(query) == 0 then
        vim.fn.writefile({}, query)
    end

    local toolchains = vim.fs.joinpath(query_dir, "toolchains-v1")
    if vim.fn.filereadable(toolchains) == 0 then
        vim.fn.writefile({}, toolchains)
    end
end

--- Normalizes a File API `artifacts` entry: newer codemodel versions use
--- `{ path = "..." }` objects, older ones plain strings. Relative paths are
--- resolved against the build directory.
---@param artifacts any
---@return string?
local function artifact_path(artifacts)
    if type(artifacts) ~= "table" then
        return nil
    end

    local first = artifacts[1]
    local path
    if type(first) == "string" then
        path = first
    elseif type(first) == "table" and type(first.path) == "string" then
        path = first.path
    end

    if not path then
        return nil
    end

    if not config.is_absolute(path) then
        path = vim.fs.joinpath(M.binary_dir(), path)
    end

    return vim.fs.normalize(path)
end

--- Maps a CMake File API target type to the runtime kind used by run
--- configurations: `EXECUTABLE` → `executable`, `STATIC_LIBRARY` → `static`,
--- `MODULE_LIBRARY` → `module`, `UTILITY` → `utility`, and so on.
---@param target_type? string
---@return string
function M.runtime_for(target_type)
    if target_type == "EXECUTABLE" then
        return "executable"
    end
    local runtime = (target_type or ""):lower():gsub("_library$", "")
    return runtime ~= "" and runtime or "unknown"
end

--- Locates an object reference inside a File API index reply. Client
--- queries nest their objects under the client name, so look there too.
---@param index table?
---@param key string Object kind key, e.g. `codemodel-v2` or `toolchains-v1`.
---@return table?
local function find_file_api_ref(index, key)
    local reply = index and index.reply
    if type(reply) ~= "table" then
        return nil
    end

    if type(reply[key]) == "table" then
        return reply[key]
    end

    for _, value in pairs(reply) do
        if type(value) == "table" and type(value[key]) == "table" then
            return value[key]
        end
    end

    return nil
end

---@param index table?
---@return table?
local function find_codemodel_ref(index)
    return find_file_api_ref(index, "codemodel-v2")
end

--- A reused or misconfigured build directory may belong to another profile.
local function current_codemodel(codemodel)
    if type(codemodel) ~= "table" or type(codemodel.configurations) ~= "table" then
        return false
    end
    local source = (codemodel.paths or {}).source
    if type(source) ~= "string" then
        return true
    end
    local current = M.source_dir()
    return (vim.uv.fs_realpath(source) or vim.fs.normalize(source))
        == (vim.uv.fs_realpath(current) or vim.fs.normalize(current))
end

--- Reads targets from the last File API codemodel reply.
---
--- Returns nil when no reply is available (the project was never configured
--- through this plugin).
---@return OrchCMakeTarget[]?
function M.read_targets()
    local reply_dir = vim.fs.joinpath(M.binary_dir(), ".cmake", "api", "v1", "reply")
    if vim.fn.isdirectory(reply_dir) == 0 then
        return nil
    end

    local index_path = newest_file(vim.fs.joinpath(reply_dir, "index-*.json"))
    if not index_path then
        return nil
    end

    local index = read_json_file(index_path)
    local codemodel_ref = find_codemodel_ref(index)
    if type(codemodel_ref) ~= "table" or type(codemodel_ref.jsonFile) ~= "string" then
        return nil
    end

    local codemodel = read_json_file(vim.fs.joinpath(reply_dir, codemodel_ref.jsonFile))
    if not current_codemodel(codemodel) then
        return nil
    end

    local targets, by_name = {}, {}
    for config_index, configuration in ipairs(codemodel.configurations) do
        if type(configuration) == "table" then
            local config_name = type(configuration.name) == "string" and configuration.name or tostring(config_index)
            local references = configuration.targets
            if type(references) ~= "table" then
                references = {}
            end

            for _, reference in ipairs(references) do
                if type(reference) == "table" and type(reference.name) == "string" then
                    local name = reference.name
                    local entry = by_name[name]
                    if not entry then
                        entry = { name = name, type = reference.type, artifacts = {} }
                        by_name[name] = entry
                        targets[#targets + 1] = entry
                    end

                    local kind = reference.type
                    local artifact
                    if type(reference.jsonFile) == "string" then
                        local target = read_json_file(vim.fs.joinpath(reply_dir, reference.jsonFile))
                        if type(target) == "table" then
                            kind = kind or target.type
                            artifact = artifact_path(target.artifacts)
                        end
                    end

                    entry.type = entry.type or kind
                    if artifact then
                        -- Multi-config generators put artifacts in different
                        -- directories; remember each configuration rather than
                        -- keeping whichever configuration happened to be first.
                        entry.artifacts[config_name] = artifact
                        entry.artifact = entry.artifact or artifact
                    end
                end
            end
        end
    end

    table.sort(targets, function(a, b)
        return a.name < b.name
    end)

    return targets
end

--- Runs the configure step: in a terminal buffer when the user watches it
--- (`runner.cmake_terminal`), otherwise captured with `vim.system`.
---@return OrchProcessResult
local function run_configure()
    local spec = M.configure_spec()
    if terminal.enabled() then
        local result = terminal.run(spec, "configure")
        if result then
            return result
        end
    end
    return process.run(spec)
end

--- Configures the project and discovers its targets through the File API.
---
--- The discovered targets are cached in runtime data and returned. On a failed
--- configure the process result is returned as the second value.
---@return OrchCMakeTarget[]?
---@return OrchProcessResult?
function M.load_targets()
    local binary_dir = M.binary_dir()
    M.prepare_file_api(binary_dir)

    local result = run_configure()

    if not process.succeeded(result) then
        -- Fall back to the last File API reply, if any, so targets remain
        -- available when a reconfigure fails (e.g. a missing toolchain).
        local cached = M.read_targets()
        if cached and #cached > 0 then
            state.set_runtime("cmake_targets", cached)
            state.set_runtime("cmake_source_dir", M.source_dir())
            state.set_runtime("cmake_binary_dir", binary_dir)
            return cached, result
        end

        return nil, result
    end

    local targets = M.read_targets() or {}
    state.set_runtime("cmake_targets", targets)
    state.set_runtime("cmake_source_dir", M.source_dir())
    state.set_runtime("cmake_binary_dir", binary_dir)

    return targets
end

--- Configures the project asynchronously and discovers its targets.
---
--- `on_done` is called with the targets and the process result. On a failed
--- configure the last File API reply is used as a fallback, when available.
---@param on_done fun(targets: OrchCMakeTarget[]?, result: OrchProcessResult?)
---@return vim.SystemObj? job
function M.load_targets_async(on_done)
    local project = state.get()
    local profile = state.active_cmake_profile()
    local source_dir = M.source_dir()
    local binary_dir = M.binary_dir()
    M.prepare_file_api(binary_dir)

    local function finish(result)
        if not state.is_loaded() or state.get() ~= project or state.active_cmake_profile() ~= profile
            or M.source_dir() ~= source_dir or M.binary_dir() ~= binary_dir then
            on_done(nil, { code = -1, stdout = "", stderr = "CMake profile changed while configure was running" })
            return
        end
        if not process.succeeded(result) then
            local cached = M.read_targets()
            if cached and #cached > 0 then
                state.set_runtime("cmake_targets", cached)
                state.set_runtime("cmake_source_dir", M.source_dir())
                state.set_runtime("cmake_binary_dir", binary_dir)
                on_done(cached, result)
                return
            end

            on_done(nil, result)
            return
        end

        local targets = M.read_targets() or {}
        state.set_runtime("cmake_targets", targets)
        state.set_runtime("cmake_source_dir", M.source_dir())
        state.set_runtime("cmake_binary_dir", binary_dir)
        on_done(targets, result)
    end

    local spec = M.configure_spec()

    local function deliver(result)
        vim.schedule(function()
            finish(result)
        end)
    end

    if terminal.enabled() then
        local started = terminal.start(spec, "configure", deliver)
        if started then
            return started
        end
    end

    local ok, job = pcall(process.start, spec, deliver)
    if not ok then
        vim.schedule(function()
            on_done(nil, { code = 127, stdout = "", stderr = tostring(job) })
        end)
        return nil
    end

    return job
end

--- Discovers CMake targets from an existing build directory without running configure.
---
--- Reads the File API reply that was generated by a previous configure/build
--- and caches the discovered targets in runtime data. Returns `nil` if no
--- codemodel reply is found in the build directory.
---@return OrchCMakeTarget[]?
function M.refresh_targets()
    local binary_dir = M.binary_dir()

    local targets = M.read_targets() or {}
    if #targets == 0 then
        return nil
    end

    state.set_runtime("cmake_targets", targets)
    state.set_runtime("cmake_source_dir", M.source_dir())
    state.set_runtime("cmake_binary_dir", binary_dir)

    return targets
end

--- CMake targets for the current project.
---
--- Prefers the runtime cache populated by `load_targets`, but falls back to the
--- last File API reply already present in the build directory, so targets are
--- available in a fresh session (or after a reload) without reconfiguring.
---@return OrchCMakeTarget[]?
function M.targets()
    local source_dir = M.source_dir()
    local binary_dir = M.binary_dir()
    local cached = state.get_runtime("cmake_targets")
    local cached_binary = state.get_runtime("cmake_binary_dir")
    if
        type(cached) == "table"
        and state.get_runtime("cmake_source_dir") == source_dir
        and (cached_binary == nil or cached_binary == binary_dir)
    then
        return cached
    end

    local discovered = M.read_targets()
    if discovered and #discovered > 0 then
        state.set_runtime("cmake_targets", discovered)
        state.set_runtime("cmake_source_dir", source_dir)
        state.set_runtime("cmake_binary_dir", binary_dir)
        return discovered
    end

    return nil
end

---@param name string
---@return OrchCMakeTarget?
function M.target(name)
    for _, target in ipairs(M.targets() or {}) do
        if target.name == name then
            return target
        end
    end
    return nil
end

-- ============================================================================
-- File API — compile commands (clangd)
-- ============================================================================

--- Splits a shell-formatted command line into arguments.
---
--- CMake encodes compile command fragments in the build system's native shell
--- format: single/double quotes, backslash escapes and, for Ninja, `$`-escapes
--- (`$ ` = space, `$$` = `$`, `$\n` = line continuation). A backslash followed
--- by a newline is a Make line continuation and is dropped.
---@param text string
---@return string[]
function M.split_shell(text)
    local tokens, current, quote = {}, {}, nil
    local i, n = 1, #text
    while i <= n do
        local ch = text:sub(i, i)
        if quote == "'" then
            if ch == "'" then
                quote = nil
            else
                current[#current + 1] = ch
            end
            i = i + 1
        elseif quote == '"' then
            if ch == '"' then
                quote = nil
                i = i + 1
            elseif ch == "\\" and i < n then
                current[#current + 1] = text:sub(i + 1, i + 1)
                i = i + 2
            else
                current[#current + 1] = ch
                i = i + 1
            end
        elseif ch == "'" or ch == '"' then
            quote = ch
            i = i + 1
        elseif ch == "\\" and i < n then
            local escaped = text:sub(i + 1, i + 1)
            if escaped == "\n" then
                -- Make line continuation: it separates tokens like whitespace.
                if #current > 0 then
                    tokens[#tokens + 1] = table.concat(current)
                    current = {}
                end
            else
                current[#current + 1] = escaped
            end
            i = i + 2
        elseif ch == "$" then
            local escaped = text:sub(i + 1, i + 1)
            if escaped == " " then
                current[#current + 1] = " "
                i = i + 2
            elseif escaped == "$" then
                current[#current + 1] = "$"
                i = i + 2
            elseif escaped == "\n" then
                i = i + 2
            else
                current[#current + 1] = "$"
                i = i + 1
            end
        elseif ch == " " or ch == "\t" or ch == "\n" then
            if #current > 0 then
                tokens[#tokens + 1] = table.concat(current)
                current = {}
            end
            i = i + 1
        else
            current[#current + 1] = ch
            i = i + 1
        end
    end
    if #current > 0 then
        tokens[#tokens + 1] = table.concat(current)
    end
    return tokens
end

--- Reads the File API `toolchains-v1` reply: compiler paths and implicit
--- include directories per language. The implicit directories matter for
--- cross toolchains, whose sysroot headers clangd would otherwise never see.
---@return table<string, string>? compilers Language -> compiler path.
---@return table<string, string[]>? implicit_includes Language -> dirs.
local function read_toolchains()
    local reply_dir = vim.fs.joinpath(M.binary_dir(), ".cmake", "api", "v1", "reply")
    local index = read_json_file(newest_file(vim.fs.joinpath(reply_dir, "index-*.json")))
    local reference = find_file_api_ref(index, "toolchains-v1")
    if type(reference) ~= "table" or type(reference.jsonFile) ~= "string" then
        return nil, nil
    end

    local data = read_json_file(vim.fs.joinpath(reply_dir, reference.jsonFile))
    if not data or type(data.toolchains) ~= "table" then
        return nil, nil
    end

    local compilers, implicit = {}, {}
    for _, toolchain in ipairs(data.toolchains) do
        if type(toolchain) == "table" and type(toolchain.language) == "string" then
            local compiler = toolchain.compiler
            if type(compiler) == "table" and type(compiler.path) == "string" then
                compilers[toolchain.language] = compiler.path
                if type(compiler.implicit) == "table" and type(compiler.implicit.includeDirectories) == "table" then
                    local dirs = {}
                    for _, dir in ipairs(compiler.implicit.includeDirectories) do
                        if type(dir) == "string" then
                            dirs[#dirs + 1] = dir
                        end
                    end
                    implicit[toolchain.language] = dirs
                end
            end
        end
    end

    return next(compilers) and compilers or nil, next(implicit) and implicit or nil
end

--- Falls back to the compiler recorded in the CMake cache when the File API
--- toolchains reply is unavailable (e.g. the project was configured before
--- OrchLaunch started querying toolchains).
---@param language string
---@return string?
local function cached_compiler(language)
    local cache_path = vim.fs.joinpath(M.binary_dir(), "CMakeCache.txt")
    local file = io.open(cache_path, "r")
    if not file then
        return nil
    end

    local pattern = ("^CMAKE_%s_COMPILER:[^=]*=(.*)$"):format(language:upper())
    for line in file:lines() do
        local path = line:match(pattern)
        if path and path ~= "" then
            file:close()
            return path
        end
    end
    file:close()
    return nil
end

--- Resolves an absolute include directory recorded in the codemodel.
---
--- Include paths are absolute as CMake resolved them at configure time; when
--- the project (or its build tree) is later moved, they point nowhere. Re-root
--- a missing path onto the current source/build directory by matching the
--- known root name, so a relocated project stays indexable from the stale
--- File API reply until it is reconfigured.
---@param path string
---@return string
local function resolve_include_path(path)
    local normalized = vim.fs.normalize(path)
    if vim.fn.isdirectory(normalized) == 1 or vim.fn.filereadable(normalized) == 1 then
        return normalized
    end

    local function rebase(old_root_name, new_root)
        local marker = "/" .. old_root_name .. "/"
        local pos = normalized:find(marker, 1, true)
        if pos then
            local rebased = vim.fs.joinpath(new_root, normalized:sub(pos + #marker))
            if vim.fn.isdirectory(rebased) == 1 then
                return rebased
            end
        end
        return nil
    end

    local source_dir = M.source_dir()
    local binary_dir = M.binary_dir()
    local rebased = rebase(vim.fs.basename(source_dir), source_dir)
        or rebase(vim.fs.basename(binary_dir), binary_dir)
    if rebased then
        return rebased
    end
    return normalized
end

--- Resolves a codemodel source path to the absolute path clangd will see.
---@param path string
---@return string
local function resolve_source_path(path)
    if config.is_absolute(path) then
        return resolve_include_path(path)
    end
    return vim.fs.normalize(vim.fs.joinpath(M.source_dir(), path))
end

--- Builds `compilationDatabaseChanges` entries for one codemodel target.
---
--- Handles both codemodel shapes: modern `sources` (CMake 4.x) and the older
--- `fileSets` with `kind == "compile"`. Files map to their compile group
--- through a 0-based `compileGroupIndex`; the group supplies the compiler
--- fragments, defines, includes and language.
---@param target table
---@param compilers table<string, string>
---@param implicit table<string, string[]>
---@param out table<string, {workingDirectory: string, compilationCommand: string[]}>
local function collect_target_commands(target, compilers, implicit, out)
    local files = {}
    if type(target.sources) == "table" and #target.sources > 0 then
        for _, source in ipairs(target.sources) do
            if type(source) == "table" and type(source.path) == "string" then
                files[#files + 1] = {
                    path = source.path,
                    group_index = type(source.compileGroupIndex) == "number" and source.compileGroupIndex or nil,
                }
            end
        end
    elseif type(target.fileSets) == "table" then
        for _, file_set in ipairs(target.fileSets) do
            if type(file_set) == "table" and file_set.kind == "compile" and type(file_set.files) == "table" then
                for _, file in ipairs(file_set.files) do
                    if type(file) == "table" and type(file.source) == "string" then
                        files[#files + 1] = {
                            path = file.source,
                            group_index = type(file.compileGroupIndex) == "number" and file.compileGroupIndex or nil,
                        }
                    end
                end
            end
        end
    end

    if #files == 0 or type(target.compileGroups) ~= "table" then
        return
    end

    local groups = target.compileGroups
    for _, file in ipairs(files) do
        local group = file.group_index and groups[file.group_index + 1] or nil
        if type(group) ~= "table" then
            group = groups[1]
        end
        if type(group) == "table" then
            local language = type(group.language) == "string" and group.language or "CXX"
            local compiler = compilers[language] or cached_compiler(language) or (language == "C" and "cc" or "c++")
            local source_path = resolve_source_path(file.path)

            local argv = { compiler }
            if type(group.defines) == "table" then
                for _, definition in ipairs(group.defines) do
                    if type(definition) == "table" and type(definition.define) == "string" then
                        argv[#argv + 1] = "-D" .. definition.define
                    end
                end
            end
            if type(group.includes) == "table" then
                for _, include in ipairs(group.includes) do
                    if type(include) == "table" and type(include.path) == "string" then
                        argv[#argv + 1] = include.isSystem and "-isystem" or "-I"
                        -- Rebase stale absolute dirs onto the current source/
                        -- build root (project moved since configure).
                        argv[#argv + 1] = resolve_include_path(include.path)
                    end
                end
            end
            -- Implicit toolchain includes (e.g. a cross sysroot) come after the
            -- project includes so the project's own `-I` directories win.
            for _, dir in ipairs(implicit[language] or {}) do
                local resolved = resolve_include_path(dir)
                if vim.fn.isdirectory(resolved) == 1 then
                    argv[#argv + 1] = "-isystem"
                    argv[#argv + 1] = resolved
                end
            end
            if type(group.compileCommandFragments) == "table" then
                for _, fragment in ipairs(group.compileCommandFragments) do
                    if type(fragment) == "table" and type(fragment.fragment) == "string" then
                        for _, argument in ipairs(M.split_shell(fragment.fragment)) do
                            argv[#argv + 1] = argument
                        end
                    end
                end
            end
            argv[#argv + 1] = source_path

            -- Skip generated translation units that are not on disk yet (they
            -- are produced at build time, e.g. wayland-scanner output): their
            -- keys cannot match a file clangd would open.
            if vim.fn.filereadable(source_path) == 1 then
                out[source_path] = {
                    workingDirectory = M.binary_dir(),
                    compilationCommand = argv,
                }
            end
        end
    end
end

--- Reads the project's compile commands in clangd's `compilationDatabaseChanges`
--- format: absolute file path -> `{ workingDirectory, compilationCommand }`.
---
--- Prefers the exact `compile_commands.json` generated by CMake when one
--- exists in the build directory; otherwise the commands are reconstructed
--- from the File API codemodel (compile groups, defines, includes and the
--- toolchains compiler), so the project is indexable even when
--- `CMAKE_EXPORT_COMPILE_COMMANDS` was never enabled.
---@return table<string, {workingDirectory: string, compilationCommand: string[]}>?
function M.read_compile_commands()
    local binary_dir = M.binary_dir()

    local database = vim.fs.joinpath(binary_dir, "compile_commands.json")
    if vim.fn.filereadable(database) == 1 then
        local entries = read_json_file(database)
        if type(entries) == "table" then
            local commands = {}
            for _, entry in ipairs(entries) do
                if type(entry) == "table" and type(entry.file) == "string" then
                    local argv = entry.arguments
                    if type(argv) ~= "table" then
                        argv = type(entry.command) == "string" and M.split_shell(entry.command) or nil
                    end
                    local file = entry.file
                    if not config.is_absolute(file) and type(entry.directory) == "string" then
                        file = vim.fs.joinpath(entry.directory, file)
                    end
                    file = vim.fs.normalize(file)
                    -- A compilation database from a moved/renamed project has
                    -- entries whose translation units are gone from disk; their
                    -- keys would never match a file clangd opens, so they would
                    -- be silently ignored and clangd would fall back to
                    -- heuristics. Drop them: a stale database degrades to "no
                    -- commands" instead of pretending it is usable.
                    if vim.fn.filereadable(file) == 1 then
                        commands[file] = {
                            workingDirectory = type(entry.directory) == "string" and entry.directory or binary_dir,
                            compilationCommand = argv or {},
                        }
                    end
                end
            end
            if next(commands) then
                return commands
            end
        end
    end

    local reply_dir = vim.fs.joinpath(binary_dir, ".cmake", "api", "v1", "reply")
    if vim.fn.isdirectory(reply_dir) == 0 then
        return nil
    end

    local index = read_json_file(newest_file(vim.fs.joinpath(reply_dir, "index-*.json")))
    local codemodel_ref = find_codemodel_ref(index)
    if type(codemodel_ref) ~= "table" or type(codemodel_ref.jsonFile) ~= "string" then
        return nil
    end

    local codemodel = read_json_file(vim.fs.joinpath(reply_dir, codemodel_ref.jsonFile))
    if not current_codemodel(codemodel) then
        return nil
    end

    local compilers, implicit = read_toolchains()
    compilers = compilers or {}
    implicit = implicit or {}

    local commands = {}
    for _, configuration in ipairs(codemodel.configurations) do
        if type(configuration) == "table" and type(configuration.targets) == "table" then
            for _, reference in ipairs(configuration.targets) do
                if type(reference) == "table" and type(reference.jsonFile) == "string" then
                    local target = read_json_file(vim.fs.joinpath(reply_dir, reference.jsonFile))
                    if type(target) == "table" then
                        collect_target_commands(target, compilers, implicit, commands)
                    end
                end
            end
        end
    end

    return next(commands) and commands or nil
end

-- ============================================================================
-- Target resolution
-- ============================================================================

--- Finds a built executable for `target`: first the artifact reported by the
--- File API, then a filesystem search inside the build directory.
---@param target? string
---@return string?
function M.find_target(target)
    if not target or target == "" then
        return nil
    end

    local known = M.target(target)
    if known then
        local artifact = known.artifact
        local build_type = settings().build_type
        if type(known.artifacts) == "table" and type(build_type) == "string" then
            artifact = known.artifacts[build_type] or artifact
        end
        if type(artifact) == "string" and vim.fn.filereadable(artifact) == 1 then
            return artifact
        end
    end

    local dir = M.binary_dir()
    if vim.fn.isdirectory(dir) == 0 then
        return nil
    end

    local candidates = { target, target .. ".exe", "lib" .. target .. ".so", "lib" .. target .. ".a" }
    local wanted = {}
    for _, candidate in ipairs(candidates) do
        wanted[candidate] = true
    end

    -- Breadth-first walk so a match in the build root wins over one nested
    -- deeper (e.g. `bin/`, `Debug/`, `CMakeFiles/...`).
    local queue = { dir }
    local level = 0
    while #queue > 0 and level < 8 do
        local next_queue = {}
        for _, current in ipairs(queue) do
            for name, kind in vim.fs.dir(current) do
                local full = vim.fs.joinpath(current, name)
                if (kind == "file" or kind == "link") and wanted[name] and vim.fn.filereadable(full) == 1 then
                    return full
                end
                if kind == "directory" then
                    next_queue[#next_queue + 1] = full
                end
            end
        end
        queue = next_queue
        level = level + 1
    end

    return nil
end

return M
