local cli = require("orchlaunch.dependencies.conan.cli")
local manifest = require("orchlaunch.dependencies.conan.manifest")
local paths = require("orchlaunch.dependencies.conan.paths")
local search = require("orchlaunch.dependencies.search")
local config = require("orchlaunch.config")

local M = { label = "Conan 2", create_label = "Create conanfile.txt", add_prompt = "Conan reference (name/version)" }

local function object(value)
    return type(value) == "table" and value or {}
end

local function string_value(value)
    if value == nil or value == vim.NIL then return nil end
    if type(value) == "boolean" then return value and "True" or "False" end
    return tostring(value)
end

local function decode_graph(payload)
    local graph = object(object(payload).graph)
    local nodes, recipes, direct = {}, {}, {}
    for id, node in pairs(object(graph.nodes)) do
        local ref = type(node.ref) == "string" and manifest.reference(node.ref) or nil
        if ref and tostring(id) ~= "0" and node.recipe ~= "Consumer" and node.recipe ~= "Cli" then
            local context = node.context == "build" and "build" or "host"
            recipes[context .. ":" .. ref.identity] = node
            local children = {}
            for child, edge in pairs(object(node.dependencies)) do
                if type(edge) == "table" and edge.direct == true then children[#children + 1] = child end
            end
            table.sort(children)
            nodes[id] = {
                name = ref.identity, version = ref.version, variant = context, children = children,
                depth = node.depth, ref = ref, binary = node.binary,
            }
        end
    end
    -- Consumer-to-direct edges also cover tool and test requirements. Depth
    -- can be absent, or differ for a node also reached through another edge.
    for id, consumer in pairs(object(graph.nodes)) do
        if not nodes[id] then
            for child, edge in pairs(object(consumer.dependencies)) do
                if type(edge) == "table" and edge.direct and nodes[child] then
                    local node = nodes[child]
                    node.depth = 0
                    local ref = vim.deepcopy(node.ref)
                    ref.section = node.variant == "build" and "tool_requires" or edge.test == true and "test_requires" or "requires"
                    ref.context = ref.section == "test_requires" and "test" or node.variant
                    ref.editable, ref.source = false, "Resolved from saved Python recipe"
                    direct[#direct + 1] = ref
                end
            end
        end
    end
    return nodes, recipes, direct
end

function M.open()
    local project = paths.project()
    local saved, settings_error = config.load(project.settings_file)
    saved = saved or {}
    local manifest_value = type(saved.manifest) == "string" and saved.manifest or ""
    local output_value = type(saved.output) == "string" and saved.output or ""
    local path, path_error = paths.manifest(manifest_value, project)
    local document, err, disk
    if path then document, err, disk = manifest.open(path) end
    path = path or project.default_manifest
    local out, output_error = paths.output(output_value, project, path)
    local executable = vim.fn.exepath("conan")
    local self = setmetatable({
        path = path, directory = vim.fs.dirname(path), executable = executable ~= "" and executable or nil,
        project = project, manifest_value = manifest_value, output_value = output_value,
        disk = disk, profiles_list = {}, remotes = {},
        host = type(saved.host) == "string" and saved.host or "default",
        build = type(saved.build) == "string" and saved.build or "default",
        out = out, output_error = output_error, settings_overrides = object(saved.host_settings),
        profile_options = object(saved.profile_options), profile_settings = {}, profile_paths = {},
        installed = {}, recipes = {}, inspected = {}, failed = {}, queued = {}, resolved_direct = {},
        recipe_format = path:match("%.py$") and "python" or "text",
    }, { __index = M })
    self.create_label = "Create Conan recipe…"
    self:refresh_installed()
    return self, document, settings_error or path_error or err or output_error
end

function M:context_label()
    return self.host
end

function M:graph_context()
    return "host"
end

function M:context_args(include_remote)
    local args = { "-pr:h=" .. self.host, "-pr:b=" .. self.build }
    for _, name in ipairs(vim.fn.sort(vim.tbl_keys(self.settings_overrides))) do
        local value = self.settings_overrides[name]
        if type(value) == "string" then args[#args + 1] = "-s:h=" .. name .. "=" .. value end
    end
    for _, context in ipairs({ "host", "build" }) do
        local values = object(object(self.profile_options)[context])
        for _, name in ipairs(vim.fn.sort(vim.tbl_keys(values))) do
            if type(values[name]) == "string" then
                args[#args + 1] = (context == "host" and "-o:h=" or "-o:b=") .. name .. "=" .. values[name]
            end
        end
    end
    if include_remote ~= false then
        if self.remote == false then args[#args + 1] = "--no-remote"
        elseif self.remote then args[#args + 1] = "--remote=" .. self.remote end
    end
    return args
end

function M:state_file()
    local context = table.concat({ self.path, self.out, unpack(self:context_args(false)) }, "\n")
    return vim.fs.joinpath(vim.fn.stdpath("cache"), "orchlaunch", "conan", vim.fn.sha256(context) .. ".json")
end

function M:refresh_installed()
    if not self.out then self.installed = {}; return end
    local file = config.load(self:state_file())
    self.installed = type(file) == "table" and object(file.installed) or {}
end

function M:set_manifest(value)
    local path, err = paths.manifest(value, self.project)
    if not path then return false, err end
    local document, manifest_error, disk = manifest.open(path)
    if not document then return false, manifest_error end
    local ok, save_error = paths.save(self.project, "manifest", value)
    if not ok then return false, save_error end
    self.manifest_value, self.path, self.directory, self.disk = value, path, vim.fs.dirname(path), disk
    self.out, self.output_error = paths.output(self.output_value, self.project, path)
    self.recipes, self.inspected, self.failed, self.queued, self.resolved_direct = {}, {}, {}, {}, {}
    self.recipe_format = path:match("%.py$") and "python" or "text"
    self:refresh_installed()
    return true, document
end

function M:set_output(value)
    local out, err = paths.output(value, self.project, self.path)
    if not out then return false, err end
    local ok, save_error = paths.save(self.project, "output", value)
    if not ok then return false, save_error end
    self.output_value, self.out, self.output_error = value, out, nil
    self:refresh_installed()
    return true
end

function M:capture_install(nodes)
    local installed = {}
    for _, node in pairs(nodes) do
        if node.binary == "Cache" or node.binary == "Download" or node.binary == "Build"
            or node.binary == "Editable" or node.binary == "Update" then
            installed[node.variant .. ":" .. node.ref.identity] = node.version
        end
    end
    self.installed = installed
    return config.save(self:state_file(), { installed = installed })
end

function M:query(args, json, callback)
    local job, err = cli.run(self.executable, self.directory, args, json, nil, callback)
    if not job then callback(false, err) end
end

function M:load_profiles(redraw)
    self.profile_generation = (self.profile_generation or 0) + 1
    local generation = self.profile_generation
    self.profile_settings, self.profile_paths, self.profile_error = {}, {}, nil
    local args = vim.list_extend({ "profile", "show" }, self:context_args(false))
    args[#args + 1] = "--format=json"
    self:query(args, true,
        function(ok, result)
            if generation ~= self.profile_generation then return end
            if ok then self.profile_settings = object(result) else self.profile_error = result end
            redraw()
        end)
    for context, name in pairs({ host = self.host, build = self.build }) do
        self:query({ "profile", "path", name }, false, function(ok, result)
            if generation == self.profile_generation and ok and vim.uv.fs_stat(result) then
                self.profile_paths[context] = result
                redraw()
            end
        end)
    end
end

function M:catalogue(callback, refresh)
    if not self.executable then return callback({}, "Install Conan 2 and put conan on PATH") end
    if self.catalogue_cache and self.catalogue_cache.remote == self.remote
        and not refresh and self.catalogue_cache.until_time > os.time() then
        return callback(self.catalogue_cache.index, self.catalogue_cache.warning)
    end

    local function load_catalogue()
        local index, failures = {}, {}
        self:query({ "profile", "list", "--format=json" }, true, function(ok, result)
            if ok then self.profiles_list = object(result) end
            if self.changed then self.changed() end
        end)
        self:load_profiles(function() if self.changed then self.changed() end end)
        self:query({ "remote", "list", "--format=json" }, true, function(ok, result)
            if ok then self.remotes = object(result) else failures[#failures + 1] = result end
            local requests = { { label = "Local cache", args = { "list", "*/*", "--cache", "--format=json" } } }
            for _, remote in ipairs(self.remotes) do
                if remote.enabled ~= false and remote.name and (self.remote == nil or self.remote == remote.name) then
                    requests[#requests + 1] = { label = remote.name,
                        args = { "list", "*/*", "--remote=" .. remote.name, "--format=json" } }
                end
            end
            local pending = #requests
            local selection = self.remote
            for _, request in ipairs(requests) do
                self:query(request.args, true, function(success, payload)
                    if success then
                        vim.list_extend(failures, cli.merge_list(index, payload))
                    else
                        failures[#failures + 1] = request.label .. " · " .. tostring(payload)
                    end
                    pending = pending - 1
                    if pending == 0 then
                        cli.complete_index(index)
                        local warning = #failures > 0 and table.concat(failures, "; ") or nil
                        if self.remote == selection then
                            self.catalogue_cache = { index = index, remote = selection, warning = warning,
                                until_time = os.time() + (warning and 10 or 300) }
                        end
                        callback(index, warning)
                    end
                end)
            end
        end)
    end

    if self.compatible then return load_catalogue() end
    self:query({ "--version" }, false, function(ok, result)
        if ok and result:match("^Conan version 2%.") then
            self.compatible, self.version = true, result
            load_catalogue()
        else
            self.compatible = false
            callback({}, ok and "Conan 2 is required" or result)
        end
    end)
end

function M:rows(document, catalogue, section, query)
    local by_name, index = {}, {}
    local deps = manifest.scan(document)
    if document.format == "python" and document.exists then
        local declared = {}
        for _, ref in ipairs(deps) do declared[ref.section .. ":" .. ref.identity] = true end
        for _, ref in ipairs(self.resolved_direct or {}) do
            if not declared[ref.section .. ":" .. ref.identity] then
                local resolved_ref = vim.deepcopy(ref)
                if self.disk ~= manifest.text(document) then resolved_ref.source = "Resolved from saved Python recipe (draft changed)" end
                deps[#deps + 1] = resolved_ref
            end
        end
    end
    for _, ref in ipairs(deps) do
        local info = catalogue[ref.identity] or {}
        local context = ref.context == "build" and "build" or "host"
        local key = context .. ":" .. ref.identity
        local recipe = self.recipes[key] or {}
        local resolved = type(recipe.ref) == "string" and manifest.reference(recipe.ref)
        if resolved and not ref.range and ref.version ~= resolved.version then recipe = {} end
        local row = {
            key = ref.section .. ":" .. ref.identity .. (ref.selector and (":" .. ref.selector .. ":" .. ref.line) or ""),
            identity = ref.identity, name = ref.identity, direct = true,
            qualifier = ref.context ~= "host" and ref.context or nil, reference = ref, versioning = ref.editable ~= false,
            readonly = ref.editable == false, source = ref.source, source_line = ref.line,
            requested = ref.version .. ref.revision, latest = info.latest, installed = self.installed[key],
            broken = self.failed[key], recipe = recipe,
        }
        if document.format == "python" then
            local qualifier = row.qualifier and (row.qualifier .. " · ") or ""
            if ref.line then qualifier = qualifier .. "L" .. ref.line else qualifier = qualifier .. "resolved" end
            row.qualifier = qualifier
        end
        local candidate = ref.version:find("-", 1, true) and (info.order or {})[1] or info.latest
        if not row.readonly and not vim.uv.fs_stat(vim.fs.joinpath(self.directory, "conan.lock")) and candidate then
            if ref.range then
                row.upgrade = { kind = "resolve_update", row = row }
                row.outdated = false
            elseif cli.compare(candidate, ref.version) > 0 then
                row.upgrade = { kind = "version", row = row, mode = "exact", value = candidate }
            end
        end
        by_name[ref.identity] = by_name[ref.identity] or {}
        by_name[ref.identity][#by_name[ref.identity] + 1] = row
        index[ref.identity] = { description = string_value(recipe.description) }
    end
    if section == "catalogue" then
        for name, info in pairs(catalogue) do
            local inspected = self.inspected[name]
            index[name] = index[name] or { description = inspected and string_value(inspected.recipe.description),
                version = info.latest }
        end
    end
    local rows = {}
    for _, match in ipairs(search.search(query, math.huge, index)) do
        if by_name[match.name] then
            vim.list_extend(rows, by_name[match.name])
        else
            rows[#rows + 1] = {
                key = "catalogue:" .. match.name, identity = match.name, name = match.name, latest = match.version,
                installed = self.installed["host:" .. match.name],
            }
        end
    end
    return rows
end

local function option_change(row, name, value)
    return { kind = "option", row = row, name = name, value = value }
end

function M:details(document, row)
    local ref = row.reference
    local pkg = self.catalogue_cache and self.catalogue_cache.index[row.identity] or {}
    pkg = pkg or {}
    local candidate = ref and ref.full
    if not candidate and row.latest then
        local name, scope = row.identity:match("^([^@]+)(.*)$")
        candidate = name .. "/" .. row.latest .. scope
    end
    local context = ref and ref.context == "build" and "build" or "host"
    local inspected = self.inspected[row.identity]
    local recipe = inspected and inspected.reference == candidate and inspected.context == context and inspected.recipe
        or row.recipe or {}
    local _, saved_options = manifest.scan(document)
    local options, used, versions = {}, {}, {}
    if row.direct then
        for _, name in ipairs(vim.fn.sort(vim.tbl_keys(object(recipe.options_definitions)))) do
            local definition = recipe.options_definitions[name]
            local key = ref.name .. "/*" .. ref.scope .. ":" .. name
            local explicit = saved_options[key] or (ref.scope == "" and saved_options[ref.name .. ":" .. name])
            local value = explicit and explicit.value or string_value(object(recipe.options)[name])
                or string_value(object(recipe.default_options)[name])
            local choice = { label = name, value = value }
            if type(definition) == "table" and #definition == 2
                and string_value(definition[1]) ~= string_value(definition[2])
                and (string_value(definition[1]) == "True" or string_value(definition[1]) == "False")
                and (string_value(definition[2]) == "True" or string_value(definition[2]) == "False") then
                choice.checked = value == "True"
                choice.change = option_change(row, name, choice.checked and "False" or "True")
            elseif type(definition) == "table" and #definition > 0 and not vim.tbl_contains(definition, "ANY") then
                choice.choices = {}
                for _, available in ipairs(definition) do
                    local label = string_value(available) or "None"
                    choice.choices[#choice.choices + 1] = { label = label, value = label }
                end
                choice.select = function(selected) return option_change(row, name, selected) end
            else
                choice.input = function(value_input) return option_change(row, name, value_input) end
            end
            if explicit then choice.reset = option_change(row, name, nil) end
            options[#options + 1] = choice
            used[name] = true
        end
        for key, option in pairs(saved_options) do
            local package, name = key:match("^(.*):([%w_]+)$")
            if (package == ref.name .. "/*" .. ref.scope or (ref.scope == "" and package == ref.name)) and not used[name] then
                options[#options + 1] = {
                    label = name, value = option.value, reset = option_change(row, name, nil),
                    input = function(value) return option_change(row, name, value) end,
                }
            end
        end
    end
    for _, version in ipairs(pkg.order or {}) do
        local remotes = vim.fn.sort(vim.tbl_keys(pkg.versions[version]))
        versions[#versions + 1] = { label = version, scheme = table.concat(remotes, ", "), modes = { exact = true } }
    end
    local function metadata(value)
        if type(value) == "table" then return table.concat(value, ", ") end
        return string_value(value)
    end
    return {
        description = metadata(recipe.description), license = metadata(recipe.license),
        homepage = metadata(recipe.homepage) or metadata(recipe.url),
        versioning = row.direct and not row.readonly, versions = versions, options = options,
        source = row.source, source_line = row.source_line, recipe_file = document.format == "python" and row.direct and self.path or nil,
        source_notice = row.readonly and "Resolved or ambiguous declaration. Open the recipe to change the dependency." or nil,
        version_modes = {
            { key = "exact", label = "Exact reference version", prompt = "Version (optional #recipe revision)",
                value = ref and not ref.range and ref.version .. ref.revision or nil },
            { key = "range", label = "Conan version range", prompt = "Range, e.g. [>=1.2 <2]",
                value = ref and ref.range and ref.version or nil, list = false },
        },
        inspect = candidate and self.compatible and {
            operation = "inspect", reference = candidate, identity = row.identity,
            context = context,
        } or nil,
        add_contexts = not row.direct and candidate and {
            { label = "Stage as a build tool", change = { kind = "add", reference = candidate, section = "tool_requires" } },
            { label = "Stage as a test requirement", change = { kind = "add", reference = candidate, section = "test_requires" } },
        } or nil,
        manual_option = row.direct and function(name, value) return option_change(row, name, value) end or nil,
        update_label = row.upgrade and row.upgrade.kind == "resolve_update" and "Re-resolve the existing range" or nil,
    }
end

function M:batch(kind, rows)
    local changes = {}
    for _, row in ipairs(rows) do
        if kind == "add" and row.latest then
            local name, scope = row.identity:match("^([^@]+)(.*)$")
            changes[#changes + 1] = { kind = kind, reference = name .. "/" .. row.latest .. scope }
        elseif kind == "remove" then
            changes[#changes + 1] = { kind = kind, row = row }
        end
    end
    return changes
end

function M:pending(original, draft)
    local function aggregate(document)
        local out = {}
        local deps, options = manifest.scan(document)
        for _, ref in ipairs(deps) do
            out[ref.identity] = out[ref.identity] or {}
            local record = { ref.full, ref.section, document.updates and document.updates[ref.name] }
            for key, option in pairs(options) do
                if key:match("^(.-):") == ref.name .. "/*" .. ref.scope or key:match("^(.-):") == ref.name then
                    record[key] = option.value
                end
            end
            out[ref.identity][#out[ref.identity] + 1] = record
        end
        return out
    end
    local before, after = aggregate(original), aggregate(draft)
    local changed, removed = {}, {}
    for name in pairs(vim.tbl_extend("keep", {}, before, after)) do
        if not vim.deep_equal(before[name], after[name]) then
            changed[name], removed[name] = true, after[name] == nil
        end
    end
    return changed, removed
end

function M:edit(draft, change)
    return manifest.edit(draft, change)
end

function M:preview(original, draft)
    return vim.diff(manifest.text(original), manifest.text(draft), { result_type = "unified", ctxlen = 2 })
end

function M:has_intents(draft)
    return draft.updates and next(draft.updates) ~= nil
end

function M:review_notice(_, draft)
    if draft.updates and next(draft.updates) then
        local names = table.concat(vim.fn.sort(vim.tbl_keys(draft.updates)), ", ")
        return "Re-resolve on next install: " .. names .. ". Conan keeps the declared ranges and lockfile."
    end
end

function M:apply(draft)
    if manifest.read(self.path) ~= self.disk or (not self.disk and vim.uv.fs_stat(self.path)) then
        return false, vim.fs.basename(self.path) .. " changed on disk. Reopen the workspace to use the current manifest."
    end
    local buffer = vim.fn.bufnr(self.path)
    if buffer >= 0 and vim.bo[buffer].modified then return false, "Save or discard the unsaved recipe buffer first." end
    local text = manifest.text(draft)
    if self.disk ~= text then
        local ok, err = config.save_text(self.path, text)
        if not ok then return false, err end
        self.disk = text
    end
    self.resolved_direct = {}
    local present = {}
    for _, ref in ipairs(manifest.scan(draft)) do present[ref.name] = true end
    for name in pairs(self.queued) do
        if not present[name] then self.queued[name] = nil end
    end
    self.queued = vim.tbl_extend("force", self.queued, draft.updates or {})
    draft.exists, draft.updates = true, nil
    return true
end

local function choices(values)
    local result = {}
    for _, value in ipairs(values) do result[#result + 1] = { label = value, value = value } end
    return result
end

function M:set_profile_option(context, key, value)
    if (context ~= "host" and context ~= "build") or type(key) ~= "string"
        or not key:match("^[^%s:=]+:[%w_]+$") or (value ~= nil and (type(value) ~= "string" or value:find("[%c]"))) then
        return false, "Enter an option such as fmt/*:shared=True"
    end
    local next_options = vim.deepcopy(self.profile_options)
    next_options[context] = object(next_options[context])
    next_options[context][key] = value ~= "" and value or nil
    local ok, err = paths.save(self.project, "profile_options", next_options)
    if not ok then return false, err end
    self.profile_options = next_options
    self.recipes, self.inspected, self.failed, self.resolved_direct = {}, {}, {}, {}
    self:refresh_installed()
    self:load_profiles(function() if self.changed then self.changed() end end)
    return true
end

function M:profiles()
    local rows = {}
    local function select_profile(field, label)
        return {
            label = label, value = self[field], choices = #self.profiles_list > 0 and choices(self.profiles_list) or nil,
            set = function(value)
                if self[field] == value then return true end
                local settings = { [field] = value }
                if field == "host" then settings.host_settings = vim.empty_dict() end
                local ok, err = paths.save_fields(self.project, settings)
                if not ok then return false, err end
                self[field] = value
                if field == "host" then self.settings_overrides = {} end
                self.recipes, self.inspected, self.failed, self.resolved_direct = {}, {}, {}, {}
                self:refresh_installed()
                self:load_profiles(function() if self.changed then self.changed() end end)
                return true
            end,
        }
    end
    rows[#rows + 1] = select_profile("host", "Host profile")
    rows[#rows + 1] = select_profile("build", "Build profile")
    if self.compatible and not vim.tbl_contains(self.profiles_list, "default") then
        rows[#rows + 1] = { label = "Detect default profile", operation = "profile_detect",
            description = "Create Conan's default profile from the local compiler and platform." }
    end
    if self.profile_error then
        rows[#rows + 1] = { label = "Profile status", value = self.profile_error }
    end
    for _, context in ipairs({ "host", "build" }) do
        if self.profile_paths[context] then
            rows[#rows + 1] = { label = "Open " .. context .. " profile", value = self.profile_paths[context],
                file = self.profile_paths[context] }
        end
        local overrides = object(self.profile_options[context])
        rows[#rows + 1] = {
            label = "Add " .. context .. " option override…", value = "",
            description = "Enter package/*:option=value. Passed to Conan for this project and context.",
            reload = false,
            input = function(value)
                local name, setting = value:match("^([^=]+)=(.*)$")
                if not name or setting == "" then return false, "Enter package/*:option=value" end
                return self:set_profile_option(context, vim.trim(name), setting)
            end,
        }
        for _, name in ipairs(vim.fn.sort(vim.tbl_keys(overrides))) do
            rows[#rows + 1] = {
                label = context .. " option · " .. name, value = overrides[name],
                description = "Clear the value to remove this override.", allow_empty = true, reload = false,
                input = function(value) return self:set_profile_option(context, name, value) end,
            }
        end
        local values = object(object(self.profile_settings[context]).settings)
        for _, name in ipairs(vim.fn.sort(vim.tbl_keys(values))) do
            local item = { label = context .. " · " .. name, value = string_value(values[name]) }
            if context == "host" then
                item.value = self.settings_overrides[name] or item.value
                local function set(value)
                    local next_values = vim.deepcopy(self.settings_overrides)
                    next_values[name] = value ~= values[name] and value or nil
                    local ok, err = paths.save(self.project, "host_settings", next_values)
                    if not ok then return false, err end
                    self.settings_overrides = next_values
                    self.recipes, self.inspected, self.failed, self.resolved_direct = {}, {}, {}, {}
                    self:refresh_installed()
                    return true
                end
                if name == "build_type" then
                    item.choices = choices({ "Debug", "Release", "RelWithDebInfo", "MinSizeRel" })
                    item.set = set
                else
                    item.input = set
                    item.reload = false
                end
            end
            rows[#rows + 1] = item
        end
    end
    return rows
end

function M:recipe_choices()
    local result = {}
    for _, filename in ipairs(paths.filenames) do
        local path = vim.fs.joinpath(self.directory, filename)
        local value = config.is_absolute(path) and vim.startswith(path, self.project.workspace .. "/")
            and ("${workspace}/" .. path:sub(#self.project.workspace + 2)) or path
        result[#result + 1] = { label = filename .. (vim.uv.fs_stat(path) and "" or " (create)"), value = value, path = path,
            current = path == self.path }
    end
    return result
end

function M:settings(document)
    local remotes = {
        { label = "All enabled remotes", value = "*" },
        { label = "Local cache only", value = false },
    }
    for _, remote in ipairs(self.remotes) do
        if remote.enabled ~= false then remotes[#remotes + 1] = { label = remote.name, value = remote.name } end
    end
    local scope = self.remote == false and "Local cache only" or self.remote or "All enabled remotes"
    local rows = {
        { label = "Manifest path", value = self.manifest_value, description = self.path, reload = false,
            path = paths.completion("manifest", self.project, self.path), replaces_manifest = true,
            input = function(value) return self:set_manifest(value) end },
        { label = "Output folder", value = self.output_value ~= "" and self.output_value or paths.default_output,
            description = self.out or self.output_error, reload = false,
            path = paths.completion("output", self.project, self.path),
            input = function(value) return self:set_output(value) end },
        { label = "Recipe format", value = self.recipe_format == "python" and "Python (conanfile.py)" or "Text (conanfile.txt)",
            choices = self:recipe_choices(), replaces_manifest = true, reload = false,
            set = function(value) return self:set_manifest(value) end },
        { label = "Conan executable", value = self.version or self.executable or "Install Conan 2 and put conan on PATH" },
        {
            label = "Remote selection", value = scope, choices = self.compatible and remotes or nil, reload = true,
            set = function(value)
                if value == "*" then value = nil end
                self.remote = value
                self.inspected, self.recipes, self.failed, self.resolved_direct = {}, {}, {}, {}
                self:refresh_installed()
            end,
        },
        {
            label = "Build missing binaries", value = self.build_missing == false and "Off" or "On",
            choices = { { label = "On", value = true }, { label = "Off", value = false } },
            set = function(value) self.build_missing = value end,
        },
    }
    if document and document.exists then
        rows[#rows + 1] = { label = "Open " .. vim.fs.basename(self.path), value = self.path, file = self.path }
        if document.format == "python" then
            rows[#rows + 1] = { label = "Recipe analysis", value = document.parse_error or (document.analysis and document.analysis.editable and "Literal Python declarations" or "Graph only"),
                description = "Use g to resolve runtime requirements for the selected Conan profiles." }
        end
    end
    local lockfile = vim.fs.joinpath(self.directory, "conan.lock")
    if vim.uv.fs_stat(lockfile) then
        rows[#rows + 1] = { label = "Lockfile", value = lockfile, file = lockfile,
            description = "Conan uses this lockfile for resolution." }
    end
    for _, remote in ipairs(self.remotes) do
        local enabled = remote.enabled ~= false
        rows[#rows + 1] = {
            label = remote.name, value = enabled and "Enabled" or "Disabled",
            description = remote.url, operation = "remote_toggle",
            context = { name = remote.name, enabled = not enabled },
        }
    end
    if self.compatible then
        rows[#rows + 1] = { label = "Add remote…", operation = "remote_add", prompt = "Remote name and URL",
            context = function(input)
                local name, url = input:match("^([%w_.%-]+)%s+(https?://[^%s@]+)$")
                if not name then return nil, "Enter a remote name and HTTP(S) URL" end
                return { name = name, url = url }
            end,
        }
    end
    return rows
end

function M:activity()
    if next(self.queued) then
        return ("Re-resolution queued for %d package(s) · i install"):format(vim.tbl_count(self.queued))
    end
end

function M:requires_manifest(operation)
    return operation == "install" or operation == "graph"
end

function M:argv(operation, context)
    if not self.compatible then return nil end
    if operation == "profile_detect" then return { "profile", "detect", "--name=default" } end
    if operation == "remote_toggle" and context then
        return { "remote", context.enabled and "enable" or "disable", context.name }
    end
    if operation == "remote_add" and context then return { "remote", "add", context.name, context.url } end

    local args
    if operation == "inspect" and context then
        args = { "graph", "info", (context.context == "build" and "--tool-requires=" or "--requires=") .. context.reference }
    elseif operation == "install" then
        args = { "install", self.path }
        if self.out then args[#args + 1] = "--output-folder=" .. self.out end
        if self.build_missing ~= false then args[#args + 1] = "--build=missing" end
        for _, name in ipairs(vim.fn.sort(vim.tbl_keys(self.queued))) do args[#args + 1] = "--update=" .. name end
    elseif operation == "graph" then
        args = { "graph", "info", self.path }
    else
        return nil
    end
    vim.list_extend(args, self:context_args())
    args[#args + 1] = "--format=json"
    return args
end

function M:run(operation, output, done, context)
    if operation == "install" and self.output_error then return nil, self.output_error end
    local args = self:argv(operation, context)
    if not args then return nil, "Conan 2 is unavailable for this operation" end
    if self:requires_manifest(operation) and manifest.read(self.path) ~= self.disk then
        return nil, vim.fs.basename(self.path) .. " changed on disk. Reopen the workspace to use the current manifest."
    end

    local json = operation == "inspect" or operation == "graph" or operation == "install"
    local function stream(chunk)
        local progress
        for line in chunk:gmatch("[^\r\n]+") do
            if line:find("Building", 1, true) or line:find("Downloading", 1, true)
                or line:find("Installing", 1, true) or line:find("Resolving", 1, true) then
                progress = line
            end
        end
        output(chunk, progress)
    end
    return cli.run(self.executable, self.directory, args, json, stream, function(ok, result, failed_graph)
        if not ok then
            if operation == "install" then
                self.failed = {}
                local nodes = decode_graph(failed_graph)
                for _, node in pairs(nodes) do
                    if node.binary == "Missing" or node.binary == "Invalid" then
                        self.failed[node.variant .. ":" .. node.ref.identity] = true
                    end
                end
            end
            return done(false, result)
        end
        if not json then
            if operation == "remote_toggle" and self.remote == context.name and not context.enabled then self.remote = nil end
            self.catalogue_cache = nil
            return done(true)
        end
        if type(result) ~= "table" or type(result.graph) ~= "table" or type(result.graph.nodes) ~= "table" then
            return done(false, "Conan returned no dependency graph")
        end
        local nodes, recipes, direct = decode_graph(result)
        if operation == "inspect" then
            local recipe = recipes[context.context .. ":" .. context.identity]
            if not recipe then return done(false, "Conan did not resolve the selected recipe") end
            self.inspected[context.identity] = { reference = context.reference, context = context.context, recipe = recipe }
            return done(true)
        end
        self.recipes, self.failed, self.resolved_direct = recipes, {}, direct
        if operation == "graph" then return done(true, nodes) end
        local saved, err = self:capture_install(nodes)
        self.queued = {}
        if not saved then output(tostring(err) .. "\n") end
        done(true)
    end)
end

return M
