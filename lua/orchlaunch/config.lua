-- OrchLaunch — JSON I/O, serialization and object factories.
--
-- This module owns everything related to turning Lua data into JSON and back,
-- plus the canonical factories used to build configuration objects. It is
-- deliberately free of any UI or process logic.

local M = {}

-- ============================================================================
-- JSON backend
-- ============================================================================

-- Serialization is built on Neovim's built-in `vim.json`: `load` decodes files
-- and `stringify` produces deterministic, pretty-printed JSON. No external
-- parser is required.

-- ============================================================================
-- Serialization helpers
-- ============================================================================

--- Lua reserved words that cannot be used as bare keys in a Lua literal.
local KEYWORDS = {
    ["and"] = true, ["break"] = true, ["do"] = true, ["else"] = true,
    ["elseif"] = true, ["end"] = true, ["false"] = true, ["for"] = true,
    ["function"] = true, ["goto"] = true, ["if"] = true, ["in"] = true,
    ["local"] = true, ["nil"] = true, ["not"] = true, ["or"] = true,
    ["repeat"] = true, ["return"] = true, ["then"] = true, ["true"] = true,
    ["until"] = true, ["while"] = true,
}

--- @param value string
--- @return string
local function encode_string(value)
    local out = value
        :gsub("\\", "\\\\")
        :gsub('"', '\\"')
        :gsub("\b", "\\b")
        :gsub("\f", "\\f")
        :gsub("\n", "\\n")
        :gsub("\r", "\\r")
        :gsub("\t", "\\t")

    return '"' .. out .. '"'
end

--- True when `value` is a sequence (array) with no holes.
---@param value table
---@return boolean
local function is_array(value)
    if type(value) ~= "table" then
        return false
    end

    local count = 0
    for key in pairs(value) do
        if type(key) ~= "number" then
            return false
        end
        count = count + 1
    end

    if count == 0 then
        return false
    end

    for index = 1, count do
        if value[index] == nil then
            return false
        end
    end

    return true
end

--- Object keys whose value is a list in the file formats (see `schemas/`).
--- Lua cannot tell an empty list from an empty map, so an empty table under one
--- of these keys is written as `[]`; any other empty table stays `{}`. Both
--- decode back to the same empty table, so old files that contain `{}` keep
--- loading. `tests/schema_check.lua` keeps this set in sync with the schemas.
M.LIST_KEYS = {
    args = true,
    argv = true,
    build_args = true,
    configurations = true,
    configure_args = true,
    install_args = true,
    profiles = true,
    toolchains = true,
    tools = true,
}

--- Encodes a value as pretty-printed JSON with sorted object keys.
---
--- Object keys are sorted so output is deterministic and diffs stay small;
--- array order is preserved. An empty table encodes as `[]` under a key listed
--- in `M.LIST_KEYS` and as `{}` otherwise. Scalar escaping is delegated to
--- `vim.json.encode`.
---@param value any
---@param indent string
---@param key? string Key under which `value` is stored in its parent object.
---@return string
local function encode_json(value, indent, key)
    if type(value) ~= "table" then
        return vim.json.encode(value)
    end

    if next(value) == nil then
        return (key ~= nil and M.LIST_KEYS[key]) and "[]" or "{}"
    end

    local inner = indent .. "  "

    if is_array(value) then
        local items = {}
        for _, item in ipairs(value) do
            items[#items + 1] = inner .. encode_json(item, inner)
        end
        return "[\n" .. table.concat(items, ",\n") .. "\n" .. indent .. "]"
    end

    local keys = {}
    for key in pairs(value) do
        keys[#keys + 1] = key
    end
    table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
    end)

    local fields = {}
    for _, key in ipairs(keys) do
        fields[#fields + 1] = inner .. vim.json.encode(tostring(key)) .. ": " .. encode_json(value[key], inner, tostring(key))
    end
    return "{\n" .. table.concat(fields, ",\n") .. "\n" .. indent .. "}"
end

-- ============================================================================
-- Public JSON API
-- ============================================================================

--- Parses a JSON file. Missing (or blank) files yield an empty table.
---@param path string
---@return table? data
---@return string? error
function M.load(path)
    if vim.fn.filereadable(path) == 0 then
        return {}
    end

    local file, open_err = io.open(path, "r")
    if not file then
        return nil, ("cannot open %s: %s"):format(path, open_err or "unknown error")
    end
    local content, read_err = file:read("*a")
    file:close()
    if content == nil then
        return nil, ("cannot read %s: %s"):format(path, read_err or "unknown error")
    end

    if content:match("^%s*$") then
        return {}
    end

    local ok, data = pcall(vim.json.decode, content)
    if not ok then
        return nil, ("failed to parse %s: %s"):format(path, tostring(data))
    end

    if type(data) ~= "table" then
        return nil, ("%s must contain a JSON object"):format(path)
    end
    if vim.islist(data) and #data > 0 then
        return nil, ("%s must contain a JSON object, not a list"):format(path)
    end

    return data
end

--- Serializes a Lua table into pretty-printed JSON.
---@param data table
---@return string
function M.stringify(data)
    return encode_json(data, "") .. "\n"
end

--- Adds the `$schema` reference (option `write_schema_ref`) to a document
--- destined for one of the OrchLaunch files. Returns `data` untouched when the
--- option is off, the file is not one of ours, or the key already exists.
---@param path string
---@param data any
---@return any
function M.with_schema_ref(path, data)
    local ok, options = pcall(require, "orchlaunch.options")
    if not ok or not options.get().write_schema_ref or type(data) ~= "table" or data["$schema"] ~= nil then
        return data
    end
    local key = vim.fs.basename(path):gsub("%.json$", "")
    local url = require("orchlaunch.schemas").github_urls()[key]
    if not url then
        return data
    end
    return vim.tbl_extend("force", {}, data, { ["$schema"] = url })
end

--- Writes a Lua table atomically to a JSON file.
---
--- The document is written to a sibling temporary file and renamed over the
--- destination, so a crash or a full disk cannot truncate the existing file.
---@param path string
---@param data table
---@return boolean ok
---@return string? error
function M.save(path, data)
    data = M.with_schema_ref(path, data)
    local parent = vim.fs.dirname(path)
    if parent and parent ~= "" and vim.fn.isdirectory(parent) == 0 then
        vim.fn.mkdir(parent, "p")
        if vim.fn.isdirectory(parent) == 0 then
            return false, ("cannot create directory %s"):format(parent)
        end
    end

    local tmp = ("%s.tmp.%d.%d"):format(path, vim.fn.getpid(), vim.uv.hrtime())
    local file, open_err = io.open(tmp, "wb")
    if not file then
        return false, ("cannot write %s: %s"):format(path, open_err or "unknown error")
    end

    local write_ok, write_err = file:write(M.stringify(data))
    local flush_ok, flush_err = file:flush()
    local close_ok, close_err = file:close()
    if not (write_ok and flush_ok and close_ok) then
        os.remove(tmp)
        return false,
            ("cannot write %s: %s"):format(path, write_err or flush_err or close_err or "unknown error")
    end

    local renamed, rename_err = vim.uv.fs_rename(tmp, path)
    if not renamed then
        -- Windows cannot replace an existing file with rename. The fallback is
        -- not atomic, but it is still better than leaving the destination
        -- truncated and is only used on that platform.
        if os.remove(path) then
            renamed, rename_err = vim.uv.fs_rename(tmp, path)
        end
    end
    if not renamed then
        os.remove(tmp)
        return false, ("cannot replace %s: %s"):format(path, rename_err or "unknown error")
    end

    return true
end

-- ============================================================================
-- Lua literal serialization (scratch-buffer editor)
-- ============================================================================

local LUA_KEY = "^[%a_][%w_]*$"

--- @param key any
--- @return string
local function lua_key(key)
    if type(key) == "string" and key:match(LUA_KEY) and not KEYWORDS[key] then
        return key
    end
    return "[" .. encode_string(tostring(key)) .. "]"
end

--- Pretty-prints a value as a Lua literal, one field per line.
--- @param value any
--- @param indent string
--- @return string
local function lua_value(value, indent)
    local kind = type(value)

    if kind == "string" then
        return encode_string(value)
    end
    if kind == "number" or kind == "boolean" then
        return tostring(value)
    end
    if kind == "nil" then
        return "nil"
    end

    if kind ~= "table" then
        error(("[orchlaunch] cannot serialize %s as Lua"):format(kind))
    end

    if next(value) == nil then
        return "{}"
    end

    local inner = indent .. "  "
    local items = {}

    if is_array(value) then
        for _, item in ipairs(value) do
            items[#items + 1] = inner .. lua_value(item, inner) .. ","
        end
    else
        local keys = {}
        for key in pairs(value) do
            keys[#keys + 1] = key
        end
        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)

        for _, key in ipairs(keys) do
            items[#items + 1] = inner .. lua_key(key) .. " = " .. lua_value(value[key], inner) .. ","
        end
    end

    return "{\n" .. table.concat(items, "\n") .. "\n" .. indent .. "}"
end

--- Serializes a table as a Lua expression (without `return`).
---@param value any
---@return string
function M.to_lua(value)
    return lua_value(value, "")
end

--- Parses a Lua literal (optionally prefixed with `return`).
---
--- The scratch editor is expected to contain data, but the text is still
--- executed. Run it in an empty environment with an instruction budget so a
--- pasted `os.execute(...)` or an accidental infinite loop cannot reach the
--- editor or freeze it.
---@param text string
---@return table
function M.from_lua(text)
    local env = {}
    local chunk, err
    if setfenv and loadstring then
        chunk, err = loadstring(text, "orchlaunch-profile")
        if chunk then
            setfenv(chunk, env)
        end
    else
        chunk, err = load(text, "orchlaunch-profile", "t", env)
    end
    assert(chunk, ("[orchlaunch] invalid Lua: %s"):format(err or "parse error"))

    -- LuaJIT may compile the untrusted loop and bypass count hooks, so disable
    -- JIT for the duration of the evaluation and restore its previous state.
    local jit = rawget(_G, "jit")
    local restore_jit = false
    if type(jit) == "table" and type(jit.status) == "function" then
        local jit_ok, jit_on = pcall(jit.status)
        if jit_ok and jit_on and type(jit.off) == "function" then
            restore_jit = pcall(jit.off)
        end
    end

    local steps = 0
    debug.sethook(function()
        steps = steps + 1
        if steps > 100000 then
            error("profile exceeds the instruction budget", 0)
        end
    end, "", 1000)

    local ok, value = pcall(chunk)
    debug.sethook()
    if restore_jit and type(jit.on) == "function" then
        pcall(jit.on)
    end
    assert(ok, ("[orchlaunch] invalid Lua: %s"):format(value))
    assert(type(value) == "table", "[orchlaunch] profile must be a Lua table")
    assert(not (vim.islist(value) and #value > 0), "[orchlaunch] profile must be a Lua table, not a list")

    return value
end

-- ============================================================================
-- Variable / path resolution
-- ============================================================================

--- Context required to resolve project variables.
--- `build_dir` / `source_dir` may be strings or lazy functions, so that resolving
--- them never recurses into the path resolution that is calling `expand`.
---@class OrchResolveContext
---@field workspace string
---@field orch_dir string
---@field build_dir? string|fun(): string
---@field source_dir? string|fun(): string
---@field build_type? string|fun(): string
---@field toolchain? string|fun(): string
---@field target? string Name of the CMake target the configuration points at.
---@field vars? table<string,string> Values for `${var:name}` (from a before-step).
---@field target_path? string|fun(): string Built artifact of `target`, when known.
---@field target_name? string CMake target name (works for libraries too).
---@field target_dir? string|fun(): string Directory of the built artifact.
---@field source_parent_dir? string
---@field temp_dir? string
---@field user_home? string
---@field os_name? string

--- Macros understood in paths, arguments and environment values. Like CLion's
--- CMake macros, these resolve from the project state at launch time:
---   ${workspace}  project root            ${orch}        the .orch directory
---   ${buildDir}   CMake binary dir        ${sourceDir}   CMake source dir
---   ${buildType}  active build type       ${toolchain}   active toolchain name
---   ${target}     the configuration's CMake target name
---   ${targetPath} built artifact of that target (File API)
---   ${projectName} basename of the workspace
---   ${env:NAME}   environment variable NAME
--- Unknown macros are left untouched so the mistake stays visible.
---@param value string
---@param ctx OrchResolveContext
---@return string
function M.expand(value, ctx)
    local function value_of(field)
        if type(field) == "function" then
            return field() or ""
        end
        return field or ""
    end

    local function resolve(name, env)
        if name == "workspace" then return ctx.workspace or "" end
        if name == "orch" then return ctx.orch_dir or "" end
        if name == "projectName" then
            return vim.fs.basename(ctx.workspace or "")
        end
        if name == "buildDir" then return value_of(ctx.build_dir) end
        if name == "sourceDir" then return value_of(ctx.source_dir) end
        if name == "buildType" then return value_of(ctx.build_type) end
        if name == "toolchain" then return value_of(ctx.toolchain) end
        if name == "target" then return ctx.target or "" end
        if name == "targetPath" then return value_of(ctx.target_path) end
        if name == "targetName" then return ctx.target_name or "" end
        if name == "targetDir" then
            local path = value_of(ctx.target_path)
            return path ~= "" and vim.fs.dirname(path) or ""
        end
        if name == "sourceParentDir" then
            local src = value_of(ctx.source_dir)
            return src ~= "" and vim.fs.dirname(src) or ""
        end
        if name == "projectDir" then return ctx.workspace or "" end
        if name == "userHome" then return vim.env.HOME or "" end
        if name == "tempDir" or name == "tmp" then return vim.uv.os_tmpdir() or "" end
        if name == "osName" then return vim.uv.os_uname().sysname end
        if env then return os.getenv(env) or "" end
        return nil
    end

    -- One pass over the original text: substituted values are never expanded
    -- again, so a variable whose value contains `${...}` stays literal.
    return (value:gsub("%${([^}]+)}", function(expr)
        local env_name = expr:match("^env:([%w_]+)$")
        if env_name then
            return os.getenv(env_name) or ""
        end

        -- ${var:name} or ${var:name?default}
        local var_name, fallback = expr:match("^var:([%w_]+)%?(.*)$")
        if not var_name then
            var_name = expr:match("^var:([%w_]+)$")
        end
        if var_name then
            local v = ctx.vars and ctx.vars[var_name]
            if v ~= nil then
                return v
            end
            if fallback then
                return fallback
            end
            return "${" .. expr .. "}"
        end

        if expr:match("^[%w_]+$") then
            return resolve(expr) or ("${" .. expr .. "}")
        end
        return "${" .. expr .. "}"
    end))
end

---@param value string
---@return boolean
function M.is_absolute(value)
    return value:sub(1, 1) == "/" or value:match("^%a:[/\\]") ~= nil
end

--- Resolves a filesystem path: expands variables and makes it absolute.
---
--- Relative paths are resolved against the `.orch` directory.
---@param value? string
---@param ctx OrchResolveContext
---@return string?
function M.resolve_path(value, ctx)
    if value == nil or value == "" then
        return value
    end

    local expanded = M.expand(value, ctx)
    if not M.is_absolute(expanded) then
        expanded = vim.fs.joinpath(ctx.orch_dir, expanded)
    end

    return vim.fs.normalize(expanded)
end

--- Resolves a tool path. Bare command names are kept as-is so the OS can
--- resolve them from `PATH`; paths with a separator are resolved against `.orch`.
---@param value? string
---@param ctx OrchResolveContext
---@return string?
function M.resolve_tool(value, ctx)
    if value == nil or value == "" then
        return value
    end

    local expanded = M.expand(value, ctx)
    if M.is_absolute(expanded) then
        return vim.fs.normalize(expanded)
    end

    if expanded:find("[/\\]") then
        return vim.fs.normalize(vim.fs.joinpath(ctx.orch_dir, expanded))
    end

    return expanded
end

--- Resolves every string in a list.
---@param value? string[]
---@param ctx OrchResolveContext
---@return string[]
function M.resolve_list(value, ctx)
    local out = {}
    for _, item in ipairs(value or {}) do
        out[#out + 1] = M.expand(item, ctx)
    end
    return out
end

--- Expands environment variable values.
---@param value? OrchEnvironment
---@param ctx OrchResolveContext
---@return OrchEnvironment
function M.resolve_environment(value, ctx)
    local out = {}
    for key, item in pairs(value or {}) do
        out[key] = M.expand(tostring(item), ctx)
    end
    return out
end

-- ============================================================================
-- Factories — console / before-launch
-- ============================================================================

---@class OrchConsoleOptions
---@field mode? "embedded" | "hidden" | "none"
---@field keep_open? boolean
---@field clear_on_start? boolean

---@param opts? OrchConsoleOptions
---@return OrchConsole
function M.console(opts)
    opts = opts or {}

    return {
        mode = opts.mode or "embedded",
        keep_open = opts.keep_open ~= false,
        clear_on_start = opts.clear_on_start ~= false,
    }
end

---@param target? string
---@return OrchBeforeTool
function M.build(target)
    if target == nil then
        return "build"
    end
    return { type = "build", target = target }
end

---@param target? string
---@return OrchBeforeTool
function M.install(target)
    if target == nil then
        return "install"
    end
    return { type = "install", target = target }
end

---@param name string
---@return OrchBeforeToolSpec
function M.external(name)
    return { type = "external", tool = name }
end

---@param tools? OrchBeforeTool[]
---@return OrchBefore
--- Before-launch block. `log` is the default output policy for every step.
---@param tools OrchBeforeTool[]
---@param opts? { log?: string|table }
function M.before(tools, opts)
    opts = opts or {}
    return { tools = tools or {}, log = opts.log }
end

-- ============================================================================
-- Factories — run configurations
-- ============================================================================

---@class OrchNativeOptions
---@field name string
---@field target? string
---@field runtime? string
---@field cwd? string
---@field args? string[]
---@field inherit_env? boolean
---@field sudo? boolean
---@field environment? OrchEnvironment
---@field console? OrchConsole
---@field before? OrchBefore

---@param opts OrchNativeOptions
---@return OrchNativeConfiguration
function M.native(opts)
    assert(opts.name and opts.name ~= "", "native configuration requires `name`")

    return {
        name = opts.name,
        type = "native",
        target = opts.target,
        runtime = opts.runtime,
        cwd = opts.cwd,
        args = opts.args,
        inherit_env = opts.inherit_env ~= false,
        sudo = opts.sudo == true,
        environment = opts.environment,
        console = opts.console,
        before = opts.before,
    }
end

---@class OrchRemoteDebugOptions
---@field name string
---@field symbol? string
---@field connection string
---@field adapter? string
---@field server? "lldb-server" | "gdbserver" Start this debug server for the program in `symbol`.
---@field before? OrchBefore

---@param opts OrchRemoteDebugOptions
---@return OrchRemoteDebugConfiguration
function M.remote_debug(opts)
    assert(opts.name and opts.name ~= "", "remote-debug configuration requires `name`")
    assert(opts.connection and opts.connection ~= "", "remote-debug configuration requires `connection`")

    return {
        name = opts.name,
        type = "remote-debug",
        symbol = opts.symbol,
        connection = opts.connection,
        adapter = opts.adapter,
        server = opts.server,
        before = opts.before,
    }
end

---@class OrchCompoundOptions
---@field name string
---@field configurations string[]

---@param opts OrchCompoundOptions
---@return OrchCompoundConfiguration
function M.compound(opts)
    assert(opts.name and opts.name ~= "", "compound configuration requires `name`")
    assert(opts.configurations and #opts.configurations > 0, "compound configuration requires `configurations`")

    return {
        name = opts.name,
        type = "compound",
        configurations = opts.configurations,
    }
end

-- ============================================================================
-- Factories — external tools
-- ============================================================================

---@class OrchExternalToolOptions
---@field name string
---@field program string
---@field cwd? string
---@field args? string[]
---@field inherit_env? boolean
---@field sudo? boolean
---@field environment? OrchEnvironment

---@param opts OrchExternalToolOptions
---@return OrchExternalTool
function M.external_tool(opts)
    assert(opts.name and opts.name ~= "", "external tool requires `name`")
    assert(opts.program and opts.program ~= "", "external tool requires `program`")

    return {
        name = opts.name,
        program = opts.program,
        cwd = opts.cwd,
        args = opts.args,
        inherit_env = opts.inherit_env ~= false,
        sudo = opts.sudo == true,
        environment = opts.environment,
    }
end

-- ============================================================================
-- Factories — toolchains
-- ============================================================================

---@class OrchToolchainOptions
---@field name string
---@field type "system" | "unix" | "msvc"
---@field cmake string
---@field c string
---@field cxx string
---@field debugger string
---@field environment? OrchEnvironment
---@field sysroot? string
---@field target? string
---@field sdk? string

---@param opts OrchToolchainOptions
---@return OrchToolchain
function M.toolchain(opts)
    assert(opts.name and opts.name ~= "", "toolchain requires `name`")
    assert(opts.type and opts.type ~= "", "toolchain requires `type`")
    assert(opts.cmake and opts.cmake ~= "", "toolchain requires `cmake`")
    assert(opts.c and opts.c ~= "", "toolchain requires `c`")
    assert(opts.cxx and opts.cxx ~= "", "toolchain requires `cxx`")
    assert(opts.debugger and opts.debugger ~= "", "toolchain requires `debugger`")

    return {
        name = opts.name,
        type = opts.type,
        cmake = opts.cmake,
        c = opts.c,
        cxx = opts.cxx,
        debugger = opts.debugger,
        environment = opts.environment,
        sysroot = opts.sysroot,
        target = opts.target,
        sdk = opts.sdk,
    }
end

-- ============================================================================
-- Factories — CMake settings
-- ============================================================================

---@class OrchCMakeSettingsOptions
---@field name? string
---@field source_dir? string
---@field toolchain? string
---@field configure_preset? string
---@field build_preset? string
---@field test_preset? string
---@field ctest? string
---@field package_preset? string
---@field workflow_preset? string
---@field generator? string
---@field build_type? string
---@field build_dir? string
---@field install_dir? string
---@field configure_args? string[]
---@field build_args? string[]
---@field install_args? string[]
---@field definitions? table<string, string>
---@field environment? OrchEnvironment

---@param opts? OrchCMakeSettingsOptions
---@return OrchCMakeSettings
function M.cmake_settings(opts)
    opts = opts or {}

    return {
        name = opts.name,
        source_dir = opts.source_dir,
        toolchain = opts.toolchain,
        configure_preset = opts.configure_preset,
        build_preset = opts.build_preset,
        test_preset = opts.test_preset,
        ctest = opts.ctest,
        package_preset = opts.package_preset,
        workflow_preset = opts.workflow_preset,
        generator = opts.generator,
        build_type = opts.build_type,
        build_dir = opts.build_dir,
        install_dir = opts.install_dir,
        configure_args = opts.configure_args or {},
        build_args = opts.build_args or {},
        install_args = opts.install_args or {},
        definitions = opts.definitions or {},
        environment = opts.environment or {},
    }
end

-- ============================================================================
-- Factories — root documents
-- ============================================================================

---@return OrchRunConfigurations
function M.run_configurations()
    return { configurations = {} }
end

---@return OrchExternalToolsConfig
function M.external_tools_config()
    return { tools = {} }
end

---@return OrchToolchainConfig
function M.toolchain_config()
    return { toolchains = {} }
end

---@param opts? { active?: string, source_dir?: string, profiles?: OrchCMakeProfile[] }
---@return OrchCMakeConfig
function M.cmake_config(opts)
    opts = opts or {}
    return { active = opts.active, source_dir = opts.source_dir, profiles = opts.profiles or {} }
end

--- Default language-engine document (.orch/language_engine.json).
---
--- The created file is an EMPTY overrides document: the complete default
--- template (sync + capabilities + init_options + settings + args, everything
--- extra OFF) lives in `orchlaunch.language_engine` and is the base layer of
--- the resolution chain defaults -> setup -> JSON. Keeping the file empty
--- means the JSON only overrides what the user actually wrote, instead of the
--- file's template values silently winning over the setup layer.
---@return OrchLanguageEngine
function M.language_engine()
    return {}
end

return M
