-- Integration test: `.orch/language_engine.json` (`cpp` engine) end-to-end.
--
-- Starts a plain clangd client, restarts it through OrchLaunch with the
-- language-engine option (inactiveRegions capability via the high-level
-- `inactive_regions` sugar), and verifies that the restarted client
-- advertises the capability and that clangd then PUSHES the
-- textDocument/inactiveRegions notification (server->client).

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")
h.require_tool("cmake")
h.require_tool("clangd")

local root = h.tempdir()
h.write(root .. "/CMakeLists.txt", [[
cmake_minimum_required(VERSION 3.15)
project(clangd_opts CXX)
add_executable(app main.cpp)
]])
h.write(root .. "/main.cpp", "#if defined(_WIN32)\nint inactive_win32;\n#endif\nint main(){return 0;}\n")

local orch = require("orchlaunch")
local state = require("orchlaunch.state")
local config = require("orchlaunch.config")
local cmake = require("orchlaunch.cmake")

orch.create_project(root)
state.add_toolchain(config.toolchain({ name = "Gcc", type = "system", cmake = "cmake", c = "gcc", cxx = "g++", debugger = "gdb" }))
state.add_cmake_profile(config.cmake_settings({ name = "Debug", toolchain = "Gcc", generator = "Ninja" }))
state.save()

-- Real configure: compile commands become available.
local targets, result = cmake.load_targets()
h.check("configure succeeded", targets ~= nil, result and result.stderr)

-- The language-engine JSON document opts the `cpp` engine into the
-- inactiveRegions extension (high-level sugar).
h.write(state.orch_dir() .. "/language_engine.json", vim.json.encode({
    cpp = { inactive_regions = true, completion = { enabled = true, auto_include = false } },
}))
state.setup(root)

orch.setup({ root = root, silent = true })

vim.cmd("edit " .. root .. "/main.cpp")
vim.bo.filetype = "cpp"
local bufnr = vim.api.nvim_get_current_buf()

-- A plain clangd client (no extension capabilities advertised).
local first_id = vim.lsp.start({
    name = "clangd",
    cmd = { "clangd", "--background-index" },
    root_dir = root,
}, { bufnr = bufnr })
h.check("plain clangd up", vim.wait(30000, function()
    local c = vim.lsp.get_client_by_id(first_id)
    return c and c.initialized
end, 100))

-- Capture the server->client notification.
local inactive = nil
vim.lsp.handlers["textDocument/inactiveRegions"] = function(_, params)
    inactive = params
end

-- Restart through OrchLaunch: the profile option must be merged in.
h.check("restart applies the option", require("orchlaunch.clangd").restart({ force = true }) == true)

local new_client = nil
vim.wait(40000, function()
    local list = vim.lsp.get_clients({ name = "clangd" })
    -- Pick the NEWEST restarted client (highest id); the old one is still
    -- listed while stopping.
    local newest = nil
    for _, c in ipairs(list) do
        if c.id ~= first_id and c.initialized then
            if not newest or c.id > newest.id then
                newest = c
            end
        end
    end
    if newest then
        new_client = newest
        return true
    end
    return false
end, 100)
h.check("new client up after restart", new_client ~= nil)

h.check("option capability advertised at initialize", new_client
    and new_client.config.capabilities
    and new_client.config.capabilities.textDocument.inactiveRegionsCapabilities.inactiveRegions == true,
    new_client and vim.inspect(new_client.config.capabilities))

h.check("completion policy sets clangd header insertion", new_client and vim.tbl_contains(new_client.config.cmd, "--header-insertion=never"))

-- clangd must push inactive regions for the #if defined(_WIN32) block.
local got = vim.wait(25000, function()
    return inactive and inactive.regions and #inactive.regions > 0
end, 200)
h.check("inactiveRegions notification received", got, inactive and vim.inspect(inactive))
if got then
    local first = inactive.regions[1]
    h.check("notification carries the document uri", inactive.textDocument ~= nil
        and type(inactive.textDocument.uri) == "string")
    -- the region object is the range itself (start/end at top level)
    h.check("region covers the guarded statement", first and first.start and first.start.line == 1,
        first and vim.inspect(first))
end

local request = {
    textDocument = { uri = vim.uri_from_bufnr(bufnr) },
    position = { line = 3, character = 11 },
    context = { triggerKind = 1 },
}
local response
if new_client then
    if vim.fn.has("nvim-0.11") == 1 then
        response = new_client:request_sync("textDocument/completion", request, 10000, bufnr)
    else
        response = new_client.request_sync("textDocument/completion", request, 10000, bufnr)
    end
end
h.check("real clangd returns completion response", response and response.result ~= nil)
h.write(state.orch_dir() .. "/language_engine.json", '{"cpp":{"completion":{"enabled":true,"auto_include":true}}}')
state.setup(root)
local updated = require("orchlaunch.clangd").start_config(cmake.read_compile_commands())
h.check("auto include enabled selects IWYU", updated and vim.tbl_contains(updated.cmd, "--header-insertion=iwyu")
    and not vim.tbl_contains(updated.cmd, "--header-insertion=never"))
h.done("clangd option e2e")