-- Editable preview for manual profile generation and cloning.
local api = vim.api
local model = require("orchlaunch.profile_matrix")
local state = require("orchlaunch.state")
local notify = require("orchlaunch.notify").notify
local picker = require("orchlaunch.ui.picker")
local M = {}

local function split(value)
    local result = {}
    for _, item in ipairs(vim.split(value, ",", { plain = true, trimempty = true })) do
        item = vim.trim(item)
        if item ~= "" and not vim.tbl_contains(result, item) then
            result[#result + 1] = item
        end
    end
    return result
end

function M.open(opts, on_done, draft)
    opts = vim.deepcopy(opts or {})
    if not opts.toolchains then
        opts.toolchains = vim.tbl_map(function(tc)
            return tc.name
        end, state.toolchains().toolchains)
        if #opts.toolchains == 0 then
            opts.toolchains = { "Auto" }
        end
    end
    opts.configurations = opts.configurations or { "Debug", "Release" }
    opts.source = opts.source or state.cmake_source_dir()
    opts.generator = opts.generator or "Ninja"
    opts.build_root = opts.build_root or "${sourceDir}/build"
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].filetype = "orchlaunch-profile-preview"
    local width = math.max(20, math.min(vim.o.columns - 6, 125))
    local height = math.max(8, math.min(vim.o.lines - 6, 28))
    local win = api.nvim_open_win(buf, true, {
        relative = "editor",
        width = width,
        height = height,
        row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
        col = math.max(0, math.floor((vim.o.columns - width) / 2)),
        style = "minimal",
        border = "rounded",
        title = draft and " Clone profile " or " Generate build profiles ",
    })
    vim.wo[win].wrap = false
    local self = { rows = draft or model.generate(opts), opts = opts, index = 1, buf = buf, win = win }
    local first_row
    function self.render()
        if not api.nvim_win_is_valid(win) then
            return
        end
        model.validate(self.rows)
        local lines = {}
        if not draft then
            lines = {
                "t Toolchains: " .. table.concat(opts.toolchains, ", "),
                "c Configurations: " .. table.concat(opts.configurations, ", "),
                "s Source: " .. opts.source,
                "g Generator: " .. opts.generator,
                "o Build root: " .. opts.build_root,
                "p Base profile: " .. (opts.base and opts.base.name or "Default"),
                "",
            }
        end
        lines[#lines + 1] = "PROFILE                                      STATUS / BUILD DIRECTORY"
        first_row = #lines + 1
        for index, row in ipairs(self.rows) do
            local path = row.context.binary_dir
            lines[#lines + 1] = (index == self.index and "> " or "  ")
                .. (row.selected and "[x] " or "[ ] ")
                .. row.profile.name
                .. "  ["
                .. row.status
                .. "]  "
                .. path
        end
        if #self.rows == 0 then
            lines[#lines + 1] = "Select at least one toolchain and configuration."
        end
        self.index = math.max(1, math.min(self.index, #self.rows))
        local row = self.rows[self.index]
        if row then
            lines[#lines + 1] = ""
            for _, error in ipairs(row.errors) do
                lines[#lines + 1] = error
            end
            lines[#lines + 1] = "Name: " .. row.profile.name
            lines[#lines + 1] = "Build: " .. row.context.binary_dir
            lines[#lines + 1] = "Compiler: " .. (row.context.compilers.CXX or row.context.compilers.C or "Auto")
            lines[#lines + 1] = "Architecture: " .. (row.context.architecture or "Unknown")
        end
        lines[#lines + 1] = ""
        lines[#lines + 1] = "Space Include   e Edit name/path   w Apply   q Cancel"
        vim.bo[buf].modifiable = true
        api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.bo[buf].modifiable = false
        api.nvim_win_set_cursor(win, { math.min(#lines, first_row + self.index - 1), 0 })
    end
    local function map(key, callback)
        vim.keymap.set("n", key, callback, { buffer = buf, silent = true, nowait = true })
    end
    local function close()
        if api.nvim_win_is_valid(win) then
            api.nvim_win_close(win, true)
        end
    end
    local function change(field, prompt, list)
        vim.ui.input(
            { prompt = prompt, default = list and table.concat(opts[field], ", ") or opts[field] },
            function(value)
                if value == nil then
                    return
                end
                opts[field] = list and split(value) or value
                self.rows = model.generate(opts)
                self.index = 1
                self.render()
            end
        )
    end
    if not draft then
        map("p", function()
            local choices = { { name = "Default" } }
            for _, profile in ipairs(state.cmake_profiles()) do
                if not profile.configure_preset then
                    choices[#choices + 1] = { name = profile.name, profile = profile }
                end
            end
            picker.select(choices, {
                prompt = "Base manual profile",
                format_item = function(item)
                    return item.name
                end,
            }, function(item)
                if item then
                    opts.base = item.profile
                    self.rows = model.generate(opts)
                    self.index = 1
                    self.render()
                end
            end)
        end)
        map("t", function()
            change("toolchains", "Toolchain names (comma-separated): ", true)
        end)
        map("c", function()
            change("configurations", "Configurations (comma-separated): ", true)
        end)
        map("s", function()
            change("source", "CMake source directory: ")
        end)
        map("g", function()
            change("generator", "CMake generator: ")
        end)
        map("o", function()
            change("build_root", "Build root: ")
        end)
    end
    for key, delta in pairs({ j = 1, k = -1, ["<Down>"] = 1, ["<Up>"] = -1 }) do
        map(key, function()
            self.index = math.max(1, math.min(#self.rows, self.index + delta))
            self.render()
        end)
    end
    map("<Space>", function()
        local row = self.rows[self.index]
        if row then
            row.selected = not row.selected
            self.render()
        end
    end)
    map("e", function()
        local row = self.rows[self.index]
        if not row then
            return
        end
        vim.ui.input({ prompt = "Profile name: ", default = row.profile.name }, function(name)
            if not name or name == "" then
                return
            end
            vim.ui.input({ prompt = "Build directory: ", default = row.profile.build_dir }, function(path)
                if path and path ~= "" then
                    row.profile.name = name
                    row.profile.build_dir = path
                    self.render()
                end
            end)
        end)
    end)
    map("w", function()
        local ok, err = model.apply(self.rows)
        if not ok then
            notify(err, vim.log.levels.ERROR)
            self.render()
            return
        end
        close()
        if on_done then
            on_done()
        end
    end)
    map("q", close)
    map("<Esc>", close)
    self.render()
    return self
end

return M
