-- Unit tests: language-engine configuration inheritance (per language).
--
-- Effective value per language = built-in defaults (every option present,
-- everything extra OFF) -> Lua setup layer (orchlaunch.setup({
-- language_engine = { cpp = ... } })) -> project JSON document
-- (.orch/language_engine.json, wins on top). High-level options are
-- translated into LSP structures by `effective()`.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")

local root = h.tempdir()
h.write(root .. "/CMakeLists.txt", "cmake_minimum_required(VERSION 3.15)\nproject(opts CXX)\nadd_executable(app main.cpp)\n")
h.write(root .. "/main.cpp", "int main(){return 0;}\n")

local orch = require("orchlaunch")
orch.create_project(root)
local state = require("orchlaunch.state")
local config = require("orchlaunch.config")
local language_engine = require("orchlaunch.language_engine")

state.add_toolchain(config.toolchain({ name = "Gcc", type = "system", cmake = "cmake", c = "gcc", cxx = "g++", debugger = "gdb" }))
state.add_cmake_profile(config.cmake_settings({ name = "Debug", toolchain = "Gcc", generator = "Ninja" }))
state.save()

-- 1. project creation wrote an EMPTY overrides document --------------------------------
local doc = state.language_engine()
h.check("project created language_engine.json", doc ~= nil)
h.check("created document is empty (overrides only)", next(doc) == nil)

-- 2. defaults only ---------------------------------------------------------------------
local raw = language_engine.resolve("cpp")
h.check("resolve defaults: sync on", raw.sync == true)
h.check("resolve defaults: all high-level options OFF", raw.inactive_regions == false
    and raw.inlay_hints == false and raw.include_cleaner == false and raw.file_status == false)
h.check("resolve defaults: no args", vim.deep_equal(raw.args, {}))
local eff = language_engine.effective("cpp")
h.check("effective defaults: no capabilities", vim.deep_equal(eff.capabilities, {}))
h.check("effective defaults: no init_options", vim.deep_equal(eff.init_options, {}))
h.check("effective defaults: no settings", vim.deep_equal(eff.settings, {}))
h.check("effective defaults: sync on", eff.sync == true)
h.check("unconfigured language gets the same defaults", vim.deep_equal(language_engine.effective("rust"), eff))

-- 3. Lua setup layer -------------------------------------------------------------------
language_engine.apply_setup({
    cpp = {
        sync = false,
        file_status = true,
        fallback_flags = { "-std=c++26" },
        args = { "--inactive-regions-precise" },
    },
})
raw = language_engine.resolve("cpp")
h.check("setup layer: sync overridden", raw.sync == false)
h.check("setup layer: file_status overridden", raw.file_status == true)
eff = language_engine.effective("cpp")
h.check("effective: clangdFileStatus from file_status", eff.init_options.clangdFileStatus == true)
h.check("effective: fallbackFlags from fallback_flags", vim.deep_equal(eff.init_options.fallbackFlags, { "-std=c++26" }))
h.check("effective: args passed through", vim.deep_equal(eff.args, { "--inactive-regions-precise" }))
h.check("setup layer: other language untouched", language_engine.resolve("python").sync == true)

-- 4. JSON document wins over the setup layer -------------------------------------------
h.write(state.orch_dir() .. "/language_engine.json", vim.json.encode({
    cpp = {
        sync = true, -- JSON re-enables what setup disabled
        inactive_regions = true, -- high-level sugar
        include_cleaner = "strict", -- high-level sugar
        inlay_hints = true, -- high-level sugar
        settings = { Diagnostics = { ClangTidy = { Add = { "bugprone-*", "misc-*" } } } },
    },
}))
language_engine.apply_setup(nil) -- fresh session: clear, then re-apply
language_engine.apply_setup({
    cpp = {
        sync = false,
        file_status = true,
        settings = {
            InlayHints = { Enabled = "Yes" },
            Diagnostics = { ClangTidy = { Add = { "bugprone-*" } } },
        },
    },
})
state.setup(root) -- reload the project so the JSON is picked up
eff = language_engine.effective("cpp")
h.check("json wins over setup (sync)", eff.sync == true)
h.check("sugar: inactive_regions -> capability", eff.capabilities.textDocument ~= nil
    and eff.capabilities.textDocument.inactiveRegionsCapabilities.inactiveRegions == true)
h.check("sugar: include_cleaner strict -> settings", eff.settings.IncludeCleaner ~= nil
    and eff.settings.IncludeCleaner.Analysis == "Strict")
h.check("sugar: inlay_hints true -> InlayHints config", eff.settings.InlayHints ~= nil
    and eff.settings.InlayHints.Enabled == "Yes" and eff.settings.InlayHints.ParameterNames == "Yes")
h.check("json overrides setup leaf (Diagnostics)", eff.settings.Diagnostics ~= nil
    and vim.deep_equal(eff.settings.Diagnostics.ClangTidy.Add, { "bugprone-*", "misc-*" }))
h.check("setup-only keys survive (clangdFileStatus)", eff.init_options.clangdFileStatus == true)

-- 5. clangd.start_config consumes the effective configuration ----------------------------
vim.lsp.config("clangd", {
    name = "clangd",
    cmd = { "clangd", "--background-index" },
    root_dir = root,
    init_options = { clangdFileStatus = false },
})
local clangd = require("orchlaunch.clangd")
local changes = { [vim.fs.joinpath(root, "main.cpp")] = { workingDirectory = root, compilationCommand = { "c++" } } }
local cfg = clangd.start_config(changes)
h.check("start_config: sugar capability merged", cfg and cfg.capabilities.textDocument.inactiveRegionsCapabilities.inactiveRegions == true)
h.check("start_config: file_status merged into init", cfg and cfg.init_options.clangdFileStatus == true)
h.check("start_config: commands injected", cfg and cfg.init_options.compilationDatabaseChanges ~= nil)
local settings = clangd.merged_settings(changes)
h.check("merged_settings: IncludeCleaner from sugar", settings.IncludeCleaner ~= nil and settings.IncludeCleaner.Analysis == "Strict")
h.check("merged_settings: commands in payload", settings.compilationDatabaseChanges ~= nil)

-- 6. empty JSON document -> clean defaults ----------------------------------------------
h.write(state.orch_dir() .. "/language_engine.json", "{}")
state.setup(root)
language_engine.apply_setup(nil)
eff = language_engine.effective("cpp")
h.check("empty document: nothing extra", vim.deep_equal(eff.capabilities, {})
    and vim.deep_equal(eff.init_options, {}) and vim.deep_equal(eff.settings, {})
    and vim.deep_equal(eff.args, {}) and eff.sync == true)

h.done("language engine inheritance")