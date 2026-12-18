-- Exercise the user's complete Build Profiles workflow against real CMake.
local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")
for _, program in ipairs({ "cmake", "ninja", "gcc", "clang" }) do
    h.require_tool(program)
end
local orch = require("orchlaunch")
local state = require("orchlaunch.state")
local cmake = require("orchlaunch.cmake")
local model = require("orchlaunch.profile_matrix")
local profiles = require("orchlaunch.profiles")
local runner = require("orchlaunch.runner")
local process = require("orchlaunch.process")
local root = h.tempdir()
h.write(
    root .. "/CMakeLists.txt",
    [[
cmake_minimum_required(VERSION 3.20)
project(MatrixWorkflow C)
add_executable(hello main.c)
install(TARGETS hello RUNTIME DESTINATION bin)
enable_testing()
add_test(NAME hello COMMAND hello)
]]
)
h.write(
    root .. "/main.c",
    [[
#include <stdio.h>
int main(void) {
#ifdef NDEBUG
    puts("Release");
#else
    puts("Debug");
#endif
    return 0;
}
]]
)
orch.create_project(root)
state.add_toolchain({
    name = "Clang",
    type = "system",
    cmake = "cmake",
    c = "clang",
    cxx = "clang++",
    debugger = "lldb",
})
state.add_toolchain({ name = "GCC", type = "system", cmake = "cmake", c = "gcc", cxx = "g++", debugger = "gdb" })
state.save()
local rows = model.generate({
    source = root,
    toolchains = { "Clang", "GCC" },
    configurations = { "Debug", "Release" },
    generator = "Ninja",
    base = { definitions = { CMAKE_EXPORT_COMPILE_COMMANDS = "ON" } },
})
h.eq("generate four profiles", model.apply(rows), true)
local built = {}
for _, row in ipairs(rows) do
    local name = row.profile.name
    h.eq(name .. " activation", profiles.activate(name), true)
    local ctx = cmake.resolve_profile()
    h.eq(name .. " starts unconfigured", profiles.inspect(ctx), "New")
    h.eq(name .. " builds", runner.build("hello"), true)
    h.eq(name .. " ready", profiles.inspect(ctx), "Ready")
    h.eq(name .. " CTest", runner.test(), true)
    local artifact = cmake.find_target("hello")
    h.eq(name .. " selected artifact", artifact, ctx.binary_dir .. "/hello")
    local result = process.run({ program = artifact, args = {}, cwd = ctx.binary_dir, inherit_env = true })
    h.contains(name .. " executable output", result.stdout, ctx.configuration)
    local compile = cmake.read_compile_commands()[root .. "/main.c"]
    h.contains(name .. " clangd compiler", compile.compilationCommand[1], ctx.compilers.C)
    h.check(
        name .. " exact compilation flags",
        vim.tbl_contains(compile.compilationCommand, ctx.configuration == "Debug" and "-g" or "-DNDEBUG")
    )
    built[name] = artifact
end
h.eq("switch back to Clang Debug", profiles.activate("Clang-Debug"), true)
h.eq("reuse previously built executable", cmake.find_target("hello"), built["Clang-Debug"])
h.eq("debug adapter follows selected toolchain", runner.launch_adapter({}), "lldb")
state.reload()
h.eq("active profile survives reload", state.active_cmake_profile(), "Clang-Debug")
h.eq("artifact survives reload", cmake.find_target("hello"), built["Clang-Debug"])
local matrix = model.build(root)
h.eq("two compiler rows", #matrix.rows, 2)
h.eq(
    "all four profiles ready",
    vim.iter(matrix.rows):all(function(row)
        return row.cells.Debug[1].status == "Ready" and row.cells.Release[1].status == "Ready"
    end),
    true
)
h.done("end-to-end build profile matrix")
