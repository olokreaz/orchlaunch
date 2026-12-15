-- OrchLaunch — vcpkg manifest (`vcpkg.json`) model.
--
-- Everything the manifest menu needs to read and change lives here, without any
-- UI: locating the manifest, parsing it (vcpkg allows `//` and `/* */`
-- comments, which are stripped before decoding), listing/normalizing
-- dependencies (a port is either a bare string or an object with `features`,
-- `default-features`, `platform`, `host` and a `version>=` constraint), editing
-- them, and writing the file back atomically through `config.save`.
--
-- Dependency entries keep their meaning: a bare string stays a bare string
-- until a feature/version is added to it, and only the edited entries are
-- rewritten; everything the menu does not understand is preserved verbatim.

local config = require("orchlaunch.config")
local state = require("orchlaunch.state")

local M = {}

M.FILE = "vcpkg.json"
M.SCHEMA = "https://raw.githubusercontent.com/microsoft/vcpkg-tool/main/docs/vcpkg.schema.json"

--- Keys whose empty value is dropped on save (vcpkg rejects `dependencies: {}`).
local DROP_WHEN_EMPTY = { "dependencies", "overrides" }

--- Version keys a manifest may carry, in the order `version_field` checks them.
local VERSION_FIELDS = { "version", "version-semver", "version-date", "version-string" }

-- ============================================================================
-- Locating and parsing
-- ============================================================================

--- The directory whose `vcpkg.json` this project uses.
---
--- The CMake project directory wins (presets and the toolchain read the
--- manifest from the source tree), then the `.orch` root, then the cwd.
---@return string dir
function M.dir()
    local candidates = {}
    if state.is_loaded() then
        local source = state.cmake_source_dir()
        local profile = state.cmake_settings()
        if profile.source_dir and profile.source_dir ~= "" then
            return source
        end
        candidates[#candidates + 1] = source
        candidates[#candidates + 1] = state.root()
    end
    candidates[#candidates + 1] = vim.fn.getcwd()

    for _, dir in ipairs(candidates) do
        if type(dir) == "string" and dir ~= "" and vim.fn.filereadable(vim.fs.joinpath(dir, M.FILE)) == 1 then
            return dir
        end
    end
    return candidates[1] or vim.fn.getcwd()
end

--- Path of the manifest this project would use (it may not exist yet).
---@return string
function M.path()
    return vim.fs.joinpath(M.dir(), M.FILE)
end

--- Removes `//` and `/* */` comments outside of strings.
---
--- vcpkg parses its manifest with a JSON reader that allows comments, so the
--- plugin has to strip them before `vim.json.decode`. Comments cannot be
--- preserved through a rewrite; `load()` records that they were there so the UI
--- can warn once.
---@param text string
---@return string stripped
---@return boolean had_comments
function M.strip_comments(text)
    local out = {}
    local index, length = 1, #text
    local in_string, escaped, had_comments = false, false, false

    while index <= length do
        local char = text:sub(index, index)
        local next_char = text:sub(index + 1, index + 1)

        if in_string then
            out[#out + 1] = char
            if escaped then
                escaped = false
            elseif char == "\\" then
                escaped = true
            elseif char == '"' then
                in_string = false
            end
            index = index + 1
        elseif char == '"' then
            in_string = true
            out[#out + 1] = char
            index = index + 1
        elseif char == "/" and next_char == "/" then
            had_comments = true
            index = index + 2
            while index <= length and text:sub(index, index) ~= "\n" do
                index = index + 1
            end
        elseif char == "/" and next_char == "*" then
            had_comments = true
            index = index + 2
            while index <= length - 1 and not (text:sub(index, index) == "*" and text:sub(index + 1, index + 1) == "/") do
                index = index + 1
            end
            index = index + 2
        else
            out[#out + 1] = char
            index = index + 1
        end
    end

    return table.concat(out), had_comments
end

---@class OrchVcpkgManifest
---@field path string
---@field data table decoded document (empty table when the file is missing)
---@field exists boolean
---@field had_comments boolean

--- Reads the manifest.
---@param path? string default `M.path()`
---@return OrchVcpkgManifest? manifest
---@return string? error
function M.load(path)
    path = path or M.path()

    if vim.fn.filereadable(path) == 0 then
        return { path = path, data = {}, exists = false, had_comments = false }
    end

    local file, open_err = io.open(path, "r")
    if not file then
        return nil, ("cannot open %s: %s"):format(path, open_err or "unknown error")
    end
    local text = file:read("*a")
    file:close()
    if text == nil then
        return nil, ("cannot read %s"):format(path)
    end
    if text:match("^%s*$") then
        return { path = path, data = {}, exists = true, had_comments = false }
    end

    local stripped, had_comments = M.strip_comments(text)
    local ok, data = pcall(vim.json.decode, stripped)
    if not ok then
        return nil, ("failed to parse %s: %s"):format(path, tostring(data))
    end
    if type(data) ~= "table" or vim.islist(data) then
        return nil, ("%s must contain a JSON object"):format(path)
    end

    return { path = path, data = data, exists = true, had_comments = had_comments }
end

--- Writes the manifest back, atomically.
---
--- `$schema` is added when missing (it is what makes jsonls validate the file),
--- and empty `dependencies`/`overrides` are dropped because vcpkg expects those
--- keys to be lists, never objects.
---@param manifest OrchVcpkgManifest
---@return boolean ok
---@return string? error
function M.document_data(manifest)
    local data = vim.deepcopy(manifest.data or {})
    data["$schema"] = data["$schema"] or M.SCHEMA
    for _, key in ipairs(DROP_WHEN_EMPTY) do
        if type(data[key]) == "table" and next(data[key]) == nil then
            data[key] = nil
        end
    end
    return data
end

function M.save(manifest)
    local data = M.document_data(manifest)
    local ok, err = config.save(manifest.path, data)
    if not ok then
        return false, err
    end

    manifest.data = data
    manifest.exists = true
    return true
end

--- Creates a manifest for `dir` when there is none yet.
---@param dir string
---@param name string
---@param dependencies? string[]
---@return OrchVcpkgManifest? manifest
---@return string? error
function M.create(dir, name, dependencies)
    local path = vim.fs.joinpath(dir, M.FILE)
    if vim.fn.filereadable(path) == 1 then
        return M.load(path)
    end

    local manifest = {
        path = path,
        exists = true,
        had_comments = false,
        data = {
            ["$schema"] = M.SCHEMA,
            name = name,
            version = "0.1.0",
            dependencies = dependencies,
        },
    }

    local ok, err = M.save(manifest)
    if not ok then
        return nil, err
    end
    return manifest
end

-- ============================================================================
-- Dependencies
-- ============================================================================

---@class OrchVcpkgDependency
---@field name string
---@field features string[]
---@field default_features? boolean
---@field host? boolean
---@field platform? string
---@field version? string constraint (`version>=`)
---@field entry any the raw entry (string or table)

---@param manifest OrchVcpkgManifest
---@return any[] dependencies list (possibly empty)
local function dependency_list(manifest)
    local list = manifest and manifest.data and manifest.data.dependencies
    return type(list) == "table" and list or {}
end

---@param entry any
---@return string?
local function entry_name(entry)
    if type(entry) == "string" then
        return entry
    end
    if type(entry) == "table" and type(entry.name) == "string" then
        return entry.name
    end
    return nil
end

--- Normalized view of the manifest dependencies, in file order.
---@param manifest OrchVcpkgManifest
---@return OrchVcpkgDependency[]
function M.dependencies(manifest)
    local out = {}
    for _, entry in ipairs(dependency_list(manifest)) do
        local name = entry_name(entry)
        if name then
            local features = {}
            if type(entry) == "table" and type(entry.features) == "table" then
                for _, feature in ipairs(entry.features) do
                    if type(feature) == "string" then
                        features[#features + 1] = feature
                    end
                end
            end
            -- `false` is a meaningful value here (`default-features: false`,
            -- `host: false`), so copy each key explicitly: `a and b or nil`
            -- would turn false into nil.
            local record = { name = name, features = features, entry = entry }
            if type(entry) == "table" then
                if entry["default-features"] ~= nil then
                    record.default_features = entry["default-features"]
                end
                if entry.host ~= nil then
                    record.host = entry.host
                end
                if entry.platform ~= nil then
                    record.platform = entry.platform
                end
                record.version = entry["version>="] or entry.version
            end
            out[#out + 1] = record
        end
    end
    return out
end

--- Index of `name` in the raw dependency list.
---@param manifest OrchVcpkgManifest
---@param name string
---@return integer? index
---@return any? entry
function M.find(manifest, name)
    for index, entry in ipairs(dependency_list(manifest)) do
        if entry_name(entry) == name then
            return index, entry
        end
    end
    return nil
end

---@param manifest OrchVcpkgManifest
---@param name string
---@return boolean
function M.has_dependency(manifest, name)
    return M.find(manifest, name) ~= nil
end

--- Adds a dependency. A bare port name stays a plain string entry; a feature or
--- a version constraint upgrades it to the object form vcpkg expects.
---@param manifest OrchVcpkgManifest
---@param name string
---@param opts? { features?: string[], version?: string, default_features?: boolean }
---@return any? entry
---@return string? error
function M.add_dependency(manifest, name, opts)
    name = vim.trim(name or "")
    if name == "" then
        return nil, "a dependency needs a name"
    end
    if M.has_dependency(manifest, name) then
        return nil, ("%q is already a dependency"):format(name)
    end

    opts = opts or {}
    local features = opts.features or {}
    local entry
    if #features == 0 and opts.version == nil and opts.default_features == nil then
        entry = name
    else
        entry = { name = name }
        if opts.version ~= nil and opts.version ~= "" then
            entry["version>="] = opts.version
        end
        if #features > 0 then
            entry.features = vim.deepcopy(features)
        end
        if opts.default_features ~= nil then
            entry["default-features"] = opts.default_features
        end
    end

    manifest.data = manifest.data or {}
    local list = dependency_list(manifest)
    list[#list + 1] = entry
    manifest.data.dependencies = list
    return entry
end

---@param manifest OrchVcpkgManifest
---@param name string
---@return boolean removed
function M.remove_dependency(manifest, name)
    local list = manifest and manifest.data and manifest.data.dependencies
    if type(list) ~= "table" then
        return false
    end
    for index, entry in ipairs(list) do
        if entry_name(entry) == name then
            table.remove(list, index)
            return true
        end
    end
    return false
end

--- Collapses an object entry back to the bare string form when `name` is all
--- that is left, so removing the last constraint does not reshape the file.
---@param manifest OrchVcpkgManifest
---@param name string
local function collapse(manifest, name)
    local index, entry = M.find(manifest, name)
    if not index or type(entry) ~= "table" then
        return
    end
    for key in pairs(entry) do
        if key ~= "name" then
            return
        end
    end
    manifest.data.dependencies[index] = name
end

--- The object form of a dependency, upgrading a bare string in place.
---@param manifest OrchVcpkgManifest
---@param name string
---@return table? entry
local function object_entry(manifest, name)
    local index, entry = M.find(manifest, name)
    if not index then
        return nil
    end
    if type(entry) == "string" then
        entry = { name = entry }
        manifest.data.dependencies[index] = entry
    end
    return entry
end

--- Sets the feature list of a dependency, converting a string entry to the
--- object form when features are added and back when they are all removed.
---@param manifest OrchVcpkgManifest
---@param name string
---@param features string[]
---@return boolean ok
---@return string? error
function M.set_features(manifest, name, features)
    local entry = object_entry(manifest, name)
    if not entry then
        return false, ("%q is not a dependency"):format(name)
    end

    features = features or {}
    if #features == 0 then
        entry.features = nil
        collapse(manifest, name)
        return true
    end

    entry.features = vim.deepcopy(features)
    return true
end

-- ============================================================================
-- Per-dependency constraints
-- ============================================================================

--- Sentinel: passing it as a constraint value REMOVES that key.
---
--- A plain `nil` cannot carry "remove" in a Lua table (it means "not there"),
--- and `false` is a meaningful value for `default-features`/`host`.
M.CLEAR = setmetatable({}, {
    __tostring = function()
        return "vcpkg.CLEAR"
    end,
})

--- User-facing constraint name -> manifest key.
local CONSTRAINT_KEYS = {
    version = "version>=",
    default_features = "default-features",
    host = "host",
    platform = "platform",
}

--- Keys `M.set_constraint` understands, in display order.
M.CONSTRAINT_FIELDS = { "version", "default_features", "host", "platform" }

--- Sets and/or clears constraints of one dependency.
---
--- `changes` maps a constraint name (`version`, `default_features`, `host`,
--- `platform`) to its new value; `M.CLEAR` removes the key and an absent key is
--- left alone. The entry is upgraded to the object form to write anything and
--- collapsed back to a bare string when the last constraint goes away.
---@param manifest OrchVcpkgManifest
---@param name string
---@param changes table<string, any>
---@return boolean ok
---@return string? error
function M.set_constraint(manifest, name, changes)
    local entry = object_entry(manifest, name)
    if not entry then
        return false, ("%q is not a dependency"):format(name)
    end

    for field, value in pairs(changes or {}) do
        local key = CONSTRAINT_KEYS[field]
        if key then
            if value == M.CLEAR then
                entry[key] = nil
            elseif value ~= nil then
                entry[key] = value
            end
        end
    end

    collapse(manifest, name)
    return true
end

-- ============================================================================
-- Version overrides (`overrides`)
-- ============================================================================

---@class OrchVcpkgOverride
---@field name string
---@field version string
---@field port_version? integer
---@field entry table the raw override object

---@param manifest OrchVcpkgManifest
---@return table[] overrides list (possibly empty)
local function override_list(manifest)
    local list = manifest and manifest.data and manifest.data.overrides
    return type(list) == "table" and list or {}
end

--- Overrides in file order.
---@param manifest OrchVcpkgManifest
---@return OrchVcpkgOverride[]
function M.overrides(manifest)
    local out = {}
    for _, entry in ipairs(override_list(manifest)) do
        if type(entry) == "table" and type(entry.name) == "string" then
            out[#out + 1] = {
                name = entry.name,
                version = tostring(entry.version or ""),
                port_version = entry["port-version"],
                entry = entry,
            }
        end
    end
    return out
end

--- Index of the override pinning `name`.
---@param manifest OrchVcpkgManifest
---@param name string
---@return integer? index
---@return table? entry
function M.find_override(manifest, name)
    for index, entry in ipairs(override_list(manifest)) do
        if type(entry) == "table" and entry.name == name then
            return index, entry
        end
    end
    return nil
end

--- Formats a version with its port revision as shown by vcpkg.
function M.version_label(version, revision)
    if version and revision and revision > 0 then
        return ("%s#%d"):format(version, revision)
    end
    return version
end

--- The version `name` is pinned to, if any.
---@param manifest OrchVcpkgManifest
---@param name string
---@return string? version
function M.override_version(manifest, name)
    local _, entry = M.find_override(manifest, name)
    return entry and entry.version or nil
end

function M.override_label(manifest, name)
    local _, entry = M.find_override(manifest, name)
    return entry and M.version_label(entry.version, tonumber(entry["port-version"])) or nil
end

--- Pins `name` to `version`, replacing an existing override.
---@param manifest OrchVcpkgManifest
---@param name string
---@param version string
---@param port_version? integer
---@return boolean ok
---@return string? error
function M.set_override(manifest, name, version, port_version)
    name = vim.trim(name or "")
    version = vim.trim(version or "")
    if name == "" or version == "" then
        return false, "an override needs a port name and a version"
    end

    local entry = { name = name, version = version }
    if type(port_version) == "number" and port_version > 0 then
        entry["port-version"] = port_version
    end

    local index = M.find_override(manifest, name)
    manifest.data = manifest.data or {}
    local list = override_list(manifest)
    if index then
        list[index] = entry
    else
        list[#list + 1] = entry
        manifest.data.overrides = list
    end

    -- A port pinned by an override does not need its `version>=` constraint to
    -- agree: the override is what vcpkg resolves. Drop the constraint so the
    -- manifest does not carry two contradictory versions.
    local _, dependency = M.find(manifest, name)
    if type(dependency) == "table" then
        dependency["version>="] = nil
        collapse(manifest, name)
    end

    return true
end

--- Removes the override of `name`.
---@param manifest OrchVcpkgManifest
---@param name string
---@return boolean removed
function M.remove_override(manifest, name)
    local list = manifest and manifest.data and manifest.data.overrides
    if type(list) ~= "table" then
        return false
    end
    for index, entry in ipairs(list) do
        if type(entry) == "table" and entry.name == name then
            table.remove(list, index)
            return true
        end
    end
    return false
end

-- ============================================================================
-- Manifest fields
-- ============================================================================

--- The version key this manifest uses (`version`, `version-semver`, …).
---@param manifest OrchVcpkgManifest
---@return string
function M.version_field(manifest)
    for _, key in ipairs(VERSION_FIELDS) do
        if type(manifest.data[key]) == "string" then
            return key
        end
    end
    return "version"
end

---@param manifest OrchVcpkgManifest
---@param key string
---@return any
function M.get_field(manifest, key)
    return manifest.data[key]
end

--- Sets (or removes, when `value` is nil/empty) a manifest field.
---@param manifest OrchVcpkgManifest
---@param key string
---@param value any
---@return any value
function M.set_field(manifest, key, value)
    manifest.data = manifest.data or {}
    if value == nil or value == "" then
        manifest.data[key] = nil
        return nil
    end
    manifest.data[key] = value
    return value
end

--- `builtin-baseline` value suggested by the local vcpkg checkout.
---
--- The baseline is a vcpkg commit id; taking it from `$VCPKG_ROOT` is what
--- `vcpkg x-update-baseline` does, without shelling out to vcpkg itself.
---@return string? baseline
function M.suggested_baseline()
    local root = M.root()
    if not root then
        return nil
    end
    local ok, result = pcall(function()
        return vim.system({ "git", "-C", root, "rev-parse", "HEAD:versions/baseline.json", "HEAD" }, {
            text = true,
        }):wait()
    end)
    if not ok or result.code ~= 0 then
        return nil
    end
    return vim.trim(result.stdout or ""):match("%s*(%x+)$")
end

--- Enables version resolution for the builtin registry on the first versioned edit.
function M.ensure_baseline(manifest)
    if M.get_field(manifest, "builtin-baseline") then
        return true
    end

    local embedded = M.get_field(manifest, "vcpkg-configuration")
    local path = vim.fs.joinpath(vim.fs.dirname(manifest.path), "vcpkg-configuration.json")
    local external, err = M.load(path)
    if not external then
        return false, err
    end
    local configuration = embedded or external.data
    if type(configuration) == "table" and configuration["default-registry"] ~= nil then
        return true
    end

    local baseline = M.suggested_baseline()
    if not baseline then
        return false, "set builtin-baseline in Manifest fields or configure a default registry first"
    end
    M.set_field(manifest, "builtin-baseline", baseline)
    return true
end

-- ============================================================================
-- The port catalogue ($VCPKG_ROOT/ports)
-- ============================================================================

local catalogue = {
    names = nil,
    described = {},
    index = nil,
    total = nil,
    ports = {},
    versions = {},
    installed = nil,
}

--- The vcpkg checkout the catalogue is read from.
---@return string?
function M.root()
    local root
    if state.is_loaded() then
        local environment = state.cmake_settings().environment or {}
        if environment.VCPKG_ROOT ~= nil then
            root = state.resolve_environment({ VCPKG_ROOT = environment.VCPKG_ROOT }).VCPKG_ROOT
        end
    end
    root = root or vim.env.VCPKG_ROOT
    if not root or root == "" then
        local executable = vim.fn.exepath("vcpkg")
        root = executable ~= "" and vim.fs.dirname(vim.uv.fs_realpath(executable) or executable) or nil
    end
    if root and vim.fn.isdirectory(vim.fs.joinpath(root, "ports")) == 1 then
        return root
    end
    return nil
end

--- Every port name in the local vcpkg checkout (cached for the session).
---@return string[]
function M.ports()
    if catalogue.names then
        return catalogue.names
    end

    local root = M.root()
    if not root then
        catalogue.names = {}
        return catalogue.names
    end

    local names = {}
    local ok, iterator = pcall(vim.fs.dir, vim.fs.joinpath(root, "ports"))
    if ok and type(iterator) == "function" then
        for name, kind in iterator do
            if kind == "directory" then
                names[#names + 1] = name
            end
        end
    end
    table.sort(names)
    catalogue.names = names
    return names
end

--- Drops the cached catalogue (after a vcpkg update, or in tests).
function M.reset_catalogue()
    catalogue = {
        names = nil,
        described = {},
        index = nil,
        total = nil,
        ports = {},
        versions = {},
        installed = nil,
    }
end

--- Drops only the cached install state (after a vcpkg install).
function M.reset_installed()
    catalogue.installed = nil
    catalogue.project_installed = nil
end

---@param manifest table
---@return string
local function manifest_description(manifest)
    local description = manifest.description
    if type(description) == "table" then
        description = table.concat(vim.tbl_filter(function(line)
            return type(line) == "string"
        end, description), " ")
    end
    if type(description) ~= "string" then
        return ""
    end
    return vim.trim((description:gsub("%s+", " ")))
end

---@param manifest table
---@return string?
local function manifest_version(manifest)
    return manifest.version
        or manifest["version-semver"]
        or manifest["version-string"]
        or manifest["version-date"]
end

--- Reads every port manifest once (≈0.3 s for ~3 000 ports) and caches the
--- result, so a search can match descriptions as well as names.
---@return table<string, { description: string, version?: string }> index
---@return integer total
function M.index()
    if catalogue.index then
        return catalogue.index, catalogue.total or 0
    end

    local root = M.root()
    if not root then
        catalogue.index, catalogue.total = {}, 0
        return catalogue.index, 0
    end

    local index = {}
    local total = 0
    for name, kind in vim.fs.dir(vim.fs.joinpath(root, "ports")) do
        if kind == "directory" then
            total = total + 1
            local manifest = M.load(vim.fs.joinpath(root, "ports", name, M.FILE))
            if manifest and type(manifest.data) == "table" then
                index[name] = {
                    description = manifest_description(manifest.data),
                    version = M.version_label(manifest_version(manifest.data), tonumber(manifest.data["port-version"])),
                }
            end
        end
    end

    catalogue.index, catalogue.total = index, total
    catalogue.names = nil
    return index, total
end

-- Project configuration and overlay ports can change what vcpkg lists.
local search_cache, search_logs = {}, {}
local SEARCH_CACHE_SECONDS = 300

function M.executable()
    local root = M.root() or vim.env.VCPKG_ROOT
    if root and root ~= "" then
        local name = vim.fn.has("win32") == 1 and "vcpkg.exe" or "vcpkg"
        local executable = vim.fs.joinpath(root, name)
        if vim.fn.executable(executable) == 1 then
            return vim.fn.fnamemodify(executable, ":p")
        end
    end
    local executable = vim.fn.exepath("vcpkg")
    return executable ~= "" and executable or nil
end

local function decode_catalogue(stdout)
    local ok, decoded = pcall(vim.json.decode, stdout or "")
    if not ok or type(decoded) ~= "table" then
        return nil
    end
    local index = {}
    for key, record in pairs(decoded) do
        if type(key) == "string" and key:match("^[a-z0-9][a-z0-9%-]*$")
            and type(record) == "table" and record.package_name == key and type(record.version) == "string" then
            index[key] = {
                description = manifest_description(record),
                version = M.version_label(record.version, tonumber(record.port_version)),
            }
        end
    end
    return next(index) and index or nil
end

--- Loads the full CLI catalogue without blocking Neovim. Concurrent browsers
--- for the same project share a request and its name-keyed in-memory index.
function M.load_search_index(directory, callback, refresh, environment)
    local executable = M.executable()
    if not executable then
        callback(M.index())
        return
    end
    directory = vim.fn.fnamemodify(directory, ":p")
    local root = M.root()
    local env = vim.tbl_extend("force", {}, environment or {}, root and { VCPKG_ROOT = root } or {})
    local key = table.concat({
        directory, executable, env.VCPKG_ROOT or vim.env.VCPKG_ROOT or "",
        env.VCPKG_OVERLAY_PORTS or vim.env.VCPKG_OVERLAY_PORTS or "",
        env.VCPKG_OVERLAY_TRIPLETS or vim.env.VCPKG_OVERLAY_TRIPLETS or "",
    }, "\n")
    local cached = search_cache[key]
    if cached and cached.callbacks then
        cached.callbacks[#cached.callbacks + 1] = callback
        return
    elseif cached and not refresh and os.time() < cached.expires then
        callback(cached.index)
        return
    end

    local request = { callbacks = { callback } }
    search_cache[key] = request
    local function finish(result)
        search_logs[directory] = {
            ("%s search --x-json"):format(executable),
            ("Directory %s · exit %d"):format(directory, result.code),
            result.stderr or "",
            result.stdout or "",
        }
        local index = result.code == 0 and decode_catalogue(result.stdout) or nil
        local ttl = index and SEARCH_CACHE_SECONDS or 15
        index = index or M.index()
        search_cache[key] = { index = index, expires = os.time() + ttl }
        for _, done in ipairs(request.callbacks) do
            done(index)
        end
    end

    local ok = pcall(vim.system, { executable, "search", "--x-json" }, {
        cwd = directory,
        env = env,
        text = true,
        timeout = 15000,
    }, vim.schedule_wrap(finish))
    if not ok then
        finish({ code = -1, stderr = "Could not start vcpkg" })
    end
end

function M.search_log(directory)
    local log = search_logs[vim.fn.fnamemodify(directory, ":p")]
    return log and vim.split(table.concat(log, "\n"), "\n", { plain = true }) or nil
end

--- Description/version/homepage of a port, read from its manifest on demand
--- (or straight from the cached index).
---@param name string
---@return { description: string, version?: string, homepage?: string }?
function M.describe(name)
    if type(name) ~= "string" or name == "" then
        return nil
    end
    if catalogue.index then
        return catalogue.index[name]
    end
    if catalogue.described[name] ~= nil then
        return catalogue.described[name] or nil
    end

    local root = M.root()
    if not root then
        return nil
    end

    local manifest = M.load(vim.fs.joinpath(root, "ports", name, M.FILE))
    local info
    if manifest and manifest.exists and type(manifest.data) == "table" then
        info = {
            description = manifest_description(manifest.data),
            version = M.version_label(manifest_version(manifest.data), tonumber(manifest.data["port-version"])),
            homepage = type(manifest.data.homepage) == "string" and manifest.data.homepage or nil,
        }
    end

    catalogue.described[name] = info or false
    return info
end

--- Everything the UI needs about one port: what it is, which version the
--- checkout ships, its homepage, and its named feature set.
---
--- Features come from the port manifest (`features`, with their own
--- descriptions) and `default-features` marks the ones the port enables by
--- itself — that is the difference the feature picker has to show.
---@param name string
---@param directory? string Explicit overlay port directory.
---@return { name: string, description: string, version?: string, homepage?: string, default_features: string[], features: { name: string, description: string }[] }?
function M.port(name, directory)
    if type(name) ~= "string" or name == "" then
        return nil
    end
    local key = directory or name
    if catalogue.ports[key] ~= nil then
        return catalogue.ports[key] or nil
    end
    if not directory then
        local root = M.root()
        if not root then return nil end
        directory = vim.fs.joinpath(root, "ports", name)
    end
    local manifest = M.load(vim.fs.joinpath(directory, M.FILE))
    local port
    if manifest and manifest.exists and type(manifest.data) == "table" then
        local data = manifest.data
        local features = {}
        if type(data.features) == "table" then
            for feature, definition in pairs(data.features) do
                local description = ""
                if type(definition) == "table" and type(definition.description) == "string" then
                    description = vim.trim((definition.description:gsub("%s+", " ")))
                end
                features[#features + 1] = { name = feature, description = description }
            end
            table.sort(features, function(left, right)
                return left.name < right.name
            end)
        end

        local default_features = {}
        if type(data["default-features"]) == "table" then
            for _, feature in ipairs(data["default-features"]) do
                if type(feature) == "string" then
                    default_features[#default_features + 1] = feature
                end
            end
        end

        port = {
            name = name,
            description = manifest_description(data),
            version = M.version_label(manifest_version(data), tonumber(data["port-version"])),
            homepage = type(data.homepage) == "string" and data.homepage or nil,
            license = type(data.license) == "string" and data.license or nil,
            supports = type(data.supports) == "string" and data.supports or nil,
            default_features = default_features,
            features = features,
        }
    end

    catalogue.ports[key] = port or false
    return port
end

-- ============================================================================
-- The versions database (`$VCPKG_ROOT/versions/<letter>-/<port>.json`)
-- ============================================================================

--- Where the versions file of `name` lives in the local checkout.
---
--- vcpkg stores one file per port under the first letter of the name plus a
--- dash: `versions/z-/zlib.json`.
---@param name string
---@return string?
function M.versions_path(name)
    local root = M.root()
    if not root or type(name) ~= "string" or name == "" then
        return nil
    end
    return vim.fs.joinpath(root, "versions", name:sub(1, 1):lower() .. "-", name .. ".json")
end

--- Every version of `name` the checkout's versions database knows, newest
--- first (that is the order vcpkg writes them in), with the port revision.
---@param name string
---@return { version: string, label: string, scheme: string, port_version?: integer, git_tree?: string }[]
function M.versions(name)
    if catalogue.versions[name] ~= nil then
        return catalogue.versions[name]
    end

    local out = {}
    local path = M.versions_path(name)
    if path and vim.fn.filereadable(path) == 1 then
        local ok, text = pcall(vim.fn.readfile, path)
        if ok and type(text) == "table" then
            local decoded_ok, decoded = pcall(vim.json.decode, table.concat(text, "\n"))
            if decoded_ok and type(decoded) == "table" and type(decoded.versions) == "table" then
                for _, record in ipairs(decoded.versions) do
                    if type(record) == "table" then
                        local version, scheme
                        for _, key in ipairs(VERSION_FIELDS) do
                            if type(record[key]) == "string" then
                                version, scheme = record[key], key
                                break
                            end
                        end
                        if version then
                            local port_version = tonumber(record["port-version"])
                            out[#out + 1] = {
                                version = version,
                                scheme = scheme,
                                port_version = port_version,
                                git_tree = type(record["git-tree"]) == "string" and record["git-tree"] or nil,
                                -- vcpkg prints a port revision as `1.2.11#9`.
                                label = M.version_label(version, port_version),
                            }
                        end
                    end
                end
            end
        end
    end

    catalogue.versions[name] = out
    return out
end

-- ============================================================================
-- Installed versions (the vcpkg `status` file)
-- ============================================================================

--- Parses a vcpkg `status` file: blank-line separated blocks with
--- `Package:`/`Version:` lines.
---@param text string
---@return table<string, string> name -> installed version
function M.parse_status(text)
    local out = {}
    local record = {}
    for line in ((text or "") .. "\n\n"):gmatch("([^\n]*)\n") do
        if line:match("^%s*$") then
            if record.Package and record.Version and not record.Feature
                and (not record.Status or record.Status:match("%sinstalled$")) then
                out[record.Package] = M.version_label(record.Version, tonumber(record["Port-Version"]))
            end
            record = {}
        else
            local field, value = line:match("^([%w%-]+):%s*(.-)%s*$")
            if field then
                record[field] = value
            end
        end
    end
    return out
end

local function read_status(path)
    local ok, lines = pcall(vim.fn.readfile, path)
    return ok and M.parse_status(table.concat(lines, "\n")) or {}
end

function M.classic_installed()
    local root = M.root()
    return root and read_status(vim.fs.joinpath(root, "installed", "vcpkg", "status")) or {}
end

--- Status files that can describe this project's install tree, best first:
--- the manifest-mode tree under the source and build directories (vcpkg puts
--- it in `vcpkg_installed`), then classic mode's `$VCPKG_ROOT/installed`.
---@param project_only? boolean Exclude the shared classic install tree.
---@return string[]
function M.status_candidates(project_only)
    local out = {}
    local roots = { M.dir() }
    if state.is_loaded() then
        local ok, cmake = pcall(require, "orchlaunch.cmake")
        if ok and type(cmake) == "table" and type(cmake.binary_dir) == "function" then
            local built = select(2, pcall(cmake.binary_dir))
            if type(built) == "string" and built ~= "" and built ~= roots[1] then
                roots[#roots + 1] = built
            end
        end
    end

    for _, dir in ipairs(roots) do
        if type(dir) == "string" and dir ~= "" then
            out[#out + 1] = vim.fs.joinpath(dir, "vcpkg_installed", "vcpkg", "status")
            local ok, iterator = pcall(vim.fs.dir, vim.fs.joinpath(dir, "vcpkg_installed"))
            if ok and type(iterator) == "function" then
                for triplet, kind in iterator do
                    if kind == "directory" then
                        out[#out + 1] = vim.fs.joinpath(dir, "vcpkg_installed", triplet, "vcpkg", "status")
                    end
                end
            end
        end
    end

    local vcpkg_root = not project_only and M.root()
    if vcpkg_root then
        out[#out + 1] = vim.fs.joinpath(vcpkg_root, "installed", "vcpkg", "status")
    end

    return out
end

--- Reads installed package versions from the available status files.
---@param project_only? boolean Exclude the shared classic install tree.
---@return table<string, string>
function M.installed(project_only)
    local key = project_only and "project_installed" or "installed"
    if catalogue[key] then
        return catalogue[key]
    end

    local installed = {}
    for _, path in ipairs(M.status_candidates(project_only)) do
        if vim.fn.filereadable(path) == 1 then
            for name, version in pairs(read_status(path)) do
                installed[name] = installed[name] or version
            end
        end
    end

    catalogue[key] = installed
    return installed
end

--- The installed version of one port, if the install tree is known.
---@param name string
---@param project_only? boolean
---@return string? version
function M.installed_version(name, project_only)
    return M.installed(project_only)[name]
end

-- ============================================================================
-- Search: scored on the NAME and on the DESCRIPTION
-- ============================================================================

--- Splits a query on separators while retaining C++ and dotted names.
function M.tokens(query)
    local out = {}
    for token in ((query or ""):lower()):gmatch("[%w%+%.]+") do
        out[#out + 1] = token
    end
    return out
end

--- Allows one insertion, deletion, substitution, or adjacent transposition.
local function one_edit(left, right)
    local difference = #left - #right
    if math.abs(difference) > 1 then
        return false
    end
    for at = 1, math.min(#left, #right) do
        if left:byte(at) ~= right:byte(at) then
            if difference > 0 then
                return left:sub(at + 1) == right:sub(at)
            elseif difference < 0 then
                return left:sub(at) == right:sub(at + 1)
            end
            return left:sub(at + 1) == right:sub(at + 1)
                or (left:byte(at) == right:byte(at + 1)
                    and left:byte(at + 1) == right:byte(at)
                    and left:sub(at + 2) == right:sub(at + 2))
        end
    end
    return true
end

local function token_in_name(token, name)
    if name == token then
        return 300
    end
    local at = name:find(token, 1, true)
    if at then
        return at == 1 and 220 or 150
    end
    if #token >= 4 then
        for word in name:gmatch("[%w%+%.]+") do
            if one_edit(token, word) then
                return 120
            end
        end
        if one_edit(token, name) then
            return 120
        end
    end
    if #token >= 3 then
        local position = 1
        for index = 1, #token do
            local found = name:find(token:sub(index, index), position, true)
            if not found then
                return 0
            end
            position = found + 1
        end
        return 55
    end
    return 0
end

local function token_in_description(token, description)
    local at = description:find(token, 1, true)
    local best = 0
    while at do
        local before = description:sub(at - 1, at - 1)
        if at == 1 or not before:match("%w") then
            return description:sub(at + #token, at + #token):match("%w") and 75 or 85
        end
        if #token >= 4 then
            best = 45
        end
        at = description:find(token, at + 1, true)
    end
    if best == 0 and #token >= 4 then
        for word in description:gmatch("[%w%+%.]+") do
            if one_edit(token, word) then
                return 35
            end
        end
    end
    return best
end

local function score_tokens(needle, tokens, name, description)
    name = name:lower()
    description = (description or ""):lower()
    local score = name == needle and 1000 or token_in_name(needle, name)
    local matched = 0
    for _, token in ipairs(tokens) do
        local best = math.max(token_in_name(token, name), token_in_description(token, description))
        if best > 0 then
            matched = matched + 1
            score = score + best
        end
    end
    if matched > 0 and description:find(needle, 1, true) then
        score = score + 60
    end
    return score, matched, #tokens
end

--- Scores `name`/`description` against `query`.
---
--- Every token has to match either the name or the description (AND), which
--- is what makes a two-word query precise; a literal full-query hit on the name
--- scores far higher than a per-word description hit, so names stay on top.
---@param query string
---@param name string
---@param description? string
---@return integer score sum of the best per-token hits
---@return integer matched how many tokens matched
---@return integer needed how many tokens the query had
function M.score(query, name, description)
    local needle = vim.trim((query or ""):lower())
    return score_tokens(needle, M.tokens(needle), name, description)
end

--- Ranks `names` against `query` using the catalogue scorer.
---
--- Pure, so the ordering is testable without a checkout.
---@param names string[]
---@param query string
---@return string[] matches
function M.rank(names, query)
    local needle = vim.trim((query or ""):lower())
    if needle == "" then
        return names
    end

    local tokens = M.tokens(needle)
    local scored = {}
    for order, name in ipairs(names) do
        local score, matched = score_tokens(needle, tokens, name)
        if matched > 0 then
            scored[#scored + 1] = { name = name, score = score, order = order }
        end
    end

    table.sort(scored, function(left, right)
        if left.score ~= right.score then
            return left.score > right.score
        end
        return left.order < right.order
    end)

    local out = {}
    for _, entry in ipairs(scored) do
        out[#out + 1] = entry.name
    end
    return out
end

--- Ports matching `query`, best match first.
---
--- A port qualifies when every query word hits its name or its description; if
--- no port matches all words, the ones matching most of them are returned
--- instead, so a two-word query over a small catalogue is not silent.
---@param query string
---@param limit? integer default 150
---@param index? table<string, { description: string, version?: string }>
---@return { name: string, description: string, version?: string, score: integer }[] results
---@return integer matched total matches before the limit
function M.search(query, limit, index)
    limit = limit or 150
    index = index or M.index()
    local needle = vim.trim((query or ""):lower())

    local entries = {}
    for name, info in pairs(index) do
        entries[#entries + 1] = {
            name = name,
            description = info.description or "",
            version = info.version,
            score = 0,
        }
    end
    table.sort(entries, function(left, right)
        return left.name < right.name
    end)

    if needle ~= "" then
        local strict, loose = {}, {}
        local tokens = M.tokens(needle)
        for _, entry in ipairs(entries) do
            local score, matched, needed = score_tokens(needle, tokens, entry.name, entry.description)
            entry.score = score
            if matched >= needed and needed > 0 then
                strict[#strict + 1] = entry
            elseif matched > 0 then
                entry.matched = matched
                loose[#loose + 1] = entry
            end
        end

        if #strict > 0 then
            table.sort(strict, function(left, right)
                if left.score ~= right.score then
                    return left.score > right.score
                end
                return left.name < right.name
            end)
            entries = strict
        else
            table.sort(loose, function(left, right)
                if left.matched ~= right.matched then
                    return left.matched > right.matched
                end
                if left.score ~= right.score then
                    return left.score > right.score
                end
                return left.name < right.name
            end)
            entries = loose
        end
    end

    local out = {}
    for position = 1, math.min(#entries, limit) do
        out[#out + 1] = entries[position]
    end
    return out, #entries
end

return M
