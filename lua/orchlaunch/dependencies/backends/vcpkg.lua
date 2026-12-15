local config = require("orchlaunch.config")
local vcpkg = require("orchlaunch.vcpkg")

local M = { label = "vcpkg", import_label = "Import classic packages…" }

local function read(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local text = file:read("*a")
    file:close()
    return text
end

local function entries(document)
    return document.data.dependencies or {}
end

local function dependency_name(entry)
    return type(entry) == "table" and entry.name or entry
end

local function port_name(value)
    return type(value) == "string" and value:match("^[a-z0-9][a-z0-9%-]*$") ~= nil
end

local function version_parts(label)
    local version, revision = label:match("^(.*)#(%d+)$")
    return version or label, tonumber(revision) or 0
end

local function numeric_parts(value)
    local parts = {}
    for part in value:gmatch("%d+") do parts[#parts + 1] = tonumber(part) end
    return parts
end

local function compare_parts(left, right, identifiers)
    for index = 1, math.max(#left, #right) do
        local a, b = left[index], right[index]
        if a ~= b then
            if a == nil then return -1 end
            if b == nil then return 1 end
            if identifiers then
                local number_a, number_b = tonumber(a), tonumber(b)
                if number_a and number_b then
                    a, b = number_a, number_b
                elseif number_a or number_b then
                    return number_a and -1 or 1
                end
            end
            if a ~= b then return a > b and 1 or -1 end
        end
    end
    return 0
end

local function prerelease_parts(version)
    local identifiers = {}
    for identifier in (version or ""):gmatch("[^%.]+") do identifiers[#identifiers + 1] = identifier end
    return identifiers
end

-- vcpkg only orders versions within the same scheme. A version-string
-- supports port revision comparisons for identical upstream versions.
local function newer(candidate, current, scheme)
    local left, left_revision = version_parts(candidate)
    local right, right_revision = version_parts(current)
    if left == right then return left_revision > right_revision end
    if scheme == "version-string" then return false end

    left, right = left:gsub("%+.*$", ""), right:gsub("%+.*$", "")
    local left_core, left_pre = left:match("^([%d%.]+)%-(.+)$")
    local right_core, right_pre = right:match("^([%d%.]+)%-(.+)$")
    if scheme == "version-date" then
        left_core, right_core, left_pre, right_pre = left, right, nil, nil
    end
    local compared = compare_parts(numeric_parts(left_core or left), numeric_parts(right_core or right))
    if compared ~= 0 then return compared > 0 end
    if left_pre ~= right_pre then
        if not left_pre or not right_pre then return left_pre == nil end
        compared = compare_parts(prerelease_parts(left_pre), prerelease_parts(right_pre), true)
        if compared ~= 0 then return compared > 0 end
    end
    return left_revision > right_revision
end

local function platform_triplet()
    local system = vim.uv.os_uname()
    local arch = ({ x86_64 = "x64", amd64 = "x64", aarch64 = "arm64", arm64 = "arm64", i686 = "x86" })[system.machine]
    local os_name = vim.fn.has("win32") == 1 and "windows"
        or ({ Linux = "linux", Darwin = "osx", FreeBSD = "freebsd" })[system.sysname]
    return arch and os_name and (arch .. "-" .. os_name) or nil
end

local function status_file(root)
    return vim.fs.joinpath(root, "vcpkg", "status")
end

function M.open()
    vcpkg.reset_catalogue()
    local path = vcpkg.path()
    local document, err = vcpkg.load(path)
    local directory = vim.fs.dirname(path)
    local registry_path = vim.fs.joinpath(directory, "vcpkg-configuration.json")
    local registry, registry_err = vcpkg.load(registry_path)
    local environment, configured = {}, {}
    local state = require("orchlaunch.state")
    if state.is_loaded() then
        local cmake = require("orchlaunch.cmake")
        local spec = cmake.configure_spec()
        environment = spec.env or {}
        local preset = cmake.resolved("configure") or {}
        for key, value in pairs(preset.cacheVariables or {}) do
            configured[key] = type(value) == "table" and value.value or value
        end
        for _, argument in ipairs(spec.args) do
            local key, value = argument:match("^%-D(VCPKG_[%u_]+)[^=]*=(.*)$")
            if key then configured[key] = value end
        end
    end
    local self = setmetatable({
        path = path,
        directory = directory,
        root = vcpkg.root(),
        executable = vcpkg.executable(),
        registry_path = registry_path,
        external_registry = registry and registry.data,
        registry_exists = registry_err ~= nil or (registry and registry.exists),
        registry_error = registry_err,
        environment = environment,
        triplet = configured.VCPKG_TARGET_TRIPLET or environment.VCPKG_DEFAULT_TRIPLET or vim.env.VCPKG_DEFAULT_TRIPLET or platform_triplet(),
        host_triplet = configured.VCPKG_HOST_TRIPLET or environment.VCPKG_DEFAULT_HOST_TRIPLET or vim.env.VCPKG_DEFAULT_HOST_TRIPLET,
        install_root = vim.fs.joinpath(directory, "vcpkg_installed"),
        install_roots = {},
        failed_packages = {},
        disk = read(path),
    }, { __index = M })

    for _, status in ipairs(vcpkg.status_candidates(true)) do
        if vim.fn.filereadable(status) == 1 then
            local root = vim.fs.dirname(vim.fs.dirname(status))
            self.install_roots[#self.install_roots + 1] = root
            if #self.install_roots == 1 then
                self.install_root = root
            end
        end
    end
    if not vim.tbl_contains(self.install_roots, vim.fs.joinpath(directory, "vcpkg_installed")) then
        self.install_roots[#self.install_roots + 1] = vim.fs.joinpath(directory, "vcpkg_installed")
    end
    if type(configured.VCPKG_INSTALLED_DIR) == "string" and configured.VCPKG_INSTALLED_DIR ~= "" then
        local install_root = configured.VCPKG_INSTALLED_DIR
        self.install_root = config.is_absolute(install_root) and install_root or vim.fs.joinpath(directory, install_root)
        if not vim.tbl_contains(self.install_roots, self.install_root) then
            table.insert(self.install_roots, 1, self.install_root)
        end
    end
    self.default_triplet = self.triplet
    self.default_host_triplet = self.host_triplet or platform_triplet()
    self:refresh_installed()
    return self, document, err
end

function M:search(query, catalogue)
    return vcpkg.search(query, math.huge, catalogue)
end

function M:catalogue(callback, refresh)
    vcpkg.load_search_index(self.directory, callback, refresh, self.environment)
end

function M:context_label()
    return self.triplet
end

function M:refresh_installed()
    local text = read(status_file(self.install_root)) or ""
    local installed, host = {}, {}
    for block in (text .. "\n\n"):gmatch("(.-)\n%s*\n") do
        local architecture = ("\n" .. block):match("\nArchitecture:%s*([^%s]+)")
        local target_triplet = self.triplet or self.default_triplet
        local host_triplet = self.host_triplet or self.default_host_triplet
        if not architecture or architecture == target_triplet or architecture == host_triplet then
            local versions = vcpkg.parse_status(block)
            if not architecture or architecture == target_triplet then
                installed = vim.tbl_extend("force", installed, versions)
            end
            if not architecture or architecture == host_triplet then
                host = vim.tbl_extend("force", host, versions)
            end
        end
    end
    self.installed, self.host_installed = installed, host
end

function M:source_for(document)
    return vcpkg.get_field(document, "vcpkg-configuration") or self.external_registry or {}
end

function M:overlay_source(document, name)
    local settings = self:source_for(document)
    local configured = type(settings) == "table" and settings["overlay-ports"] or nil
    local paths = type(configured) == "table" and vim.deepcopy(configured) or {}
    local env = self.environment.VCPKG_OVERLAY_PORTS or vim.env.VCPKG_OVERLAY_PORTS
    if env and env ~= "" then
        local separator = vim.fn.has("win32") == 1 and ";" or ":"
        vim.list_extend(paths, vim.split(env, separator, { plain = true, trimempty = true }))
    end
    for _, path in ipairs(paths) do
        if type(path) == "string" then
            local directory = config.is_absolute(path) and path or vim.fs.joinpath(self.directory, path)
            local candidate = vim.fs.joinpath(directory, name)
            if vim.fn.filereadable(vim.fs.joinpath(candidate, "portfile.cmake")) == 1 then
                return candidate
            end
            local direct = vcpkg.load(vim.fs.joinpath(directory, "vcpkg.json"))
            if direct and direct.data.name == name then return directory end
        end
    end
    return nil
end

function M:builtin_history(document)
    local registry = self:source_for(document)
    if type(registry) ~= "table" or self.registry_error then return false end
    local default = registry["default-registry"]
    local function empty(setting)
        return setting == nil or (type(setting) == "table" and next(setting) == nil)
    end
    return (default == nil or (type(default) == "table" and default.kind == "builtin"))
        and empty(registry.registries) and empty(registry["overlay-ports"])
        and (self.environment.VCPKG_OVERLAY_PORTS or vim.env.VCPKG_OVERLAY_PORTS or "") == ""
end

function M:requested(document, entry, name)
    local minimum = type(entry) == "table" and entry["version>="] or nil
    local pin = vcpkg.override_label(document, name)
    return pin and ("= " .. pin) or minimum and ("≥ " .. minimum) or nil, pin, minimum
end

function M:upgrade(document, row)
    local name = row.name
    if not row.direct or not row.latest or row.duplicate or not self:builtin_history(document) then
        return nil
    end
    local history = vcpkg.versions(name)
    local by_version = {}
    for _, version in ipairs(history) do by_version[version.label] = version end
    local latest = by_version[row.latest]
    if not latest then
        return nil
    end
    local _, pin, minimum = self:requested(document, entries(document)[row.entry], name)
    local current = pin or minimum or row.installed
    local function can_raise(value)
        local record = by_version[value]
        return record and record.scheme == latest.scheme and newer(latest.label, value, latest.scheme)
    end
    if not can_raise(current) then
        return nil
    end
    if row.installed and row.installed ~= latest.label and not can_raise(row.installed) then
        return nil
    end
    return { kind = "version", row = row, mode = pin and "exact" or "minimum", value = latest.label }
end

function M:rows(document, catalogue, section, query)
    local added, relevant, counts = {}, {}, {}
    for _, entry in ipairs(entries(document)) do
        local name = dependency_name(entry)
        if port_name(name) then counts[name] = (counts[name] or 0) + 1 end
    end
    for index, entry in ipairs(entries(document)) do
        local name = dependency_name(entry)
        if port_name(name) then
            local info = catalogue[name] or vcpkg.describe(name) or {}
            local overlay = self:overlay_source(document, name)
            added[name] = added[name] or {}
            added[name][#added[name] + 1] = {
                key = "direct:" .. index .. ":" .. name, entry = index, name = name, direct = true,
                versioning = counts[name] == 1 and not overlay, overlay = overlay,
                duplicate = counts[name] > 1, description = info.description, latest = info.version,
                installed = (type(entry) == "table" and entry.host and self.host_installed or self.installed)[name],
                requested = self:requested(document, entry, name), broken = self.failed_packages[name],
                qualifier = type(entry) == "table" and (entry.platform or (entry.host and "host")) or nil,
            }
            relevant[name] = info
        end
    end
    local matches = self:search(query, section == "catalogue" and vim.tbl_extend("keep", {}, catalogue, relevant) or relevant)
    local rows = {}
    for _, match in ipairs(matches) do
        local direct = added[match.name]
        if direct then
            for _, row in ipairs(direct) do
                row.upgrade = self:upgrade(document, row)
                rows[#rows + 1] = row
            end
        else
            rows[#rows + 1] = {
                key = "port:" .. match.name, name = match.name, description = match.description,
                latest = match.version, installed = self.installed[match.name],
            }
        end
    end
    return rows
end

function M:details(document, row)
    local name = row.name
    local overlay = row.overlay or (not row.direct and self:overlay_source(document, name))
    local port = ((overlay or self:builtin_history(document)) and vcpkg.port(name, overlay or nil)) or {}
    local entry = row.direct and entries(document)[row.entry] or {}
    entry = type(entry) == "table" and entry or {}
    local selected, defaults, features = {}, {}, {}
    for _, feature in ipairs(entry.features or {}) do selected[feature] = true end
    for _, feature in ipairs(port.default_features or {}) do defaults[feature] = true end
    local toggle = function(feature, enabled)
        return { kind = "feature", row = row, name = feature, enabled = not enabled }
    end
    local versioning = row.versioning
    if row.direct then
        for _, feature in ipairs(port.features or {}) do
            local active = selected[feature.name] == true
            features[#features + 1] = {
                label = feature.name, description = feature.description,
                default = defaults[feature.name], checked = active, change = toggle(feature.name, active),
            }
            selected[feature.name] = nil
        end
        for _, name in ipairs(vim.fn.sort(vim.tbl_keys(selected))) do
            features[#features + 1] = { label = name, checked = true, change = toggle(name, true) }
        end
    end
    local versions = {}
    if self:builtin_history(document) then
        for _, version in ipairs(vcpkg.versions(name)) do
            versions[#versions + 1] = { label = version.label, scheme = version.scheme,
                modes = { minimum = version.scheme ~= "version-string", exact = true } }
        end
    end
    return {
        description = port.description or row.description, license = port.license, homepage = port.homepage,
        supports = port.supports, qualifier = row.qualifier, features = features, versions = versions,
        versioning = versioning,
        version_reset = true,
        version_modes = {
            { key = "minimum", label = "Minimum version" },
            { key = "exact", label = "Exact pin" },
        },
        default_features = row.direct and {
            checked = entry["default-features"] ~= false,
            change = { kind = "defaults", row = row, enabled = entry["default-features"] == false },
        } or nil,
        custom_feature = row.direct and function(feature) return toggle(feature, false) end or nil,
        options = row.direct and {
            { label = "Host dependency", checked = entry.host == true,
                change = { kind = "host", row = row, enabled = entry.host ~= true } },
            { label = "Platform expression", value = entry.platform,
                input = function(value) return { kind = "platform", row = row, value = value } end },
        } or {},
    }
end

function M:pending(original, draft)
    local function by_name(document)
        local ports = {}
        for _, entry in ipairs(entries(document)) do
            local name = dependency_name(entry)
            if port_name(name) then
                ports[name] = ports[name] or {}
                ports[name][#ports[name] + 1] = entry
            end
        end
        return ports
    end

    local before, after = by_name(original), by_name(draft)
    local changed, removed = {}, {}
    for name in pairs(vim.tbl_extend("keep", {}, before, after)) do
        if not vim.deep_equal(before[name], after[name])
            or vcpkg.override_label(original, name) ~= vcpkg.override_label(draft, name) then
            changed[name] = true
            removed[name] = after[name] == nil
        end
    end
    return changed, removed
end

function M:batch(kind, rows)
    local changes = {}
    if kind == "remove" then
        table.sort(rows, function(a, b) return a.entry > b.entry end)
        for _, row in ipairs(rows) do changes[#changes + 1] = { kind = "remove", row = row } end
    elseif kind == "add" then
        for _, row in ipairs(rows) do changes[#changes + 1] = { kind = "add", name = row.name } end
    end
    return changes
end

function M:edit(draft, change)
    local kind, row = change.kind, change.row
    if kind == "create" then
        if not port_name(change.name) or draft.exists or draft.data.name then
            return false, "Enter a valid vcpkg project name"
        end
        draft.data.name, draft.data.version = change.name, "0.1.0"
        draft.data.dependencies = change.dependencies
        return true
    elseif kind == "baseline" then
        vcpkg.set_field(draft, "builtin-baseline", change.value)
        return true
    elseif kind == "add" then
        if not port_name(change.name) then
            return false, "Enter a valid vcpkg port name"
        end
        local added, err = vcpkg.add_dependency(draft, change.name)
        return added ~= nil, err
    end

    local list = entries(draft)
    local entry = row and list[row.entry]
    if not entry or dependency_name(entry) ~= row.name then
        return false, "The selected dependency has changed"
    end
    if kind == "remove" then
        table.remove(list, row.entry)
        -- Keep a global override when another direct entry still uses it.
        if not vcpkg.has_dependency(draft, row.name) then
            vcpkg.remove_override(draft, row.name)
        end
        return true
    end

    if type(entry) == "string" then
        entry = { name = entry }
        list[row.entry] = entry
    end
    if kind == "feature" then
        if not port_name(change.name) then
            return false, "Enter a valid vcpkg feature name"
        end
        local features = vim.tbl_filter(function(name) return name ~= change.name end, entry.features or {})
        if change.enabled then
            features[#features + 1] = change.name
        end
        entry.features = #features > 0 and features or nil
    elseif kind == "defaults" then
        entry["default-features"] = nil
        if not change.enabled then entry["default-features"] = false end
    elseif kind == "host" then
        entry.host = change.enabled or nil
    elseif kind == "platform" then
        entry.platform = change.value ~= "" and change.value or nil
    elseif kind == "version" then
        if not row.versioning then
            return false, "Version selection is unavailable for this dependency"
        end
        if change.mode ~= "default" then
            if type(change.value) ~= "string" or not change.value:match("^[^#%c]+#?%d*$")
                or (change.value:find("#", 1, true) and not change.value:match("#%d+$")) then
                return false, "Enter a version with an optional numeric #revision"
            end
            local valid, err = vcpkg.ensure_baseline(draft)
            if not valid then return false, err end
        end
        entry["version>="] = nil
        vcpkg.remove_override(draft, row.name)
        if change.mode == "exact" then
            local version, revision = version_parts(change.value)
            return vcpkg.set_override(draft, row.name, version, revision)
        elseif change.mode == "minimum" then
            entry["version>="] = change.value
        end
    else
        return false, "Unsupported vcpkg change"
    end
    if vim.tbl_count(entry) == 1 then
        list[row.entry] = row.name
    end
    return true
end

function M:review_notice(original)
    if original.had_comments then
        return "Saving generates JSON without the original comments."
    end
end

function M:preview(original, draft)
    local before = original.exists and config.stringify(vcpkg.document_data(original)) or ""
    local after = config.stringify(vcpkg.document_data(draft))
    return vim.diff(before, after, { result_type = "unified", ctxlen = 2 })
end

function M:apply(draft)
    if self.disk == nil and vim.uv.fs_stat(self.path) then
        return false, "Cannot verify the existing manifest on disk"
    end
    if read(self.path) ~= self.disk then
        return false, "The manifest changed on disk. Reopen the workspace to use the current file."
    end
    local ok, err = vcpkg.save(draft)
    if ok then
        self.disk = read(self.path)
    end
    return ok, err
end

function M:triplets(document)
    local paths = {}
    if self.root then
        paths = { vim.fs.joinpath(self.root, "triplets"), vim.fs.joinpath(self.root, "triplets", "community") }
    end
    local registry = self:source_for(document or { data = {} })
    if type(registry) ~= "table" then registry = {} end
    for _, path in ipairs(type(registry["overlay-triplets"]) == "table" and registry["overlay-triplets"] or {}) do
        paths[#paths + 1] = config.is_absolute(path) and path or vim.fs.joinpath(self.directory, path)
    end
    local seen = {}
    for _, path in ipairs(paths) do
        if vim.fn.isdirectory(path) == 1 then
            for file in vim.fs.dir(path) do
                local name = file:match("^(.*)%.cmake$")
                if name then seen[name] = true end
            end
        end
    end
    return vim.fn.sort(vim.tbl_keys(seen))
end

function M:profiles(document)
    local triplets = self:triplets(document)
    local choices = { { label = "vcpkg default", value = false } }
    for _, name in ipairs(triplets) do
        choices[#choices + 1] = { label = name, value = name }
    end
    local function choice(key, label)
        return {
            label = label, value = self[key] or "vcpkg default", choices = choices,
            set = function(value)
                self[key] = value or self["default_" .. key]
                self:refresh_installed()
            end,
        }
    end
    local roots = {}
    for _, root in ipairs(self.install_roots) do
        roots[#roots + 1] = { label = root, value = root }
    end
    return {
        choice("triplet", "Target triplet"),
        choice("host_triplet", "Host triplet"),
        {
            label = "Install tree", value = self.install_root, choices = roots,
            set = function(root)
                self.install_root = root
                self:refresh_installed()
            end,
        },
    }
end

function M:select_root(path)
    local root = vim.uv.fs_realpath(vim.fn.expand(path))
    if not root or vim.fn.isdirectory(vim.fs.joinpath(root, "ports")) ~= 1 then
        return false, "Choose a vcpkg directory containing ports/"
    end
    local state = require("orchlaunch.state")
    local name = state.is_loaded() and state.active_cmake_profile()
    if name then
        local profile = state.cmake_profile(name)
        local updated = vim.deepcopy(profile)
        updated.environment = updated.environment or {}
        updated.environment.VCPKG_ROOT = root
        state.update_cmake_profile(name, updated)
        local ok, err = state.save()
        if not ok then
            state.update_cmake_profile(name, profile)
            return false, err
        end
    else
        vim.env.VCPKG_ROOT = root
    end
    vcpkg.reset_catalogue()
    self.root, self.executable = vcpkg.root(), vcpkg.executable()
    self.environment.VCPKG_ROOT = self.root
    return true
end

function M:settings(document)
    local exists = document and document.exists or self.disk ~= nil
    document = document or { data = {} }
    local registry = self:source_for(document)
    local rows = {
        { label = "Manifest", value = self.path, file = exists and self.path or nil },
        { label = "vcpkg root", value = self.root or "",
            input = function(path) return self:select_root(path) end },
        { label = "Executable", value = self.executable or "Unavailable" },
        { label = "Registry configuration", value = self.registry_exists and self.registry_path or "Embedded or built-in",
            file = (self.registry_exists or not vcpkg.get_field(document, "vcpkg-configuration"))
                and self.registry_path or self.path },
    }
    if type(registry) == "table" then
        local default = registry["default-registry"]
        rows[#rows + 1] = { label = "Default registry", value = default == vim.NIL and "Disabled"
            or (type(default) == "table" and (default.repository or default.path or default.kind)) or "Built-in" }
        for _, item in ipairs(type(registry.registries) == "table" and registry.registries or {}) do
            rows[#rows + 1] = { label = item.kind or "Registry",
                value = item.repository or item.path or item.baseline or "" }
        end
        for _, path in ipairs(type(registry["overlay-ports"]) == "table" and registry["overlay-ports"] or {}) do
            rows[#rows + 1] = { label = "Overlay ports", value = path }
        end
    end
    if self:argv("update_checkout") then
        rows[#rows + 1] = { label = "Update Git checkout", value = "Fast-forward only", operation = "update_checkout" }
    end
    local baseline = vcpkg.get_field(document, "builtin-baseline")
    rows[#rows + 1] = { label = "Built-in baseline", value = baseline or "Registry default" }
    if self:builtin_history(document) and self.root then
        rows[#rows + 1] = {
            label = "Stage checkout baseline", description = "Updates the built-in registry floor, including transitive ports.",
            action = function()
                local head = vcpkg.suggested_baseline()
                if not head then return nil, "The checkout has no Git baseline" end
                return { kind = "baseline", value = head }
            end,
        }
    end
    return rows
end

function M:importable()
    return vcpkg.classic_installed()
end

function M:argv(operation)
    if operation == "update_checkout" then
        if self.root and vim.uv.fs_stat(vim.fs.joinpath(self.root, ".git")) and vim.fn.executable("git") == 1 then
            return { "git", "-C", self.root, "pull", "--ff-only" }
        end
        return nil
    end
    if not self.executable or (operation ~= "graph" and operation ~= "install") then
        return nil
    end
    local args = { self.executable, operation == "graph" and "depend-info" or "install" }
    if operation == "graph" then args[#args + 1] = "--format=json" end
    if self.root then args[#args + 1] = "--vcpkg-root=" .. self.root end
    if self.triplet then args[#args + 1] = "--triplet=" .. self.triplet end
    if self.host_triplet then args[#args + 1] = "--host-triplet=" .. self.host_triplet end
    args[#args + 1] = "--x-install-root=" .. self.install_root
    return args
end

function M:run(operation, on_output, on_done)
    local args = self:argv(operation)
    if not args then return nil, "vcpkg executable unavailable" end

    local stdout, stderr = {}, {}
    if operation == "install" then self.failed_packages = {} end
    on_output(table.concat(args, " ") .. "\n")
    local ok, job = pcall(vim.system, args, {
        cwd = self.directory,
        env = self.environment,
        text = true,
        stdout = function(_, data)
            if data then
                if operation == "graph" then
                    stdout[#stdout + 1] = data
                else
                    stdout[#stdout + 1] = data
                    on_output(data, data:match("(Installing %d+/%d+[^\r\n]*)"))
                end
            end
        end,
        stderr = function(_, data)
            if data then
                stderr[#stderr + 1] = data
                on_output(data)
            end
        end,
    }, vim.schedule_wrap(function(result)
        if result.code ~= 0 then
            if operation == "install" then
                local output = table.concat(stdout) .. "\n" .. table.concat(stderr)
                for name in output:gmatch("building ([a-z0-9%-]+)[^%s]* failed") do
                    self.failed_packages[name] = true
                end
                self:refresh_installed()
            end
            return on_done(false, ("%s exited with code %d"):format(
                operation == "update_checkout" and "git" or "vcpkg", result.code))
        end
        if operation == "update_checkout" then
            vcpkg.reset_catalogue()
            return on_done(true)
        end
        if operation == "graph" then
            local decoded, graph = pcall(vim.json.decode, table.concat(stdout))
            if not decoded or type(graph) ~= "table" then
                return on_done(false, "vcpkg returned an invalid dependency graph")
            end
            local nodes = {}
            for key, node in pairs(graph) do
                if type(node) == "table" and node.name then
                    local children = {}
                    for _, dependency in ipairs(node.dependencies or {}) do
                        if type(dependency) == "string" then
                            children[#children + 1] = dependency
                        elseif type(dependency) == "table" and dependency.name and dependency.triplet then
                            children[#children + 1] = dependency.name .. ":" .. dependency.triplet
                        end
                    end
                    nodes[key] = {
                        name = node.name, version = vcpkg.version_label(node.version, node["port-version"]),
                        variant = node.triplet, children = children, depth = node.depth,
                    }
                end
            end
            return on_done(true, nodes)
        end
        self:refresh_installed()
        on_done(true)
    end))
    if not ok then return nil, tostring(job) end
    return job
end

return M
