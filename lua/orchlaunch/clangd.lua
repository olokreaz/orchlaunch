-- OrchLaunch — clangd integration.
--
-- Feeds the CMake compile commands to clangd through the LSP extension
-- `compilationDatabaseChanges` (https://clangd.llvm.org/extensions): at client
-- start via `initializationOptions` (restart) and, for clients started outside
-- OrchLaunch's control, live via `workspace/didChangeConfiguration`. The goal
-- is CLion-like indexing: the project is indexable with or without a
-- `compile_commands.json` on disk, and the index follows CMake reconfigures.

local cmake = require("orchlaunch.cmake")
local language_engine = require("orchlaunch.language_engine")
local notify = require("orchlaunch.notify").notify
local state = require("orchlaunch.state")

local M = {}

local INFO = vim.log.levels.INFO
local WARN = vim.log.levels.WARN

-- clangd filetypes, mirroring the LazyVim clangd extra.
local CLANGD_FILETYPES = { "c", "cpp", "objc", "objcpp", "cuda", "proto" }

-- Module-level sync state (survives `.orch` reloads within a session, so an
-- unchanged database is not re-pushed after every configure).
local last_hash = nil
local last_binary_dir = nil
local last_options_hash = nil
local managed_header_arg, original_header_args

-- Clients that already received the current commands via `push` (one push per
-- client; a restart creates a new client id, so the guard never blocks a
-- fresh data push).
local pushed_clients = {}

--- Deterministic fingerprint of a compilationDatabaseChanges map.
---@param changes table<string, {workingDirectory: string, compilationCommand: string[]}>
---@return string
local function hash_changes(changes)
    local files = vim.tbl_keys(changes)
    table.sort(files)
    local rows = {}
    for _, file in ipairs(files) do
        local entry = changes[file]
        rows[#rows + 1] = vim.json.encode({ file, entry.workingDirectory, entry.compilationCommand })
    end
    return table.concat(rows, "\n")
end

--- The clangd LSP configuration registered by the user's setup
--- (nvim-lspconfig / mason-lspconfig / LazyVim), or nil.
---@return table?
local function registered_config()
    local stored = vim.lsp.config and vim.lsp.config._configs
    if stored and type(stored["clangd"]) == "table" then
        return stored["clangd"]
    end

    -- Neovim 0.11 getter form (0.12 moved to key access; pcall keeps this
    -- portable across both).
    local ok, config = pcall(vim.lsp.config, "clangd")
    if ok and type(config) == "table" then
        return config
    end

    -- Resolved configs (defaults applied).
    local ok_get, configs = pcall(vim.lsp.get_configs)
    if ok_get and type(configs) == "table" then
        for _, entry in ipairs(configs) do
            local resolved = entry and entry.resolved_config
            if (entry.name or resolved and resolved.name) == "clangd" then
                return resolved or entry
            end
        end
    end

    return nil
end

--- Fields of a client config safe to pass back into `vim.lsp.start`.
local CONFIG_KEYS = {
    "name",
    "cmd",
    "root_dir",
    "settings",
    "capabilities",
    "init_options",
    "workspace_folders",
    "single_file_support",
    "handlers",
    "autostart",
    "filetypes",
}

--- Rebuilds a startable config from a running clangd client, so a restart
--- preserves exactly what the user's setup launched (cmd, capabilities,
--- settings), whatever plugin started it.
---@param client vim.lsp.Client
---@return table
local function config_from_client(client)
    local config = {}
    for _, key in ipairs(CONFIG_KEYS) do
        local value = client.config and client.config[key]
        if value ~= nil then
            config[key] = vim.deepcopy(value)
        end
    end
    config.name = "clangd"
    config.root_dir = client.root_dir or config.root_dir or vim.fn.getcwd()
    return config
end

--- The resolved clangd configuration for the `cpp` language: built-in
--- defaults overridden by `orchlaunch.setup({ language_engine = { cpp = ... } })`,
--- then by the project's `.orch/language_engine.json`. High-level options
--- (inactive_regions, inlay_hints, include_cleaner, file_status,
--- fallback_flags) are translated into LSP structures; pass-through keys
--- (capabilities, initialize_options, settings, args) are merged raw.
---@return table
local function clangd_options()
    return language_engine.effective("cpp")
end

-- Ranking and popup layout are client-side settings and take effect on the
-- next completion request without restarting clangd.
local function options_fingerprint()
    local options = clangd_options()
    local completion = options.completion
    options.completion = { enabled = completion.enabled, auto_include = completion.auto_include }
    return require("orchlaunch.config").stringify(options)
end

--- Merged clangd configuration settings for `workspace/didChangeConfiguration`:
--- the user's `settings` overrides plus the compile commands. clangd REPLACES
--- its settings wholesale on this notification, so every key must travel in
--- one payload.
---@param changes table<string, {workingDirectory: string, compilationCommand: string[]}>
---@return table
function M.merged_settings(changes)
    local overrides = clangd_options()
    local settings = {}
    if type(overrides.settings) == "table" then
        settings = vim.deepcopy(overrides.settings)
    end
    settings.compilationDatabaseChanges = changes
    return settings
end

--- The config to (re)start clangd with: the running client's config, else the
--- registered one, with the profile `clangd` overrides (capabilities,
--- init_options, args) applied and `compilationDatabaseChanges` merged into
--- init_options.
---@param changes table<string, {workingDirectory: string, compilationCommand: string[]}>
---@return table? config nil when clangd is not configured anywhere.
function M.start_config(changes)
    local clients = vim.lsp.get_clients({ name = "clangd" })
    local base
    if clients[1] then
        base = config_from_client(clients[1])
    else
        local registered = registered_config()
        if not registered then
            return nil
        end
        base = vim.deepcopy(registered)
        base.name = "clangd"
        base.cmd = base.cmd or { "clangd" }
        if type(base.root_dir) == "function" then
            local ok, root = pcall(base.root_dir, vim.api.nvim_buf_get_name(0), 0)
            base.root_dir = ok and root or vim.fn.getcwd()
        end
        base.root_dir = base.root_dir
            or (state.is_loaded() and state.root() or nil)
            or vim.fn.getcwd()
    end

    local overrides = clangd_options()
    if overrides then
        if type(overrides.capabilities) == "table" then
            base.capabilities = vim.tbl_deep_extend("force", vim.deepcopy(base.capabilities or {}), overrides.capabilities)
        end
        if type(overrides.init_options) == "table" then
            base.init_options = vim.tbl_deep_extend("force", vim.deepcopy(base.init_options or {}), overrides.init_options)
        end
        if type(overrides.args) == "table" then
            base.cmd = base.cmd or { "clangd" }
            for _, arg in ipairs(overrides.args) do
                if not vim.tbl_contains(base.cmd, arg) then
                    base.cmd[#base.cmd + 1] = arg
                end
            end
        end
    end

    if type(base.cmd) == "table" then
        if managed_header_arg and vim.tbl_contains(base.cmd, managed_header_arg) then
            base.cmd = vim.tbl_filter(function(arg) return arg ~= managed_header_arg end, base.cmd)
            vim.list_extend(base.cmd, original_header_args or {})
        end
        managed_header_arg, original_header_args = nil, nil
        if overrides and overrides.completion and overrides.completion.enabled then
            original_header_args = vim.tbl_filter(function(arg) return vim.startswith(arg, "--header-insertion=") end, base.cmd)
            base.cmd = vim.tbl_filter(function(arg) return not vim.startswith(arg, "--header-insertion=") end, base.cmd)
            managed_header_arg = "--header-insertion=" .. (overrides.completion.auto_include == false and "never" or "iwyu")
            base.cmd[#base.cmd + 1] = managed_header_arg
        end
    end
    base.init_options = vim.deepcopy(base.init_options or {})
    base.init_options.compilationDatabaseChanges = changes
    return base
end

--- Buffers clangd should serve in this project.
---@param root_dir string
---@return integer[]
local function clangd_buffers(root_dir)
    local buffers = {}
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].buftype == "" then
            if vim.tbl_contains(CLANGD_FILETYPES, vim.bo[bufnr].filetype) then
                local name = vim.fs.normalize(vim.api.nvim_buf_get_name(bufnr))
                if name ~= "" and vim.startswith(name, root_dir) then
                    buffers[#buffers + 1] = bufnr
                end
            end
        end
    end
    return buffers
end

--- Stops a client without triggering the `vim.lsp.stop_client` deprecation
--- warning on 0.12+ (it still exists for older versions).
---@param client vim.lsp.Client
local function stop_client(client)
    if client.stop then
        client:stop()
    else
        vim.lsp.stop_client(client.id)
    end
end

--- (Re)starts clangd with the current compile commands baked into
--- `initializationOptions.compilationDatabaseChanges`.
---@param opts? { force?: boolean } force skips the unchanged-database check.
---@return boolean restarted
function M.restart(opts)
    opts = opts or {}

    local changes = cmake.read_compile_commands()
    if not changes or next(changes) == nil then
        if last_binary_dir and last_binary_dir ~= cmake.binary_dir() then
            changes = vim.empty_dict()
        else
            notify("no CMake compile commands found; run :OrchLaunchLoadCMake to configure the project first", WARN)
            return false
        end
    end

    local hash = hash_changes(changes)
    local clients = vim.lsp.get_clients({ name = "clangd" })
    local options_hash = options_fingerprint()
    local changed = hash ~= last_hash or last_binary_dir ~= cmake.binary_dir() or options_hash ~= last_options_hash

    if not opts.force and #clients > 0 and not changed then
        notify(("clangd already has %d compile command(s); nothing changed"):format(#vim.tbl_keys(changes)), INFO)
        return false
    end

    local config = M.start_config(changes)
    if not config then
        notify("clangd is not configured in this Neovim; nothing to (re)start", WARN)
        return false
    end

    for _, client in ipairs(clients) do
        stop_client(client)
    end

    local root_dir = type(config.root_dir) == "string" and config.root_dir or vim.fn.getcwd()
    local started = 0
    local first_id = nil
    for _, bufnr in ipairs(clangd_buffers(root_dir)) do
        local ok, id = pcall(vim.lsp.start, config, { bufnr = bufnr })
        if ok and id then
            started = started + 1
            first_id = first_id or id
        end
    end

    last_hash = hash
    last_options_hash = options_hash
    last_binary_dir = cmake.binary_dir()

    -- Apply the merged settings (user overrides + commands) once the new
    -- client is up; the LspAttach hook would do it in a UI session, this
    -- covers headless/manual restarts too.
    if first_id then
        local new_client = vim.lsp.get_client_by_id(first_id)
        if new_client then
            vim.schedule(function()
                if new_client:is_stopped() then
                    return
                end
                vim.wait(30000, function()
                    return new_client.initialized or new_client:is_stopped()
                end, 100)
                if new_client.initialized then
                    M.push(new_client)
                end
            end)
        end
    end

    local verb = #clients > 0 and "restarted" or "started"
    local note = started == 0
            and " (staged; clangd attaches when a C/C++ buffer opens)"
            or ""
    notify(("clangd %s: %d compile command(s) from %s%s"):format(verb, #vim.tbl_keys(changes), cmake.binary_dir(), note), INFO)
    return true
end

--- Pushes the current compile commands to a running clangd client through
--- `workspace/didChangeConfiguration`, without a restart. Used when clangd
--- starts outside OrchLaunch's control, so the project is indexed correctly
--- from the very first parse.
---@param client vim.lsp.Client
---@return boolean pushed
function M.push(client)
    if not client or client.name ~= "clangd" or client:is_stopped() then
        return false
    end
    -- One push per client: a restart (or a fresh session) gets a new client
    -- id, so this never blocks updated commands.
    if pushed_clients[client.id] then
        return false
    end
    if not state.is_loaded() then
        return false
    end

    local changes = cmake.read_compile_commands()
    if not changes or next(changes) == nil then
        return false
    end

    client.rpc.notify("workspace/didChangeConfiguration", {
        settings = M.merged_settings(changes),
    })
    pushed_clients[client.id] = true
    last_hash = hash_changes(changes)
    if not clangd_options().completion.enabled and not last_options_hash then
        last_options_hash = options_fingerprint()
    end
    last_binary_dir = cmake.binary_dir()
    return true
end

--- Syncs clangd with the current CMake compile commands. Called from the
--- `OrchLaunchCMakeSynced` event after a configure/load; restarts clangd only
--- when the commands actually changed, unless `force` is set. Disabled by
--- `sync: false` for the `cpp` language in the language-engine configuration
--- (`.orch/language_engine.json`).
---@param opts? { force?: boolean }
---@return boolean
function M.options_changed()
    return last_options_hash ~= options_fingerprint()
end

function M.sync(opts)
    if not state.is_loaded() then
        return false
    end
    if language_engine.effective("cpp").sync == false then
        return false
    end

    -- Nothing to keep in sync when clangd is not part of this setup.
    if #vim.lsp.get_clients({ name = "clangd" }) == 0 and not registered_config() then
        return false
    end

    return M.restart(opts)
end

return M
