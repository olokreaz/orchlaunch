local api = vim.api
local theme = require("orchlaunch.dependencies.theme")
local widget = require("orchlaunch.dependencies.widgets")
local span, line = widget.span, widget.line

local M = {}
local tabs = {
    { key = "dependencies", label = "Dependencies", icon = "󰏖" },
    { key = "catalogue", label = "Catalogue", icon = "󰀍" },
    { key = "profiles", label = "Profiles", icon = "󰙅" },
    { key = "settings", label = "Settings", icon = "󰒓" },
}

local states = {
    pending = { "󰏫", "Pending" }, broken = { "󰅙", "Broken" }, outdated = { "󰁞", "Outdated" },
    installed = { "󰄬", "Installed" }, available = { "󰇚", "Available" },
}

local function package_state(row)
    if row.broken then return states.broken end
    if row.pending then return states.pending end
    if row.upgrade and row.outdated ~= false then return states.outdated end
    return row.installed and states.installed or states.available
end

local function geometry(focus, expanded)
    local layout = require("orchlaunch.ui.layout")
    local viewport = layout.viewport()
    viewport.height = math.max(7, viewport.height)
    local width, height = viewport.width, viewport.height
    local header = height >= 19 and 3 or 2
    local footer = height >= 19 and (width < 95 and 4 or 3) or 2
    local vertical = layout.split(viewport, "vertical", { header, { weight = 1 }, footer })
    local boxes = { banner = vertical[1], status = vertical[3] }
    local body = vertical[2]
    if not body then return boxes end
    if width >= 91 then
        local rail = math.floor(width * 0.18)
        local list = math.floor((width - rail) * 0.54)
        if expanded then
            local columns = layout.split(body, "horizontal", { rail, { weight = 1 } })
            boxes.nav, boxes.details = columns[1], columns[2]
        else
            local columns = layout.split(body, "horizontal", { rail, list, { weight = 1 } })
            boxes.nav, boxes.details = columns[1], columns[3]
            local center = layout.split(columns[2], "vertical", { 1, { weight = 1 } })
            boxes.search, boxes.list = center[1], center[2]
        end
    else
        local sections = layout.split(body, "vertical", { 1, { weight = 1 } })
        boxes.nav = sections[1]
        if expanded then
            boxes.details = sections[2]
        else
            local center = layout.split(sections[2], "vertical", { 1, { weight = 1 } })
            boxes.search = center[1]
            local content = center[2]
            if content and content.height >= 14 then
                local panels = layout.split(content, "vertical", { math.floor(content.height * 0.52), { weight = 1 } })
                boxes.list, boxes.details = panels[1], panels[2]
            else
                boxes[focus == "details" and "details" or "list"] = content
            end
        end
    end
    return boxes
end

local function section_index(section)
    for index, tab in ipairs(tabs) do
        if tab.key == section then return index end
    end
    return 1
end

local function graph_rows(model, row, width, add)
    if not model.graph then return end
    local roots = {}
    for key, node in pairs(model.graph) do
        if (row and node.name == row.name) or (not row and node.depth == 0) then
            roots[#roots + 1] = key
        end
    end
    table.sort(roots)
    local context = model.backend.graph_context and model.backend:graph_context() or model.backend:context_label()
    local function branch(key, trail, depth, ancestors)
        local node = model.graph[key]
        local expanded = model.expanded[trail]
        local has_children = node and #node.children > 0 and not ancestors[key]
        local icon = has_children and (expanded and " " or " ") or "· "
        local label = node and (node.name .. (node.version and (" " .. node.version) or "")) or key
        if node and node.variant and (depth == 0 or node.variant ~= context) then
            label = label .. " · " .. node.variant
        end
        local indent = string.rep(" ", math.min(depth * 2, math.floor(width / 3)))
        add(indent .. icon .. label, has_children and "Available" or "Text", has_children and function()
            model.expanded[trail] = not expanded
        end or nil)
        if has_children and expanded then
            local active = vim.tbl_extend("force", {}, ancestors, { [key] = true })
            for _, child in ipairs(node.children) do
                branch(child, trail .. "/" .. child, depth + 1, active)
            end
        end
    end
    for _, key in ipairs(roots) do branch(key, key, 0, {}) end
    if #roots == 0 then add("No matching node in the saved graph", "Muted") end
end

function M.open(model, on_close)
    local close, redraw, begin_search, end_search, focus
    local searching, closed = false, false
    local owner
    owner = require("orchlaunch.ui.workspace").new({
        panes = {
            banner = { "Frame", false }, nav = { "Rail", true },
            search = { "Search", true, true }, list = { "Surface", true },
            details = { "Details", true }, status = { "Bar", false },
        },
        create = function(options) return widget.create(unpack(options)) end,
        can_leave = function() return not model.job and #model.changes == 0 end,
        on_blur = function() close(false) end,
        on_window_closed = function() close(false) end,
        on_focus = function(name)
            if name == "search" and not searching then
                if model.section == "dependencies" or model.section == "catalogue" then begin_search()
                else owner:focus(model.focus) end
            elseif name ~= "search" and name ~= "banner" and name ~= "status" then
                if searching then end_search(); focus(name)
                elseif model.focus ~= name then model.focus = name; redraw() end
            end
        end,
    })
    local panes, group = owner.panes, owner.group
    local search = panes.search.buf
    -- This is a live filter, not a completion input. Blink honors the
    -- buffer-local flag; disable Neovim's own completion sources as well.
    vim.b[search].completion = false
    vim.bo[search].complete = ""
    vim.bo[search].completefunc = ""
    vim.bo[search].omnifunc = ""
    if vim.fn.exists("+autocomplete") == 1 then
        vim.bo[search].autocomplete = false
    end
    api.nvim_buf_set_lines(search, 0, -1, false, { "" })
    vim.bo[search].modifiable = false
    local search_ns = api.nvim_create_namespace("orchlaunch-dependency-search")
    local backend = model.backend
    local focus_order = { "nav", "list", "details" }
    local nav_selection, detail_selection = 1, 0
    local detail_mode, version_mode = nil, "minimum"
    local close_path_input
    local expanded_layout = false
    local detail_rows, detail_actions = {}, {}
    local current_key
    model.expanded = {}

    local function packages()
        return model.section == "dependencies" or model.section == "catalogue"
    end

    local function items()
        if packages() then return model:rows() end
        if model.section == "profiles" then return backend:profiles(model.draft) end
        return backend:settings(model.draft)
    end

    local function selected()
        local rows = items()
        model.selection = math.max(1, math.min(model.selection, #rows))
        return rows[model.selection]
    end

    close = function(restore)
        if closed then return end
        closed = true
        if close_path_input then close_path_input() end
        if searching then vim.cmd.stopinsert() end
        owner:close(restore)
        on_close()
    end

    local function leave()
        if model.job or #model.changes > 0 then return false end
        close()
        return true
    end

    local function ask_close()
        if model.job then
            model.error = "A package manager command is running. Cancel it with X."
        elseif #model.changes > 0 then
            owner:select({ "Keep editing", "Discard changes and close" }, { prompt = "Unapplied manifest changes" },
                function(choice) if choice == "Discard changes and close" then close() end end)
        else
            close()
        end
    end

    local function is_expanded()
        return model.focus == "details" and (detail_mode == "review" or detail_mode == "log")
    end

    local function place()
        expanded_layout = is_expanded()
        owner:place(geometry(model.focus, expanded_layout))
    end

    focus = function(name)
        model.focus = name
        if not panes[name].win or expanded_layout ~= is_expanded() then place() end
        owner:focus(name)
        redraw()
    end

    local function switch(index)
        model.section = tabs[index].key
        nav_selection, detail_selection, model.selection = index, 0, 1
        detail_mode = nil
        focus("list")
    end

    local function update(changes)
        if changes and model:stage(changes) and detail_mode ~= "features" then detail_mode = nil end
        redraw()
    end

    local function edit_file(path, source_line)
        if model.job or #model.changes > 0 then
            model.error = "Apply or discard staged changes before opening the file in an editor."
            redraw()
            return
        end
        close()
        vim.cmd.edit(vim.fn.fnameescape(path))
        if source_line then api.nvim_win_set_cursor(0, { math.min(source_line, api.nvim_buf_line_count(0)), 0 }) end
    end

    local function input(label, default, callback)
        owner:input({ prompt = label .. " ", default = default }, function(value)
            if value and not closed then callback(vim.trim(value)) end
        end)
    end

    local run
    local function reset_manifest(document)
        model.original = document
        model:discard()
        model.log, model.tail, model.last_result = {}, "", nil
        model.graph, model.row_cache, model.error = nil, nil, document.parse_error
        model.expanded = {}
    end

    local function edit_setting(item)
        if not item or model.job then return end
        if item.replaces_manifest and #model.changes > 0 then
            model.error = "Apply or discard staged changes before switching manifests."
            redraw()
            return
        end
        if item.path then
            local release = owner:hold_focus()
            close_path_input = require("orchlaunch.dependencies.path_input").open(item, function(value)
                if closed then return false, "The dependency workspace is closed" end
                local ok, result = item.input(value)
                if not ok then return false, result end
                if item.replaces_manifest then
                    reset_manifest(result)
                else
                    model.graph, model.row_cache, model.error = nil, nil, nil
                    model.expanded = {}
                end
                redraw()
                return true
            end, function(restore)
                close_path_input = nil
                release(restore)
            end)
        elseif item.choices then
            local initial
            for _, choice in ipairs(item.choices) do
                if choice.current or choice.value == item.value then initial = choice; break end
            end
            owner:select(item.choices, {
                prompt = item.label, initial = initial, format_item = function(choice) return choice.label end,
                preview = item.replaces_manifest and function(choice) return choice.path or choice.label end or nil,
            }, function(choice)
                if choice and not closed then
                    local ok, result = item.set(choice.value)
                    if ok == false then
                        model.error = result
                    elseif item.replaces_manifest then
                        reset_manifest(result)
                    else
                        model.row_cache, model.graph, model.error = nil, nil, nil
                        model.expanded = {}
                        if item.reload then model:load(true, redraw) end
                    end
                    redraw()
                end
            end)
        elseif item.input then
            input(item.label, item.value, function(value)
                if value == "" and not item.allow_empty then return end
                local ok, err = item.input(value)
                if ok then
                    model.graph, model.row_cache, model.error = nil, nil, nil
                    if item.reload ~= false then model:load(false, redraw) end
                else
                    model.error = err
                end
                redraw()
            end)
        elseif item.action then
            local change, err = item.action()
            if change then update({ change }) else model.error = err; redraw() end
        elseif item.operation then
            if item.prompt then
                input(item.prompt, nil, function(value)
                    local context, err = item.context(value)
                    if context then run(item.operation, context) else model.error = err; redraw() end
                end)
            else
                run(item.operation, item.context)
            end
        elseif item.file then
            edit_file(item.file)
        end
    end

    run = function(operation, context)
        if model.job then return end
        local requires_manifest = backend.requires_manifest and backend:requires_manifest(operation)
            or operation == "install" or operation == "graph"
        if requires_manifest and (not model.original or not model.original.exists) then return end
        if not backend:argv(operation, context) then return end
        if operation == "install" and #model.changes > 0 then
            detail_mode = "review"
            model.error = "Apply the manifest with w before installing."
        elseif model:run(operation, function()
            if not closed then
                if detail_mode == "tree" and model.graph and not model.job and detail_selection <= 3 then
                    detail_selection = 0
                end
                redraw()
            end
        end, context) then
            if operation == "graph" then detail_mode = "tree"
            elseif operation ~= "inspect" then detail_mode = "log" end
        end
        detail_selection = 0
        focus("details")
    end

    local function version_picker(row)
        if not row or not row.direct or row.removed then return end
        local details = backend:details(model.draft, row)
        if not details.versioning then return end
        version_mode = details.version_modes[1].key
        detail_mode, detail_selection = "versions", 0
        focus("details")
    end

    local function stage_selection(kind)
        if not packages() or not model.draft then return end
        local candidates = {}
        if next(model.marks) then
            local section = kind == "add" and "catalogue" or "dependencies"
            candidates = vim.tbl_filter(function(row) return model.marks[row.key] end,
                backend:rows(model.draft, model.catalogue, section, ""))
        else
            local row = selected()
            if row then candidates[1] = row end
        end
        local direct = kind == "remove"
        local rows = vim.tbl_filter(function(row)
            return not row.removed and ((row.direct == true) == direct)
        end, candidates)
        if #rows > 0 then update(backend:batch(kind, rows)) end
    end

    local function upgrade_all()
        if not model.draft or model.job then return end
        local changes = model:upgrades()
        if #changes > 0 then
            update(changes)
            detail_mode, detail_selection = "review", 1
            focus("details")
        end
    end

    local function create_manifest(packages_to_import)
        if backend.recipe_choices then
            local choices = backend:recipe_choices()
            local initial
            for _, choice in ipairs(choices) do if choice.current then initial = choice; break end end
            owner:select(choices, {
                prompt = "Conan recipe format", initial = initial,
                format_item = function(choice) return choice.label end,
                preview = function(choice) return choice.path end,
            }, function(choice)
                if not choice or closed then return end
                local ok, document = backend:set_manifest(choice.value)
                if not ok then model.error = document; redraw(); return end
                reset_manifest(document)
                if not document.exists then update({ { kind = "create" } }) else redraw() end
            end)
            return
        elseif backend.create_label then
            update({ { kind = "create" } })
            return
        end
        input("Project name", vim.fs.basename(backend.directory):lower():gsub("[^a-z0-9%-]", "-"), function(name)
            if name ~= "" then update({ { kind = "create", name = name, dependencies = packages_to_import } }) end
        end)
    end

    local function show_import()
        local packages_by_name = backend:importable()
        local names = vim.fn.sort(vim.tbl_keys(packages_by_name))
        detail_mode, detail_selection = "import", 0
        model.import_names, model.imported = names, {}
        focus("details")
    end

    local function show(mode)
        detail_mode, detail_selection = mode, 0
        focus("details")
    end

    local function clean_log(text)
        return (text:gsub("\27%[[0-9;?]*[A-Za-z]", ""))
    end

    local function render_details(row)
        detail_rows, detail_actions = {}, {}
        local box = panes.details.box
        if not box then return end
        local width = math.max(1, box.width - 4)
        local function add(text, role, action)
            detail_rows[#detail_rows + 1] = line("  " .. text, role)
            detail_actions[#detail_rows] = action
        end
        local function text(value, role)
            for _, wrapped in ipairs(widget.wrap(value, width)) do add(wrapped, role) end
        end
        local function heading(value)
            add("")
            add(value, "Head")
        end
        local function toggle(item)
            local marker = item.checked and "󰄲 " or "󰄱 "
            add(marker .. item.label .. (item.default and "  · default" or ""), item.checked and "Installed" or "Text",
                function() update({ item.change }) end)
        end

        local title = ({ review = "Changes", log = "Activity log", tree = "Dependency graph",
            versions = "Available versions", features = "Package options",
            help = "Keyboard shortcuts", import = "Import installed packages" })[detail_mode]
        if model.focus == "details" and row and row.name and not title then
            title = "Package details · " .. row.name
        end
        add(title or (packages() and "Package details" or tabs[section_index(model.section)].label), "Title")
        add(string.rep("─", width), "Separator")
        if detail_mode == "review" then
            if #model.changes == 0 then
                add("Manifest is up to date", "Muted")
            else
                local notice = backend.review_notice and backend:review_notice(model.original, model.draft)
                if notice then text(notice, "Outdated") end
                for _, diff in ipairs(vim.split(backend:preview(model.original, model.draft), "\n", { plain = true })) do
                    local first = diff:sub(1, 1)
                    add(diff, first == "+" and "Added" or first == "-" and "Removed" or first == "@" and "Title" or "Text")
                end
            end
        elseif detail_mode == "log" then
            if #model.log == 0 and model.tail == "" then add("No activity in this session", "Muted") end
            for _, value in ipairs(model.log) do text(clean_log(value), "Text") end
            if model.tail ~= "" then text(clean_log(model.tail), "Muted") end
        elseif detail_mode == "tree" then
            if model.graph then heading("Resolved from the saved manifest"); graph_rows(model, nil, width, add)
            elseif model.operation == "graph" then add("Resolving dependencies…", "Progress")
            else add(model.error or "Run g to resolve the saved manifest", model.error and "Broken" or "Muted") end
        elseif detail_mode == "import" then
            add("Create a manifest from marked packages", "Available", function()
                local names = vim.fn.sort(vim.tbl_keys(model.imported))
                if #names > 0 then create_manifest(names) end
            end)
            for _, name in ipairs(model.import_names) do
                add((model.imported[name] and "󰄲 " or "󰄱 ") .. name, model.imported[name] and "Installed" or "Text",
                    function() model.imported[name] = not model.imported[name] or nil end)
            end
        elseif detail_mode == "help" then
            text("Tab / Shift-Tab  Focus panel    1–4  Switch section", "Key")
            text("j / k or arrows  Move    Enter  Open or toggle    /  Search", "Key")
            text("Space  Mark package    a / d  Stage add or remove    m  Add by name", "Key")
            text("f  Features and options    v  Version", "Key")
            if #model:upgrades() > 0 then text("u  Update selected    U  Update outdated", "Key") end
            text("p  Review changes    w  Apply manifest    x  Discard changes", "Key")
            if backend:argv("install") then
                text("i  Install    g  Resolve tree    L  View log    X  Cancel command", "Key")
            end
            text("r  Reload catalogue    Esc  Back    q  Close", "Key")
        elseif detail_mode == "versions" and row then
            local details = backend:details(model.draft, row)
            add(row.name, "Title")
            local active_mode = details.version_modes[1]
            for _, mode in ipairs(details.version_modes) do
                if mode.key == version_mode then active_mode = mode end
                add((version_mode == mode.key and "● " or "○ ") .. mode.label, "Available",
                    function() version_mode = mode.key end)
            end
            if details.version_reset then
                add("Use registry resolution", "Muted", function()
                    update({ { kind = "version", row = row, mode = "default" } })
                end)
            end
            add("Enter version manually…", "Available", function()
                input(active_mode.prompt or "Version (revision suffix optional)", active_mode.value, function(value)
                    if value ~= "" then update({ { kind = "version", row = row, mode = version_mode, value = value } }) end
                end)
            end)
            if active_mode.list ~= false then
                heading("Available versions")
                for _, version in ipairs(details.versions) do
                    if not version.modes or version.modes[version_mode] then
                        local label = version.scheme and (version.label .. "  ·  " .. version.scheme) or version.label
                        add(label, "Version", function()
                            update({ { kind = "version", row = row, mode = version_mode, value = version.label } })
                        end)
                    end
                end
                if #details.versions == 0 then add("Use manual entry for this source", "Muted") end
            end
        elseif detail_mode == "features" and row then
            local details = backend:details(model.draft, row)
            add(row.name, "Title")
            if details.default_features or #(details.features or {}) > 0 then heading("FEATURES") end
            if details.inspect then
                add("Query recipe options…", "Available", function() run(details.inspect.operation, details.inspect) end)
            end
            if details.default_features then
                details.default_features.label = "Default features"
                toggle(details.default_features)
            end
            for _, feature in ipairs(details.features or {}) do toggle(feature) end
            if details.custom_feature then
                add("Add feature by name…", "Available", function()
                    input("Feature name", nil, function(value)
                        if value ~= "" then update({ details.custom_feature(value) }) end
                    end)
                end)
            end
            if #(details.options or {}) > 0 then heading("OPTIONS") end
            for _, option in ipairs(details.options or {}) do
                if option.choices then
                    add(option.label .. "  " .. (option.value or "Default"), "Available", function()
                        owner:select(option.choices, { prompt = option.label, format_item = function(choice) return choice.label end },
                            function(choice) if choice and not closed then update({ option.select(choice.value) }) end end)
                    end)
                elseif option.change then toggle(option)
                elseif option.input then
                    add(option.label .. "  " .. (option.value or "Any"), "Text", function()
                        input(option.label, option.value, function(value) update({ option.input(value) }) end)
                    end)
                end
                if option.reset then
                    add("  Reset " .. option.label, "Muted", function() update({ option.reset }) end)
                end
            end
            if details.manual_option then
                add("Set option by name…", "Available", function()
                    input("Option name", nil, function(name)
                        if name == "" then return end
                        input("Option value", nil, function(value)
                            if value ~= "" then update({ details.manual_option(name, value) }) end
                        end)
                    end)
                end)
            end
        elseif not packages() then
            if row then
                add(row.label, "Title")
                text(row.value, "Text")
                text(row.description, "Muted")
                if row.choices or row.file or row.action or row.input or row.operation then
                    add("")
                    add(row.path and "Edit path…" or row.choices and "Select…" or row.file and "Open file…" or "Stage change…", "Available",
                        function() edit_setting(row) end)
                end
            end
        elseif row then
            local details = backend:details(model.draft, row)
            local state = package_state(row)
            add(row.name, "Title")
            add(state[1] .. "  " .. (row.removed and "Pending removal" or state[2]), state[2])
            text(details.description, "Text")
            heading("VERSIONS")
            add("Requested  " .. (row.requested or "Registry default"), "Version")
            add("Installed  " .. (row.installed or "—"), "Installed")
            add("Catalogue  " .. (row.latest or "—"), "Version")
            if #(details.versions or {}) > 1 then
                local recent = {}
                for index = 1, math.min(3, #details.versions) do recent[index] = details.versions[index].label end
                text("History  " .. table.concat(recent, "  ·  "), "Muted")
            end
            if not row.removed then
                if row.direct and details.versioning then
                    add("Choose version…  [v]", "Available", function() version_picker(row) end)
                elseif not row.direct then
                    add("Stage addition  [a]", "Available", function()
                        update(backend:batch("add", { row }))
                    end)
                    for _, action in ipairs(details.add_contexts or {}) do
                        add(action.label, "Available", function() update({ action.change }) end)
                    end
                end
                if row.upgrade then
                    add((details.update_label or ("Stage update to " .. row.latest)) .. "  [u]", "Outdated",
                        function() update({ row.upgrade }) end)
                end
            end
            if details.license or details.homepage or details.supports then
                heading("METADATA")
                if details.license then text("License  " .. details.license, "Text") end
                if details.homepage then text(details.homepage, "Muted") end
                if details.supports then text("Supports  " .. details.supports, "Muted") end
            end
            if not row.direct and details.inspect then
                heading("RECIPE")
                add("Inspect recipe…", "Available", function() run(details.inspect.operation, details.inspect) end)
            end
            if row.direct and not row.removed then
                heading("PACKAGE OPTIONS")
                local enabled = {}
                for _, feature in ipairs(details.features or {}) do
                    if feature.checked then enabled[#enabled + 1] = feature.label end
                end
                if #enabled > 0 then text(table.concat(enabled, ", "), "Installed") end
                if details.default_features or #(details.features or {}) > 0 or #(details.options or {}) > 0 or details.manual_option then
                    add("Features and options…  [f]", "Available", function() show("features") end)
                end
                heading("MANIFEST")
                if details.source then
                    text(details.source .. (details.source_line and (" · line " .. details.source_line) or ""), "Muted")
                end
                if details.source_notice then text(details.source_notice, "Muted") end
                if details.recipe_file then
                    add("Open Python recipe…", "Available", function() edit_file(details.recipe_file, details.source_line) end)
                end
                if not row.readonly then
                    add("Stage removal  [d]", "Outdated", function() update({ { kind = "remove", row = row } }) end)
                end
            end
            if row.direct and not row.removed and backend:argv("graph") and model.original.exists then
                heading("DEPENDENCY TREE")
                if model.graph then graph_rows(model, row, width, add)
                else add("Resolve saved dependencies  [g]", "Available", function() run("graph") end) end
            end
        elseif model.draft and not model.original.exists then
            text("Create a manifest or stage packages from the catalogue.", "Muted")
            add(backend.create_label or "Create manifest…", "Available", create_manifest)
            local imported = backend.importable and backend:importable()
            if imported and next(imported) then
                add(backend.import_label or "Import installed packages…", "Available", show_import)
            end
        else
            text(model.error or "Select a package to inspect its versions and features.", model.error and "Broken" or "Muted")
            if model.original and model.original.format == "python" and model.original.exists then
                text("Python recipe dependencies may depend on the selected profiles.", "Muted")
                if backend:argv("graph") then add("Resolve saved dependencies  [g]", "Available", function() run("graph") end) end
                add("Open Python recipe…", "Available", function() edit_file(backend.path) end)
            end
        end
    end

    local function panel_title(label, active)
        return line("  " .. label, active and "Focus" or "Head")
    end

    local function render_nav()
        local box = panes.nav.box
        local rows = {}
        local active = section_index(model.section)
        if box.height == 1 then
            local strip = {}
            for index, tab in ipairs(tabs) do
                local label = box.width < 58 and tostring(index) .. " " .. tab.icon or tab.icon .. " " .. tab.label
                strip[#strip + 1] = span(" " .. label .. " ", index == active and "Active"
                    or index == nav_selection and model.focus == "nav" and "Focus" or "Muted")
            end
            rows[1] = strip
        else
            rows[1] = panel_title("WORKSPACE", model.focus == "nav")
            rows[2] = {}
            for index, tab in ipairs(tabs) do
                rows[#rows + 1] = {
                    span(index == active and " ▌ " or "   ", index == active and "Title" or "Muted"),
                    span(tab.icon .. " " .. tab.label, index == active and "Active" or "Text"),
                }
            end
            rows[#rows + 1] = {}
            rows[#rows + 1] = line("   1–4   Jump to section", "Muted")
            if box.height >= 17 then
                rows[#rows + 1] = {}
                rows[#rows + 1] = line("   PACKAGE STATES", "Head")
                for _, state in ipairs({ states.installed, states.available, states.outdated, states.pending, states.broken }) do
                    rows[#rows + 1] = line("   " .. state[1] .. "  " .. state[2], state[2])
                end
            end
        end
        local highlighted = box.height > 1 and model.focus == "nav" and nav_selection + 2 or nil
        widget.draw(panes.nav, rows, highlighted)
    end

    local function render_list(rows)
        local box = panes.list.box
        if not box then return end
        local width = box.width
        local room = math.max(1, box.height - 3)
        local first = math.max(1, math.min(model.selection - math.floor(room / 2), #rows - room + 1))
        local drawn = { panel_title(tabs[section_index(model.section)].label:upper(), model.focus == "list") }
        local show_requested, show_catalogue = width >= 62, width >= 42
        local name_width = math.max(8, math.floor(width * (show_requested and 0.34 or show_catalogue and 0.42 or 0.59)))
        local version_width = math.max(8, math.floor((width - name_width - 5) / (show_requested and 3 or show_catalogue and 2 or 1)))
        if packages() then
            drawn[#drawn + 1] = {
                span("    " .. widget.pad("PACKAGE", name_width), "Head"),
                span(show_requested and widget.pad("REQUESTED", version_width) or "", "Head"),
                span(widget.pad("INSTALLED", version_width), "Head"),
                span(show_catalogue and "CATALOGUE" or "", "Head"),
            }
        else
            drawn[#drawn + 1] = line("  " .. (model.section == "profiles" and "INSTALL CONFIGURATION" or "PROJECT CONFIGURATION"), "Head")
        end
        drawn[#drawn + 1] = line("  " .. string.rep("─", math.max(0, width - 4)), "Separator")
        for index = first, math.min(#rows, first + room - 1) do
            local row = rows[index]
            if packages() then
                local state = package_state(row)
                local name = row.name .. (row.qualifier and " · " .. row.qualifier or "")
                drawn[#drawn + 1] = {
                    span((model.marks[row.key] and "● " or "  ") .. state[1] .. " ",
                        model.marks[row.key] and "Active" or state[2]),
                    span(widget.pad(name, name_width), index == model.selection and "Title" or "Text"),
                    span(show_requested and widget.pad(row.requested or "—", version_width) or "", "Version"),
                    span(widget.pad(row.installed or "—", version_width), row.installed and "Installed" or "Muted"),
                    span(show_catalogue and (row.latest or "—") or "", row.upgrade and row.outdated ~= false and "Outdated" or "Version"),
                }
            else
                drawn[#drawn + 1] = {
                    span("  " .. widget.pad(row.label, name_width), index == model.selection and "Title" or "Text"),
                    span(row.value or (row.action and "Action") or "", "Muted"),
                }
            end
        end
        if #rows == 0 then
            local message = model.loading and "Loading catalogue…"
                or model.query ~= "" and "No matching packages"
                or model.section == "catalogue" and "Catalogue unavailable"
                or "No dependencies yet. Open Catalogue with 2."
            drawn[#drawn + 1] = line("  " .. message, "Muted")
        end
        local highlighted = #rows > 0 and model.selection - first + 4 or nil
        widget.draw(panes.list, drawn, highlighted)
    end

    local function render_footer(row)
        local error_message = model.error
        local warning = (model.section == "catalogue" or not backend:argv("graph")) and model.catalogue_warning
        local state_role = error_message and "Broken" or model.job and "Progress" or #model.changes > 0 and "Pending" or warning and "Outdated" or "Installed"
        local status = error_message and ("󰅙  " .. error_message)
            or model.job and ("󰑮  " .. (model.progress or ({
                install = "Installing dependencies…", graph = "Resolving dependency graph…",
                update_checkout = "Updating checkout…", inspect = "Reading recipe metadata…",
            })[model.operation] or "Running…"))
            or #model.changes > 0 and ("󰏫  %d staged · %s"):format(#model.changes,
                detail_mode == "review" and "w apply · x discard" or "p review")
            or warning and ("󰀪  " .. warning)
            or backend.activity and backend:activity()
            or model.last_result == "installed" and "󰄬  Installation finished"
            or model.last_result == "updated" and "󰄬  Checkout updated" or "󰄬  Ready"
        local count = vim.tbl_count(model.marks)
        if count > 0 and not error_message then status = status .. ("   ● %d marked"):format(count) end
        local keys, task_keys = { span("  ") }, { span("  ") }
        local function key(label, action, task)
            local target = task and task_keys or keys
            target[#target + 1] = span(label .. " ", "Key")
            target[#target + 1] = span(action .. "   ", "Muted")
        end
        key("Tab", "focus")
        key("1–4", "sections")
        if packages() then
            key("/", "search")
            if row and not row.removed then key("Space", "mark", true) end
            if row and not row.direct then key("a", "add", true) end
            if row and row.direct and not row.removed then
                key("f", "features", true)
                if not row.readonly then key("d", "remove", true) end
                if row.versioning then key("v", "version", true) end
            end
            if row and row.upgrade then key("u/U", "update", true) end
        end
        if model.job then key("X", "stop", true)
        elseif model.original and model.original.exists and #model.changes == 0 then
            if backend:argv("install") then key("i", "install", true) end
            if backend:argv("graph") then key("g", "graph", true) end
        end
        key("?", "keys")
        key("q", "close")
        local rows = { line("  " .. status .. (error_message and #model.log > 0 and " · L logs" or ""), state_role), keys }
        if panes.status.box.height >= 4 then
            if #task_keys > 1 then rows[#rows + 1] = task_keys end
        else
            vim.list_extend(keys, vim.list_slice(task_keys, 2))
        end
        if panes.status.box.height >= 3 then
            table.insert(rows, 1, line(string.rep("─", panes.status.box.width), "Separator"))
        end
        widget.draw(panes.status, rows)
    end

    redraw = function()
        if closed then return end
        if expanded_layout ~= is_expanded() then
            place()
            owner:focus(model.focus)
        end
        local rows = items()
        local row = selected()
        local key = row and (row.key or row.label) or nil
        if key ~= current_key then
            current_key = key
            detail_selection = 0
            if detail_mode == "versions" then detail_mode = nil end
        end
        local context = backend:context_label()
        local target = context and ("  /  " .. context) or ""
        local banner = {
            { span("  󰏖  DEPENDENCIES", "Title"), span("   " .. backend.label .. target, "Version") },
            line("  " .. vim.fn.fnamemodify(backend.path, ":~:."), "Muted"),
            line(string.rep("━", panes.banner.box.width), "Separator"),
        }
        widget.draw(panes.banner, banner)
        render_nav()

        api.nvim_buf_clear_namespace(panes.search.buf, search_ns, 0, -1)
        if not searching then
            vim.bo[panes.search.buf].modifiable = true
            api.nvim_buf_set_lines(panes.search.buf, 0, -1, false, { packages() and model.query or "" })
            vim.bo[panes.search.buf].modifiable = false
        end
        local prompt = packages() and (searching and "    " or "    /  ")
            or ("  " .. tabs[section_index(model.section)].icon .. "  ")
        api.nvim_buf_set_extmark(panes.search.buf, search_ns, 0, 0, {
            virt_text = { { prompt, theme.group(searching and "Focus" or "Key") } }, virt_text_pos = "inline",
        })
        if (model.query == "" or not packages()) and not searching then
            api.nvim_buf_set_extmark(panes.search.buf, search_ns, 0, 0, {
                virt_text = { { packages() and "Search by name or description" or "Enter to configure", theme.group("Muted") } },
                virt_text_pos = "eol",
            })
        end
        render_list(rows)
        render_details(row)
        if panes.details.box then
            local count = #detail_rows
            local height = panes.details.box.height
            if detail_selection == 0 then
                detail_selection = 3
                for index = 3, count do
                    if detail_actions[index] then detail_selection = index; break end
                end
            end
            detail_selection = math.max(1, math.min(detail_selection, count))
            local top = math.max(3, math.min(detail_selection - math.floor(height / 2), count - height + 3))
            if model.focus ~= "details" then top = 3 end
            if detail_mode == "log" and model.job then top = math.max(3, count - height + 3) end
            local title = detail_rows[1]
            if model.focus == "details" then title[1].role = "Focus" end
            local visible = { title, detail_rows[2] }
            for index = top, math.min(count, top + height - 3) do
                visible[#visible + 1] = detail_rows[index]
            end
            local cursor = detail_selection - top + 3
            local highlighted = model.focus == "details" and cursor >= 3 and visible[cursor] and cursor or nil
            widget.draw(panes.details, visible, highlighted)
        end
        render_footer(row)
    end

    local function move(amount, panel)
        if panel == "nav" then nav_selection = math.max(1, math.min(nav_selection + amount, #tabs))
        elseif panel == "list" then model.selection = model.selection + amount
        elseif panel == "details" then detail_selection = math.max(3, detail_selection + amount)
        end
        redraw()
    end

    local function cycle(amount)
        local index = 2
        for position, panel in ipairs(focus_order) do if model.focus == panel then index = position end end
        focus(focus_order[(index - 1 + amount) % #focus_order + 1])
    end

    local function enter(panel)
        if panel == "nav" then return switch(nav_selection) end
        if panel == "details" then
            local action = detail_actions[detail_selection]
            if action and not model.job then action(); redraw() end
            return
        end
        if panel == "list" then
            detail_mode, detail_selection = nil, 0
            focus("details")
        end
    end

    begin_search = function()
        if not packages() then return end
        if expanded_layout then focus("list") end
        searching = true
        vim.bo[panes.search.buf].modifiable = true
        owner:focus("search")
        redraw()
        vim.cmd.startinsert({ bang = true })
    end

    local function update_query()
        local query = table.concat(api.nvim_buf_get_lines(search, 0, -1, false), " ")
        if query ~= model.query then
            model.query = query
            model.selection, detail_selection = 1, 1
            detail_mode = nil
        end
    end

    end_search = function()
        if not searching then return end
        -- Read the text directly: TextChangedI may not have been delivered
        -- yet when the user types the final character and immediately exits.
        update_query()
        searching = false
        vim.cmd.stopinsert()
        vim.bo[search].modifiable = true
        api.nvim_buf_set_lines(search, 0, -1, false, { model.query })
        vim.bo[search].modifiable = false
        focus("list")
    end

    local function escape()
        if detail_mode then
            detail_mode = nil
            focus("list")
        elseif model.focus == "details" then
            focus("list")
        else
            ask_close()
            redraw()
        end
    end

    for _, panel in ipairs(focus_order) do
        for index = 1, #tabs do owner:map(panel, "n", tostring(index), function() switch(index) end) end
        for _, motion in ipairs({ { "j", 1 }, { "<Down>", 1 }, { "k", -1 }, { "<Up>", -1 },
            { "<PageDown>", 10 }, { "<PageUp>", -10 } }) do
            owner:map(panel, "n", motion[1], function() move(motion[2], panel) end)
        end
        owner:map(panel, "n", "<Tab>", function() cycle(1) end)
        owner:map(panel, "n", "<S-Tab>", function() cycle(-1) end)
        owner:map(panel, "n", "<CR>", function() enter(panel) end)
        owner:map(panel, "n", "/", begin_search)
        owner:map(panel, "n", "<Esc>", escape)
        owner:map(panel, "n", "q", function() ask_close(); redraw() end)
        owner:map(panel, "n", "?", function() show("help") end)
        owner:map(panel, "n", "p", function() show("review") end)
        owner:map(panel, "n", "L", function() show("log") end)
        owner:map(panel, "n", "x", function()
            if #model.changes > 0 and not model.job then
                model:discard()
                detail_mode = nil
                redraw()
            end
        end)
        owner:map(panel, "n", "X", function() if model.job then pcall(model.job.kill, model.job, 15) end end)
        owner:map(panel, "n", "w", function()
            if #model.changes > 0 and detail_mode ~= "review" then
                show("review")
            else
                if model:apply() then detail_mode = nil end
                redraw()
            end
        end)
        owner:map(panel, "n", "i", function() run("install") end)
        owner:map(panel, "n", "g", function() run("graph") end)
        owner:map(panel, "n", "r", function()
            if not model.job then
                backend:refresh_installed()
                model:load(true, redraw)
                redraw()
            end
        end)
        owner:map(panel, "n", "m", function()
            if packages() and model.draft then
                input(backend.add_prompt or "Package name", model.query, function(value)
                    if value ~= "" then update({ { kind = "add", name = value } }) end
                end)
            end
        end)
        owner:map(panel, "n", "<Space>", function()
            local row = packages() and selected()
            if panel == "list" and row and not row.removed then
                model.marks[row.key] = not model.marks[row.key] or nil
                redraw()
            end
        end)
        owner:map(panel, "n", "a", function() stage_selection("add") end)
        owner:map(panel, "n", "d", function() stage_selection("remove") end)
        owner:map(panel, "n", "f", function()
            local row = packages() and selected()
            if row and row.direct and not row.removed then show("features") end
        end)
        owner:map(panel, "n", "v", function() if packages() then version_picker(selected()) end end)
        owner:map(panel, "n", "u", function()
            local row = packages() and selected()
            if row and row.upgrade then update({ row.upgrade }) end
        end)
        owner:map(panel, "n", "U", upgrade_all)
    end

    owner:map("search", { "i", "n" }, "<CR>", end_search)
    owner:map("search", { "i", "n" }, "<Esc>", end_search)
    owner:map("search", { "i", "n" }, "<Tab>", end_search)
    owner:map("search", "i", "<Down>", function() end_search(); move(1, "list") end)
    owner:map("search", "i", "<Up>", function() end_search(); move(-1, "list") end)
    api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
        group = group, buffer = search,
        callback = function()
            if searching then
                model.query = api.nvim_buf_get_lines(search, 0, 1, false)[1] or ""
                model.selection, detail_selection = 1, 1
                detail_mode = nil
                redraw()
            end
        end,
    })
    api.nvim_create_autocmd("VimResized", { group = group, callback = function()
        place()
        if owner.dialogs == 0 then owner:focus(searching and "search" or model.focus) end
        redraw()
    end })
    api.nvim_create_autocmd("ColorScheme", { group = group, callback = function()
        theme.apply()
        redraw()
    end })
    backend.changed = redraw
    theme.apply()
    place()
    focus("list")
    owner:start("list")
    model:load(false, redraw)
    return {
        close = close,
        leave = function()
            if leave() then return true end
            focus(model.focus)
            model.error = "Finish or discard pending work before switching package managers."
            redraw()
            return false
        end,
        focus = function() focus(model.focus) end,
    }
end

return M
