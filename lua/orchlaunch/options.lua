-- OrchLaunch — setup options.
--
-- Holds the normalized options passed to `require("orchlaunch").setup()`.
-- Other modules read them through `options.get()` so user settings such as
-- `ui.backend` or `ui.edit.window` actually take effect.

local M = {}

---@class OrchUiEditOptions
---@field window "split" | "vsplit" | "float" | "tab"
---@field fold_others boolean
---@field close_on_write boolean

---@class OrchUiOptions
---@field backend "buffer"
---@field picker "visual" | "select"
---@field edit OrchUiEditOptions
---@field virtual_text boolean

---@class OrchRunnerOptions
---@field cmake_terminal "auto" | boolean Run CMake steps in a terminal buffer.
---   `"auto"` (default) uses one whenever a UI is attached; `true` always does
---   (even headless); `false` captures output with `vim.system` instead.

---@class OrchOptions
---@field conan boolean Enable the Conan dependency manager.
---@field vcpkg boolean Enable the vcpkg dependency manager.
---@field root? string
---@field silent? boolean
---@field jsonls boolean
---@field write_schema_ref boolean
---@field language_engine? table Lua layer of the language-engine (clangd)
---   configuration, per-language: `{ cpp = { inactive_regions = true, ... } }`.
---   Overridden by the project's `.orch/language_engine.json`.
---@field runner OrchRunnerOptions
---@field ui OrchUiOptions

---@return OrchOptions
local function defaults()
    return {
        jsonls = true,
        conan = true,
        vcpkg = false,
        write_schema_ref = false,
        runner = { cmake_terminal = "auto" },
        ui = {
            backend = "buffer",
            picker = "visual",
            edit = { window = "float", fold_others = false, close_on_write = true },
            virtual_text = true,
        },
    }
end

local WINDOWS = { split = true, vsplit = true, float = true, tab = true }
-- Only the buffer backend remains; other values warn and fall back so old
-- configs (ui.backend = "fibrous") degrade gracefully instead of raising.
local BACKENDS = { buffer = true }
local PICKERS = { visual = true, select = true }

---@type OrchOptions
local current = defaults()
local setup_values = {}
local project_values = {}
local global_values = defaults()

local function normalize(merged)
    local ui = type(merged.ui) == "table" and merged.ui or defaults().ui
    if type(ui.edit) ~= "table" then
        ui.edit = defaults().ui.edit
    end
    if not BACKENDS[ui.backend] then
        vim.notify(
            ("[orchlaunch] unknown ui.backend %q; using \"buffer\""):format(tostring(ui.backend)),
            vim.log.levels.WARN
        )
        ui.backend = "buffer"
    end
    if not PICKERS[ui.picker] then
        vim.notify(
            ("[orchlaunch] unknown ui.picker %q; using \"visual\""):format(tostring(ui.picker)),
            vim.log.levels.WARN
        )
        ui.picker = "visual"
    end
    if not WINDOWS[ui.edit.window] then
        vim.notify(
            ("[orchlaunch] unknown ui.edit window %q; using \"float\""):format(tostring(ui.edit.window)),
            vim.log.levels.WARN
        )
        ui.edit.window = "float"
    end
    ui.edit.fold_others = ui.edit.fold_others == true
    ui.edit.close_on_write = ui.edit.close_on_write ~= false
    ui.virtual_text = ui.virtual_text ~= false
    merged.ui = ui
    merged.conan = merged.conan == true
    merged.vcpkg = merged.vcpkg == true
    merged.jsonls = merged.jsonls ~= false
    merged.write_schema_ref = merged.write_schema_ref == true

    local runner = type(merged.runner) == "table" and merged.runner or {}
    local cmake_terminal = runner.cmake_terminal
    if cmake_terminal ~= nil and cmake_terminal ~= "auto" and type(cmake_terminal) ~= "boolean" then
        vim.notify(
            ("[orchlaunch] unknown runner.cmake_terminal %q; using \"auto\""):format(tostring(cmake_terminal)),
            vim.log.levels.WARN
        )
        cmake_terminal = "auto"
    end
    runner.cmake_terminal = cmake_terminal
    merged.runner = runner

    return merged
end

local function public_settings(document)
    local result = vim.deepcopy(document or {})
    result.root, result.global_config_dir, result.language_engine = nil, nil, nil
    return result
end

local function rebuild()
    local next_options = normalize(require("orchlaunch.global").merge(global_values, project_values))
    for key in pairs(current) do current[key] = nil end
    for key, value in pairs(next_options) do current[key] = value end
    return current
end

function M.setup(opts)
    setup_values = vim.deepcopy(type(opts) == "table" and opts or {})
    if type(setup_values.ui) == "table" then
        local ui = setup_values.ui
        ui.edit = type(ui.edit) == "table" and ui.edit or {}
        if ui.edit_window ~= nil then ui.edit.window = ui.edit_window end
        if ui.fold_others ~= nil then ui.edit.fold_others = ui.fold_others end
    end
    local global = require("orchlaunch.global")
    global.setup(setup_values.global_config_dir)
    global_values = global.merge(global.merge(defaults(), setup_values), public_settings(global.get("settings")))
    return rebuild()
end

function M.apply_project(document)
    local next_values = public_settings(document)
    if vim.deep_equal(next_values, project_values) then return current end
    project_values = next_values
    return rebuild()
end

---@return OrchOptions
function M.get()
    return current
end

function M.reload_global()
    return M.setup(setup_values)
end

return M
