local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")
local orch = require("orchlaunch")
local state = require("orchlaunch.state")
local cmake = require("orchlaunch.cmake")

local root = h.tempdir()
orch.create_project(root)
state.add_toolchain({ name = "Clang", cmake = "cmake", c = "clang", cxx = "clang++" })
state.add_toolchain({ name = "GCC", cmake = "cmake", c = "gcc", cxx = "g++", environment = { TYPE = "${buildType}" } })
state.add_cmake_profile({
    name = "Debug",
    toolchain = "Clang",
    build_type = "Debug",
    source_dir = "${workspace}/app",
    build_dir = "${sourceDir}/build/${toolchain}/${buildType}",
    generator = "Ninja",
})
state.add_cmake_profile({
    name = "Release",
    toolchain = "GCC",
    build_type = "Release",
    generator = "Ninja",
    source_dir = "${workspace}/tools",
    build_dir = "${sourceDir}/out/${toolchain}/${buildType}",
    install_dir = "${buildDir}/install",
    configure_args = { "-DOUTPUT=${buildDir}" },
    environment = { OUTPUT = "${buildDir}" },
})
state.set_active_cmake_profile("Debug")
local debug = cmake.resolve_profile()
local release = cmake.resolve_profile("Release")
h.eq("active name preserved", state.active_cmake_profile(), "Debug")
h.eq("independent source", release.source_dir, root .. "/tools")
h.eq("independent build directory", release.binary_dir, root .. "/tools/out/GCC/Release")
h.eq("independent install directory", release.install_dir, release.binary_dir .. "/install")
h.eq("independent environment", release.environments.configure.OUTPUT, release.binary_dir)
h.eq("toolchain environment macro", release.environments.configure.TYPE, "Release")
h.eq("no validation errors", release.errors, {})
h.eq("requested GCC C compiler", release.compilers.C, "gcc")
h.eq("requested Clang C++ compiler", debug.compilers.CXX, "clang++")
local override = vim.deepcopy(release.profile)
override.configure_args =
    { "-DCMAKE_BUILD_TYPE:STRING=RelWithDebInfo", "-DCMAKE_C_COMPILER=other-gcc", "-DCMAKE_SYSTEM_PROCESSOR=aarch64" }
local overridden = cmake.resolve_profile(override)
h.eq("configure argument determines configuration", overridden.configuration, "RelWithDebInfo")
h.eq("configure argument determines compiler", overridden.compilers.C, "other-gcc")
h.eq("configure argument determines architecture", overridden.architecture, "aarch64")
h.eq("active build directory preserved", cmake.binary_dir(), debug.binary_dir)
h.contains(
    "inactive configure compiler",
    table.concat(cmake.configure_spec(release).args, " "),
    "-DCMAKE_CXX_COMPILER=g++"
)
h.contains(
    "inactive configure macro",
    table.concat(cmake.configure_spec(release).args, " "),
    "-DOUTPUT=" .. release.binary_dir
)
h.eq("inactive build directory", cmake.build_spec("hello", release).args[2], release.binary_dir)
h.eq("inactive CTest directory", cmake.test_spec(release).args[2], release.binary_dir)
h.contains("inactive install configuration", table.concat(cmake.install_spec(release).args, " "), "--config Release")

h.write(
    root .. "/tools/CMakePresets.json",
    vim.json.encode({
        version = 6,
        configurePresets = {
            { name = "base", hidden = true, generator = "Ninja Multi-Config", environment = { OUT = "out" } },
            { name = "multi", inherits = "base", binaryDir = "${sourceDir}/$env{OUT}/multi" },
            { name = "other", inherits = "base", binaryDir = "${sourceDir}/other" },
            { name = "conditional", inherits = "base", binaryDir = "${sourceDir}/conditional", condition = false },
        },
        buildPresets = { { name = "release-build", configurePreset = "multi", configuration = "Release" } },
        testPresets = {
            { name = "release-test", configurePreset = "multi" },
            { name = "bad-test", configurePreset = "other" },
        },
    })
)
state.add_cmake_profile({
    name = "Multi",
    source_dir = "${workspace}/tools",
    configure_preset = "multi",
    build_preset = "release-build",
    test_preset = "release-test",
})
local multi = cmake.resolve_profile("Multi")
h.eq("resolve presets in inactive source", multi.binary_dir, root .. "/tools/out/multi")
h.eq("generator inherited from preset", multi.generator, "Ninja Multi-Config")
h.eq("effective build configuration", multi.configuration, "Release")
h.eq("preset validation", multi.errors, {})
h.contains(
    "test configuration inherited from build selection",
    table.concat(cmake.test_spec(multi).args, " "),
    "-C Release"
)
h.contains("install uses preset configuration", table.concat(cmake.install_spec(multi).args, " "), "--config Release")
local bad = vim.deepcopy(multi.profile)
bad.test_preset = "bad-test"
h.check("mismatched preset reported", #cmake.resolve_profile(bad).errors > 0)
bad.toolchain = "Missing"
h.check("missing toolchain reported", #cmake.resolve_profile(bad).errors > 1)
h.eq("draft resolution did not modify saved profile", state.cmake_profile("Multi").test_preset, "release-test")
h.eq("active selection unchanged by preset resolution", state.active_cmake_profile(), "Debug")
local conditional =
    cmake.resolve_profile({ name = "Conditional", source_dir = "${workspace}/tools", configure_preset = "conditional" })
h.check("false preset condition reported", #conditional.errors > 0)
local hidden = cmake.resolve_profile({ name = "Hidden", source_dir = "${workspace}/tools", configure_preset = "base" })
h.check("hidden preset reported", #hidden.errors > 0)
state.set_active_cmake_profile("Multi")
h.eq("active configuration macro matches preset", state.context().build_type, "Release")
h.eq(
    "captured context still independent after switching",
    cmake.build_spec("hello", release).args[2],
    release.binary_dir
)
-- Use actual CMake File API artifacts to ensure a selected configuration
-- cannot accidentally launch a binary from another configuration.
if vim.fn.executable("cmake") == 1 and vim.fn.executable("ninja") == 1 and vim.fn.executable("clang") == 1 then
    local process = require("orchlaunch.process")
    h.write(
        root .. "/tools/CMakeLists.txt",
        [[
cmake_minimum_required(VERSION 3.20)
project(MatrixTest C)
add_executable(hello main.c)
enable_testing()
add_test(NAME hello COMMAND hello)
]]
    )
    h.write(root .. "/tools/main.c", "int main(void) { return 0; }\n")
    h.write(root .. "/app/CMakeLists.txt", h.read(root .. "/tools/CMakeLists.txt"))
    h.write(root .. "/app/main.c", h.read(root .. "/tools/main.c"))
    if vim.fn.executable("gcc") == 1 then
        for _, context in ipairs({ debug, release }) do
            local name = context.profile.name
            local result = process.run(cmake.configure_spec(context))
            h.check(name .. " manual configure", result.code == 0, result.stderr)
            if result.code == 0 then
                local cache = h.read(context.binary_dir .. "/CMakeCache.txt")
                h.contains(name .. " configured build type", cache, "CMAKE_BUILD_TYPE:STRING=" .. context.configuration)
                h.check(
                    name .. " configured compiler",
                    cache:match("CMAKE_C_COMPILER:[^=]+=[^\n]*/" .. context.toolchain.c .. "\n") ~= nil,
                    cache:match("CMAKE_C_COMPILER:[^\n]+")
                )
                h.eq(name .. " manual build", process.run(cmake.build_spec("hello", context)).code, 0)
                h.eq(name .. " manual CTest", process.run(cmake.test_spec(context)).code, 0)
            end
        end
        h.eq("inactive real builds preserve active selection", state.active_cmake_profile(), "Multi")
    end
    cmake.prepare_file_api(multi.binary_dir)
    local configured = process.run(cmake.configure_spec(multi))
    h.check("multi-config configure succeeds", configured.code == 0, configured.stderr)
    local debug_variant = vim.deepcopy(multi.profile)
    debug_variant.build_preset = nil
    debug_variant.test_preset = nil
    debug_variant.build_type = "Debug"
    local debug_context = cmake.resolve_profile(debug_variant)
    h.eq("multi-config variants share a build directory", debug_context.binary_dir, multi.binary_dir)
    h.eq("build Debug only", process.run(cmake.build_spec("hello", debug_context)).code, 0)
    h.eq("Release cannot resolve existing Debug executable", cmake.find_target("hello"), nil)
    h.eq("build Release", process.run(cmake.build_spec("hello", multi)).code, 0)
    h.eq("Release resolves exact artifact", cmake.find_target("hello"), multi.binary_dir .. "/Release/hello")
    h.eq("CTest runs Release configuration", process.run(cmake.test_spec(multi)).code, 0)
else
    print("SKIP real multi-config fixture (requires CMake, Ninja, clang)")
end
h.done("profile context")
