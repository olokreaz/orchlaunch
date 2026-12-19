local h = require("harness")
local presets = require("orchlaunch.presets")
local root = h.tempdir()
local project = root .. "/CMakePresets.json"
local user = root .. "/CMakeUserPresets.json"
local included = root .. "/sub/base.json"
h.write(root .. "/CMakeLists.txt", "cmake_minimum_required(VERSION 3.20)\nproject(Presets NONE)\n")
h.write(
    included,
    vim.json.encode({
        version = 6,
        configurePresets = {
            {
                name = "first",
                hidden = true,
                generator = "Ninja",
                cacheVariables = { A = "first", B = "first" },
                environment = { KEEP = "yes" },
            },
            {
                name = "second",
                hidden = true,
                generator = "Unix Makefiles",
                cacheVariables = { A = "second", C = "second" },
            },
        },
    })
)
h.write(
    project,
    vim.json.encode({
        version = 6,
        include = { "sub/base.json" },
        configurePresets = {
            {
                name = "dev",
                inherits = { "first", "second" },
                binaryDir = "${sourceDir}/out",
                cacheVariables = { B = vim.NIL },
                condition = { type = "equals", lhs = "${hostSystemName}", rhs = vim.uv.os_uname().sysname },
            },
        },
        buildPresets = { { name = "dev", configurePreset = "dev" } },
    })
)
h.write(
    user,
    vim.json.encode({
        version = 6,
        configurePresets = { { name = "local", inherits = "dev", binaryDir = "${sourceDir}/local" } },
        testPresets = { { name = "dev", configurePreset = "local" } },
    })
)
local discovered = presets.discover(root)
h.eq("three document origins", #discovered.sources, 3)
h.eq("canonical graph valid", presets.validate(discovered), {})
local dev = presets.resolve(discovered, "configure", "dev")
h.eq("first parent wins generator", dev.generator, "Ninja")
h.eq("first parent wins cache variable", dev.cacheVariables.A, "first")
h.eq("child null preserved", dev.cacheVariables.B, vim.NIL)
h.eq("second parent fills missing key", dev.cacheVariables.C, "second")
h.eq("hidden flag not inherited", dev.hidden, nil)
h.eq("origin follows inherited field", dev._origins["cacheVariables.A"].file, included)
h.eq("user implicitly inherits project", presets.resolve(discovered, "configure", "local").generator, "Ninja")
h.eq("same name across preset kinds allowed", presets.resolve(discovered, "build", "dev").configurePreset, "dev")
h.eq("canonical condition evaluated", presets.condition(dev.condition, {}), true)
h.eq("canonical false", presets.condition({ type = "const", value = false }), false)
h.eq("canonical negated comparison", presets.condition({ type = "notEquals", lhs = "a", rhs = "b" }), true)
h.eq("canonical regex", presets.condition({ type = "matches", string = "linux-x86", regex = "^linux.*$" }), true)
local wrong = vim.deepcopy(discovered.documents[project].data)
wrong.configurePresets[1].inherits = "local"
local bad = presets.discover(root, { [project] = wrong })
h.check("project cannot inherit from user file", not presets.resolve(bad, "configure", "dev"))
wrong.configurePresets[1].inherits = "missing"
bad = presets.discover(root, { [project] = wrong })
h.check("missing parent diagnosed", not presets.resolve(bad, "configure", "dev"))
local duplicate = vim.deepcopy(discovered.documents[user].data)
duplicate.configurePresets[1].name = "dev"
bad = presets.discover(root, { [user] = duplicate })
h.check("duplicate same-kind name rejected", not presets.resolve(bad, "configure", "dev"))
h.check("duplicate reported with file", #bad.errors > 0)
h.eq(
    "literal dollar is not recursively expanded",
    presets.expand("${dollar}{sourceDir}", { source_dir = root }),
    "${sourceDir}"
)
if vim.fn.executable("cmake") == 1 then
    local result = require("orchlaunch.process").run({
        program = "cmake",
        args = { "--list-presets=all" },
        cwd = root,
        inherit_env = true,
    })
    h.check("real CMake accepts document graph", result.code == 0, result.stderr)
    h.contains("real CMake finds user preset", result.stdout, "local")
end
h.done("canonical preset documents")
