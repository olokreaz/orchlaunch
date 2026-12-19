local h = require("harness")
h.require_tool("conan", "real Conan 2 integration")
local conan = vim.fn.exepath("conan")
local root = h.tempdir()
vim.env.CONAN_HOME = root .. "/cache"
local function command(args)
    local result = vim.system(vim.list_extend({ conan }, args), { text = true, cwd = root }):wait(60000)
    h.check("Conan " .. table.concat(args, " "), result.code == 0, result.stderr)
    return result.code == 0
end
h.check("real Conan 2 available", vim.fn.system({ conan, "--version" }):match("Conan version 2%.") ~= nil)
command({ "profile", "detect", "--force" })
for _, spec in ipairs({
    { "sample", "1.0" },
    { "sample", "2.0" },
    { "dynamic", "1.0" },
    { "toolpkg", "1.0" },
    { "testpkg", "1.0" },
}) do
    local dir = root .. "/recipes/" .. spec[1] .. "-" .. spec[2]
    h.write(
        dir .. "/conanfile.py",
        string.format(
            [[
from conan import ConanFile
class Package(ConanFile):
    name = %q
    version = %q
    package_type = "header-library"
    options = {"shared": [True, False]}
    default_options = {"shared": False}
]],
            spec[1],
            spec[2]
        )
    )
    command({ "export", dir })
end
local project = root .. "/project"
local path = project .. "/conanfile.py"
h.write(
    path,
    [[
from conan import ConanFile
from conan.tools.cmake import cmake_layout
class Project(ConanFile):
    name = "consumer"
    version = "1.0"
    settings = "os", "arch", "compiler", "build_type"
    requires = "sample/1.0"
    generators = "CMakeDeps", "CMakeToolchain"

    def requirements(self):
        if self.settings.os == "Linux":
            self.requires("dynamic/" + "1.0")

    def build_requirements(self):
        self.tool_requires("toolpkg/1.0")
        self.test_requires("testpkg/1.0")

    def layout(self):
        cmake_layout(self)
]]
)
vim.cmd.cd(project)
local backend, document = require("orchlaunch.dependencies.backends.conan").open()
h.eq("backend selected real Python recipe", document.path, path)
backend.compatible, backend.remote = true, false
local model = require("orchlaunch.dependencies.model").new(backend, document)
local function redraw() end
local function run(op)
    h.check("start " .. op, model:run(op, redraw), model.error)
    h.check(
        op .. " completes",
        vim.wait(60000, function()
            return not model.job
        end, 100)
    )
    h.check(op .. " succeeds", not model.error, model.error or table.concat(model.log, "\n"))
end
run("graph")
local rows = {}
for _, row in ipairs(model:rows()) do
    rows[row.name] = row
end
h.check("dynamic direct requirement appears from real graph", rows.dynamic and rows.dynamic.readonly)
h.check("named consumer is not presented as dependency", rows.consumer == nil)
h.check("host and build/test declarations are preserved", rows.sample and rows.toolpkg and rows.testpkg)
h.eq(
    "dynamic dependency cannot be destructively edited",
    model:stage({ { kind = "remove", row = rows.dynamic } }),
    false
)
model:discard()
h.check(
    "real Python recipe update stages",
    model:stage({ { kind = "version", row = rows.sample, mode = "exact", value = "2.0" } })
)
h.check("updated Python recipe applies", model:apply())
h.contains("Python recipe preserved existing layout", h.read(path), "cmake_layout(self)")
h.check("save host profile option override", backend:set_profile_option("host", "sample/*:shared", "True"))
h.check("option is passed as host CLI override", vim.tbl_contains(backend:argv("graph"), "-o:h=sample/*:shared=True"))
run("graph")
h.eq("real resolved graph sees profile override", tostring(backend.recipes["host:sample"].options.shared), "True")
run("install")
h.eq("real installation records new version", backend.installed["host:sample"], "2.0")
h.check(
    "CMakeToolchain was generated",
    vim.fs.find("conan_toolchain.cmake", { path = backend.out, type = "file" })[1] ~= nil
)
local reopened = require("orchlaunch.dependencies.backends.conan").open()
reopened.compatible, reopened.remote = true, false
h.check(
    "host option override persists across workspace reopen",
    vim.tbl_contains(reopened:argv("graph"), "-o:h=sample/*:shared=True")
)
h.check("clearing profile option removes explicit override", reopened:set_profile_option("host", "sample/*:shared", ""))
h.check("removed option no longer passed", not vim.tbl_contains(reopened:argv("graph"), "-o:h=sample/*:shared=True"))
local default_profile = vim.trim(vim.system({ conan, "profile", "path", "default" }, { text = true }):wait().stdout)
h.write(root .. "/cache/profiles/release", h.read(default_profile))
reopened.profiles_list = { "default", "release" }
h.check("host profile can be selected", reopened:profiles()[1].set("release"))
h.check("build profile can be selected independently", reopened:profiles()[2].set("release"))
local persisted = require("orchlaunch.dependencies.backends.conan").open()
h.eq("host profile selection survives reopen", persisted.host, "release")
h.eq("build profile selection survives reopen", persisted.build, "release")
h.done("real Conan 2 Python graph and install")
