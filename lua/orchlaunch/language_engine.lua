-- OrchLaunch — language engine configuration with inheritance.
--
-- The configuration is organized per language (`language_engine.json`):
--
--   {
--     "cpp": { ... }            -- clangd (C/C++) options
--     -- future: "rust", "python", ...
--   }
--
-- Each language's effective configuration is resolved from four layers,
-- each overriding the previous one:
--
--   1. built-in defaults  (every option present, everything extra OFF);
--   2. the Lua setup layer (orchlaunch.setup({ language_engine = { cpp = ... } }));
--   3. the global JSON document (orchlaunch/language_engine.json);
--   4. the project JSON document (.orch/language_engine.json).
--
-- The created JSON document is empty on purpose: only explicitly written
-- values count as overrides, so the file never shadows the setup layer with
-- defaults.
--
-- Options are MEANINGFUL, not raw LSP jargon: `inactive_regions: true`,
-- `inlay_hints: true`, `include_cleaner: "strict"`, `fallback_flags: [...]`,
-- `file_status: true`. Expert pass-through (`capabilities`, `initialize_options`,
-- `settings`, `args`) stays for the raw LSP structures.

local state = require("orchlaunch.state")

local M = {}

--- The built-in default for EVERY language: every option present, all
--- extra features OFF. `sync` keeps the core auto-(re)sync after a CMake
--- configure/load.
---@return OrchLanguageEngine
local DEFAULT = {
    sync = true,

    -- high-level clangd options
    inactive_regions = false, -- textDocument/inactiveRegions notifications
    inlay_hints = false, -- true, a config table, or false
    include_cleaner = false, -- "suggest" | "strict" (or a config table)
    file_status = false, -- clangdFileStatus initialization option
    fallback_flags = {}, -- [-std=...] when no compile command exists

    -- expert pass-through (raw LSP structures)
    capabilities = {},
    initialize_options = {},
    settings = {},
    args = {},
}

local setup_overrides = nil
local completion_defaults = {
    enabled = false,
    ranking = {
        mode = "static",
        adaptive = { context = true, type_matching = true, frequency = true, recency = true, active_target = true },
        project_symbols = 100,
        local_variables = 90,
        class_members = 80,
        standard_library = 50,
        external_libraries = 30,
    },
    filters = { namespaces = {}, deprecated = true, macros = true },
    auto_include = true,
    menu = { enabled = true, width_percent = 25, max_width_percent = 65, details = true },
}
local document_cache = {}
local function project_document(buf)
    if not buf then
        return state.is_loaded() and state.language_engine() or nil
    end
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" then
        return nil
    end
    local root, orch = require("orchlaunch.project").locate(vim.fs.dirname(name))
    if not root then
        return nil
    end
    if state.is_loaded() and state.root() == root then
        return state.language_engine()
    end
    local path = vim.fs.joinpath(orch, "language_engine.json")
    local stat = vim.uv.fs_stat(path)
    local stamp = stat and (stat.mtime.sec .. ":" .. stat.mtime.nsec .. ":" .. stat.size) or "missing"
    local entry = document_cache[path]
    if not entry or entry.stamp ~= stamp then
        entry = { stamp = stamp, data = require("orchlaunch.config").load(path) or {} }
        document_cache[path] = entry
    end
    return entry.data
end

--- Deep-merges `overrides` on top of `base`.
---@param base table
---@param overrides? table
---@return table
local function merge_layer(base, overrides)
    return require("orchlaunch.global").merge(base, overrides)
end

--- The merged RAW configuration for one language: defaults -> setup -> global -> project.
---@param lang string
---@return table
function M.resolve(lang, buf)
    local setup_lang = setup_overrides and setup_overrides[lang]
    local document = project_document(buf)
    local doc_lang = type(document) == "table" and document[lang]
    local defaults = vim.deepcopy(DEFAULT)
    defaults.completion = completion_defaults
    local merged = merge_layer(defaults, setup_lang)
    merged = merge_layer(merged, require("orchlaunch.global").get("language_engine")[lang])
    return merge_layer(merged, doc_lang)
end

--- The effective clangd-facing configuration for one language: the high-level
--- options are translated into LSP structures and merged with the raw
--- pass-through keys.
---@param lang string "cpp" today; other languages resolve to the defaults.
---@return table { sync: boolean, capabilities: table, init_options: table,
---         settings: table, args: string[] }
function M.effective(lang)
    local raw = M.resolve(lang)

    local capabilities = vim.deepcopy(type(raw.capabilities) == "table" and raw.capabilities or {})
    if raw.inactive_regions then
        capabilities.textDocument = capabilities.textDocument or {}
        capabilities.textDocument.inactiveRegionsCapabilities = capabilities.textDocument.inactiveRegionsCapabilities
            or {}
        capabilities.textDocument.inactiveRegionsCapabilities.inactiveRegions = true
    end

    local init_options = vim.deepcopy(type(raw.initialize_options) == "table" and raw.initialize_options or {})
    if raw.file_status then
        init_options.clangdFileStatus = true
    end
    if type(raw.fallback_flags) == "table" and #raw.fallback_flags > 0 then
        init_options.fallbackFlags = raw.fallback_flags
    end

    local settings = vim.deepcopy(type(raw.settings) == "table" and raw.settings or {})
    if raw.inlay_hints == true then
        settings.InlayHints = vim.tbl_deep_extend("force", settings.InlayHints or {}, {
            Enabled = "Yes",
            ParameterNames = "Yes",
            DeducedTypes = "Yes",
        })
    elseif type(raw.inlay_hints) == "table" then
        settings.InlayHints = vim.tbl_deep_extend("force", settings.InlayHints or {}, raw.inlay_hints)
    end
    if raw.include_cleaner == "strict" or raw.include_cleaner == "suggest" then
        settings.IncludeCleaner = vim.tbl_deep_extend("force", settings.IncludeCleaner or {}, {
            Analysis = raw.include_cleaner == "strict" and "Strict" or "Suggest",
        })
    elseif type(raw.include_cleaner) == "table" then
        settings.IncludeCleaner = vim.tbl_deep_extend("force", settings.IncludeCleaner or {}, raw.include_cleaner)
    end

    return {
        sync = raw.sync ~= false,
        capabilities = capabilities,
        init_options = init_options,
        settings = settings,
        args = type(raw.args) == "table" and raw.args or {},
        completion = type(raw.completion) == "table" and raw.completion or completion_defaults,
    }
end

--- Applies the Lua-layer overrides from `orchlaunch.setup({ language_engine =
--- { cpp = ... } })`. The JSON document still wins on top of them.
---@param opts? table
function M.apply_setup(opts)
    setup_overrides = (type(opts) == "table") and opts or nil
end

return M
