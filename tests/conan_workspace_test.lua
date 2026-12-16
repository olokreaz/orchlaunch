local h = require("harness")
local options = require("orchlaunch.options")
local commands = require("orchlaunch.commands")
commands.register()
h.eq("Conan is the default dependency manager", vim.fn.exists(":OrchLaunchConan"), 2)
h.eq("vcpkg remains disabled by default", vim.fn.exists(":OrchLaunchVcpkg"), 0)
h.eq("Conan is lazy before opening the workspace", package.loaded["orchlaunch.dependencies.backends.conan"], nil)

local fixture = h.tempdir()
local project, bin = fixture .. "/project", fixture .. "/bin"
local path = project .. "/conanfile.txt"
local source = table.concat({
    "# keep the project header",
    "[requires]",
    "sample/1.0@team/stable # keep the requirement note",
    "fmt/[>=9 <11]",
    "",
    "[tool_requires]",
    "ninja/1.12.1",
    "",
    "[generators]",
    "CMakeDeps",
    "CMakeToolchain",
    "",
    "[options]",
    "sample/*@team/stable:mode=fast # keep this too",
    "",
}, "\r\n")
h.write(path, source)
h.write(bin .. "/conan", [[#!/bin/sh
printf '%s\n' "$*" >> calls
case "$1" in
  --version) printf '%s\n' 'Conan version 2.35.0' ;;
  profile)
    case "$2" in
      list) printf '%s\n' '["default","release"]' ;;
      show) printf '%s\n' '{"host":{"settings":{"build_type":"Release"}},"build":{"settings":{"arch":"x86_64"}}}' ;;
      path) exit 1 ;;
    esac ;;
  remote) printf '%s\n' '[{"name":"team","url":"https://packages.example","enabled":true},{"name":"disabled","enabled":false}]' ;;
  list)
    case "$*" in
      *--remote=team*)
        printf '%s\n' '{"team":{"sample/1.0@team/stable":{},"sample/1.9@team/stable":{},"sample/1.10@team/stable":{},"sample/9.0@someone/else":{},"fmt/12.0":{},"fmt/10.2.1":{},"ninja/1.12.1":{}}}' ;;
      *) printf '%s\n' '{"Local Cache":{"sample/1.0@team/stable":{}}}' ;;
    esac ;;
  graph|install)
    printf 'Installing dependencies\n' >&2
    printf '%s\n' '{"graph":{"nodes":{"0":{"ref":"conanfile","dependencies":{"1":{"direct":true},"2":{"direct":false}}},"1":{"ref":"sample/1.10@team/stable#abcdef","context":"host","binary":"Cache","license":"MIT","options":{"shared":"False","mode":"fast"},"options_definitions":{"shared":["True","False"],"mode":["fast","safe"]},"dependencies":{"2":{"direct":true}}},"2":{"ref":"leaf/1.0","context":"host","binary":"Cache","dependencies":{}}}}}' ;;
esac
]])
vim.fn.setfperm(bin .. "/conan", "rwx------")
vim.env.PATH = bin .. ":" .. vim.env.PATH
vim.env.XDG_CACHE_HOME = fixture .. "/cache"
vim.cmd.cd(project)

local backend, document = require("orchlaunch.dependencies.backends.conan").open()
local model = require("orchlaunch.dependencies.model").new(backend, document)
local function redraw() end
model:load(false, redraw)
h.check("Conan discovery finishes asynchronously", vim.wait(2000, function() return not model.loading end))
h.check("the configured remote contributes packages", model.catalogue["sample@team/stable"] ~= nil)
h.eq("dotted numeric versions sort correctly", model.catalogue["sample@team/stable"].latest, "1.10")
h.eq("namespaces are kept separate", model.catalogue["sample@someone/else"].latest, "9.0")
h.check("disabled remotes are not queried", not h.read(project .. "/calls"):find("--remote=disabled", 1, true))
h.eq("Conan did not initialize vcpkg", package.loaded["orchlaunch.vcpkg"], nil)
h.eq("build requirements appear as direct dependencies", #model:rows(), 3)

local changes = model:upgrades()
h.eq("bulk update includes both the fixed and ranged requirement", #changes, 2)
h.check("bulk update stages successfully", model:stage(changes))
h.eq("staging leaves the text document untouched", h.read(path), source)
h.contains("review explains staged range resolution", backend:review_notice(model.original, model.draft), "fmt")
h.check("staged updates apply successfully", model:apply())
local after = h.read(path)
h.contains("fixed update retains channel, indentation and comment", after, "sample/1.10@team/stable # keep the requirement note\r\n")
h.contains("range updates preserve the actual range", after, "fmt/[>=9 <11]")
h.contains("existing generators are preserved", after, "[generators]\r\nCMakeDeps\r\nCMakeToolchain")
h.check("the selected Conan range is passed to the resolver", vim.tbl_contains(backend:argv("install"), "--update=fmt"))

h.check("Conan resolves a saved project graph", model:run("graph", redraw))
h.check("graph computation completes", vim.wait(2000, function() return not model.job end))
h.eq("only direct graph edges are displayed", model.graph["1"].children[1], "2")
h.eq("the transitive recipe is decoded", model.graph["2"].name, "leaf")

local row
for _, item in ipairs(model:rows()) do if item.name == "sample@team/stable" then row = item end end
local details = backend:details(model.draft, row)
h.eq("Conan recipe metadata is exposed", details.license, "MIT")
local mode, shared
for _, option in ipairs(details.options) do
    if option.label == "mode" then mode = option end
    if option.label == "shared" then shared = option end
end
h.eq("enumerated options use recipe values", mode.choices[2].value, "safe")
h.eq("boolean options are toggles", shared.checked, false)
h.check("option changes stage together", model:stage({ mode.select("safe"), shared.change }))
h.check("option changes write the text manifest", model:apply())
after = h.read(path)
h.contains("the option expression retains its comment", after, "sample/*@team/stable:mode=safe # keep this too")
h.contains("a scoped boolean setting is serialized", after, "sample/*@team/stable:shared=True")

h.check("Conan starts install asynchronously", model:run("install", redraw))
h.check("installation completes", vim.wait(2000, function() return not model.job end))
h.eq("successful installs record the resolved package version", backend.installed["host:sample@team/stable"], "1.10")
h.contains("progress is available in the shared log", table.concat(model.log, "\n"), "Installing dependencies")
h.check("an applied range request is consumed after install", not next(backend.queued))

model.section, model.query = "catalogue", "someone"
h.eq("catalogue browsing keeps the complete package identity", model:rows()[1].name, "sample@someone/else")
local requirements = require("orchlaunch.dependencies.conan.manifest")
local empty = assert(requirements.open(project .. "/new-conanfile.txt"))
h.check("manual additions accept Conan version ranges", requirements.edit(empty, { kind = "add", name = "zlib/[>=1 <2]" }))
h.contains("adding to a new manifest prepares CMake generators", requirements.text(empty), "CMakeToolchain")

local config = require("orchlaunch.config")
local state = require("orchlaunch.state")
local adapter = require("orchlaunch.dependencies.backends.conan")
local checkout = fixture .. "/checkout"
local worktree = checkout .. "/pe"
local source_dir = worktree .. "/Engine"
local recipes_dir = worktree .. "/recipes with spaces"
h.write(source_dir .. "/CMakeLists.txt", "cmake_minimum_required(VERSION 3.20)\n")
h.write(source_dir .. "/conanfile.txt", "[requires]\nsample/1.0\n")
h.write(recipes_dir .. "/conanfile.txt", "[requires]\nfmt/10.2.1\n")
h.check("create nested OrchLaunch project", require("orchlaunch.project").create(worktree))
local cmake_file = worktree .. "/.orch/cmake_settings.json"
local cmake = assert(config.load(cmake_file))
cmake.cmake.source_dir = "${workspace}/Engine"
h.check("configure a CMake project below .orch", config.save(cmake_file, cmake))
state.setup(worktree)
vim.cmd.cd(worktree)
local nested, nested_document = adapter.open()
h.eq("uses the inherited CMake source directory", nested_document.path, source_dir .. "/conanfile.txt")
local settings = nested:settings(nested_document)
h.eq("completes macro names", settings[2].path.complete("${conan")[1].word, "${conanfiledir}/")
h.eq("completes the manifest directory with a space", settings[1].path.complete("${workspace}/reci")[1].word,
    "${workspace}/recipes with spaces/")
h.eq("completes conanfile.txt", settings[1].path.complete("${workspace}/recipes with spaces/con")[1].word,
    "${workspace}/recipes with spaces/conanfile.txt")
h.eq("output paths support the CMake root", settings[2].path.resolve("${cmakeroot}/build/third-party"),
    source_dir .. "/build/third-party")
h.check("unknown macros fail validation", not settings[2].path.resolve("${typo}/build"))
h.check("retains the raw output template", nested:set_output("{conanfiledir}/build/thirdparty"))
local switched, picked = nested:set_manifest("${workspace}/recipes with spaces/conanfile.txt")
h.check("can switch to a separate manifest", switched)
h.eq("opens the new document immediately", picked.path, recipes_dir .. "/conanfile.txt")
h.eq("output is recalculated from the new manifest", nested.out, recipes_dir .. "/build/thirdparty")
local saved_paths = assert(config.load(worktree .. "/.orch/conan.json"))
h.eq("settings store a portable path expression", saved_paths.output, "{conanfiledir}/build/thirdparty")
h.eq("the manifest expression is saved verbatim", saved_paths.manifest, "${workspace}/recipes with spaces/conanfile.txt")
vim.cmd.cd(fixture)
local relocated = fixture .. "/relocated"
h.check("move the checkout", vim.uv.fs_rename(checkout, relocated))
local moved = relocated .. "/pe"
vim.cmd.cd(moved)
state.setup(moved)
local reopened, reopened_document = adapter.open()
h.eq("reopening resolves the manifest inside the moved checkout", reopened_document.path,
    moved .. "/recipes with spaces/conanfile.txt")
h.eq("reopening resolves the output inside the moved checkout", reopened.out,
    moved .. "/recipes with spaces/build/thirdparty")
reopened.compatible = true
h.check("Conan receives the expanded output argument",
    vim.tbl_contains(reopened:argv("install"), "--output-folder=" .. reopened.out))

options.setup({ conan = false, vcpkg = true })
commands.register()
h.eq("disabling Conan removes its command", vim.fn.exists(":OrchLaunchConan"), 0)
h.eq("vcpkg can be enabled independently", vim.fn.exists(":OrchLaunchVcpkg"), 2)
options.setup({ conan = false, vcpkg = false })
commands.register()
h.eq("disabling both removes the shared command", vim.fn.exists(":OrchLaunchDependencies"), 0)
h.done("Conan dependency workspace")
