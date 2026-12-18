-- Keyboard-first CMake profile matrix, using ordinary Neovim windows/buffers.
local api = vim.api
local state = require("orchlaunch.state")
local profiles = require("orchlaunch.profiles")
local model = require("orchlaunch.profile_matrix")
local picker = require("orchlaunch.ui.picker")
local M = {}
local namespace = api.nvim_create_namespace("OrchLaunchBuildProfiles")
local instance

local function relative(path)
    return path and vim.fn.fnamemodify(path, ":~:.") or "—"
end

local function pad(value, width)
    value = tostring(value)
    if vim.fn.strdisplaywidth(value) > width then
        local out = ""
        for i = 0, vim.fn.strchars(value) - 1 do
            local next_value = out .. vim.fn.strcharpart(value, i, 1)
            if vim.fn.strdisplaywidth(next_value) >= width then
                break
            end
            out = next_value
        end
        value = out .. "…"
    end
    return value .. string.rep(" ", math.max(0, width - vim.fn.strdisplaywidth(value)))
end

local function cell_label(cell)
    if not cell or #cell == 0 then
        return "+ Create"
    end
    local active = vim.iter(cell):any(function(item)
        return item.active
    end)
    return (active and "● " or "") .. (#cell > 1 and (#cell .. " profiles") or cell[1].status)
end

local function choose(cell, callback)
    if not cell or #cell == 0 then
        return
    end
    if #cell == 1 then
        return callback(cell[1])
    end
    picker.select(cell, {
        prompt = "Choose profile",
        format_item = function(item)
            return (item.active and "● " or "  ") .. item.name .. "  [" .. item.status .. "]"
        end,
    }, function(item)
        if item then
            callback(item)
        end
    end)
end

function M.open()
    if instance and api.nvim_win_is_valid(instance.win) then
        api.nvim_set_current_win(instance.win)
        return instance
    end
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "orchlaunch-build-profiles"
    local function layout()
        local width = math.max(18, math.min(vim.o.columns - 4, 150))
        local height = math.max(6, vim.o.lines - 6)
        return {
            relative = "editor",
            width = width,
            height = height,
            row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
            col = math.max(0, math.floor((vim.o.columns - width) / 2)),
            style = "minimal",
            border = "rounded",
            title = " Build Profiles ",
        }
    end
    local win = api.nvim_open_win(buf, true, layout())
    vim.wo[win].wrap = false
    local self =
        { buf = buf, win = win, source = state.cmake_source_dir(), query = "", row = 1, column = 1, details = false }
    instance = self
    local function selected()
        local row = self.matrix.rows[self.row]
        local column = self.matrix.columns[self.column]
        return row, column, row and row.cells[column]
    end
    local function detail_lines(row, column, cell)
        local item = cell and cell[1]
        if cell then
            for _, candidate in ipairs(cell) do
                if candidate.active then
                    item = candidate
                    break
                end
            end
        end
        if not item then
            return row and { "New profile", row.toolchain, column or "", row.architecture, row.generator }
                or { "No matching profiles" }
        end
        local ctx = item.context
        local metadata = item.metadata or {}
        local compilers = metadata.compilers or ctx.compilers
        local versions = metadata.versions or {}
        local lines = {
            item.name .. " [" .. item.status .. "]",
            ctx.profile.configure_preset and "CMake preset" or "Manual profile",
            "Generator: " .. (ctx.generator or "Auto"),
            "Compiler: " .. (compilers.CXX or compilers.C or ctx.compilers.CXX or ctx.compilers.C or "Auto"),
            "Version: " .. (versions.CXX or versions.C or "Unknown"),
            "Architecture: " .. (metadata.architecture or ctx.architecture or "Unknown"),
            "Configuration: " .. (ctx.configuration or "Auto"),
            "Source: " .. relative(ctx.source_dir),
            "Build: " .. relative(ctx.binary_dir),
            "Install: " .. relative(ctx.install_dir),
            "Compile commands: " .. (metadata.compile_commands and "available" or "File API / pending"),
            "CTest: " .. (metadata.ctest and "available" or "pending"),
        }
        for _, kind in ipairs({ "configure", "build", "test" }) do
            if ctx.profile[kind .. "_preset"] then
                lines[#lines + 1] = kind .. ": " .. ctx.profile[kind .. "_preset"]
            end
        end
        for _, err in ipairs(item.errors) do
            lines[#lines + 1] = err
        end
        return lines
    end
    function self.render(refresh)
        if not api.nvim_win_is_valid(win) then
            return
        end
        if refresh or not self.matrix then
            self.matrix = model.build(self.source, self.query)
        end
        local rows, columns = self.matrix.rows, self.matrix.columns
        self.row = math.max(1, math.min(self.row, #rows))
        self.column = math.max(1, math.min(self.column, #columns))
        local width = api.nvim_win_get_width(win)
        local row, column, cell = selected()
        local details = detail_lines(row, column, cell)
        local lines = {
            "Active: " .. (state.active_cmake_profile() or "—"),
            "Project: " .. (self.source and relative(self.source) or "All sources") .. "   / " .. self.query,
            "",
        }
        local selected_line = 4
        local wide = width >= 100
        local label_width = 28
        local cell_width = 16
        local visible = math.max(1, math.floor((width - label_width - (wide and 36 or 0)) / cell_width))
        local first = math.max(1, self.column - visible + 1)
        local last = math.min(#columns, first + visible - 1)
        if wide and not self.details then
            local body = { pad("Toolchain / architecture", label_width) }
            for i = first, last do
                body[1] = body[1] .. pad(columns[i], cell_width)
            end
            for index, value in ipairs(rows) do
                local label = (index == self.row and "> " or "  ") .. value.toolchain .. " / " .. value.architecture
                local text = pad(label, label_width)
                for i = first, last do
                    local marker = index == self.row and i == self.column and ">" or " "
                    text = text .. pad(marker .. cell_label(value.cells[columns[i]]), cell_width)
                end
                body[#body + 1] = text
                body[#body + 1] =
                    pad("  " .. value.generator .. (self.source and "" or (" " .. relative(value.source))), label_width)
                if index == self.row then
                    selected_line = 3 + #body - 1
                end
            end
            local grid_width = label_width + (last - first + 1) * cell_width
            for i = 1, math.max(#body, #details) do
                lines[#lines + 1] = pad(body[i] or "", grid_width) .. " │ " .. (details[i] or "")
            end
        elseif self.details then
            vim.list_extend(lines, details)
        else
            for index, value in ipairs(rows) do
                lines[#lines + 1] = (index == self.row and "> " or "  ")
                    .. value.toolchain
                    .. " / "
                    .. value.architecture
                    .. " / "
                    .. value.generator
                for i, config in ipairs(columns) do
                    if index == self.row and i == self.column then
                        selected_line = #lines + 1
                    end
                    lines[#lines + 1] = (index == self.row and i == self.column and " > " or "   ")
                        .. pad(config, 17)
                        .. cell_label(value.cells[config])
                end
            end
        end
        if #rows == 0 then
            lines[#lines + 1] = "No matching profiles. Press a to create a profile."
        end
        lines[#lines + 1] = ""
        lines[#lines + 1] =
            "Enter Activate   c Configure   b Build   t Test   e Edit   a Add   m Generate   y Clone   d Remove   i Import"
        lines[#lines + 1] = "h/j/k/l Navigate  / Search  s Source  Tab Details  R Refresh  q Close"
        vim.bo[buf].modifiable = true
        api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.bo[buf].modifiable = false
        api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
        if selected_line <= #lines then
            api.nvim_buf_add_highlight(buf, namespace, "Visual", selected_line - 1, 0, -1)
            api.nvim_win_set_cursor(win, { selected_line, 0 })
        end
    end
    function self.close()
        if api.nvim_win_is_valid(win) then
            api.nvim_win_close(win, true)
        end
    end
    local function map(key, callback)
        vim.keymap.set("n", key, callback, { buffer = buf, silent = true, nowait = true })
    end
    local function move(dr, dc)
        self.row = self.row + dr
        self.column = self.column + dc
        self.render()
    end
    for key, delta in pairs({
        h = { 0, -1 },
        l = { 0, 1 },
        j = { 1, 0 },
        k = { -1, 0 },
        ["<Left>"] = { 0, -1 },
        ["<Right>"] = { 0, 1 },
        ["<Down>"] = { 1, 0 },
        ["<Up>"] = { -1, 0 },
    }) do
        map(key, function()
            move(delta[1], delta[2])
        end)
    end
    function self.choose(callback)
        local _, _, cell = selected()
        choose(cell, callback)
    end
    self.selected = selected
    local function generate(single)
        local row, column = selected()
        local opts = { source = self.source or (row and row.source) or state.cmake_source_dir() }
        if single and row then
            opts.toolchains = { row.toolchain }
            opts.configurations = { column }
            opts.generator = row.generator ~= "Auto" and row.generator or "Ninja"
        end
        require("orchlaunch.ui.profile_generation").open(opts, function()
            self.render(true)
        end)
    end
    map("<CR>", function()
        local _, _, cell = selected()
        if not cell or #cell == 0 then
            generate(true)
            return
        end
        self.choose(function(item)
            profiles.select(item.name)
            self.render(true)
        end)
    end)
    map("m", function()
        generate(false)
    end)
    map("y", function()
        self.choose(function(item)
            require("orchlaunch.ui.profile_generation").open({}, function()
                self.render(true)
            end, model.clone(item.name))
        end)
    end)
    map("d", function()
        self.choose(function(item)
            picker.select({ "Remove profile", "Cancel" }, { prompt = "Remove " .. item.name .. "?" }, function(choice)
                if choice ~= "Remove profile" then
                    return
                end
                local function remove(replacement)
                    local ok, err = model.remove(item.name, replacement)
                    if not ok then
                        vim.notify(err, vim.log.levels.ERROR)
                    else
                        self.render(true)
                    end
                end
                if item.active and #state.cmake_profiles() > 1 then
                    local names = {}
                    for _, profile in ipairs(state.cmake_profiles()) do
                        if profile.name ~= item.name then
                            names[#names + 1] = profile.name
                        end
                    end
                    picker.select(names, { prompt = "Select new active profile" }, function(name)
                        if name then
                            remove(name)
                        end
                    end)
                else
                    remove()
                end
            end)
        end)
    end)
    map("i", function()
        local added, err = model.import(self.source or state.cmake_source_dir())
        if not added then
            vim.notify(err, vim.log.levels.ERROR)
        else
            self.render(true)
        end
    end)
    map("e", function()
        self.choose(function(item)
            self.close()
            require("orchlaunch").edit("cmake_settings", item.name)
        end)
    end)
    map("a", function()
        generate(true)
    end)
    local function action(command)
        self.choose(function(item)
            local function run()
                if profiles.select(item.name) then
                    self.close()
                    vim.cmd(command)
                end
            end
            if item.active then
                run()
            else
                picker.select({ "Activate and run", "Cancel" }, { prompt = item.name }, function(choice)
                    if choice == "Activate and run" then
                        run()
                    end
                end)
            end
        end)
    end
    for key, command in pairs({
        c = "OrchLaunchConfigure",
        b = "OrchLaunchBuild",
        t = "OrchLaunchTest",
    }) do
        map(key, function()
            action(command)
        end)
    end
    map("L", function()
        self.close()
        vim.cmd.OrchLaunchOutput()
    end)
    map("?", function()
        vim.notify(
            "Navigate h/j/k/l, Enter activates, Tab details, / filter, s source, c configure, b build, t test, e edit, a add, L output, R refresh, q close"
        )
    end)
    map("/", function()
        vim.ui.input({ prompt = "Filter profiles: ", default = self.query }, function(value)
            if value then
                self.query = value
                self.render(true)
            end
        end)
    end)
    map("s", function()
        local sources = model.sources()
        table.insert(sources, 1, "All sources")
        picker.select(sources, {
            prompt = "CMake project",
            format_item = function(item)
                return item == "All sources" and item or relative(item)
            end,
        }, function(source)
            if source then
                self.source = source ~= "All sources" and source or nil
                self.render(true)
            end
        end)
    end)
    map("<Tab>", function()
        self.details = not self.details
        self.render()
    end)
    map("R", function()
        self.render(true)
    end)
    map("q", self.close)
    map("<Esc>", self.close)
    local group = api.nvim_create_augroup("OrchLaunchProfileMatrix" .. buf, { clear = true })
    api.nvim_create_autocmd("VimResized", {
        group = group,
        callback = function()
            if api.nvim_win_is_valid(win) then
                api.nvim_win_set_config(win, layout())
                self.render()
            end
        end,
    })
    local project_root = state.root()
    api.nvim_create_autocmd("User", {
        group = group,
        pattern = { "OrchLaunchProfileStatus", "OrchLaunchProfileChanged" },
        callback = function()
            if api.nvim_win_is_valid(win) and state.is_loaded() and state.root() == project_root then
                self.render(true)
            end
        end,
    })
    api.nvim_create_autocmd("DirChanged", {
        group = group,
        callback = function()
            vim.schedule(function()
                if api.nvim_win_is_valid(win) and (not state.is_loaded() or state.root() ~= project_root) then
                    self.close()
                end
            end)
        end,
    })
    api.nvim_create_autocmd("BufWipeout", {
        group = group,
        buffer = buf,
        once = true,
        callback = function()
            pcall(api.nvim_del_augroup_by_id, group)
            instance = nil
        end,
    })
    self.render(true)
    return self
end

return M
