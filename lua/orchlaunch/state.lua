-- OrchLaunch — single loaded project state and the unified access API.
--
-- Every other module reads and mutates configurations through this module;
-- none of them parse JSON directly.

local config = require("orchlaunch.config")
local project = require("orchlaunch.project")

local M = {}

---@type OrchState?
local state = nil

---@param orch_dir string
---@return OrchPaths
local function build_paths(orch_dir)
    return {
        run_configurations = vim.fs.joinpath(orch_dir, "run_configurations.json"),
        external_tools = vim.fs.joinpath(orch_dir, "external_tools.json"),
        toolchain = vim.fs.joinpath(orch_dir, "toolchain.json"),
        cmake_settings = vim.fs.joinpath(orch_dir, "cmake_settings.json"),
        breakpoints = vim.fs.joinpath(orch_dir, "breakpoints.json"),
        language_engine = vim.fs.joinpath(orch_dir, "language_engine.json"),
        settings = vim.fs.joinpath(orch_dir, "settings.json"),
    }
end

local last_reported_error = nil

---@param value any
---@return boolean
local function is_list(value)
    return type(value) == "table" and (next(value) == nil or vim.islist(value))
end

--- Shows a load/save error once per identical message, so DirChanged and
--- focus events do not turn one malformed file into a notification storm.
---@param message string
function M.report_error(message)
    if last_reported_error == message then
        return
    end
    last_reported_error = message
    vim.notify("[orchlaunch] " .. message, vim.log.levels.ERROR)
end

---@param path string
---@return OrchRunConfigurations? data
---@return string? error
local function load_run_configurations(path)
    local raw, err = config.load(path)
    if not raw then
        return nil, err
    end
    local list = raw.configurations or raw.configuration or {}
    if not is_list(list) then
        return nil, ("%s: `configurations` must be a list"):format(path)
    end
    for index, item in ipairs(list) do
        if type(item) ~= "table" then
            return nil, ("%s: configurations[%d] must be an object"):format(path, index)
        end
        if type(item.name) ~= "string" or item.name == "" then
            return nil, ("%s: configurations[%d] requires a non-empty `name`"):format(path, index)
        end
    end
    return { configurations = list }
end

---@param path string
---@return OrchExternalToolsConfig? data
---@return string? error
local function load_external_tools(path)
    local raw, err = config.load(path)
    if not raw then
        return nil, err
    end
    local list = raw.tools or raw.tool or {}
    if not is_list(list) then
        return nil, ("%s: `tools` must be a list"):format(path)
    end
    for index, item in ipairs(list) do
        if type(item) ~= "table" then
            return nil, ("%s: tools[%d] must be an object"):format(path, index)
        end
        if type(item.name) ~= "string" or item.name == "" then
            return nil, ("%s: tools[%d] requires a non-empty `name`"):format(path, index)
        end
    end
    return { tools = list }
end

---@param path string
---@return OrchToolchainConfig? data
---@return string? error
local function load_toolchains(path)
    local raw, err = config.load(path)
    if not raw then
        return nil, err
    end
    local list = raw.toolchains or raw.toolchain or {}
    if not is_list(list) then
        return nil, ("%s: `toolchains` must be a list"):format(path)
    end
    for index, item in ipairs(list) do
        if type(item) ~= "table" then
            return nil, ("%s: toolchains[%d] must be an object"):format(path, index)
        end
        if type(item.name) ~= "string" or item.name == "" then
            return nil, ("%s: toolchains[%d] requires a non-empty `name`"):format(path, index)
        end
    end
    return { toolchains = list }
end

---@param path string
---@return OrchCMakeConfig? data
---@return string? error
local function load_cmake_settings(path)
    local raw, err = config.load(path)
    if not raw then
        return nil, err
    end
    local doc = raw.cmake or raw.settings or raw
    if type(doc) ~= "table" or (vim.islist(doc) and #doc > 0) then
        return nil, ("%s: expected a CMake settings object"):format(path)
    end
    if doc.active ~= nil and type(doc.active) ~= "string" then
        return nil, ("%s: `active` must be a string"):format(path)
    end
    if doc.source_dir ~= nil and type(doc.source_dir) ~= "string" then
        return nil, ("%s: `source_dir` must be a string"):format(path)
    end

    if doc.profiles ~= nil then
        -- Empty arrays decode as `{}` through the JSON layer, so an empty
        -- table is accepted as an empty list. Non-empty maps are rejected.
        if type(doc.profiles) ~= "table" or (#doc.profiles > 0 and not vim.islist(doc.profiles)) then
            return nil, ("%s: `profiles` must be a list"):format(path)
        end
        for index, profile in ipairs(doc.profiles) do
            if type(profile) ~= "table" then
                return nil, ("%s: profiles[%d] must be an object"):format(path, index)
            end
            if type(profile.name) ~= "string" or profile.name == "" then
                return nil, ("%s: profiles[%d] requires a non-empty `name`"):format(path, index)
            end
            if profile.source_dir ~= nil and type(profile.source_dir) ~= "string" then
                return nil, ("%s: profiles[%d].source_dir must be a string"):format(path, index)
            end
        end
        return { active = doc.active, source_dir = doc.source_dir, profiles = doc.profiles }
    end

    -- Legacy single `[cmake]` table: wrap it into a single profile. A legacy
    -- `source_dir` remains available as the default for other profiles.
    local legacy = false
    for key in pairs(doc) do
        if key ~= "active" and key ~= "profiles" and key ~= "source_dir" then
            legacy = true
            break
        end
    end

    if legacy then
        local settings = config.cmake_settings(doc)
        settings.source_dir = nil
        settings.name = doc.name or "Default"
        return { active = settings.name, source_dir = doc.source_dir, profiles = { settings } }
    end

    return { source_dir = doc.source_dir, profiles = {} }
end

--- @param path string
--- @return table[]? data
--- @return string? error
local function load_breakpoints(path)
    local raw, err = config.load(path)
    if not raw then
        return nil, err
    end
    local list = raw.breakpoints or {}
    if not is_list(list) then
        return nil, ("%s: `breakpoints` must be a list"):format(path)
    end
    for index, record in ipairs(list) do
        if type(record) ~= "table" then
            return nil, ("%s: breakpoints[%d] must be an object"):format(path, index)
        end
        if type(record.file) ~= "string" or record.file == "" then
            return nil, ("%s: breakpoints[%d] requires `file`"):format(path, index)
        end
        if type(record.line) ~= "number" then
            return nil, ("%s: breakpoints[%d] requires a numeric `line`"):format(path, index)
        end
    end
    return list
end

--- Reads a file verbatim. `false` distinguishes "missing" from an empty file.
---@param path string
---@return string|false
local function read_disk(path)
    if vim.fn.filereadable(path) == 0 then
        return false
    end
    local file = io.open(path, "r")
    if not file then
        return false
    end
    local text = file:read("*a")
    file:close()
    return text or ""
end

---@param path string
---@param text string|false
---@return table
local function decode_document(path, text)
    if type(text) ~= "string" or text:match("^%s*$") then
        return {}
    end
    local ok, decoded = pcall(vim.json.decode, text)
    if not ok or type(decoded) ~= "table" or (vim.islist(decoded) and #decoded > 0) then
        -- The typed loaders already returned an error for this file; keep an
        -- empty document rather than trying to round-trip a malformed shape.
        return {}
    end
    return decoded
end

---@param a string|false
---@param b table
---@return boolean
local function semantically_equal(a, b)
    if type(a) ~= "string" or a:match("^%s*$") then
        return next(b) == nil
    end
    local ok, decoded = pcall(vim.json.decode, a)
    return ok and vim.deep_equal(decoded, b)
end

---@param path string
---@return OrchLanguageEngine?
---@return string? error
local function load_language_engine(path)
    local raw, err = config.load(path)
    if not raw then
        return nil, err
    end
    -- An empty document (the created template) is a fine overrides object;
    -- only reject non-empty ARRAYS.
    if type(raw) ~= "table" or (vim.islist(raw) and next(raw) ~= nil) then
        return nil, (("%s: expected a JSON object"):format(path))
    end
    return raw
end

--- Builds a complete replacement state from disk.
---@param root string
---@param orch_dir string
---@return OrchState? loaded
---@return string? error
local function load_state(root, orch_dir)
    local paths = build_paths(orch_dir)
    local run_configurations, err = load_run_configurations(paths.run_configurations)
    if not run_configurations then
        return nil, err
    end
    local external_tools
    external_tools, err = load_external_tools(paths.external_tools)
    if not external_tools then
        return nil, err
    end
    local toolchains
    toolchains, err = load_toolchains(paths.toolchain)
    if not toolchains then
        return nil, err
    end
    local cmake
    cmake, err = load_cmake_settings(paths.cmake_settings)
    if not cmake then
        return nil, err
    end
    local breakpoints
    breakpoints, err = load_breakpoints(paths.breakpoints)
    if not breakpoints then
        return nil, err
    end
    local language_engine
    language_engine, err = load_language_engine(paths.language_engine)
    if not language_engine then
        return nil, err
    end

    local settings
    settings, err = config.load(paths.settings)
    if not settings then return nil, err end
    local documents, last_seen = {}, {}
    for _, key in ipairs({
        "run_configurations",
        "external_tools",
        "toolchain",
        "cmake_settings",
        "breakpoints",
        "language_engine", "settings",
    }) do
        local path = paths[key]
        local text = read_disk(path)
        last_seen[path] = text
        documents[path] = decode_document(path, text)
    end

    return {
        root = root,
        orch_dir = orch_dir,
        paths = paths,
        run_configurations = run_configurations,
        external_tools = external_tools,
        toolchains = toolchains,
        cmake = cmake,
        breakpoints = breakpoints,
        language_engine = language_engine,
        settings = settings,
        runtime = {},
        documents = documents,
        last_seen = last_seen,
    }
end

---@param list table[]
---@param name string
---@return table?
local function find_by_name(list, name)
    for _, item in ipairs(list or {}) do
        if item.name == name then
            return item
        end
    end
    return nil
end

---@param container table
---@param field string
---@param item table
---@return table
local function add_named(container, field, item)
    assert(type(item) == "table" and type(item.name) == "string" and item.name ~= "", "[orchlaunch] item requires `name`")
    assert(not find_by_name(container[field], item.name), ("[orchlaunch] %s already exists: %s"):format(field, item.name))

    container[field][#container[field] + 1] = item
    return item
end

---@param container table
---@param field string
---@param name string
---@param item table
---@return table
local function update_named(container, field, name, item)
    assert(type(item) == "table" and type(item.name) == "string" and item.name ~= "", "[orchlaunch] item requires `name`")

    local list = container[field]
    local clash = find_by_name(list, item.name)
    if clash and clash.name ~= name then
        error(("[orchlaunch] %s already exists: %s"):format(field, item.name))
    end

    for index, current in ipairs(list) do
        if current.name == name then
            list[index] = item
            return item
        end
    end
    error(("[orchlaunch] cannot update missing %s: %s"):format(field, name))
end

---@param container table
---@param field string
---@param name string
---@return boolean
local function remove_named(container, field, name)
    local list = container[field]
    for index, current in ipairs(list) do
        if current.name == name then
            table.remove(list, index)
            return true
        end
    end
    return false
end

-- ============================================================================
-- Lifecycle
-- ============================================================================

--- Loads the `.orch` project that contains `root` (or the current directory).
---
--- When `orch_dir` is already known (e.g. resolved by a previous `locate`
--- call) it can be passed to skip the directory walk.
---@param root? string
---@param orch_dir? string
---@return OrchState
function M.setup(root, orch_dir)
    local found
    if orch_dir then
        found = vim.fs.dirname(orch_dir)
    else
        found, orch_dir = project.locate(root)
    end
    assert(found and orch_dir, "[orchlaunch] no .orch project found")

    local loaded, err = load_state(found, orch_dir)
    if not loaded then
        error(("[orchlaunch] %s"):format(err), 0)
    end

    state = loaded
    require("orchlaunch.options").apply_project(state.settings)
    return state
end

---@return boolean
function M.is_loaded()
    return state ~= nil
end

---@return OrchState
function M.get()
    assert(state, "[orchlaunch] not initialized; call setup() first")
    return state
end

--- Discards the loaded project.
function M.reset()
    state = nil
    require("orchlaunch.options").apply_project(nil)
end

---@return string
function M.root()
    return M.get().root
end

---@return string
function M.orch_dir()
    return M.get().orch_dir
end

--- Resolution context used by `config` path/variable helpers.
--- `scope` ties target macros to one run configuration. Artifact lookup stays
--- lazy because path resolution is also used during target discovery.
---@param scope? { target?: string, target_name?: string, vars?: table<string,string> }
---@return OrchResolveContext
function M.context(scope)
    local cmake = require("orchlaunch.cmake")
    local context = cmake.resolve_profile().variables
    local target = scope and scope.target or nil
    context.target = target
    context.target_name = scope and (scope.target_name or target) or nil
    context.vars = scope and scope.vars or nil
    context.target_path = function()
        return target and cmake.find_target(target) or ""
    end
    return context
end

-- ============================================================================
-- Collections
-- ============================================================================

---@return OrchRunConfigurations
function M.run_configurations()
    return M.get().run_configurations
end

---@return OrchExternalToolsConfig
function M.external_tools()
    return { tools = require("orchlaunch.global").named("external_tools", state and state.external_tools.tools or {}) }
end

---@return OrchToolchainConfig
function M.toolchains()
    return { toolchains = require("orchlaunch.global").named("toolchain", state and state.toolchains.toolchains or {}) }
end

---@return OrchLanguageEngine
function M.language_engine()
    return M.get().language_engine
end

---@return OrchCMakeConfig
function M.cmake()
    return M.get().cmake
end

--- All defined CMake profiles.
---@return OrchCMakeProfile[]
function M.cmake_profiles()
    return M.get().cmake.profiles
end

--- Name of the active CMake profile, or nil when none is marked active.
---@return string?
function M.active_cmake_profile()
    local doc = M.get().cmake
    local profile = find_by_name(doc.profiles, doc.active)
    return profile and profile.name or nil
end

--- The effective CMake settings: the active profile, else an empty table
--- (built-in defaults). Exactly one profile is active at a time.
---@return OrchCMakeProfile
function M.cmake_settings()
    local doc = M.get().cmake
    return find_by_name(doc.profiles, doc.active) or {}
end

--- Persisted breakpoints (project-relative records; applied by `breakpoints`).
---@return table[]
function M.breakpoints()
    return M.get().breakpoints or {}
end

--- Resolve a CMakeLists.txt path or source directory within the profile.
--- In the source expression itself, `${sourceDir}` means the inherited source.
local function resolve_cmake_source(value, inherited, profile)
    if value == nil or value == "" then
        return inherited
    end
    if value:sub(1, 2) == "~/" then
        value = vim.fs.joinpath(vim.uv.os_homedir() or "~", value:sub(3))
    end
    local fallback_toolchain = M.toolchains().toolchains[1] or {}
    local context = {
        workspace = M.root(),
        orch_dir = M.orch_dir(),
        source_dir = inherited,
        build_type = profile.build_type or "",
        toolchain = profile.toolchain or fallback_toolchain.name or "",
    }
    context.build_dir = function()
        local result = config.resolve_path(profile.build_dir, vim.tbl_extend("force", context, { build_dir = "" }))
        return result and result ~= "" and result or vim.fs.joinpath(inherited, "build")
    end
    local expanded = config.resolve_path(value, context)
    if vim.fs.basename(expanded) == "CMakeLists.txt" then
        return vim.fs.dirname(expanded)
    end
    return expanded
end

--- The raw source setting for a profile, with the project default as fallback.
---@param profile? OrchCMakeProfile
---@return string?
function M.cmake_source_dir_raw(profile)
    profile = profile or M.cmake_settings()
    local value = profile.source_dir
    return value and value ~= "" and value or M.get().cmake.source_dir
end

--- Resolve the active (or given) profile's CMake project.
---@param profile? OrchCMakeProfile
---@return string
function M.cmake_source_dir(profile)
    profile = profile or M.cmake_settings()
    local fallback = resolve_cmake_source(M.get().cmake.source_dir, M.root(), profile)
    return resolve_cmake_source(profile.source_dir, fallback, profile)
end

--- Sets the project-wide CMake project directory (`nil`/`""` clears it).
---@param value? string
---@return string?
function M.set_cmake_source_dir(value)
    if value == "" then
        value = nil
    end
    M.get().cmake.source_dir = value
    M.get().runtime.presets = nil
    M.get().runtime.cmake_targets = nil
    M.get().runtime.cmake_source_dir = nil
    M.get().runtime.cmake_binary_dir = nil
    return value
end

---@param name string
---@return OrchCMakeProfile?
function M.cmake_profile(name)
    return find_by_name(M.get().cmake.profiles, name)
end

--- Update one profile without altering the project default or the active selection.
function M.set_cmake_profile_source(name, source)
    local profile = vim.deepcopy(assert(M.cmake_profile(name), "CMake profile not found"))
    profile.source_dir = source ~= "" and source or nil
    return M.update_cmake_profile(name, profile)
end

---@param name? string Pass nil to clear the active selection.
---@return OrchCMakeProfile
function M.set_active_cmake_profile(name)
    local doc = M.get().cmake
    if name ~= nil then
        assert(find_by_name(doc.profiles, name), ("[orchlaunch] CMake profile not found: %s"):format(name))
    end
    doc.active = name
    local runtime = M.get().runtime
    runtime.presets = nil
    runtime.cmake_targets = nil
    runtime.cmake_source_dir = nil
    runtime.cmake_binary_dir = nil
    runtime.cmake_reply_stamp = nil
    return M.cmake_settings()
end

---@param profile OrchCMakeProfile
---@return OrchCMakeProfile
function M.add_cmake_profile(profile)
    local doc = M.get().cmake
    local added = add_named(doc, "profiles", profile)
    if doc.active == nil then
        doc.active = added.name
    end
    M.get().runtime.presets = nil
    return added
end

---@param name string
---@param profile OrchCMakeProfile
---@return OrchCMakeProfile
function M.update_cmake_profile(name, profile)
    local doc = M.get().cmake
    local updated = update_named(doc, "profiles", name, profile)
    if doc.active == name then
        doc.active = profile.name
    end
    M.get().runtime.presets = nil
    return updated
end

---@param name string
---@return boolean
function M.remove_cmake_profile(name)
    local doc = M.get().cmake
    local removed = remove_named(doc, "profiles", name)
    if removed and doc.active == name then
        doc.active = doc.profiles[1] and doc.profiles[1].name or nil
    end
    M.get().runtime.presets = nil
    return removed
end

--- Generates disabled profiles for every visible CMake configure and build
--- preset, in the spirit of CLion's preset profiles. Existing profiles are
--- left untouched. Configure and build presets are kept separate.
---
--- A profile is named after the preset's `displayName` (macros expanded), which
--- is what CMake and CLion show to the user; presets without one fall back to
--- their `name`. The `configure_preset`/`build_preset` keys always store the
--- real preset names, so a profile name may differ from the preset it points at.
---@return integer added Number of profiles created.
function M.sync_cmake_profiles(source_dir)
    local presets = require("orchlaunch.presets")
    local explicit_source = source_dir ~= nil
    source_dir = source_dir or M.cmake_source_dir()
    local root = M.root()
    local relative = source_dir == root and "." or nil
    local prefix = root:gsub("/+$", "") .. "/"
    if source_dir:sub(1, #prefix) == prefix then
        relative = source_dir:sub(#prefix + 1)
    end
    local profile_source = relative and vim.fs.joinpath("${workspace}", relative) or source_dir
    local discovered = explicit_source and presets.discover(source_dir) or M.refresh_presets()
    if not discovered then
        return 0
    end

    local doc = M.get().cmake
    local added = 0

    local function free_name(base, kind)
        if not find_by_name(doc.profiles, base) then
            return base
        end
        local tag = kind == "build" and "build" or "configure"
        local name = ("%s (%s)"):format(base, tag)
        local index = 2
        while find_by_name(doc.profiles, name) do
            name = ("%s (%s %d)"):format(base, tag, index)
            index = index + 1
        end
        return name
    end

    --- The profile name for a preset: its `displayName` with macros expanded,
    --- else the preset name itself.
    ---@param preset OrchCMakePreset
    ---@return string
    local function profile_name(preset)
        local display = preset.displayName
        if type(display) == "string" then
            display = vim.trim(display)
            if display ~= "" then
                return presets.expand(display, {
                    source_dir = source_dir,
                    source_parent_dir = vim.fs.dirname(source_dir),
                    source_dir_name = vim.fs.basename(source_dir),
                    file_dir = preset._file_dir,
                    preset_name = preset.name,
                    env = vim.fn.environ(),
                })
            end
        end
        return preset.name
    end

    local function find_imported(kind, preset_name)
        for _, profile in ipairs(doc.profiles) do
            local key = kind == "build" and "build_preset" or "configure_preset"
            if profile.kind == kind and profile[key] == preset_name
                and M.cmake_source_dir(profile) == source_dir then
                return profile
            end
        end
        return nil
    end

    for _, preset in ipairs(presets.visible(discovered, "configure")) do
        if not find_imported("configure", preset.name) then
            doc.profiles[#doc.profiles + 1] = {
                name = free_name(profile_name(preset), "configure"),
                kind = "configure",
                source_dir = profile_source,
                configure_preset = preset.name,
            }
            added = added + 1
        end
    end

    for _, preset in ipairs(presets.visible(discovered, "build")) do
        if not find_imported("build", preset.name) then
            local resolved, err = presets.resolve(discovered, "build", preset.name)
            if err then
                M.report_error(("CMake preset %q: %s"):format(preset.name, err))
            else
                doc.profiles[#doc.profiles + 1] = {
                    name = free_name(profile_name(preset), "build"),
                    kind = "build",
                    source_dir = profile_source,
                    configure_preset = resolved and resolved.configurePreset,
                    build_preset = preset.name,
                }
                added = added + 1
            end
        end
    end

    return added
end

--- Replaces the active profile's settings (creating one when none exist).
--- Kept for backward compatibility with callers that edit the effective settings.
---@param settings OrchCMakeSettings
---@return OrchCMakeProfile
function M.set_cmake_settings(settings)
    settings = settings or {}
    local doc = M.get().cmake
    local active = find_by_name(doc.profiles, doc.active) or doc.profiles[1]

    if not active then
        local value = vim.tbl_extend("force", { name = "Default" }, settings)
        return M.add_cmake_profile(value)
    end

    local value = vim.tbl_extend("force", { name = active.name }, settings)
    return M.update_cmake_profile(active.name, value)
end

--- Discovers (and caches) the project's CMake presets.
---
--- The result is cached in runtime data, so it is discarded on reload.
---@return OrchCMakePresets?
function M.presets()
    local current = M.get()

    if current.runtime.presets == nil then
        local ok, discovered = pcall(function()
            return require("orchlaunch.presets").discover(M.cmake_source_dir())
        end)
        current.runtime.presets = (ok and discovered) or false
    end

    local value = current.runtime.presets
    if value == false then
        return nil
    end
    return value
end

--- Discards the cached presets and re-discovers them.
---@return OrchCMakePresets?
function M.refresh_presets()
    M.get().runtime.presets = nil
    return M.presets()
end

-- ============================================================================
-- Lookups
-- ============================================================================

---@param name string
---@return OrchRunConfiguration?
function M.configuration(name)
    return find_by_name(M.run_configurations().configurations, name)
end

---@param name string
---@return OrchRunConfiguration
function M.require_configuration(name)
    local value = M.configuration(name)
    assert(value, ("[orchlaunch] configuration not found: %s"):format(name))
    return value
end

---@param name string
---@return OrchExternalTool?
function M.external_tool(name)
    return find_by_name(M.external_tools().tools, name)
end

---@param name string
---@return OrchExternalTool
function M.require_external_tool(name)
    local value = M.external_tool(name)
    assert(value, ("[orchlaunch] external tool not found: %s"):format(name))
    return value
end

---@param name string
---@return OrchToolchain?
function M.toolchain(name)
    return find_by_name(M.toolchains().toolchains, name)
end

---@param name string
---@return OrchToolchain
function M.require_toolchain(name)
    local value = M.toolchain(name)
    assert(value, ("[orchlaunch] toolchain not found: %s"):format(name))
    return value
end

-- ============================================================================
-- Mutations
-- ============================================================================

---@param value OrchRunConfiguration
---@return OrchRunConfiguration
function M.add_configuration(value)
    return add_named(M.run_configurations(), "configurations", value)
end

---@param name string
---@param value OrchRunConfiguration
---@return OrchRunConfiguration
function M.update_configuration(name, value)
    local updated = update_named(M.run_configurations(), "configurations", name, value)
    local root = M.root()
    local active = require("orchlaunch.active")
    if active.get(root) == name then
        active.set(root, updated.name)
    end
    return updated
end

---@param name string
---@return boolean
function M.remove_configuration(name)
    local removed = remove_named(M.run_configurations(), "configurations", name)
    if removed then
        local root = M.root()
        local active = require("orchlaunch.active")
        if active.get(root) == name then
            active.set(root, nil)
        end
    end
    return removed
end

---@param value OrchExternalTool
---@return OrchExternalTool
function M.add_external_tool(value)
    return add_named(M.get().external_tools, "tools", value)
end

---@param name string
---@param value OrchExternalTool
---@return OrchExternalTool
function M.update_external_tool(name, value)
    return update_named(M.get().external_tools, "tools", name, value)
end

---@param name string
---@return boolean
function M.remove_external_tool(name)
    return remove_named(M.get().external_tools, "tools", name)
end

---@param value OrchToolchain
---@return OrchToolchain
function M.add_toolchain(value)
    return add_named(M.get().toolchains, "toolchains", value)
end

---@param name string
---@param value OrchToolchain
---@return OrchToolchain
function M.update_toolchain(name, value)
    return update_named(M.get().toolchains, "toolchains", name, value)
end

---@param name string
---@return boolean
function M.remove_toolchain(name)
    return remove_named(M.get().toolchains, "toolchains", name)
end

-- ============================================================================
-- Runtime data
-- ============================================================================

--- Runtime-only data store (never serialized).
---@return table<string, any>
function M.runtime()
    return M.get().runtime
end

---@param key string
---@param value any
function M.set_runtime(key, value)
    M.get().runtime[key] = value
end

---@param key string
---@return any
function M.get_runtime(key)
    return M.get().runtime[key]
end

-- ============================================================================
-- Persistence
-- ============================================================================

---@param current OrchState
---@param loaded OrchState
local function replace_loaded(current, loaded)
    current.run_configurations = loaded.run_configurations
    current.external_tools = loaded.external_tools
    current.toolchains = loaded.toolchains
    current.cmake = loaded.cmake
    current.breakpoints = loaded.breakpoints
    current.language_engine = loaded.language_engine
    current.settings = loaded.settings
    require("orchlaunch.options").apply_project(current.settings)
    current.documents = loaded.documents
    current.last_seen = loaded.last_seen
    current.runtime = {}
end

--- Builds the five on-disk documents from the current state while preserving
--- unknown top-level keys (including `$schema`) from the last load.
---@param current OrchState
---@return table<string, table>
local function build_documents(current)
    local paths = current.paths
    local documents = {}

    local run = vim.deepcopy(current.documents[paths.run_configurations] or {})
    run.configurations = current.run_configurations.configurations
    documents[paths.run_configurations] = run

    local tools = vim.deepcopy(current.documents[paths.external_tools] or {})
    tools.tools = current.external_tools.tools
    documents[paths.external_tools] = tools

    local toolchains = vim.deepcopy(current.documents[paths.toolchain] or {})
    toolchains.toolchains = current.toolchains.toolchains
    documents[paths.toolchain] = toolchains

    local cmake = vim.deepcopy(current.documents[paths.cmake_settings] or {})
    local nested
    if type(cmake.cmake) == "table" then
        nested = cmake.cmake
    elseif type(cmake.settings) == "table" then
        nested = cmake.settings
    else
        nested = {}
    end
    nested.active = current.cmake.active
    nested.source_dir = current.cmake.source_dir
    nested.profiles = current.cmake.profiles
    cmake.cmake = nested
    documents[paths.cmake_settings] = cmake

    local breakpoints = vim.deepcopy(current.documents[paths.breakpoints] or {})
    breakpoints.breakpoints = current.breakpoints or {}
    documents[paths.breakpoints] = breakpoints

    documents[paths.language_engine] = vim.deepcopy(current.language_engine or {})

    return documents
end

---@return boolean ok
---@return string? error
function M.save()
    local current = M.get()
    local documents = build_documents(current)
    local paths = {
        current.paths.run_configurations,
        current.paths.external_tools,
        current.paths.toolchain,
        current.paths.cmake_settings,
        current.paths.breakpoints,
        current.paths.language_engine,
    }

    -- Refuse to overwrite a file that changed since the last load/save. The
    -- state remains untouched so an external hand edit is never lost.
    for _, path in ipairs(paths) do
        local disk = read_disk(path)
        if current.last_seen[path] ~= disk then
            local err = ("%s changed on disk; reload the project before saving"):format(path)
            M.report_error(err)
            return false, err
        end
    end

    for _, path in ipairs(paths) do
        local document = config.with_schema_ref(path, documents[path])
        local disk = current.last_seen[path]
        local text = config.stringify(document)

        if not semantically_equal(disk, document) then
            local ok, err = config.save(path, document)
            if not ok then
                M.report_error(err)
                return false, err
            end
            current.last_seen[path] = text
        end
        current.documents[path] = document
    end

    last_reported_error = nil
    return true
end

--- Persist only the CMake document for profile-management transactions.
--- Keep the same optimistic disk check as the general save operation.
function M.save_cmake()
    local current = M.get()
    local path = current.paths.cmake_settings
    if current.last_seen[path] ~= read_disk(path) then
        local err = path .. " changed on disk; reload the project before saving"
        M.report_error(err)
        return false, err
    end
    local document = config.with_schema_ref(path, build_documents(current)[path])
    if not semantically_equal(current.last_seen[path], document) then
        local ok, err = config.save(path, document)
        if not ok then M.report_error(err); return false, err end
        current.last_seen[path] = config.stringify(document)
    end
    current.documents[path] = document
    return true
end

--- Reloads every document and replaces the in-memory state only when all of
--- them are valid. A malformed file therefore leaves the old state intact.
---@return OrchState
function M.reload()
    local current = M.get()
    local loaded, err = load_state(current.root, current.orch_dir)
    if not loaded then
        error(("[orchlaunch] %s"):format(err), 0)
    end

    replace_loaded(current, loaded)
    last_reported_error = nil
    return current
end

--- Reloads only when one of the `.orch` documents changed on disk.
--- Returns true when a reload happened.
---@return boolean reloaded
function M.reload_if_changed()
    if not state then
        return false
    end

    local changed = false
    for _, key in ipairs({ "run_configurations", "external_tools", "toolchain", "cmake_settings", "breakpoints", "language_engine", "settings" }) do
        local path = state.paths[key]
        if read_disk(path) ~= state.last_seen[path] then
            changed = true
            break
        end
    end
    if not changed then
        return false
    end

    local loaded, err = load_state(state.root, state.orch_dir)
    if not loaded then
        M.report_error(err)
        return false
    end

    replace_loaded(state, loaded)
    last_reported_error = nil
    vim.notify("[orchlaunch] reloaded .orch after an external change", vim.log.levels.INFO)
    return true
end

-- ============================================================================
-- Resolution helpers
-- ============================================================================

---@param value? string
---@return string?
function M.resolve_path(value, scope)
    return config.resolve_path(value, M.context(scope))
end

---@param value? string
---@return string?
function M.resolve_tool(value, scope)
    return config.resolve_tool(value, M.context(scope))
end

---@param value? string[]
---@return string[]
function M.resolve_list(value, scope)
    return config.resolve_list(value, M.context(scope))
end

---@param value? OrchEnvironment
---@return OrchEnvironment
function M.resolve_environment(value, scope)
    return config.resolve_environment(value, M.context(scope))
end

return M
