local h = require("harness")
local options = require("orchlaunch.options")
local commands = require("orchlaunch.commands")
commands.register()
h.eq("the default hides the vcpkg command", vim.fn.exists(":OrchLaunchVcpkg"), 0)
h.eq("the default never loaded the vcpkg backend", package.loaded["orchlaunch.vcpkg"], nil)
options.setup({ vcpkg = true })
commands.register()
h.eq("opt-in registers the workspace command", vim.fn.exists(":OrchLaunchVcpkg"), 2)
h.eq("opt-in is still lazy", package.loaded["orchlaunch.vcpkg"], nil)

local fixture = h.tempdir()
local registry = fixture .. "/registry"
local project = fixture .. "/project"
local manifest = project .. "/vcpkg.json"
local baseline = string.rep("a", 40)
h.write(manifest, vim.json.encode({
    name = "workspace-test", version = "1.0.0", ["builtin-baseline"] = baseline,
    dependencies = { { name = "sample", ["version>="] = "1.0" }, "terminal" },
}))
h.write(registry .. "/ports/sample/vcpkg.json", [[
{"name":"sample","version":"2.0","license":"MIT","description":"An asynchronous transport library",
 "features":{"tls":{"description":"Use TLS"}}}
]])
h.write(registry .. "/ports/terminal/vcpkg.json", '{"name":"terminal","version":"1.0"}')
h.write(registry .. "/versions/s-/sample.json", [[{"versions":[{"version":"2.0"},{"version":"1.0"}]}]])
h.write(project .. "/vcpkg_installed/vcpkg/status", table.concat({
    "Package: sample", "Version: 1.0", "Architecture: x64-linux", "Status: install ok installed", "",
}, "\n"))
h.write(registry .. "/vcpkg", [[#!/bin/sh
case "$1" in
  search)
    printf '%s\n' '{"sample":{"package_name":"sample","version":"2.0","description":["An asynchronous transport library"]},"terminal":{"package_name":"terminal","version":"1.0","description":["Terminal support"]},"utility":{"package_name":"utility","version":"3.1","description":["Utility algorithms"]}}'
    ;;
  depend-info)
    printf '%s\n' '{"sample:x64-linux":{"name":"sample","version":"2.0","triplet":"x64-linux","depth":0,"dependencies":[{"name":"terminal","triplet":"x64-linux","host":false}]},"terminal:x64-linux":{"name":"terminal","version":"1.0","triplet":"x64-linux","depth":1,"dependencies":[]}}'
    ;;
  install)
    printf 'Installing 1/2 sample:x64-linux\n'
    printf 'error: building sample:x64-linux failed with: BUILD_FAILED\n' >&2
    exit 1
    ;;
esac
]])
vim.fn.setfperm(registry .. "/vcpkg", "rwx------")
vim.env.VCPKG_ROOT = registry
vim.env.VCPKG_DEFAULT_TRIPLET = "x64-linux"
vim.cmd.cd(project)

local backend, document = require("orchlaunch.dependencies.backends.vcpkg").open()
local model = require("orchlaunch.dependencies.model").new(backend, document)
local function redraw() end
model:load(false, redraw)
h.check("catalogue command loads asynchronously", vim.wait(2000, function() return not model.loading end))
h.eq("the dependency view starts on the manifest", #model:rows(), 2)
model.section, model.query = "catalogue", "transprot"
h.eq("catalogue search is fuzzy over descriptions", model:rows()[1].name, "sample")
model.section, model.query = "dependencies", ""
local row = model:rows()[1]
h.eq("requested version is reported separately", row.requested, "≥ 1.0")
h.eq("installed version is read from the selected tree", row.installed, "1.0")
h.eq("the catalogue version is separate", row.latest, "2.0")
h.eq("the port exposes its license", backend:details(model.draft, row).license, "MIT")
h.check("a comparable upgrade is available", row.upgrade ~= nil)
h.check("feature and version changes can be staged atomically", model:stage({
    { kind = "feature", row = row, name = "tls", enabled = true },
    row.upgrade,
}))
h.eq("staging leaves disk untouched", vim.json.decode(h.read(manifest)).dependencies[1]["version>="], "1.0")
h.contains("review contains the staged version", backend:preview(model.original, model.draft), '"version>=": "2.0"')
h.check("apply writes the staged changes", model:apply())
local saved = vim.json.decode(h.read(manifest))
h.eq("the desired version reaches the manifest", saved.dependencies[1]["version>="], "2.0")
h.eq("the requested feature reaches the manifest", saved.dependencies[1].features[1], "tls")

h.check("the graph command can run on a saved manifest", model:run("graph", redraw))
h.check("the graph resolves asynchronously", vim.wait(2000, function() return not model.job end))
h.eq("the graph preserves the transitive edge", model.graph["sample:x64-linux"].children[1], "terminal:x64-linux")
h.check("install is asynchronous", model:run("install", redraw))
h.check("install errors finish the job", vim.wait(2000, function() return not model.job end))
h.contains("the log includes progress", table.concat(model.log, "\n"), "Installing 1/2")
h.contains("the log includes the error", table.concat(model.log, "\n"), "BUILD_FAILED")
h.check("the failed port has a broken state", model:rows()[1].broken)
h.contains("the exit status stays visible", model.error, "exited with code 1")

h.check("a direct dependency can be staged for removal", model:stage({ { kind = "remove", row = model:rows()[1] } }))
h.check("the review keeps the removed row visible", model:rows()[2].removed)
h.write(manifest, '{"dependencies":["utility"]}')
h.check("an external edit blocks a stale apply", not model:apply())
h.eq("the manifest on disk is preserved", vim.json.decode(h.read(manifest)).dependencies[1], "utility")

local editor = vim.api.nvim_get_current_win()
vim.cmd.OrchLaunchVcpkg()
h.check("the command opens multiple dedicated panels", #vim.api.nvim_list_wins() > 4)
vim.o.columns = 120
vim.o.lines = 35
vim.api.nvim_exec_autocmds("VimResized", {})
h.check("wide resize keeps the workspace focused", vim.api.nvim_get_current_win() ~= editor)
vim.o.columns = 65
vim.o.lines = 22
vim.api.nvim_exec_autocmds("VimResized", {})
h.check("narrow resize keeps the workspace focused", vim.api.nvim_get_current_win() ~= editor)
vim.api.nvim_set_current_win(editor)
h.check("a clean dependency workspace closes on leaving", vim.wait(200, function() return #vim.api.nvim_list_wins() == 1 end))
h.eq("focus remains in the editor", vim.api.nvim_get_current_win(), editor)
local closed = false
require("orchlaunch.dependencies.workspace").open(model, function() closed = true end)
vim.api.nvim_set_current_win(editor)
h.check("staged work keeps the dependency workspace focused", vim.wait(200, function() return vim.api.nvim_get_current_win() ~= editor end))
h.check("staged changes are retained", not closed and #model.changes > 0)
model:discard()
vim.api.nvim_set_current_win(editor)
h.check("discarding permits focus-driven close", vim.wait(200, function() return closed end))
vim.cmd.OrchLaunchVcpkg()
options.setup({ vcpkg = false })
commands.register()
h.eq("disabling removes the command", vim.fn.exists(":OrchLaunchVcpkg"), 0)
h.eq("disabling closes the dependency workspace", #vim.api.nvim_list_wins(), 1)

h.done("dependency workspace")
