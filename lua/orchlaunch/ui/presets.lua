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
        for _, row in ipairs(rows) do
            local raw = row.raw
            list_lines[#list_lines + 1] = {
                Surface.span((raw.hidden and "◌ " or "  ") .. raw.name, row.error and "DiagnosticError" or "Normal"),
                Surface.span("  " .. path_label(raw._file_path, session.source), "Comment"),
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
            detail_lines =
                { Surface.line(raw.name, "Title"), Surface.line(path_label(raw._file_path, session.source), "Comment") }
            local known = {}
            for _, field in ipairs(vim.list_extend(vim.deepcopy(common), fields[kind] or {})) do
                detail_fields[#detail_fields + 1] = field
                known[field[1]] = true
            end
            for key in pairs(raw) do
                if key:sub(1, 1) ~= "_" and not known[key] then
                    detail_fields[#detail_fields + 1] = { key, "json" }
                end
            end
            bounded("details", #detail_fields)
            local height = view.panes.details.box and view.panes.details.box.height or 12
            local start = math.max(1, math.min(indices.details - math.floor(height / 2), #detail_fields - height + 3))
            for index = start, math.min(#detail_fields, start + height - 3) do
                local field = detail_fields[index][1]
                local inherited = raw[field] == nil and effective[field] ~= nil
                detail_lines[#detail_lines + 1] = {
                    Surface.span(field .. "  ", "Title"),
                    Surface.span(
                        printable(inherited and effective[field] or raw[field]),
                        inherited and "Comment" or "Normal"
                    ),
                }
            end
            if item.error then
                detail_lines[#detail_lines + 1] = Surface.line(item.error, "DiagnosticError")
            end
            view:draw("details", detail_lines, panel == "details" and indices.details - start + 3 or nil)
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
        return result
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
                view:select(configure_names(), { prompt = "Configure preset" }, function(choice)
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
        if field_kind == "configure" then
            options.kind = "text"
            options.choices = configure_names()
        elseif field_kind == "configuration" then
            options.kind = "text"
            options.choices = { "Debug", "Release", "RelWithDebInfo", "MinSizeRel" }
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
                    if type(current) == "table" then value = current.value end
                    if value == vim.NIL then
                        value = nil
                    end
                    local input = vim.tbl_extend(
                        "force",
                        {},
                        options,
                        {
                            label = name,
                            value = value == nil and "" or tostring(value),
                            kind = type_name == "PATH" and "directory"
                                or type_name == "FILEPATH" and "file"
                                or type_name == "BOOL" and "boolean"
                                or "text",
                        }
                    )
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
            view:select(choices, { prompt = key }, function(choice)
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
            view:focus(panel)
            redraw()
        end,
    })
    place()
    redraw()
    view:start("list")
    return view
end

return M
