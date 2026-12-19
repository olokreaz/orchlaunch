-- OrchLaunch — user commands.
--
-- Commands are registered once and stay thin; all behaviour lives in the
-- `state`, `runner` and `ui` modules.

local M = {}

local WARN = vim.log.levels.WARN
local ERROR = vim.log.levels.ERROR

local registered = false

--- @param message string
--- @param level? integer
local notify = require("orchlaunch.notify").notify

local picker = require("orchlaunch.ui.picker")

--- @return string[]
local function configuration_names()
    local state = require("orchlaunch.state")
    if not state.is_loaded() then
        return {}
    end

    local names = {}
    for _, cfg in ipairs(state.run_configurations().configurations) do
        names[#names + 1] = cfg.name
    end
    return names
end

--- @return string[]
local function target_names()
    local state = require("orchlaunch.state")
    if not state.is_loaded() then
        return {}
    end

    local cmake = require("orchlaunch.cmake")
    local names = {}
    for _, target in ipairs(cmake.targets() or {}) do
        names[#names + 1] = target.name
    end
    return names
end

--- @return string[]
local function toolchain_names()
    local state = require("orchlaunch.state")
    if not state.is_loaded() then
        return {}
    end
    local names = {}
    for _, tc in ipairs(state.toolchains().toolchains) do
        names[#names + 1] = tc.name
    end
    return names
end

--- @return string[]
local function profile_names()
    local state = require("orchlaunch.state")
    if not state.is_loaded() then
        return {}
    end
    local names = {}
    for _, p in ipairs(state.cmake_profiles()) do
        names[#names + 1] = p.name
    end
    return names
end

--- Loads the `.orch` project containing the current directory when needed.
--- @return table? state
local function ensure_loaded()
    local state = require("orchlaunch.state")
    if state.is_loaded() then
        return state
    end

    local project = require("orchlaunch.project")
    local found, orch_dir = project.locate(vim.fn.getcwd())
    if not found then
        notify("no .orch project found; run :OrchLaunchCreateProject first", WARN)
        return nil
    end

    local ok, err = pcall(state.setup, found, orch_dir)
    if not ok then
        state.report_error(tostring(err):gsub("^%[orchlaunch%]%s*", ""))
        return nil
    end

    local breakpoints_ok, breakpoints_err = pcall(function()
        require("orchlaunch.breakpoints").load()
    end)
    if not breakpoints_ok then
        state.report_error(tostring(breakpoints_err))
    end

    return state
end

--- Resolves a name argument, falling back to the active configuration.
--- @param arg? string
--- @return string?
local function resolve_name(arg)
    if arg and arg ~= "" then
        return arg
    end

    local state = require("orchlaunch.state")
    local active = require("orchlaunch.active")

    local name = active.get(state.root())
    if name and state.configuration(name) then
        return name
    end

    local first = state.run_configurations().configurations[1]
    return first and first.name
end

local function register_dependencies()
    local options = require("orchlaunch.options").get()
    local backends = { { "conan", "OrchLaunchConan", "Conan" }, { "vcpkg", "OrchLaunchVcpkg", "vcpkg" } }
    for _, backend in ipairs(backends) do
        local manager, command, label = unpack(backend)
        if options[manager] then
            vim.api.nvim_create_user_command(command, function()
                require("orchlaunch.dependencies").open(manager)
            end, { desc = "Open the " .. label .. " dependency workspace" })
        elseif vim.fn.exists(":" .. command) == 2 then
            vim.api.nvim_del_user_command(command)
            local dependencies = package.loaded["orchlaunch.dependencies"]
            if dependencies then dependencies.close(manager) end
        end
    end
    if options.conan or options.vcpkg then
        vim.api.nvim_create_user_command("OrchLaunchDependencies", function()
            require("orchlaunch.dependencies").open()
        end, { desc = "Open the primary dependency workspace" })
    elseif vim.fn.exists(":OrchLaunchDependencies") == 2 then
        vim.api.nvim_del_user_command("OrchLaunchDependencies")
    end
end

function M.register()
    register_dependencies()
    if registered then
        return
    end
    registered = true

    -- =========================================================================
    -- Core project commands
    -- =========================================================================

    vim.api.nvim_create_user_command("OrchLaunch", function()
        if not ensure_loaded() then return end
        require("orchlaunch.select").select_and_run({ mode = "run" })
    end, { desc = "Open the OrchLaunch Run/Debug configurations browser" })

    vim.api.nvim_create_user_command("OrchLaunchCreateProject", function(args)
        require("orchlaunch").create_project(args.args ~= "" and args.args or nil)
    end, { nargs = "?", desc = "Create a .orch project", complete = "dir" })

    vim.api.nvim_create_user_command("OrchLaunchReload", function()
        local state = require("orchlaunch.state")
        if not state.is_loaded() then
            notify("no .orch project loaded", WARN)
            return
        end
        state.reload()
        M.register()
        require("orchlaunch.breakpoints").load()
        notify("configuration reloaded")
    end, { desc = "Reload the .orch configuration" })

    -- =========================================================================
    -- Run/Debug commands
    -- =========================================================================

    vim.api.nvim_create_user_command("OrchLaunchSelect", function(args)
        local state = ensure_loaded()
        if not state then return end
        local name = vim.trim(args.args)
        if name ~= "" then
            if not state.configuration(name) then
                notify(("run configuration not found: %s"):format(name), WARN)
                return
            end
            local ok, err = require("orchlaunch.active").set(state.root(), name)
            if not ok then
                notify(tostring(err), ERROR)
                return
            end
            notify("active configuration: " .. name)
            return
        end
        require("orchlaunch.select").select_active()
    end, {
        nargs = "?",
        desc = "Set the active run configuration",
        complete = function() return configuration_names() end,
    })

    vim.api.nvim_create_user_command("OrchLaunchRun", function(args)
        if not ensure_loaded() then return end
        local runner = require("orchlaunch.runner")
        if args.args ~= "" then
            runner.run(args.args, { mode = "run", async = true })
        else
            runner.run_active({ mode = "run", async = true })
        end
    end, {
        nargs = "?",
        desc = "Run a configuration (active when omitted)",
        complete = function() return configuration_names() end,
    })

    vim.api.nvim_create_user_command("OrchLaunchDebug", function(args)
        if not ensure_loaded() then return end
        local runner = require("orchlaunch.runner")
        if args.args ~= "" then
            runner.run(args.args, { mode = "debug", async = true })
        else
            runner.run_active({ mode = "debug", async = true })
        end
    end, {
        nargs = "?",
        desc = "Debug a configuration (active when omitted)",
        complete = function() return configuration_names() end,
    })

    -- =========================================================================
    -- Buffer-based editing commands (new)
    -- =========================================================================

    vim.api.nvim_create_user_command("OrchLaunchEdit", function(args)
        if not ensure_loaded() then return end

        -- Syntax: :OrchLaunchEdit [configs|tools|toolchain|cmake|breakpoints [entry name]]
        -- The entry name is everything after the file type, so names with
        -- spaces work.
        local sub, rest = vim.trim(args.args):match("^(%S+)%s*(.*)$")
        local file_type_map = {
            configs = "run_configurations",
            tools = "external_tools",
            toolchain = "toolchain",
            cmake = "cmake_settings",
            breakpoints = "breakpoints",
        }

        local file_type = nil
        local entry_name = nil

        if sub then
            file_type = file_type_map[sub:lower()]
            if not file_type then
                notify(
                    ("unknown file %q; expected one of: configs, tools, toolchain, cmake, breakpoints"):format(sub),
                    WARN
                )
                return
            end
            if rest ~= "" then
                entry_name = rest
            end
        end

        require("orchlaunch").edit(file_type, entry_name)
    end, {
        nargs = "?",
        desc = "Open a configuration file for editing (optionally: configs|tools|toolchain|cmake|breakpoints)",
        complete = function(_, line)
            local subcmds = { "configs", "tools", "toolchain", "cmake", "breakpoints" }
            local parts = vim.split(line:sub(#"OrchLaunchEdit " + 1), "%s+")
            if #parts <= 1 then
                return vim.tbl_filter(function(s) return s:find(parts[1] or "") == 1 end, subcmds)
            end
            return {}
        end,
    })

    vim.api.nvim_create_user_command("OrchLaunchNew", function(args)
        if not ensure_loaded() then return end

        local types = { "native", "remote-debug", "compound", "external_tool", "toolchain", "cmake_profile" }
        local arg = args.args:lower()

        if vim.tbl_contains(types, arg) then
            require("orchlaunch").new(arg)
        elseif arg ~= "" then
            notify(("unknown type %q; expected one of: %s"):format(arg, table.concat(types, ", ")), WARN)
        else
            picker.select(types, { prompt = "Create new:" }, function(choice)
                if choice then require("orchlaunch").new(choice) end
            end)
        end
    end, {
        nargs = "?",
        desc = "Create a new configuration entry",
        complete = function()
            return { "native", "remote-debug", "compound", "external_tool", "toolchain", "cmake_profile" }
        end,
    })

    -- =========================================================================
    -- Configuration editing
    -- =========================================================================

    vim.api.nvim_create_user_command("OrchLaunchEditConfig", function(args)
        if not ensure_loaded() then return end
        local name = resolve_name(args.args)
        if not name then
            notify("no run configurations defined", WARN)
            return
        end
        require("orchlaunch").edit("run_configurations", name)
    end, {
        nargs = "?",
        desc = "Edit a run configuration",
        complete = function() return configuration_names() end,
    })

    -- =========================================================================
    -- Debugger
    -- =========================================================================

    vim.api.nvim_create_user_command("OrchLaunchDebugger", function()
        local opened = require("orchlaunch.integrations").debugger_ui()
        if not opened then
            notify("debugger UI requires nvim-dap-view or nvim-dap-ui", WARN)
        end
    end, { desc = "Toggle the debugger UI" })

    --- @return boolean ok, integer? bufnr, integer? line
    local function cursor_breakpoint_target()
        local bufnr = vim.api.nvim_get_current_buf()
        if vim.api.nvim_buf_get_name(bufnr) == "" then
            notify("current buffer is not a file", WARN)
            return false
        end
        local line = vim.api.nvim_win_get_cursor(0)[1]
        return true, bufnr, line
    end

    vim.api.nvim_create_user_command("OrchLaunchToggleBreakpoint", function()
        ensure_loaded()
        local ok, bufnr, line = cursor_breakpoint_target()
        if not ok then return end
        local breakpoints = require("orchlaunch.breakpoints")
        if not breakpoints.toggle({}, bufnr, line) then
            notify("nvim-dap is not installed; breakpoints are unavailable", WARN)
            return
        end
        notify(("breakpoint %s at %s:%d"):format(
            breakpoints.has(bufnr, line) and "set" or "removed",
            vim.fs.basename(vim.api.nvim_buf_get_name(bufnr)), line
        ))
    end, { desc = "Toggle a breakpoint at the cursor" })

    vim.api.nvim_create_user_command("OrchLaunchBreakpoint", function(args)
        ensure_loaded()
        local ok, bufnr, line = cursor_breakpoint_target()
        if not ok then return end
        if not require("orchlaunch.breakpoints").set({ condition = args.args }, bufnr, line) then
            notify("nvim-dap is not installed; breakpoints are unavailable", WARN)
            return
        end
        notify(("conditional breakpoint (%s) at line %d"):format(args.args, line))
    end, { nargs = 1, desc = "Set a conditional breakpoint at the cursor" })

    vim.api.nvim_create_user_command("OrchLaunchLogBreakpoint", function(args)
        ensure_loaded()
        local ok, bufnr, line = cursor_breakpoint_target()
        if not ok then return end
        if not require("orchlaunch.breakpoints").set({ log_message = args.args }, bufnr, line) then
            notify("nvim-dap is not installed; breakpoints are unavailable", WARN)
            return
        end
        notify(("log point (%s) at line %d"):format(args.args, line))
    end, { nargs = 1, desc = "Set a log point at the cursor" })

    vim.api.nvim_create_user_command("OrchLaunchClearBreakpoints", function()
        if not require("orchlaunch.breakpoints").clear() then
            notify("nvim-dap is not installed; breakpoints are unavailable", WARN)
            return
        end
        notify("all breakpoints cleared")
    end, { desc = "Clear all breakpoints" })

    vim.api.nvim_create_user_command("OrchLaunchBreakpoints", function()
        ensure_loaded()
        require("orchlaunch").edit("breakpoints")
    end, { desc = "Manage breakpoints" })

    vim.api.nvim_create_user_command("OrchLaunchSettings", function()
        require("orchlaunch.ui.settings").open()
    end, { desc = "Edit global OrchLaunch settings" })

    vim.api.nvim_create_user_command("OrchLaunchProjectSettings", function()
        local state = ensure_loaded()
        if not state then return end
        local path = vim.fs.joinpath(state.orch_dir(), "settings.json")
        if vim.fn.filereadable(path) == 0 then
            local ok, err = require("orchlaunch.config").save(path, {})
            if not ok then notify(err, ERROR); return end
        end
        vim.cmd.edit(vim.fn.fnameescape(path))
    end, { desc = "Edit project overrides" })

    vim.api.nvim_create_user_command("OrchLaunchLanguageEngine", function()
        if not ensure_loaded() then return end
        local state = require("orchlaunch.state")
        vim.cmd("edit " .. vim.fn.fnameescape(state.orch_dir() .. "/language_engine.json"))
    end, { desc = "Edit the clangd (language engine) configuration" })

    -- =========================================================================
    -- Check / Tools
    -- =========================================================================

    vim.api.nvim_create_user_command("OrchLaunchCheck", function()
        local preflight = require("orchlaunch.preflight")
        preflight.run(function(message, level)
            vim.notify(message, level)
        end)
        local orch = require("orchlaunch")
        local info = orch.check_schemas()
        if info.jsonls_found then
            notify(("jsonls: found (%d client%s), schemas %s"):format(
                #info.jsonls_clients,
                #info.jsonls_clients == 1 and "" or "s",
                info.schemas_registered and "registered" or "not registered"
            ))
        else
            if info.jsonls_installed then
                notify("jsonls: installed but not running (schemas apply once it attaches to a .orch buffer)")
            else
                notify("jsonls: not found (install vscode-langservers-extracted)", WARN)
            end
        end
        if preflight.ok() then
            notify("environment looks ready")
        else
            notify("some required tools are missing", WARN)
        end
    end, { desc = "Check external tools and integrations" })

    -- =========================================================================
    -- Toolchain / External Tools / CMake (vim.ui.select)
    -- =========================================================================

    local function open_toolchains()
        local state = require("orchlaunch.state")
        require("orchlaunch.select").select_toolchain({
            prompt = "Edit which toolchain?",
            on_select = function(tc)
                if require("orchlaunch.global").has("toolchain", tc.name) and not vim.iter(state.get().toolchains.toolchains):any(function(item) return item.name == tc.name end) then
                    require("orchlaunch.ui.settings").edit("toolchain", tc.name)
                else require("orchlaunch").edit("toolchain", tc.name) end
            end,
        })
    end

    local function open_external_tools()
        local state = require("orchlaunch.state")
        require("orchlaunch.select").select_external_tool({
            prompt = "Edit which external tool?",
            on_select = function(t)
                if require("orchlaunch.global").has("external_tools", t.name) and not vim.iter(state.get().external_tools.tools):any(function(item) return item.name == t.name end) then
                    require("orchlaunch.ui.settings").edit("external_tools", t.name)
                else require("orchlaunch").edit("external_tools", t.name) end
            end,
        })
    end

    vim.api.nvim_create_user_command("OrchLaunchToolchains", function()
        if not ensure_loaded() then return end
        open_toolchains()
    end, { desc = "Manage toolchains" })

    vim.api.nvim_create_user_command("OrchLaunchExternalTools", function()
        if not ensure_loaded() then return end
        open_external_tools()
    end, { desc = "Manage external tools" })

    -- =========================================================================
    -- CMake commands
    -- =========================================================================

    vim.api.nvim_create_user_command("OrchLaunchPresets", function()
        if not ensure_loaded() then return end
        require("orchlaunch.ui.presets").open()
    end, { desc = "Browse and edit CMake preset documents" })

    vim.api.nvim_create_user_command("OrchLaunchCMake", function()
        if not ensure_loaded() then return end
        require("orchlaunch.select").select_cmake_profile({
            prompt = "Edit which CMake profile?",
            on_select = function(p)
                require("orchlaunch").edit("cmake_settings", p.name)
            end,
        })
    end, { desc = "Manage CMake profiles" })

    vim.api.nvim_create_user_command("OrchLaunchCMakeProject", function()
        if not ensure_loaded() then return end
        local state = require("orchlaunch.state")
        if #state.cmake_profiles() == 0 then
            vim.cmd.OrchLaunchNew("cmake_profile")
            return
        end
        require("orchlaunch.select").select_cmake_profile({
            prompt = "Set source for which CMake profile?",
            on_select = function(profile)
                require("orchlaunch.edit").pick_cmake_source(profile, function(source)
                    local previous = state.cmake_profile(profile.name)
                    if not previous then
                        notify("the selected CMake profile is no longer available", WARN)
                        return
                    end
                    state.set_cmake_profile_source(profile.name, source)
                    if not state.save() then
                        state.update_cmake_profile(profile.name, previous)
                        return
                    end
                    notify(("CMake source for %s: %s"):format(
                        profile.name, state.cmake_source_dir(state.cmake_profile(profile.name))
                    ))
                end)
            end,
        })
    end, { desc = "Set the CMakeLists.txt for a profile" })

    vim.api.nvim_create_user_command("OrchLaunchImportCMakePresets", function()
        if not ensure_loaded() then return end
        local state = require("orchlaunch.state")
        local added = state.sync_cmake_profiles()
        state.save()
        notify(("imported %d CMake preset profile(s)"):format(added))
    end, { desc = "Import CMake presets as disabled profiles" })

    vim.api.nvim_create_user_command("OrchLaunchLoadCMake", function()
        if not ensure_loaded() then return end
        require("orchlaunch.runner").load_cmake_async()
    end, { desc = "Configure the project and load its CMake targets" })

    vim.api.nvim_create_user_command("OrchLaunchOutput", function()
        local terminal = require("orchlaunch.terminal")
        if not terminal.toggle() and not terminal.buffer() then
            notify("no CMake output yet")
        end
    end, { desc = "Toggle the CMake output window" })

    vim.api.nvim_create_user_command("OrchLaunchRefreshTargets", function()
        if not ensure_loaded() then return end
        require("orchlaunch.runner").refresh_cmake()
    end, { desc = "Discover CMake targets from an existing build directory (no configure)" })

    vim.api.nvim_create_user_command("OrchLaunchClangd", function()
        if not ensure_loaded() then return end
        require("orchlaunch.clangd").restart({ force = true })
    end, { desc = "(Re)start clangd with the CMake File API compile commands" })

    vim.api.nvim_create_user_command("OrchLaunchConfigure", function()
        if ensure_loaded() then
            require("orchlaunch.runner").configure_async()
        end
    end, { desc = "Configure the project with the active CMake profile" })

    vim.api.nvim_create_user_command("OrchLaunchBuild", function(args)
        if ensure_loaded() then
            require("orchlaunch.runner").build_async(args.args ~= "" and args.args or nil)
        end
    end, {
        nargs = "?",
        desc = "Build the project or a single target",
        complete = function()
            return target_names()
        end,
    })

    vim.api.nvim_create_user_command("OrchLaunchRebuild", function(args)
        if ensure_loaded() then
            require("orchlaunch.runner").rebuild_async(args.args ~= "" and args.args or nil)
        end
    end, {
        nargs = "?",
        desc = "Clean and rebuild the project or a single target",
        complete = function()
            return target_names()
        end,
    })

    vim.api.nvim_create_user_command("OrchLaunchClean", function()
        if ensure_loaded() then
            require("orchlaunch.runner").clean_async()
        end
    end, { desc = "Clean build outputs through the active build tool" })

    vim.api.nvim_create_user_command("OrchLaunchInstall", function(args)
        if ensure_loaded() then
            require("orchlaunch.runner").install_async(args.args ~= "" and args.args or nil)
        end
    end, {
        nargs = "?",
        desc = "Configure, build and install the project",
        complete = function()
            return target_names()
        end,
    })

    vim.api.nvim_create_user_command("OrchLaunchTest", function()
        if ensure_loaded() then
            require("orchlaunch.runner").test_async()
        end
    end, { desc = "Build and run the CTest suite" })

    vim.api.nvim_create_user_command("OrchLaunchCancel", function()
        require("orchlaunch.runner").cancel()
    end, { desc = "Cancel the running build or external tool step" })

    vim.api.nvim_create_user_command("OrchLaunchTargets", function()
        if ensure_loaded() then
            require("orchlaunch.select").select_cmake_target({
                on_select = function(t) vim.notify("Selected target: " .. t.name) end
            })
        end
    end, { desc = "Browse CMake targets" })

    vim.api.nvim_create_user_command("OrchLaunchExternalTool", function(args)
        if not ensure_loaded() then return end
        require("orchlaunch.runner").run_external_tool_async(args.args)
    end, {
        nargs = 1,
        desc = "Run an external tool",
        complete = function()
            local state = require("orchlaunch.state")
            if not state.is_loaded() then return {} end
            local names = {}
            for _, tool in ipairs(state.external_tools().tools) do
                names[#names + 1] = tool.name
            end
            return names
        end,
    })

    -- =========================================================================
    -- Selection commands (new, vim.ui.select based)
    -- =========================================================================

    vim.api.nvim_create_user_command("OrchLaunchSelectConfig", function()
        if not ensure_loaded() then return end
        require("orchlaunch.select").select_and_run({ mode = "run" })
    end, { desc = "Select and run a configuration" })

    vim.api.nvim_create_user_command("OrchLaunchSelectDebug", function()
        if not ensure_loaded() then return end
        require("orchlaunch.select").select_and_run({ mode = "debug" })
    end, { desc = "Select and debug a configuration" })

    vim.api.nvim_create_user_command("OrchLaunchSelectTarget", function()
        if not ensure_loaded() then return end
        require("orchlaunch.select").select_cmake_target({
            on_select = function(t) vim.notify("Selected target: " .. t.name) end
        })
    end, { desc = "Select a CMake target" })

    vim.api.nvim_create_user_command("OrchLaunchSelectToolchain", function()
        if not ensure_loaded() then return end
        require("orchlaunch.select").select_toolchain({
            on_select = function(tc) vim.notify("Selected toolchain: " .. tc.name) end
        })
    end, { desc = "Select a toolchain" })

    vim.api.nvim_create_user_command("OrchLaunchSelectProfile", function(args)
        if not ensure_loaded() then return end
        local kind = args.args:lower()
        if kind ~= "configure" and kind ~= "build" then kind = "all" end
        require("orchlaunch.select").select_cmake_profile({
            kind = kind,
            prompt = "Activate which CMake profile?",
            on_select = function(p)
                require("orchlaunch.profiles").select(p.name)
            end,
        })
    end, {
        nargs = "?",
        desc = "Select a CMake profile (configure|build|all)",
        complete = function() return { "configure", "build", "all" } end,
    })

    vim.api.nvim_create_user_command("OrchLaunchSelectPreset", function(args)
        if not ensure_loaded() then return end
        local kind = args.args:lower()
        if kind ~= "configure" and kind ~= "build" then kind = "configure" end
        require("orchlaunch.select").select_cmake_preset({
            kind = kind,
            on_select = function(p)
                local state = require("orchlaunch.state")
                local key = kind == "build" and "build_preset" or "configure_preset"
                local source = state.cmake_source_dir()
                for _, profile in ipairs(state.cmake_profiles()) do
                    if profile[key] == p.name and state.cmake_source_dir(profile) == source then
                        require("orchlaunch.profiles").select(profile.name)
                        return
                    end
                end
                notify(
                    ("no profile uses the %s preset %q; run :OrchLaunchImportCMakePresets first"):format(kind, p.name),
                    WARN
                )
            end,
        })
    end, {
        nargs = "?",
        desc = "Select a CMake preset (configure|build)",
        complete = function() return { "configure", "build" } end,
    })

    vim.api.nvim_create_user_command("OrchLaunchSelectTool", function()
        if not ensure_loaded() then return end
        require("orchlaunch.select").select_external_tool({
            prompt = "Run which external tool?",
            on_select = function(t)
                require("orchlaunch.runner").run_external_tool_async(t.name)
            end,
        })
    end, { desc = "Select and run an external tool" })

    -- Run here (from buffer)
    vim.api.nvim_create_user_command("OrchLaunchRunHere", function()
        if not ensure_loaded() then return end
        local bufnr = vim.api.nvim_get_current_buf()
        local filename = vim.fs.normalize(vim.api.nvim_buf_get_name(bufnr))
        local state = require("orchlaunch.state")
        if filename ~= vim.fs.normalize(state.get().paths.run_configurations) then
            notify("OrchLaunchRunHere only works in run_configurations.json", WARN)
            return
        end

        local jsonpos = require("orchlaunch.jsonpos")
        local root, err = jsonpos.parse_buffer(bufnr)
        if not root then
            notify("run_configurations.json is not valid JSON: " .. tostring(err), ERROR)
            return
        end

        local list = jsonpos.get(root, "configurations")
        local line = vim.api.nvim_win_get_cursor(0)[1] - 1
        for _, item in ipairs(list and list.kind == "array" and list.items or {}) do
            if item.kind == "object" and item.line <= line and line <= item.end_line then
                local name = jsonpos.get_string(item, "name")
                if not name then
                    notify("the configuration under the cursor has no name", WARN)
                    return
                end
                if vim.bo[bufnr].modified then
                    notify("the buffer has unsaved changes; running the saved version of " .. name, WARN)
                end
                require("orchlaunch.runner").run(name, { mode = "run", async = true })
                return
            end
        end
        notify("the cursor is not inside a configuration", WARN)
    end, { desc = "Run the configuration under the cursor in run_configurations.json" })

    vim.api.nvim_create_user_command("OrchLaunchNormalize", function()
        if not ensure_loaded() then return end
        local changed, report = require("orchlaunch.normalize").run()
        if changed == 0 then
            notify("run configurations already use macros; nothing to rewrite")
            return
        end
        notify(("rewrote %d configuration(s):\n%s"):format(changed, table.concat(report, "\n")))
    end, { desc = "Rewrite absolute build/source/target paths in run configurations as ${macros}" })

end

return M