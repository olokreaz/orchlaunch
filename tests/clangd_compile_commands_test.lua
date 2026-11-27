-- Integration test: CMake File API -> clangd compilationDatabaseChanges.
--
-- Verifies that compile commands can be reconstructed from the File API
-- codemodel alone (no compile_commands.json on disk), that an exact
-- compile_commands.json is preferred when present, and that the shell
-- tokenizer handles CMake's quoting.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")
h.require_tool("cmake")

local root = h.tempdir()

h.write(root .. "/CMakeLists.txt", [[
cmake_minimum_required(VERSION 3.15)
project(synctest LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 20)
add_executable(app src/main.cpp src/util.cpp)
target_include_directories(app PRIVATE src)
target_compile_definitions(app PRIVATE FEATURE=on DEBUG)
target_compile_options(app PRIVATE -Wall -Wextra)
add_library(helper STATIC src/helper.c)
add_subdirectory(sub)
]])
h.write(root .. "/src/main.cpp", "#include <string>\nint main(){ std::string s; (void)s; return 0; }\n")
h.write(root .. "/src/util.cpp", "int util(){return 1;}\n")
h.write(root .. "/src/helper.c", "int helper(){return 2;}\n")
h.write(root .. "/sub/CMakeLists.txt", "add_library(inner STATIC inner.c)\n")
h.write(root .. "/sub/inner.c", "int inner(){return 3;}\n")

local orch = require("orchlaunch")
local state = require("orchlaunch.state")
local config = require("orchlaunch.config")
local cmake = require("orchlaunch.cmake")

orch.create_project(root)
state.add_toolchain(config.toolchain({
    name = "Gcc",
    type = "system",
    cmake = "cmake",
    c = "gcc",
    cxx = "g++",
    debugger = "gdb",
}))
state.set_cmake_settings(config.cmake_settings({ toolchain = "Gcc", generator = "Ninja" }))
state.save()

-- 1. File API reconstruction (no compile_commands.json on disk) ---------------

local targets = cmake.load_targets()
h.check("load_targets works", targets ~= nil)

local commands = cmake.read_compile_commands()
h.check("compile commands available without compile_commands.json", commands ~= nil)

local function command_for(commands, suffix)
    for file, entry in pairs(commands or {}) do
        if file:sub(-#suffix) == suffix then
            return file, entry
        end
    end
    return nil, nil
end

local main_path, main_cmd = command_for(commands, "/src/main.cpp")
h.check("main.cpp has a command", main_cmd ~= nil, vim.inspect(commands))

h.check(
    "workingDirectory is the build dir",
    main_cmd and vim.fs.normalize(main_cmd.workingDirectory) == vim.fs.normalize(cmake.binary_dir()),
    main_cmd and vim.inspect(main_cmd.workingDirectory) or "no command"
)

h.check("command is a non-empty argv", main_cmd and #main_cmd.compilationCommand > 0)

h.check("defines become -D flags", (function()
    local joined = table.concat(main_cmd and main_cmd.compilationCommand or {}, " ")
    return joined:find("-DFEATURE=on", 1, true) ~= nil and joined:find("-DDEBUG", 1, true) ~= nil
end)(), main_cmd and table.concat(main_cmd.compilationCommand, " ") or "no command")

h.check("include dir becomes -I flag", (function()
    local joined = table.concat(main_cmd and main_cmd.compilationCommand or {}, " ")
    return joined:find("-I " .. vim.fs.joinpath(root, "src"), 1, true) ~= nil
end)(), main_cmd and table.concat(main_cmd.compilationCommand, " ") or "no command")

h.check("language standard fragment present", (function()
    local joined = table.concat(main_cmd and main_cmd.compilationCommand or {}, " ")
    return joined:find("-std", 1, true) ~= nil
end)(), main_cmd and table.concat(main_cmd.compilationCommand, " ") or "no command")

h.check("fragments present", (function()
    local joined = table.concat(main_cmd and main_cmd.compilationCommand or {}, " ")
    return joined:find("-Wall", 1, true) ~= nil and joined:find("-Wextra", 1, true) ~= nil
end)(), main_cmd and table.concat(main_cmd.compilationCommand, " ") or "no command")

h.check("source file is the last argv entry", main_cmd and main_cmd.compilationCommand[#main_cmd.compilationCommand] == main_path)

h.check("subdir source resolved against the source dir", (function()
    local file, entry = command_for(commands, "/sub/inner.c")
    return file == vim.fs.normalize(vim.fs.joinpath(root, "sub", "inner.c")) and entry ~= nil
end)(), vim.inspect(commands and vim.tbl_keys(commands)))

h.check("C target has a command", command_for(commands, "/src/helper.c") ~= nil)

-- 2. Exact compile_commands.json is preferred when present --------------------

state.set_cmake_settings(config.cmake_settings({
    toolchain = "Gcc",
    generator = "Ninja",
    definitions = { CMAKE_EXPORT_COMPILE_COMMANDS = "ON" },
}))
state.save()

local again = cmake.load_targets()
h.check("reconfigure with export succeeds", again ~= nil)

local exact = cmake.read_compile_commands()
h.check("commands still available via compile_commands.json", exact ~= nil)
h.check("exact database still has main.cpp", command_for(exact, "/src/main.cpp") ~= nil)

-- A stale database (translation units moved/gone) must degrade to "no
-- commands" instead of pushing keys clangd can never match.
local db_path = vim.fs.joinpath(cmake.binary_dir(), "compile_commands.json")
local db = vim.json.decode(h.read(db_path))
db[#db + 1] = {
    directory = cmake.binary_dir(),
    command = "g++ -c -o /dev/null " .. vim.fs.joinpath(root, "src", "gone.cpp"),
    file = vim.fs.joinpath(root, "src", "gone.cpp"),
}
h.write(db_path, vim.json.encode(db))
local filtered = cmake.read_compile_commands()
h.check("stale entry with missing TU is dropped", (function()
    for file in pairs(filtered or {}) do
        if file:find("gone.cpp", 1, true) then
            return false
        end
    end
    return true
end)(), vim.inspect(filtered and vim.tbl_keys(filtered)))
h.check("existing entries survive the filter", command_for(filtered, "/src/main.cpp") ~= nil)

-- 3. split_shell ---------------------------------------------------------------

local split = cmake.split_shell
h.eq("split_shell: plain flags", split("-Wall -Wextra -g"), { "-Wall", "-Wextra", "-g" })
h.eq("split_shell: single quotes", split("-DFOO='a b' -g"), { "-DFOO=a b", "-g" })
h.eq("split_shell: double quotes", split('-DNAME="a b" -g'), { "-DNAME=a b", "-g" })
h.eq("split_shell: escaped double quote", split('-DNAME="a\\"b" -g'), { "-DNAME=a\"b", "-g" })
h.eq("split_shell: backslash space", split("-DVAR=a\\ b"), { "-DVAR=a b" })
h.eq("split_shell: backslash newline continuation", split("-Wall\\\n-Wextra"), { "-Wall", "-Wextra" })
h.eq("split_shell: ninja dollar-space", split("-DX=$ x"), { "-DX= x" })
h.eq("split_shell: ninja dollar-dollar", split("-DX=$$x"), { "-DX=$x" })
h.eq("split_shell: empty", split("   "), {})

h.done("clangd compile commands")
