-- Resolve a profile independently of the active selection. The resulting
-- context is also used to construct CMake process specs.
local config = require("orchlaunch.config")
local presets = require("orchlaunch.presets")
local state = require("orchlaunch.state")

local M = {}

---@class OrchCMakeProfileContext
---@field profile OrchCMakeProfile
---@field source_dir string
---@field binary_dir string
---@field install_dir string?
---@field generator string?
---@field configuration string?
---@field toolchain OrchToolchain?
---@field toolchain_args string[]
---@field compilers table<string, string> Explicitly selected compiler commands (before CMake configure).
---@field architecture string? Requested architecture or compiler target triple.
---@field presets table<string, table>
---@field variables OrchResolveContext
---@field errors string[]
---@field environments table<string, OrchEnvironment>

local function preset_environment(preset, source, parent_env)
    local environment = preset and type(preset.environment) == "table" and preset.environment or {}
    local cache, resolving = {}, {}
    local function resolve(key)
        if cache[key] ~= nil then
            return cache[key]
        end
        if resolving[key] then
            return ""
        end
        local value = environment[key]
        if value == nil then
            return parent_env[key]
        end
        if value == vim.NIL then
            return ""
        end
        resolving[key] = true
        local expanded = presets.expand(tostring(value), {
            source_dir = source,
            source_parent_dir = vim.fs.dirname(source),
            source_dir_name = vim.fs.basename(source),
            file_dir = preset._file_dir or source,
            preset_name = preset.name,
            env = setmetatable({}, {
                __index = function(_, name)
                    return resolve(name)
                end,
            }),
            penv = parent_env,
        })
        resolving[key] = nil
        cache[key] = expanded
        return expanded
    end
    local out = {}
    for key in pairs(environment) do
        out[key] = resolve(key)
    end
    return out
end

local function preset_value(preset, value, source, environment)
    return presets.expand(value, {
        source_dir = source,
        source_parent_dir = vim.fs.dirname(source),
        source_dir_name = vim.fs.basename(source),
        file_dir = preset._file_dir or source,
        preset_name = preset.name,
        env = environment,
        penv = vim.fn.environ(),
    })
end

local function cache_value(cache, name)
    local value = cache[name]
    if type(value) == "table" then
        value = value.value
    end
    return type(value) == "string" and value or nil
end

--- Resolve a stored profile name, a draft profile, or the active profile.
--- Validation problems are exposed in `errors` for callers presenting profiles.
--- No profile selection, saved document, or target cache is modified.
---@param profile? string|OrchCMakeProfile
---@return OrchCMakeProfileContext
function M.resolve(profile)
    local active = profile == nil
    if type(profile) == "string" then
        local name = profile
        profile = assert(state.cmake_profile(name), "CMake profile not found: " .. name)
    end
    local settings = vim.deepcopy(profile or state.cmake_settings())
    local source = state.cmake_source_dir(settings)
    local errors, resolved = {}, {}
    local toolchain = state.toolchain(settings.toolchain)
    if settings.toolchain and settings.toolchain ~= "" and not toolchain then
        errors[#errors + 1] = "Unknown toolchain: " .. settings.toolchain
    end
    toolchain = vim.deepcopy(toolchain or state.toolchains().toolchains[1])

    local discovered
    for _, kind in ipairs(presets.kinds) do
        local name = settings[kind .. "_preset"]
        if name and name ~= "" then
            if not discovered then
                discovered = active and state.presets() or presets.discover(source)
            end
            local value, err = presets.resolve(discovered, kind, name)
            resolved[kind] = vim.deepcopy(value)
            if not value or err then
                errors[#errors + 1] = err or ("Unknown %s preset: %s"):format(kind, name)
            elseif presets.find(discovered, kind, name).hidden == true then
                errors[#errors + 1] = ("Hidden %s preset: %s"):format(kind, name)
            end
        end
    end
    local configure = resolved.configure
    local build = resolved.build
    local test = resolved.test
    for _, kind in ipairs({ "build", "test" }) do
        local preset = resolved[kind]
        if preset and (not configure or preset.configurePreset ~= configure.name) then
            errors[#errors + 1] = ("%s preset %s requires configure preset %s"):format(
                kind,
                preset.name,
                tostring(preset.configurePreset)
            )
        end
    end
    if build and test and build.configuration and test.configuration and build.configuration ~= test.configuration then
        errors[#errors + 1] = "Build and test presets select different configurations"
    end

    local cache = configure and (configure.cacheVariables or {}) or (settings.definitions or {})
    local build_type = cache_value(cache, "CMAKE_BUILD_TYPE") or (not configure and settings.build_type or nil)
    local configuration = (build and build.configuration)
        or (test and test.configuration)
        or build_type
        or settings.build_type
    local generator = configure and configure.generator or (not configure and settings.generator or nil)
    -- Explicit -D and generator arguments follow the structured configure
    -- settings in the command line. Reflect those overrides in the context.
    for index, arg in ipairs(settings.configure_args or {}) do
        local definition = arg:match("^-D(.+)$") or (arg == "-D" and settings.configure_args[index + 1])
        if definition then
            local value = definition:match("^CMAKE_BUILD_TYPE=(.*)$")
                or definition:match("^CMAKE_BUILD_TYPE:[^=]+=(.*)$")
            if
                value
                and not value:find("${", 1, true)
                and not (build and build.configuration)
                and not (test and test.configuration)
            then
                configuration = value
            end
        end
        local explicit_generator = arg:match("^-G(.+)$") or (arg == "-G" and settings.configure_args[index + 1])
        if explicit_generator and not explicit_generator:find("${", 1, true) then
            generator = explicit_generator
        end
    end
    local variables = {
        workspace = state.root(),
        orch_dir = state.orch_dir(),
        source_dir = source,
        build_type = configuration or "",
        toolchain = toolchain and toolchain.name or "",
        build_dir = "",
    }
    local base_environment =
        vim.tbl_extend("force", {}, toolchain and toolchain.environment or {}, settings.environment or {})
    local parent_env =
        vim.tbl_extend("force", vim.fn.environ(), config.resolve_environment(base_environment, variables))
    local configure_env = preset_environment(configure, source, parent_env)
    local expanded_env = vim.tbl_extend("force", {}, parent_env, configure_env)
    local binary
    if configure and type(configure.binaryDir) == "string" and configure.binaryDir ~= "" then
        binary = preset_value(configure, configure.binaryDir, source, expanded_env)
        if not config.is_absolute(binary) then
            binary = vim.fs.joinpath(source, binary)
        end
        binary = vim.fs.normalize(binary)
    elseif settings.build_dir and settings.build_dir ~= "" then
        binary = config.resolve_path(settings.build_dir, variables)
    else
        binary = vim.fs.joinpath(source, "build")
    end
    variables.build_dir = binary

    local function environment(kind)
        local base = config.resolve_environment(base_environment, variables)
        local parent = vim.tbl_extend("force", vim.fn.environ(), base)
        local preset = resolved[kind]
        if kind ~= "configure" and (not preset or preset.inheritConfigureEnvironment ~= false) then
            base = vim.tbl_extend("force", base, preset_environment(configure, source, parent))
        end
        parent = vim.tbl_extend("force", parent, base)
        return config.resolve_environment(
            vim.tbl_extend("force", base, preset_environment(preset, source, parent)),
            variables
        )
    end

    local environments = {
        configure = environment("configure"),
        build = environment("build"),
        test = environment("test"),
    }
    for kind, preset in pairs(resolved) do
        if preset.condition ~= nil then
            local env = vim.tbl_extend("force", vim.fn.environ(), environments[kind] or environments.configure)
            local allowed = presets.condition(preset.condition, {
                source_dir = source,
                source_parent_dir = vim.fs.dirname(source),
                source_dir_name = vim.fs.basename(source),
                file_dir = preset._file_dir or source,
                preset_name = preset.name,
                env = env,
                penv = vim.fn.environ(),
            })
            if allowed ~= true then
                errors[#errors + 1] = ("Condition excludes %s preset: %s"):format(kind, preset.name)
            end
        end
    end

    local toolchain_args = presets.toolchain_args(configure, toolchain, function(value)
        return config.resolve_tool(value, variables)
    end, function(value)
        return config.resolve_path(value, variables)
    end)
    -- Collect the requested compiler/architecture definitions in command-line
    -- precedence order. A toolchain file can still choose its own compilers;
    -- these fields describe inputs, not the result of CMake compiler detection.
    local definitions = {}
    local function collect_args(args)
        for index, arg in ipairs(args) do
            local definition = arg:match("^-D(.+)$") or (arg == "-D" and args[index + 1])
            if definition then
                local key, value = definition:match("^([^:=]+)[^=]*=(.*)$")
                if key then
                    definitions[key] = value
                end
            end
        end
    end
    collect_args(toolchain_args)
    for key in pairs(cache) do
        local value = cache_value(cache, key)
        if value then
            if configure then
                local env = vim.tbl_extend("force", vim.fn.environ(), environments.configure)
                value = preset_value(configure, value, source, env)
            end
            definitions[key] = value
        end
    end
    collect_args(config.resolve_list(settings.configure_args, variables))
    local architecture = configure and configure.architecture
    if type(architecture) == "table" then
        architecture = architecture.value
    end
    if type(architecture) ~= "string" then
        architecture = definitions.CMAKE_SYSTEM_PROCESSOR
            or definitions.CMAKE_CXX_COMPILER_TARGET
            or definitions.CMAKE_C_COMPILER_TARGET
    end

    return {
        profile = settings,
        source_dir = source,
        binary_dir = binary,
        install_dir = config.resolve_path(settings.install_dir, variables),
        generator = generator,
        configuration = configuration,
        toolchain = toolchain,
        toolchain_args = toolchain_args,
        compilers = { C = definitions.CMAKE_C_COMPILER, CXX = definitions.CMAKE_CXX_COMPILER },
        architecture = architecture,
        presets = resolved,
        variables = variables,
        errors = errors,
        environments = environments,
    }
end

return M
