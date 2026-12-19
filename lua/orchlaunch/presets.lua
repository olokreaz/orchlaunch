-- OrchLaunch — CMakePresets discovery and resolution.
--
-- Reads `CMakePresets.json` and `CMakeUserPresets.json`, follows `include`
-- directives and resolves preset inheritance. This module is pure data: it
-- never launches processes nor touches the UI. It knows how to turn a CMake
-- configure preset into the compiler definitions needed to apply the project
-- toolchain when the preset does not select one itself.

local config = require("orchlaunch.config")

local M = {}

-- ============================================================================
-- Constants
-- ============================================================================

--- Preset kinds, mapped to their JSON keys (`<kind>Presets`).
---@type string[]
M.kinds = { "configure", "build", "test", "package", "workflow" }

local FILES = { "CMakePresets.json", "CMakeUserPresets.json" }

-- ============================================================================
-- JSON I/O
-- ============================================================================

---@param path string
---@return table?
local function read_json(path)
    if vim.fn.filereadable(path) == 0 then
        return nil
    end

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

-- ============================================================================
-- Macro expansion
-- ============================================================================

---@return string
local function host_system_name()
    local uname = vim.uv and vim.uv.os_uname and vim.uv.os_uname() or {}
    return uname.sysname or "Linux"
end

---@return string
local function path_list_sep()
    return package.config:sub(1, 1) == "\\" and ";" or ":"
end

--- Expands CMake preset macros in a string.
---
--- Supported: `$env{VAR}`, `$penv{VAR}`, `${sourceDir}`,
--- `${sourceParentDir}`, `${sourceDirName}`, `${fileDir}`, `${presetName}`,
--- `${hostSystemName}`, `${pathListSep}`, `${dollar}`.
---@param value any
---@param ctx table
---@return any
local function expand(value, ctx)
    if type(value) ~= "string" then
        return value
    end

    local env = ctx.env or {}
    local penv = ctx.penv or env
    local map = {
        sourceDir = ctx.source_dir,
        sourceParentDir = ctx.source_parent_dir,
        sourceDirName = ctx.source_dir_name,
        fileDir = ctx.file_dir,
        presetName = ctx.preset_name,
        hostSystemName = ctx.host_system_name or host_system_name(),
        pathListSep = path_list_sep(),
        dollar = "$",
    }

    map.generator = ctx.generator
    return (
        value:gsub("%$([%w_]*){([^}]+)}", function(namespace, name)
            if namespace == "env" then
                return env[name] or ""
            end
            if namespace == "penv" then
                return penv[name] or ""
            end
            if namespace == "" and map[name] ~= nil then
                return map[name]
            end
            return "$" .. namespace .. "{" .. name .. "}"
        end)
    )
end

---@param value any
---@param ctx table
---@return any
function M.expand(value, ctx)
    return expand(value, ctx)
end

-- ============================================================================
-- Discovery
-- ============================================================================

---@param list table[]?
---@param preset table
---@return table[]
local function canonical(path)
    return vim.uv.fs_realpath(path) or vim.fs.normalize(path)
end

local minimum_version = { configure = 1, build = 2, test = 2, package = 6, workflow = 6 }

local function diagnostic(result, path, message)
    result.errors[#result.errors + 1] = { file = path, message = message }
end

local function include_path(value, source, file, version)
    if type(value) ~= "string" or value == "" then
        return nil, "include must be a non-empty string"
    end
    if version < 4 then
        return nil, "include requires preset version 4"
    end
    if value:find("%$[%w_]*{") then
        if version < 7 or value:find("%$env{") or value:find("%${presetName}") then
            return nil, "Unsupported include macro"
        end
        if version < 9 and value:gsub("%$penv{[^}]+}", ""):find("%$[%w_]*{") then
            return nil, "Include macro requires preset version 9"
        end
        local ctx = {
            source_dir = source,
            source_parent_dir = vim.fs.dirname(source),
            source_dir_name = vim.fs.basename(source),
            file_dir = vim.fs.dirname(file),
            penv = vim.fn.environ(),
        }
        value = expand(value, ctx)
        if value:find("%$[%w_]*{") then
            return nil, "Unresolved include macro"
        end
    end
    return canonical(config.is_absolute(value) and value or vim.fs.joinpath(vim.fs.dirname(file), value))
end

--- Collect all documents, preserving raw contents and include relationships.
--- An optional overlay is used by the staged editor and never writes to disk.
local function collect_file(path, result, stack, overlay, required)
    path = canonical(path)
    if stack[path] then
        diagnostic(result, path, "Include cycle")
        return
    end
    if result.documents[path] then
        return
    end
    local data = overlay[path] or read_json(path)
    if not data then
        if required or vim.uv.fs_stat(path) then
            diagnostic(result, path, "Cannot read preset document")
        end
        return
    end
    if vim.islist(data) and next(data) then
        diagnostic(result, path, "Preset document must be an object")
        return
    end
    local version = data.version
    if type(version) ~= "number" or version < 1 or version ~= math.floor(version) then
        diagnostic(result, path, "Invalid preset version")
        version = 1
    end
    local document = { path = path, data = vim.deepcopy(data), version = version, includes = {} }
    result.documents[path] = document
    result.sources[#result.sources + 1] = path
    result.version = math.max(result.version or 0, version)
    stack[path] = true
    local includes = data.include or {}
    if type(includes) ~= "table" or (next(includes) and not vim.islist(includes)) then
        diagnostic(result, path, "include must be an array")
        includes = {}
    end
    if path == result.user_file and (overlay[result.project_file] or vim.uv.fs_stat(result.project_file)) then
        document.includes[#document.includes + 1] = result.project_file
        collect_file(result.project_file, result, stack, overlay, true)
    end
    for _, included in ipairs(includes) do
        local target, err = include_path(included, result.root, path, version)
        if not target then
            diagnostic(result, path, err)
        else
            document.includes[#document.includes + 1] = target
            collect_file(target, result, stack, overlay, true)
        end
    end
    for _, kind in ipairs(M.kinds) do
        local list = data[kind .. "Presets"]
        if list ~= nil then
            if version < minimum_version[kind] then
                diagnostic(result, path, kind .. " presets require version " .. minimum_version[kind])
            end
            if type(list) ~= "table" or (next(list) and not vim.islist(list)) then
                diagnostic(result, path, kind .. "Presets must be an array")
            else
                for index, raw in ipairs(list) do
                    if type(raw) ~= "table" or type(raw.name) ~= "string" or raw.name == "" then
                        diagnostic(result, path, "Invalid " .. kind .. " preset at index " .. index)
                    else
                        local preset = vim.deepcopy(raw)
                        preset._file_dir, preset._file_path, preset._version, preset._index =
                            vim.fs.dirname(path), path, version, index
                        if M.find(result, kind, preset.name) then
                            diagnostic(result, path, "Duplicate " .. kind .. " preset: " .. preset.name)
                        end
                        result[kind][#result[kind] + 1] = preset
                    end
                end
            end
        end
    end
    stack[path] = nil
end

function M.discover(root, overlay)
    root = canonical(root)
    local result = {
        root = root,
        version = nil,
        sources = {},
        documents = {},
        errors = {},
        configure = {},
        build = {},
        test = {},
        package = {},
        workflow = {},
    }
    result.project_file = canonical(vim.fs.joinpath(root, FILES[1]))
    result.user_file = canonical(vim.fs.joinpath(root, FILES[2]))
    collect_file(result.project_file, result, {}, overlay or {}, false)
    collect_file(result.user_file, result, {}, overlay or {}, false)
    -- The project file cannot reach the user file, even through an include.
    if M.reachable(result, result.project_file, result.user_file) then
        diagnostic(result, result.project_file, "CMakePresets.json must not include CMakeUserPresets.json")
    end
    return result
end

function M.reachable(result, from, to, seen)
    if from == to then
        return true
    end
    seen = seen or {}
    if seen[from] then
        return false
    end
    seen[from] = true
    local document = result.documents and result.documents[from]
    for _, included in ipairs(document and document.includes or {}) do
        if M.reachable(result, included, to, seen) then
            return true
        end
    end
    return false
end

--- True when no preset source file was found.
---@param presets OrchCMakePresets
---@return boolean
function M.empty(presets)
    return #presets.sources == 0
end

-- ============================================================================
-- Accessors
-- ============================================================================

--- All presets of a kind, including hidden ones.
---@param presets OrchCMakePresets
---@param kind string
---@return OrchCMakePreset[]
function M.list(presets, kind)
    return presets[kind] or {}
end

--- Evaluates a CMake preset `condition` expression.
---
--- Supports the Boolean subset (`const`, `not`, `and`, `or`) and the common
--- comparison operators (`equals`, `in`, `matches`) with `$env{}`/`$penv{}`
--- expansion. Returns nil for an unsupported expression, so callers can choose
--- to exclude the preset instead of showing a preset that may not be valid.
---@param condition any
---@param ctx? table
---@return boolean?
function M.condition(condition, ctx)
    if condition == nil or condition == vim.NIL then
        return true
    end

    ctx = ctx or {}
    local env = ctx.env or vim.fn.environ()
    local expand_ctx = {
        env = env,
        penv = ctx.penv or env,
        source_dir = ctx.source_dir,
        source_parent_dir = ctx.source_parent_dir,
        source_dir_name = ctx.source_dir_name,
        file_dir = ctx.file_dir,
        preset_name = ctx.preset_name,
        generator = ctx.generator,
    }

    local function string_value(value)
        if type(value) == "string" then
            return expand(value, expand_ctx)
        end
        return value
    end

    local function as_bool(value)
        value = string_value(value)
        if type(value) == "boolean" then
            return value
        end
        if type(value) == "number" then
            return value ~= 0
        end
        if type(value) == "string" then
            return value ~= "" and value ~= "0" and value:lower() ~= "false"
        end
        return nil
    end

    local evaluate
    evaluate = function(node)
        if node == nil or node == vim.NIL then
            return nil
        end
        if type(node) ~= "table" then
            return as_bool(node)
        end

        if node.type then
            local kind = node.type
            if kind == "const" then
                if type(node.value) == "boolean" then
                    return node.value
                end
                return nil
            end
            if kind == "equals" or kind == "notEquals" then
                if type(node.lhs) ~= "string" or type(node.rhs) ~= "string" then
                    return nil
                end
                local equal = string_value(node.lhs) == string_value(node.rhs)
                if kind == "notEquals" then
                    return not equal
                end
                return equal
            elseif kind == "inList" or kind == "notInList" then
                if type(node.string) ~= "string" or type(node.list) ~= "table" then
                    return nil
                end
                local found = false
                for _, value in ipairs(node.list) do
                    if string_value(value) == string_value(node.string) then
                        found = true
                        break
                    end
                end
                if kind == "notInList" then
                    return not found
                end
                return found
            elseif kind == "matches" or kind == "notMatches" then
                if type(node.string) ~= "string" or type(node.regex) ~= "string" then
                    return nil
                end
                local ok, regex = pcall(vim.regex, "\\v" .. string_value(node.regex))
                if not ok then
                    return nil
                end
                local matched = regex:match_str(string_value(node.string)) ~= nil
                if kind == "notMatches" then
                    return not matched
                end
                return matched
            elseif kind == "not" then
                local value = evaluate(node.condition)
                if value ~= nil then
                    return not value
                end
                return nil
            elseif kind == "allOf" or kind == "anyOf" then
                if type(node.conditions) ~= "table" then
                    return nil
                end
                for _, child in ipairs(node.conditions) do
                    local value = evaluate(child)
                    if value == nil then
                        return nil
                    end
                    if kind == "allOf" and not value then
                        return false
                    end
                    if kind == "anyOf" and value then
                        return true
                    end
                end
                return kind == "allOf"
            end
            return nil
        end
        local op, arg = next(node)
        if op == "const" then
            return as_bool(arg)
        elseif op == "not" then
            local value = evaluate(arg)
            if value == nil then
                return nil
            end
            return not value
        elseif op == "and" or op == "or" then
            if type(arg) ~= "table" then
                return nil
            end
            local saw_unknown = false
            for _, item in ipairs(arg) do
                local value = evaluate(item)
                if op == "and" and value == false then
                    return false
                end
                if op == "or" and value == true then
                    return true
                end
                if value == nil then
                    saw_unknown = true
                end
            end
            if saw_unknown then
                return nil
            end
            return op == "and"
        elseif op == "equals" then
            if type(arg) ~= "table" or #arg ~= 2 then
                return nil
            end
            return tostring(string_value(arg[1])) == tostring(string_value(arg[2]))
        elseif op == "in" then
            if type(arg) ~= "table" or #arg ~= 2 or type(arg[2]) ~= "table" then
                return nil
            end
            local needle = tostring(string_value(arg[1]))
            for _, item in ipairs(arg[2]) do
                if tostring(string_value(item)) == needle then
                    return true
                end
            end
            return false
        elseif op == "matches" then
            if type(arg) ~= "table" or #arg ~= 2 then
                return nil
            end
            local value = tostring(string_value(arg[1]))
            local pattern = tostring(string_value(arg[2]))
            local ok, matched = pcall(string.match, value, pattern)
            return ok and matched ~= nil
        end

        return nil
    end

    return evaluate(condition)
end

--- Only the presets a user may select (hidden or false-condition presets are
--- excluded).
---@param presets OrchCMakePresets
---@param kind string
---@param ctx? table
---@return OrchCMakePreset[]
function M.visible(presets, kind, ctx)
    local out = {}
    for _, preset in ipairs(presets[kind] or {}) do
        local resolved = M.resolve(presets, kind, preset.name)
        if resolved and preset.hidden ~= true then
            local source = (ctx and ctx.source_dir) or presets.root
            local preset_ctx = vim.tbl_extend("force", {
                source_dir = source,
                source_parent_dir = source and vim.fs.dirname(source),
                source_dir_name = source and vim.fs.basename(source),
            }, ctx or {})
            preset_ctx.preset_name = preset.name
            preset_ctx.file_dir = M.file_dir(resolved, "condition")
            local env = vim.tbl_extend("force", vim.fn.environ(), preset_ctx.env or {})
            local environment, err = M.environment(resolved, preset_ctx.source_dir, env)
            preset_ctx.env = vim.tbl_extend("force", env, environment)
            if not err and M.condition(resolved.condition, preset_ctx) == true then
                out[#out + 1] = preset
            end
        end
    end
    return out
end

---@param presets OrchCMakePresets
---@param kind string
---@param name string
---@return OrchCMakePreset?
function M.find(presets, kind, name)
    for _, preset in ipairs(presets[kind] or {}) do
        if preset.name == name then
            return preset
        end
    end
    return nil
end

-- ============================================================================
-- Inheritance resolution
-- ============================================================================

local DICT_FIELDS = { cacheVariables = true, environment = true }
local PRIVATE = { name = true, hidden = true, inherits = true, description = true, displayName = true }

local function merge_values(base, values)
    for key, value in pairs(values) do
        if key:sub(1, 1) ~= "_" and key ~= "inherits" then
            if DICT_FIELDS[key] and type(value) == "table" then
                base[key] = vim.tbl_extend("force", type(base[key]) == "table" and base[key] or {}, vim.deepcopy(value))
            elseif
                type(value) == "table"
                and not vim.islist(value)
                and type(base[key]) == "table"
                and not vim.islist(base[key])
            then
                base[key] = vim.tbl_deep_extend("force", base[key], vim.deepcopy(value))
            else
                base[key] = vim.deepcopy(value)
            end
        end
    end
end

local function merge_parent(result, parent)
    local inherited = vim.deepcopy(parent)
    for key in pairs(PRIVATE) do
        inherited[key] = nil
    end
    if inherited.condition == vim.NIL then
        inherited.condition = nil
    end
    merge_values(result, inherited)
    for field, origin in pairs(parent._origins or {}) do
        if not PRIVATE[field] and inherited[field] ~= nil then
            result._origins[field] = origin
        end
        local top = field:match("^([^%.]+)%.")
        if top and inherited[top] ~= nil then
            result._origins[field] = origin
        end
    end
end

local function resolve_one(document, name, map, cache, stack)
    if cache[name] then
        return cache[name]
    end
    if stack[name] then
        return nil, ("preset inheritance cycle at %q"):format(name)
    end
    local preset = map[name]
    if preset == nil then
        return nil, "Unknown inherited preset: " .. name
    end
    if preset == false then
        return nil, "Duplicate preset: " .. name
    end
    stack[name] = true
    local inherits = preset.inherits or {}
    if type(inherits) == "string" then
        inherits = { inherits }
    end
    if type(inherits) ~= "table" or (next(inherits) and not vim.islist(inherits)) then
        return nil, "Invalid inherits for " .. name
    end
    local result = { _origins = {} }
    -- Earlier parents win, so merge the parents in reverse order.
    for index = #inherits, 1, -1 do
        local parent = inherits[index]
        if type(parent) ~= "string" then
            return nil, "Invalid inherited preset name"
        end
        local raw = map[parent]
        if
            raw
            and raw._file_path
            and preset._file_path
            and not M.reachable(document, preset._file_path, raw._file_path)
        then
            return nil, ("%s cannot inherit %s from an unreachable file"):format(name, parent)
        end
        local inherited, err = resolve_one(document, parent, map, cache, stack)
        if not inherited then
            return nil, err
        end
        merge_parent(result, inherited)
    end
    merge_values(result, preset)
    local origin = { file = preset._file_path, dir = preset._file_dir, version = preset._version, preset = name }
    for key, value in pairs(preset) do
        if key:sub(1, 1) ~= "_" then
            result._origins[key] = origin
            if DICT_FIELDS[key] and type(value) == "table" then
                for member in pairs(value) do
                    result._origins[key .. "." .. member] = origin
                end
            end
        end
    end
    result._file_dir, result._file_path, result._version, result._index =
        preset._file_dir, preset._file_path, preset._version, preset._index
    stack[name] = nil
    cache[name] = result
    return result
end

function M.resolve(document, kind, name)
    local map = {}
    for _, preset in ipairs(document[kind] or {}) do
        if preset.name then
            if map[preset.name] ~= nil then
                map[preset.name] = false
            else
                map[preset.name] = preset
            end
        end
    end
    if map[name] == nil then
        return nil, "Unknown " .. kind .. " preset: " .. tostring(name)
    end
    return resolve_one(document, name, map, {}, {})
end

--- Before version 12 fileDir belongs to the selected preset; in version 12+
--- it belongs to the file defining the field containing the macro.
function M.file_dir(preset, field)
    local origin = preset and preset._origins and preset._origins[field]
    if origin and origin.version and origin.version >= 12 then
        return origin.dir
    end
    return preset and preset._file_dir
end

function M.environment(preset, source, parent_env)
    local environment = preset and type(preset.environment) == "table" and preset.environment or {}
    local values, visiting, err = {}, {}, nil
    local function resolve(key)
        if values[key] ~= nil then
            return values[key]
        end
        if visiting[key] then
            err = "Preset environment cycle at " .. key
            return ""
        end
        local value = environment[key]
        if value == nil then
            return parent_env[key]
        end
        if value == vim.NIL then
            values[key] = ""
            return ""
        end
        visiting[key] = true
        local expanded = expand(tostring(value), {
            source_dir = source,
            source_parent_dir = source and vim.fs.dirname(source),
            source_dir_name = source and vim.fs.basename(source),
            file_dir = M.file_dir(preset, "environment." .. key) or source,
            preset_name = preset.name,
            env = setmetatable({}, {
                __index = function(_, name)
                    return resolve(name)
                end,
            }),
            penv = parent_env,
        })
        visiting[key] = nil
        values[key] = expanded
        return expanded
    end
    for key in pairs(environment) do
        resolve(key)
    end
    return values, err
end

--- Validate references across all kinds, including hidden templates. Actual
--- CMake parsing remains the final authority for version-specific fields.
function M.validate(document)
    local errors = vim.deepcopy(document.errors or {})
    local function add(preset, message)
        errors[#errors + 1] = { file = preset._file_path, message = message }
    end
    local function reference(preset, kind, name)
        if type(name) ~= "string" or name == "" then
            add(preset, "Missing " .. kind .. " preset reference in " .. preset.name)
            return nil
        end
        local target, err = M.resolve(document, kind, name)
        if not target then
            add(preset, err)
            return nil
        end
        if
            preset._file_path
            and target._file_path
            and not M.reachable(document, preset._file_path, target._file_path)
        then
            add(preset, "Unreachable " .. kind .. " preset " .. name)
            return nil
        end
        if target.hidden then
            add(preset, "Cannot execute hidden preset " .. name)
            return nil
        end
        return target
    end
    for _, kind in ipairs(M.kinds) do
        for _, preset in ipairs(document[kind]) do
            local resolved, err = M.resolve(document, kind, preset.name)
            if not resolved then
                add(preset, err)
            elseif not preset.hidden then
                if kind == "build" or kind == "test" or kind == "package" then
                    reference(preset, "configure", resolved.configurePreset)
                elseif kind == "workflow" then
                    local steps = resolved.steps
                    if type(steps) ~= "table" or #steps == 0 then
                        add(preset, "Workflow requires steps")
                    else
                        local configure
                        for index, step in ipairs(steps) do
                            if
                                type(step) ~= "table"
                                or (index == 1 and step.type ~= "configure")
                                or (index > 1 and not vim.tbl_contains({ "build", "test", "package" }, step.type))
                            then
                                add(preset, "Invalid workflow step " .. index)
                            else
                                local target = reference(preset, step.type, step.name)
                                if target then
                                    if index == 1 then
                                        configure = target.name
                                    elseif target.configurePreset ~= configure then
                                        add(preset, "Workflow step uses a different configure preset")
                                    end
                                end
                            end
                        end
                    end
                end
                local _, env_error = M.environment(resolved, document.root, vim.fn.environ())
                if env_error then
                    add(preset, env_error)
                end
            end
        end
    end
    return errors
end

-- ============================================================================
-- Toolchain injection
-- ============================================================================

--- True when a resolved configure preset already selects a compiler or a
--- toolchain file, in which case the project toolchain must not be forced.
---@param resolved table?
---@return boolean
function M.has_compilers(resolved)
    if not resolved then
        return false
    end

    if resolved.toolchainFile and resolved.toolchainFile ~= "" then
        return true
    end

    local cache = resolved.cacheVariables or {}
    return cache.CMAKE_C_COMPILER ~= nil or cache.CMAKE_CXX_COMPILER ~= nil or cache.CMAKE_TOOLCHAIN_FILE ~= nil
end

local MSVC_TARGET = "x86_64-pc-windows-msvc"

--- Builds the `-DCMAKE_*` arguments that apply `toolchain` to a preset that
--- does not define compilers of its own.
---
--- - every type: `-DCMAKE_C_COMPILER` / `-DCMAKE_CXX_COMPILER`;
--- - `unix`: `-DCMAKE_SYSROOT` when `sysroot` is set (cross build);
--- - `msvc`: a Windows target driven by clang-cl/lld-link on any host. With
---   `sdk` (a Windows SDK + CRT root, e.g. `xwin splat` output) the include and
---   library search paths are passed as `/imsvc` and `/libpath:` flags.
---@param resolved table?
---@param toolchain OrchToolchain?
---@param resolve_tool? fun(value: string): string
---@param resolve_path? fun(value: string): string
---@return string[]
function M.toolchain_args(resolved, toolchain, resolve_tool, resolve_path)
    if not toolchain or M.has_compilers(resolved) then
        return {}
    end

    local resolve = resolve_tool or function(value)
        return value
    end
    local resolve_dir = resolve_path or function(value)
        return value
    end

    local args = {}
    if toolchain.c and toolchain.c ~= "" then
        args[#args + 1] = "-DCMAKE_C_COMPILER=" .. resolve(toolchain.c)
    end
    if toolchain.cxx and toolchain.cxx ~= "" then
        args[#args + 1] = "-DCMAKE_CXX_COMPILER=" .. resolve(toolchain.cxx)
    end

    if toolchain.type == "unix" and toolchain.sysroot and toolchain.sysroot ~= "" then
        args[#args + 1] = "-DCMAKE_SYSROOT=" .. resolve_dir(toolchain.sysroot)
    end

    if toolchain.type == "msvc" then
        for _, arg in ipairs(M.msvc_args(toolchain, resolve, resolve_dir)) do
            args[#args + 1] = arg
        end
    end

    return args
end

--- Arguments for an `msvc` toolchain: Windows target, LLVM tools and, when
--- `sdk` is set, the Windows SDK/CRT search paths.
---@param toolchain OrchToolchain
---@param resolve fun(value: string): string
---@param resolve_dir fun(value: string): string
---@return string[]
function M.msvc_args(toolchain, resolve, resolve_dir)
    local target = (toolchain.target and toolchain.target ~= "") and toolchain.target or MSVC_TARGET
    local args = {
        "-DCMAKE_SYSTEM_NAME=Windows",
        "-DCMAKE_C_COMPILER_TARGET=" .. target,
        "-DCMAKE_CXX_COMPILER_TARGET=" .. target,
        "-DCMAKE_LINKER=" .. resolve("lld-link"),
        "-DCMAKE_AR=" .. resolve("llvm-lib"),
        "-DCMAKE_RC_COMPILER=" .. resolve("llvm-rc"),
    }

    if toolchain.sdk and toolchain.sdk ~= "" then
        local root = resolve_dir(toolchain.sdk)
        local includes = {
            root .. "/crt/include",
            root .. "/sdk/include/ucrt",
            root .. "/sdk/include/um",
            root .. "/sdk/include/shared",
        }
        local libs = {
            root .. "/crt/lib/x86_64",
            root .. "/sdk/lib/ucrt/x86_64",
            root .. "/sdk/lib/um/x86_64",
        }
        local inc, lib = {}, {}
        for _, dir in ipairs(includes) do
            inc[#inc + 1] = "/imsvc " .. dir
        end
        for _, dir in ipairs(libs) do
            lib[#lib + 1] = "/libpath:" .. dir
        end
        local inc_flags = table.concat(inc, " ")
        local lib_flags = table.concat(lib, " ")
        args[#args + 1] = "-DCMAKE_C_FLAGS=" .. inc_flags
        args[#args + 1] = "-DCMAKE_CXX_FLAGS=" .. inc_flags
        args[#args + 1] = "-DCMAKE_EXE_LINKER_FLAGS=" .. lib_flags
        args[#args + 1] = "-DCMAKE_SHARED_LINKER_FLAGS=" .. lib_flags
        args[#args + 1] = "-DCMAKE_MODULE_LINKER_FLAGS=" .. lib_flags
    end

    return args
end

return M
