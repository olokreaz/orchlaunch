-- CMake preset workspace built from the same surfaces and field editor as the
-- dependency manager. All edits stay in the document session until Apply.
local api = vim.api
local Workspace = require("orchlaunch.ui.workspace")
local Surface = require("orchlaunch.ui.surface")
local layout = require("orchlaunch.ui.layout")
local presets = require("orchlaunch.presets")
local Editor = require("orchlaunch.preset_editor")
local notify = require("orchlaunch.notify").notify
local M = {}
local instance

local common = {
    { "name" },
    { "displayName" },
    { "description" },
    { "hidden", "boolean" },
    { "inherits", "json" },
    { "condition", "json" },
    { "environment", "json" },
    { "vendor", "json" },
}
local fields = {
    configure = {
        { "generator" },
        { "binaryDir", "directory" },
        { "installDir", "directory" },
        { "toolchainFile", "file" },
        { "architecture", "json" },
        { "toolset", "json" },
        { "cacheVariables", "json" },
        { "cmakeExecutable", "file" },
        { "warnings", "json" },
        { "errors", "json" },
        { "debug", "json" },
        { "trace", "json" },
    },
    build = {
        { "configurePreset", "configure" },
        { "configuration", "configuration" },
        { "targets", "json" },
        { "jobs", "number" },
        { "cleanFirst", "boolean" },
        { "inheritConfigureEnvironment", "boolean" },
        { "nativeToolOptions", "json" },
    },
    test = {
        { "configurePreset", "configure" },
        { "configuration", "configuration" },
        { "inheritConfigureEnvironment", "boolean" },
        { "output", "json" },
        { "filter", "json" },
        { "execution", "json" },
        { "overwriteConfigurationFile", "json" },
    },
    package = {
        { "configurePreset", "configure" },
        { "configurations", "json" },
        { "generators", "json" },
        { "variables", "json" },
        { "packageDirectory", "directory" },
        { "packageName" },
        { "packageVersion" },
        { "inheritConfigureEnvironment", "boolean" },
    },
    workflow = { { "steps", "json" } },
}
local function printable(value)
    if value == nil then
        return "—"
    end
    if type(value) == "string" then
        return value
    end
    return vim.json.encode(value)
end
local function path_label(path, source)
    if path == nil then
        return "All files"
    end
    return vim.startswith(path, source .. "/") and path:sub(#source + 2) or path
end

local function summary_lines(row, source)
    local summary = row.summary or {}
    local lines = {}
    local function add(label, value)
        if value ~= nil and value ~= vim.NIL and value ~= "" then
            lines[#lines + 1] = label .. ": " .. printable(value)
        end
    end
    if row.kind ~= "configure" then
        add("Configure", summary.configure or "Not selected")
    end
    add("Configuration", summary.configuration or "Default / generator")
    add("Build directory", summary.binary_dir and path_label(summary.binary_dir, source))
    add("Generator", summary.generator)
    add("Architecture", summary.architecture)
    if row.kind == "build" then
        add("Targets", summary.targets or "Default (all)")
        add("Jobs", summary.jobs)
    elseif row.kind == "workflow" then
        local steps = {}
        for _, step in ipairs(type(summary.steps) == "table" and summary.steps or {}) do
            if type(step) == "table" then
                steps[#steps + 1] = tostring(step.type) .. ": " .. tostring(step.name)
            end
        end
        if #steps > 0 then
            add("Steps", table.concat(steps, " → "))
        end
    end
    return lines
end

function M.open(source)
    if instance and not instance.closed then
        instance:focus(instance.panel)
        return instance
    end
    local cmake = require("orchlaunch.cmake")
    local state = require("orchlaunch.state")
    source = source or cmake.source_dir()
    local session = Editor.new(source, state.is_loaded() and cmake.cmake_program() or "cmake")
    local view
    local panel, kind, file, query = "list", "configure", nil, ""
    local indices = { nav = 1, list = 1, details = 1 }
    local rows, nav, detail_fields = {}, {}, {}
    local preview, output, message
    local scroll = 1
    local redraw, place, focus, ask_close
    view = Workspace.new({
        panes = { nav = {}, list = {}, details = {}, footer = { focusable = false } },
        can_leave = function()
            return not session.job and #session:changed() == 0
        end,
        on_focus = function(name)
            if panel ~= name then
                panel = name
                view.panel = name
                redraw()
            end
        end,
        on_close = function()
            instance = nil
        end,
    })
    view.session, view.panel = session, panel
    instance = view
    local function selected()
        return rows[indices.list]
    end
    local function bounded(name, count)
        indices[name] = math.max(1, math.min(indices[name], math.max(1, count)))
    end
    local function report(ok, err)
        message = ok and "" or tostring(err)
        if not ok then
            notify(message, vim.log.levels.ERROR)
        end
        redraw()
    end
    place = function()
        local viewport = layout.viewport()
        local areas =
            layout.split(viewport, "vertical", { { weight = 1 }, math.min(3, math.max(1, viewport.height - 1)) })
        local boxes = { footer = areas[2] }
        if viewport.width >= 95 then
            local columns = layout.split(
                areas[1],
                "horizontal",
                { math.floor(viewport.width * 0.24), { weight = 1 }, { weight = 1.3 } }
            )
            boxes.nav, boxes.list, boxes.details = columns[1], columns[2], columns[3]
        else
            boxes[panel] = areas[1]
        end
        view:place(boxes)
    end
    focus = function(name)
        panel = name
        view.panel = name
        place()
        view:focus(name)
        redraw()
    end
    redraw = function()
        if view.closed then
            return
        end
        nav = { { label = "All files", file = false } }
        for _, name in ipairs(session:files()) do
            nav[#nav + 1] = { label = path_label(name, session.source), file = name }
        end
        for _, name in ipairs(presets.kinds) do
            nav[#nav + 1] = { label = name:gsub("^%l", string.upper), kind = name }
        end
        bounded("nav", #nav)
        local nav_lines = { Surface.line("CMake presets", "Title"), Surface.line("Files / Types", "Comment") }
        for _, item in ipairs(nav) do
            local active = (item.kind and item.kind == kind) or (not item.kind and (item.file or nil) == file)
            nav_lines[#nav_lines + 1] =
                Surface.line((active and "● " or "  ") .. item.label, active and "Title" or "Normal")
        end
        view:draw("nav", nav_lines, panel == "nav" and indices.nav + 2 or nil)
        rows = session:rows(kind, file, query)
        bounded("list", #rows)
        local list_lines = {
            Surface.line(kind:gsub("^%l", string.upper) .. " presets", "Title"),
            Surface.line("Filter: " .. query, "Comment"),
        }
        local list_width = view.panes.list.box and view.panes.list.box.width or 40
        local longest_name = 0
        for _, row in ipairs(rows) do
            longest_name = math.max(longest_name, vim.fn.strdisplaywidth(row.raw.name) + 4)
        end
        local name_width = math.max(1, math.min(math.floor(list_width * 0.48), longest_name))
        for _, row in ipairs(rows) do
            local raw, summary = row.raw, row.summary
            local label = (raw.hidden and "◌ " or "  ") .. raw.name
            local description = {}
            if summary.configuration then
                description[#description + 1] = summary.configuration
            end
            if kind ~= "configure" and summary.configure then
                description[#description + 1] = "→ " .. summary.configure
            end
            if kind == "build" and summary.targets then
                local targets = type(summary.targets) == "table"
                        and table.concat(vim.tbl_map(tostring, summary.targets), ", ")
                    or tostring(summary.targets)
                if targets ~= "" then
                    description[#description + 1] = targets
                end
            end
            if #description == 0 then
                description[#description + 1] = type(raw.displayName) == "string" and raw.displayName
                    or path_label(raw._file_path, session.source)
            end
            local annotation = table.concat(description, " · ")
            list_lines[#list_lines + 1] = {
                Surface.span(Surface.pad(label, name_width), row.error and "DiagnosticError" or "Normal"),
                Surface.span(" " .. annotation, kind == "build" and "Title" or "Comment"),
            }
        end
        if #rows == 0 then
            list_lines[#list_lines + 1] = Surface.line("No presets. Press a to create.", "Comment")
        end
        view:draw("list", list_lines, panel == "list" and #rows > 0 and indices.list + 2 or nil)
        detail_fields = {}
        local detail_lines = {}
        local item = selected()
        if preview or output then
            detail_lines = { Surface.line(preview and "Staged changes" or "Command output", "Title") }
            local content = preview or output
            local height = view.panes.details.box and view.panes.details.box.height or 12
            scroll = math.max(1, math.min(scroll, math.max(1, #content - height + 2)))
            for index = scroll, math.min(#content, scroll + height - 2) do
                detail_lines[#detail_lines + 1] = Surface.line(content[index])
            end
        elseif item then
            local raw, effective = item.raw, item.effective or {}
            detail_lines = {
                Surface.line(
                    type(raw.displayName) == "string"
                            and raw.displayName ~= raw.name
                            and (raw.displayName .. " [" .. raw.name .. "]")
                        or raw.name,
                    "Title"
                ),
                Surface.line(path_label(raw._file_path, session.source), "Comment"),
            }
            local height = view.panes.details.box and view.panes.details.box.height or 12
            local summary = summary_lines(item, session.source)
            local detail_width = view.panes.details.box and view.panes.details.box.width or 40
            local summary_rows = {}
            for _, line in ipairs(summary) do
                for _, part in ipairs(Surface.wrap(line, detail_width)) do
                    summary_rows[#summary_rows + 1] = part
                end
            end
            -- Pin the relationship and effective configuration above the field
            -- list, keeping editable fields accessible even in a short pane.
            local pinned = math.min(#summary_rows, math.max(0, height - 5))
            for index = 1, pinned do
                detail_lines[#detail_lines + 1] = Surface.line(summary_rows[index], index <= 2 and "Title" or "Comment")
            end
            local known = {}
            local priority = { configurePreset = true, configuration = true, steps = true }
            for _, field in ipairs(fields[kind] or {}) do
                if priority[field[1]] then
                    detail_fields[#detail_fields + 1] = field
                    known[field[1]] = true
                end
            end
            for _, field in ipairs(vim.list_extend(vim.deepcopy(common), fields[kind] or {})) do
                if not known[field[1]] then
                    detail_fields[#detail_fields + 1] = field
                    known[field[1]] = true
                end
            end
            local additional = vim.tbl_keys(raw)
            table.sort(additional)
            for _, key in ipairs(additional) do
                if key:sub(1, 1) ~= "_" and not known[key] then
                    detail_fields[#detail_fields + 1] = { key, "json" }
                end
            end
            bounded("details", #detail_fields)
            local header_height = #detail_lines
            local visible_fields = math.max(1, height - header_height - (item.error and 1 or 0))
            local start = math.max(
                1,
                math.min(indices.details - math.floor(visible_fields / 2), #detail_fields - visible_fields + 1)
            )
            for index = start, math.min(#detail_fields, start + visible_fields - 1) do
                local field = detail_fields[index][1]
                local inherited = raw[field] == nil and effective[field] ~= nil
                local value = raw[field]
                if inherited then
                    value = effective[field]
                end
                detail_lines[#detail_lines + 1] = {
                    Surface.span(field .. "  ", "Title"),
                    Surface.span(printable(value), inherited and "Comment" or "Normal"),
                }
            end
            if item.error then
                detail_lines[#detail_lines + 1] = Surface.line(item.error, "DiagnosticError")
            end
            view:draw(
                "details",
                detail_lines,
                panel == "details" and indices.details - start + header_height + 1 or nil
            )
        else
            detail_lines = { Surface.line("Select a preset", "Comment") }
        end
        if preview or output or not item then
            view:draw("details", detail_lines)
        end
        view:draw("footer", {
            Surface.line(
                session.source
                    .. "  |  "
                    .. #session:changed()
                    .. " changed file(s)"
                    .. (session.job and "  |  Running" or ""),
                "Title"
            ),
            Surface.line(
                message and message ~= "" and message
                    or "Tab Focus  a Add  e Edit  y Clone  d Remove  p Review  w Apply  R Run  / Search  q Close",
                message and message ~= "" and "DiagnosticError" or "Comment"
            ),
            Surface.line("V Version  I Includes  E JSON field  x Discard  X Cancel command  ? Help", "Comment"),
        })
    end
    local function choose_file(callback)
        view:select(session:files(), {
            prompt = "Preset document",
            format_item = function(path)
                return path_label(path, session.source) .. (session.draft[path] and "" or " (create)")
            end,
            preview = function(path)
                local doc = session.draft[path]
                local function count(key)
                    return doc and type(doc[key]) == "table" and #doc[key] or 0
                end
                return {
                    path,
                    doc and ("Schema version: " .. tostring(doc.version)) or "New preset document",
                    doc
                            and ("Configure: " .. count("configurePresets") .. "  Build: " .. count("buildPresets") .. "  Test: " .. count(
                                "testPresets"
                            ))
                        or "Created when the draft is applied.",
                }
            end,
        }, function(choice)
            if choice then
                callback(choice)
            end
        end)
    end
    local function configure_names()
        local result = {}
        for _, preset in ipairs(presets.visible(session.graph, "configure")) do
            result[#result + 1] = preset.name
        end
        table.sort(result)
        return result
    end
    local function choose_configure(current, callback)
        local by_name = {}
        for _, row in ipairs(session:rows("configure")) do
            by_name[row.raw.name] = row
        end
        view:select(configure_names(), {
            prompt = "Configure preset",
            initial = current,
            format_item = function(name)
                local row = by_name[name]
                local summary = row and row.summary or {}
                return name
                    .. (summary.configuration and (" · " .. summary.configuration) or "")
                    .. (summary.generator and (" · " .. summary.generator) or "")
            end,
            preview = function(name)
                local row = by_name[name]
                if not row then
                    return name
                end
                local lines = { name, path_label(row.raw._file_path, session.source) }
                if type(row.raw.displayName) == "string" then
                    lines[#lines + 1] = row.raw.displayName
                end
                vim.list_extend(lines, summary_lines(row, session.source))
                if type(row.raw.description) == "string" then
                    lines[#lines + 1] = row.raw.description
                end
                return lines
            end,
        }, callback)
    end
    local function add()
        choose_file(function(dest)
            view:input_field({ label = "New " .. kind .. " preset name", value = "" }, function(name)
                if vim.trim(name) == "" then
                    return false, "Name required"
                end
                local draft = { name = name }
                local function finish(value)
                    local ok, err = session:add(dest, kind, value)
                    if ok then
                        file = dest
                        query = ""
                        preview, output = nil, nil
                        focus("list")
                    end
                    report(ok, err)
                    return ok, err
                end
                if kind == "configure" then
                    draft.generator, draft.binaryDir = "Ninja", "${sourceDir}/build/${presetName}"
                    return finish(draft)
                end
                choose_configure(nil, function(choice)
                    if not choice then
                        return
                    end
                    if kind == "workflow" then
                        draft.steps = { { type = "configure", name = choice } }
                    else
                        draft.configurePreset = choice
                    end
                    finish(draft)
                end)
                return true
            end)
        end)
    end
    local function field_edit(force_json)
        local row = selected()
        local field = detail_fields[indices.details]
        if not row or not field then
            return
        end
        local key, field_kind = field[1], field[2]
        local raw = row.raw[key]
        if key == "hidden" and kind == "workflow" then
            return
        end
        local displayed = raw ~= nil and raw or (row.effective and row.effective[key])
        if raw == false then
            displayed = false
        end
        local options = {
            label = key,
            value = displayed == nil and "" or printable(displayed),
            kind = field_kind,
            context = {
                source_dir = session.source,
                file_dir = row.raw._file_dir,
                preset_name = row.raw.name,
                generator = row.effective and row.effective.generator,
                source_parent_dir = vim.fs.dirname(session.source),
                source_dir_name = vim.fs.basename(session.source),
                env = vim.fn.environ(),
                penv = vim.fn.environ(),
            },
            base = session.source,
            dialect = "cmake",
        }
        if field_kind == "configure" and not force_json then
            choose_configure(displayed, function(choice)
                if choice then
                    report(session:edit(row, key, choice))
                end
            end)
            return
        elseif field_kind == "configuration" then
            options.kind = "text"
            local configurations = row.summary.configurations
            options.choices = configurations and vim.split(configurations, ";", { plain = true, trimempty = true })
                or { "Debug", "Release", "RelWithDebInfo", "MinSizeRel" }
            if row.summary.configuration and not vim.tbl_contains(options.choices, row.summary.configuration) then
                table.insert(options.choices, 1, row.summary.configuration)
            end
            if not force_json then
                local choices = vim.tbl_map(function(value)
                    return { label = value, value = value }
                end, options.choices)
                choices[#choices + 1] = { label = "Custom configuration…", custom = true }
                local initial
                for _, choice in ipairs(choices) do
                    if choice.value ~= nil and choice.value == (displayed or row.summary.configuration) then
                        initial = choice
                    end
                end
                view:select(choices, {
                    prompt = "Build configuration",
                    initial = initial,
                    format_item = function(choice)
                        return choice.label
                    end,
                    preview = function(choice)
                        return choice.custom and "Enter a custom CMake configuration name"
                            or {
                                "Configuration: " .. choice.value,
                                "Configure: " .. tostring(row.summary.configure or "—"),
                                "Build directory: " .. tostring(row.summary.binary_dir or "—"),
                            }
                    end,
                }, function(choice)
                    if not choice then
                        return
                    end
                    if choice.custom then
                        view:input_field(options, function(text)
                            local ok, err = session:edit(row, key, text ~= "" and text or nil)
                            report(ok, err)
                            return ok, err
                        end)
                    else
                        report(session:edit(row, key, choice.value))
                    end
                end)
                return
            end
        end
        if not force_json and (key == "cacheVariables" or key == "environment") then
            local original = type(raw) == "table" and vim.deepcopy(raw) or vim.empty_dict()
            local effective = type(displayed) == "table" and displayed or {}
            local choices = { "Add variable…" }
            for _, name in ipairs(vim.fn.sort(vim.tbl_keys(effective))) do
                choices[#choices + 1] = name
            end
            local function edit_variable(name)
                local current = effective[name]
                local function typed(type_name)
                    local value = current
                    if type(current) == "table" then
                        value = current.value
                    end
                    if value == vim.NIL then
                        value = nil
                    end
                    local input = vim.tbl_extend("force", {}, options, {
                        label = name,
                        value = value == nil and "" or tostring(value),
                        kind = type_name == "PATH" and "directory"
                            or type_name == "FILEPATH" and "file"
                            or type_name == "BOOL" and "boolean"
                            or "text",
                    })
                    if value == false then
                        input.value = "false"
                    end
                    view:input_field(input, function(text, resolved_value)
                        local stored = type_name == "BOOL" and resolved_value or text
                        if type_name == "BOOL" and resolved_value == false then
                            stored = false
                        end
                        original[name] = key == "cacheVariables" and { type = type_name, value = stored } or stored
                        local ok, err = session:edit(row, key, original)
                        if ok then
                            redraw()
                        end
                        return ok, err
                    end)
                end
                if key == "cacheVariables" then
                    view:select(
                        { "STRING", "BOOL", "PATH", "FILEPATH", "Unset (null)", "Remove override" },
                        { prompt = name .. " type/action" },
                        function(choice)
                            if not choice then
                                return
                            end
                            if choice == "Unset (null)" or choice == "Remove override" then
                                original[name] = choice == "Unset (null)" and vim.NIL or nil
                                report(session:edit(row, key, original))
                            else
                                typed(choice)
                            end
                        end
                    )
                else
                    view:select({ "Edit value", "Unset (null)", "Remove override" }, { prompt = name }, function(choice)
                        if choice == "Edit value" then
                            typed(name:match("_DIR$") and "PATH" or "STRING")
                        elseif choice then
                            original[name] = choice == "Unset (null)" and vim.NIL or nil
                            report(session:edit(row, key, original))
                        end
                    end)
                end
            end
            view:select(choices, {
                prompt = key,
                preview = function(choice)
                    return choice == "Add variable…" and "Create a new variable"
                        or { choice, printable(effective[choice]) }
                end,
            }, function(choice)
                if choice == "Add variable…" then
                    view:input_field({ label = "Variable name" }, function(name)
                        if name == "" then
                            return false, "Name required"
                        end
                        edit_variable(name)
                        return true
                    end)
                elseif choice then
                    edit_variable(choice)
                end
            end)
            return
        end
        if force_json or type(displayed) == "table" or displayed == vim.NIL then
            options.kind = "json"
            options.value = displayed == nil and "null" or vim.json.encode(displayed)
        end
        options.help = "Use Esc to cancel. x removes a field from the preset."
        view:input_field(options, function(text, resolved)
            local value = options.kind == "json" or options.kind == "boolean" or options.kind == "number"
            if value then
                value = resolved
            else
                value = text
            end
            if
                text == ""
                and key ~= "name"
                and not (options.kind == "json" or options.kind == "boolean" or options.kind == "number")
            then
                value = nil
            end
            local ok, err = session:edit(row, key, value)
            if ok then
                preview, output = nil, nil
                redraw()
            end
            return ok, err
        end)
    end
    local function run()
        local row = selected()
        if not row then
            return
        end
        local ok, err = session:run(row, function(result)
            if view.closed then
                return
            end
            output = vim.split(require("orchlaunch.process").combined(result), "\n", { plain = true })
            message = "Exit code " .. tostring(result.code)
            redraw()
        end)
        if ok then
            output = { "Running " .. row.raw.name }
            preview = nil
            focus("details")
        else
            report(false, err)
        end
    end
    ask_close = function()
        if session.job then
            report(false, "Cancel the running command with X first")
            return
        end
        if #session:changed() == 0 then
            view:close()
            return
        end
        view:select({ "Keep editing", "Discard and close" }, { prompt = "Staged preset changes" }, function(choice)
            if choice == "Discard and close" then
                view:close()
            end
        end)
    end
    local function activate_nav()
        local item = nav[indices.nav]
        if not item then
            return
        end
        if item.kind then
            kind = item.kind
        else
            file = item.file or nil
        end
        indices.list, indices.details = 1, 1
        preview, output = nil, nil
        focus("list")
    end
    for _, name in ipairs({ "nav", "list", "details" }) do
        for key, delta in pairs({ j = 1, k = -1, ["<Down>"] = 1, ["<Up>"] = -1 }) do
            view:map(name, "n", key, function()
                if name == "details" and (preview or output) then
                    scroll = scroll + delta
                    redraw()
                    return
                end
                indices[name] = indices[name] + delta
                if name == "list" then
                    indices.details = 1
                end
                redraw()
            end)
        end
        view:map(name, "n", "<Tab>", function()
            focus(({ nav = "list", list = "details", details = "nav" })[name])
        end)
        view:map(name, "n", "<S-Tab>", function()
            focus(({ nav = "details", list = "nav", details = "list" })[name])
        end)
        view:map(name, "n", "<CR>", function()
            if name == "nav" then
                activate_nav()
            elseif name == "list" then
                focus("details")
            else
                preview, output = nil, nil
                redraw()
                field_edit()
            end
        end)
        view:map(name, "n", "a", add)
        view:map(name, "n", "e", function()
            if name ~= "details" then
                focus("details")
            end
            field_edit()
        end)
        view:map(name, "n", "E", function()
            field_edit(true)
        end)
        view:map(name, "n", "y", function()
            local row = selected()
            if not row then
                return
            end
            choose_file(function(dest)
                view:input_field({ label = "Clone preset name", value = row.raw.name .. "-copy" }, function(value)
                    local ok, err = session:clone(row, dest, value)
                    if ok then
                        redraw()
                    end
                    return ok, err
                end)
            end)
        end)
        view:map(name, "n", "d", function()
            local row = selected()
            if not row then
                return
            end
            view:select({ "Remove", "Cancel" }, { prompt = "Remove " .. row.raw.name }, function(choice)
                if choice == "Remove" then
                    report(session:remove(row))
                end
            end)
        end)
        view:map(name, "n", "p", function()
            preview = session:preview()
            scroll = 1
            output = nil
            focus("details")
        end)
        view:map(name, "n", "w", function()
            local ok, err = session:apply()
            if ok then
                preview = nil
                output = nil
            end
            report(ok, err)
        end)
        view:map(name, "n", "x", function()
            if name == "details" and not preview and not output then
                local row, field = selected(), detail_fields[indices.details]
                if row and field and field[1] ~= "name" then
                    report(session:edit(row, field[1], nil))
                end
            else
                view:select({ "Discard", "Cancel" }, { prompt = "Discard staged changes?" }, function(choice)
                    if choice == "Discard" then
                        session:reload()
                        preview = nil
                        output = nil
                        redraw()
                    end
                end)
            end
        end)
        view:map(name, "n", "V", function()
            choose_file(function(dest)
                local doc = session.draft[dest]
                if doc then
                    view:input_field(
                        { label = "Preset version", kind = "number", value = doc.version },
                        function(_, value)
                            local ok, err = session:set_version(dest, value)
                            redraw()
                            return ok, err
                        end
                    )
                end
            end)
        end)
        view:map(name, "n", "I", function()
            choose_file(function(dest)
                local doc = session.draft[dest]
                if doc then
                    view:input_field({
                        label = "Included preset files (JSON array)",
                        kind = "json",
                        value = vim.json.encode(doc.include or {}),
                    }, function(_, value)
                        local ok, err = session:edit_document(dest, "include", value)
                        redraw()
                        return ok, err
                    end)
                end
            end)
        end)
        view:map(name, "n", "R", run)
        view:map(name, "n", "X", function()
            if session.job then
                require("orchlaunch.runner").cancel()
            end
        end)
        view:map(name, "n", "s", function()
            if session.job or #session:changed() > 0 then
                report(false, "Apply or discard changes before switching source projects")
                return
            end
            local sources = require("orchlaunch.profile_matrix").sources()
            view:select(sources, { prompt = "CMake source directory" }, function(choice)
                if choice and choice ~= session.source then
                    view:close()
                    M.open(choice)
                end
            end)
        end)
        view:map(name, "n", "/", function()
            view:input_field({ label = "Filter presets", value = query }, function(value)
                query = value
                indices.list = 1
                redraw()
                return true
            end)
        end)
        view:map(name, "n", "?", function()
            preview = {
                "Tab/S-Tab switch panels, j/k move, Enter selects/edits",
                "a create, y clone, d delete, e field editing, E JSON field, x unset/discard",
                "p review, w apply, R execute, X cancel, V version, I includes, / filter, q close",
            }
            output = nil
            focus("details")
        end)
        view:map(name, "n", "q", ask_close)
        view:map(name, "n", "<Esc>", function()
            if preview or output then
                preview, output = nil, nil
                redraw()
            else
                ask_close()
            end
        end)
    end
    api.nvim_create_autocmd("VimResized", {
        group = view.group,
        callback = function()
            place()
            if view.dialogs == 0 then
                view:focus(panel)
            end
            redraw()
        end,
    })
    place()
    redraw()
    view:start("list")
    return view
end

return M
