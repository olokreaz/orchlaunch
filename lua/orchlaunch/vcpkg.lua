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
        candidates[#candidates + 1] = state.cmake_source_dir()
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
function M.save(manifest)
    local data = vim.deepcopy(manifest.data or {})
    data["$schema"] = data["$schema"] or M.SCHEMA

    for _, key in ipairs(DROP_WHEN_EMPTY) do
        if type(data[key]) == "table" and next(data[key]) == nil then
            data[key] = nil
        end
    end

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
---@return OrchVcpkgManifest? manifest
---@return string? error
function M.create(dir, name)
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

--- Sets the feature list of a dependency, converting a string entry to the
--- object form when features are added and back when they are all removed.
---@param manifest OrchVcpkgManifest
---@param name string
---@param features string[]
---@return boolean ok
---@return string? error
function M.set_features(manifest, name, features)
    local index, entry = M.find(manifest, name)
    if not index then
        return false, ("%q is not a dependency"):format(name)
    end

    features = features or {}
    if #features == 0 and type(entry) == "table" then
        entry.features = nil
        -- Back to the bare string form when `name` is all that is left.
        local remaining = 0
        for key in pairs(entry) do
            if key ~= "name" then
                remaining = remaining + 1
            end
        end
        if remaining == 0 then
            manifest.data.dependencies[index] = name
        end
        return true
    end

    if type(entry) == "string" then
        manifest.data.dependencies[index] = { name = entry, features = vim.deepcopy(features) }
    else
        entry.features = vim.deepcopy(features)
    end
    return true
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
    local root = vim.env.VCPKG_ROOT
    if type(root) ~= "string" or root == "" or vim.fn.isdirectory(root) == 0 then
        return nil
    end
    local ok, result = pcall(function()
        return vim.system({ "git", "-C", root, "rev-parse", "HEAD" }, { text = true }):wait()
    end)
    if not ok or not result or result.code ~= 0 then
        return nil
    end
    local head = vim.trim(result.stdout or "")
    return head ~= "" and head or nil
end

return M
