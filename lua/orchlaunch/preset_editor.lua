-- Transactional editing of standard CMake preset documents. The user's raw
-- JSON and its effective graph are separate, so inheritance never flattens
-- into the saved files.
local presets = require("orchlaunch.presets")
local config = require("orchlaunch.config")
local process = require("orchlaunch.process")
local M = {}
local Session = {}
Session.__index = Session

local function read(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local text = file:read("*a")
    file:close()
    return text
end

-- Preserve JSON's empty array/object distinction. Unlike the .orch serializer,
-- this format has open-ended vendor objects and a different set of array keys.
local function encode(value, depth)
    if type(value) ~= "table" then
        return vim.json.encode(value)
    end
    if not next(value) then
        return vim.islist(value) and "[]" or "{}"
    end
    local indent, inner = string.rep("  ", depth), string.rep("  ", depth + 1)
    local lines = {}
    if vim.islist(value) then
        for _, item in ipairs(value) do
            lines[#lines + 1] = inner .. encode(item, depth + 1)
        end
        return "[\n" .. table.concat(lines, ",\n") .. "\n" .. indent .. "]"
    end
    local keys = vim.tbl_keys(value)
    table.sort(keys)
    for _, key in ipairs(keys) do
        lines[#lines + 1] = inner .. vim.json.encode(key) .. ": " .. encode(value[key], depth + 1)
    end
    return "{\n" .. table.concat(lines, ",\n") .. "\n" .. indent .. "}"
end
function M.stringify(value)
    return encode(value, 0) .. "\n"
end

function M.new(source, program)
    local self = setmetatable(
        { source = vim.fs.normalize(source), program = program or "cmake", snapshots = {}, original = {}, draft = {} },
        Session
    )
    self:reload()
    return self
end

function Session:reload()
    self.graph = presets.discover(self.source)
    self.row_cache = {}
    self.source = self.graph.root
    self.snapshots, self.original, self.draft = {}, {}, {}
    for file, document in pairs(self.graph.documents) do
        self.snapshots[file] = read(file) or false
        self.original[file] = vim.deepcopy(document.data)
        self.draft[file] = vim.deepcopy(document.data)
    end
    for _, file in ipairs({ self.graph.project_file, self.graph.user_file }) do
        if self.snapshots[file] == nil then
            self.snapshots[file] = read(file) or false
        end
    end
end

function Session:refresh()
    self.graph = presets.discover(self.source, self.draft)
    self.row_cache = {}
    for file, document in pairs(self.graph.documents) do
        if not self.draft[file] then
            self.snapshots[file] = read(file) or false
            self.original[file] = vim.deepcopy(document.data)
            self.draft[file] = vim.deepcopy(document.data)
        end
    end
end

function Session:edit_document(file, key, value)
    if not self.draft[file] then
        return false, "Unknown document"
    end
    self.draft[file][key] = value
    self:refresh()
    return true
end

function Session:files()
    local files = { self.graph.project_file, self.graph.user_file }
    for _, file in ipairs(self.graph.sources) do
        if not vim.tbl_contains(files, file) then
            files[#files + 1] = file
        end
    end
    return files
end

function Session:changed()
    local files = {}
    for file, document in pairs(self.draft) do
        if not vim.deep_equal(document, self.original[file]) then
            files[#files + 1] = file
        end
    end
    table.sort(files)
    return files
end

local function cache_value(preset, key)
    local value = type(preset.cacheVariables) == "table" and preset.cacheVariables[key] or nil
    if type(value) == "table" then
        value = value.value
    end
    return type(value) == "string" and value or nil
end

-- Resolve the relationship against the draft graph, including inherited
-- configurePreset and configuration values, without relying on the active
-- OrchLaunch build profile.
function Session:summary(row)
    local value = row.effective or row.raw
    local configure_name = row.kind == "configure" and value.name or value.configurePreset
    if row.kind == "workflow" and type(value.steps) == "table" then
        local first = value.steps[1]
        configure_name = type(first) == "table" and first.type == "configure" and first.name or nil
    end
    configure_name = type(configure_name) == "string" and configure_name or nil
    local configure = configure_name and presets.resolve(self.graph, "configure", configure_name) or nil
    local summary = {
        configure = configure_name,
        configuration = type(value.configuration) == "string" and value.configuration
            or (configure and cache_value(configure, "CMAKE_BUILD_TYPE")),
        generator = configure and configure.generator,
        targets = value.targets,
        architecture = configure and configure.architecture,
        jobs = value.jobs,
        steps = value.steps,
    }
    if type(summary.architecture) == "table" then
        summary.architecture = summary.architecture.value
    end
    if configure then
        summary.configurations = cache_value(configure, "CMAKE_CONFIGURATION_TYPES")
        if type(configure.binaryDir) == "string" then
            local parent = vim.fn.environ()
            local environment = presets.environment(configure, self.source, parent)
            local binary = presets.expand(configure.binaryDir, {
                source_dir = self.source,
                source_parent_dir = vim.fs.dirname(self.source),
                source_dir_name = vim.fs.basename(self.source),
                preset_name = configure.name,
                file_dir = presets.file_dir(configure, "binaryDir") or self.source,
                generator = configure.generator,
                env = vim.tbl_extend("force", parent, environment),
                penv = vim.fn.environ(),
            })
            if not config.is_absolute(binary) and not binary:find("%$", 1) then
                binary = vim.fs.joinpath(self.source, binary)
            end
            summary.binary_dir = binary
        end
    end
    return summary
end

function Session:rows(kind, file, query)
    local cached = self.row_cache[kind]
    if not cached then
        cached = {}
        for _, preset in ipairs(self.graph[kind] or {}) do
            local resolved, err = presets.resolve(self.graph, kind, preset.name)
            local row = { raw = preset, effective = resolved, error = err, kind = kind }
            row.summary = self:summary(row)
            row.search_text = table
                .concat({
                    preset.name,
                    tostring(preset.displayName or ""),
                    preset._file_path,
                    tostring(row.summary.configure or ""),
                    tostring(row.summary.configuration or ""),
                    tostring(row.summary.generator or ""),
                    tostring(row.summary.binary_dir or ""),
                    row.summary.targets and vim.json.encode(row.summary.targets) or "",
                }, " ")
                :lower()
            cached[#cached + 1] = row
        end
        table.sort(cached, function(a, b)
            return a.raw.name < b.raw.name
        end)
        self.row_cache[kind] = cached
    end
    query = (query or ""):lower()
    return vim.tbl_filter(function(row)
        return (not file or row.raw._file_path == file) and row.search_text:find(query, 1, true) ~= nil
    end, cached)
end

local minimum = { configure = 1, build = 2, test = 2, package = 6, workflow = 6 }

function Session:add(file, kind, value)
    if not vim.tbl_contains(self:files(), file) then
        return false, "Unknown preset document"
    end
    if type(value.name) ~= "string" or vim.trim(value.name) == "" then
        return false, "Preset name required"
    end
    if presets.find(self.graph, kind, value.name) then
        return false, "Duplicate " .. kind .. " preset: " .. value.name
    end
    local document = self.draft[file]
    if not document then
        if self.snapshots[file] ~= false then
            return false, "Cannot replace an invalid existing document"
        end
        document = { version = math.max(3, minimum[kind]) }
        self.draft[file] = document
    end
    if type(document.version) ~= "number" or document.version < minimum[kind] then
        return false, "Preset kind requires document version " .. minimum[kind]
    end
    local key = kind .. "Presets"
    document[key] = document[key] or {}
    document[key][#document[key] + 1] = vim.deepcopy(value)
    self:refresh()
    return true
end

local function locate(self, row)
    local preset = row.raw or row
    local kind = row.kind
    local document = self.draft[preset._file_path]
    local list = document and document[kind .. "Presets"]
    if not list then
        return nil
    end
    return list[preset._index], list, preset._index
end

function Session:references(kind, name)
    local refs = {}
    for _, document in pairs(self.draft) do
        for _, other in ipairs(presets.kinds) do
            for _, value in ipairs(document[other .. "Presets"] or {}) do
                if other == kind then
                    if value.inherits == name then
                        refs[#refs + 1] = { value, "inherits" }
                    elseif type(value.inherits) == "table" then
                        for index, parent in ipairs(value.inherits) do
                            if parent == name then
                                refs[#refs + 1] = { value.inherits, index }
                            end
                        end
                    end
                end
                if kind == "configure" and other ~= "configure" and value.configurePreset == name then
                    refs[#refs + 1] = { value, "configurePreset" }
                end
                if other == "workflow" then
                    for _, step in ipairs(value.steps or {}) do
                        if step.type == kind and step.name == name then
                            refs[#refs + 1] = { step, "name" }
                        end
                    end
                end
            end
        end
    end
    return refs
end

function Session:edit(row, key, value)
    local raw = locate(self, row)
    if not raw then
        return false, "Preset no longer exists"
    end
    if key == "name" then
        if type(value) ~= "string" or vim.trim(value) == "" then
            return false, "Name required"
        end
        if value ~= raw.name and presets.find(self.graph, row.kind, value) then
            return false, "Preset name already in use"
        end
        if value ~= raw.name then
            for _, reference in ipairs(self:references(row.kind, raw.name)) do
                reference[1][reference[2]] = value
            end
        end
    end
    raw[key] = value
    self:refresh()
    return true
end

function Session:clone(row, file, name)
    local raw = locate(self, row)
    if not raw then
        return false, "Preset no longer exists"
    end
    local copy = vim.deepcopy(raw)
    copy.name = name
    return self:add(file, row.kind, copy)
end

function Session:remove(row)
    local raw, list, index = locate(self, row)
    if not raw then
        return false, "Preset no longer exists"
    end
    if #self:references(row.kind, raw.name) > 0 then
        return false, "Preset is referenced by other presets; update those references first"
    end
    table.remove(list, index)
    self:refresh()
    return true
end

function Session:set_version(file, version)
    if not self.draft[file] then
        return false, "Document has not been created"
    end
    if type(version) ~= "number" or version < 1 or version ~= math.floor(version) then
        return false, "Invalid preset version"
    end
    self.draft[file].version = version
    self:refresh()
    return true
end

function Session:preview()
    local lines = {}
    for _, file in ipairs(self:changed()) do
        lines[#lines + 1] = file
        local before = self.snapshots[file] or ""
        local after = M.stringify(self.draft[file])
        vim.list_extend(
            lines,
            vim.split(vim.diff(before, after, { result_type = "unified", ctxlen = 2 }), "\n", { plain = true })
        )
    end
    if #lines == 0 then
        return { "No staged changes" }
    end
    return lines
end

local function check_generators(session)
    local result = process.run({
        program = session.program,
        args = { "-E", "capabilities" },
        cwd = session.source,
        timeout = 10000,
        inherit_env = true,
    })
    if not process.succeeded(result) then
        return true
    end
    local ok, capabilities = pcall(vim.json.decode, result.stdout or "")
    if not ok or type(capabilities.generators) ~= "table" then
        return true
    end
    local known = {}
    for _, generator in ipairs(capabilities.generators) do
        known[generator.name] = true
        for _, extra in ipairs(generator.extraGenerators or {}) do
            known[extra .. " - " .. generator.name] = true
        end
    end
    for _, preset in ipairs(presets.visible(session.graph, "configure")) do
        local effective = presets.resolve(session.graph, "configure", preset.name)
        if effective and effective.generator and not known[effective.generator] then
            return false, "Unavailable CMake generator: " .. effective.generator
        end
    end
    return true
end

function Session:apply()
    if self.job or require("orchlaunch.profiles").busy() then
        return false, "Finish the current operation first"
    end
    local changed = self:changed()
    if #changed == 0 then
        return true
    end
    local errors = presets.validate(self.graph)
    if #errors > 0 then
        return false, errors[1].message
    end
    for file, snapshot in pairs(self.snapshots) do
        if (read(file) or false) ~= snapshot then
            return false, "Document changed on disk: " .. file
        end
        local buffer = vim.fn.bufnr(file)
        if buffer >= 0 and vim.bo[buffer].modified then
            return false, "Unsaved editor buffer: " .. file
        end
    end
    local generators_ok, generator_err = check_generators(self)
    if not generators_ok then
        return false, generator_err
    end
    local written = {}
    local function rollback(message)
        for file, text in pairs(written) do
            if read(file) == text then
                local ok
                if self.snapshots[file] == false then
                    ok = os.remove(file)
                else
                    ok = config.save_text(file, self.snapshots[file])
                end
                if not ok then
                    message = message .. "\nCould not restore " .. file
                end
            else
                message = message .. "\nFile changed during rollback: " .. file
            end
        end
        return false, message
    end
    for _, file in ipairs(changed) do
        local text = M.stringify(self.draft[file])
        local ok, err = config.save_text(file, text)
        if not ok then
            return rollback(err)
        end
        written[file] = text
    end
    local result = process.run({
        program = self.program,
        args = { "--list-presets=all" },
        cwd = self.source,
        timeout = 10000,
        inherit_env = true,
    })
    if not process.succeeded(result) then
        return rollback(process.combined(result))
    end
    self:reload()
    local state = require("orchlaunch.state")
    if state.is_loaded() and state.cmake_source_dir() == self.source then
        state.refresh_presets()
        state.set_runtime("cmake_targets", nil)
        state.set_runtime("cmake_reply_stamp", nil)
    end
    return true
end

function Session:run(row, callback)
    if self.job or require("orchlaunch.profiles").busy() then
        return false, "Another operation is running"
    end
    if #self:changed() > 0 then
        return false, "Apply staged presets before running"
    end
    if not row.effective or row.raw.hidden then
        return false, "Preset is not executable"
    end
    local kind, name = row.kind, row.raw.name
    local program, args = self.program, { "--preset", name }
    if kind == "build" then
        args = { "--build", "--preset", name }
    elseif kind == "workflow" then
        args = { "--workflow", "--preset", name }
    elseif kind == "test" or kind == "package" then
        local sibling = kind == "test" and "ctest" or "cpack"
        local executable = vim.fn.exepath(self.program)
        local candidate = vim.fs.joinpath(vim.fs.dirname(executable ~= "" and executable or self.program), sibling)
        program = vim.fn.executable(candidate) == 1 and candidate or sibling
    end
    local spec = { program = program, args = args, cwd = self.source, inherit_env = true, timeout = 900000 }
    local done = false
    local job
    local function finish(result)
        done = true
        self.job = nil
        local run_state = require("orchlaunch.runner.state")
        if run_state.was_cancelled(job) then
            result.code = -1
            result.cancelled = true
        end
        run_state.clear_if(job)
        callback(result)
    end
    local terminal = require("orchlaunch.terminal")
    if terminal.enabled() then
        job = terminal.start(spec, kind .. " " .. name, finish)
    end
    if not job then
        job = process.start(spec, function(result)
            vim.schedule(function()
                finish(result)
            end)
        end)
    end
    if not done then
        self.job = job
        require("orchlaunch.runner.state").set(job, kind .. " preset")
    end
    return true
end

return M
