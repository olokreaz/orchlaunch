-- Screenshot probe for the vcpkg screens: mounts one screen, redraws, goes idle.
-- Launch it as an init file inside tmux (NOT --headless, that paints nothing):
--   SHOT=main tmux new-session -d -s shot -x 150 -y 40 "nvim -u scripts/ui_probe_vcpkg.lua"
-- then: tmux capture-pane -p -t shot

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
dofile(here .. "/../tests/minimal_init.lua")

local shot = vim.env.SHOT or "main"
local root = vim.fn.tempname()
local project = root .. "/project"

-- nui.nvim is the real menu backend; minimal_init only wires plenary.
local deps_root = vim.env.ORCHLAUNCH_DEPS or (vim.fn.stdpath("data") .. "/lazy")
for _, name in ipairs({ "nui.nvim" }) do
    local path = deps_root .. "/" .. name
    if vim.fn.isdirectory(path) == 1 then
        vim.opt.rtp:append(path)
    end
end

local function write(path, text)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local file = assert(io.open(path, "w"))
    file:write(text)
    file:close()
end

local function port(name, manifest)
    manifest.name = name
    write(root .. "/ports/" .. name .. "/vcpkg.json", vim.json.encode(manifest))
end

port("fmt", { version = "10.2.1", description = "Formatting library: a safe replacement for printf" })
port("zlib", { version = "1.3.1", description = "A compression library" })
port("libcurl", {
    version = "8.7.1",
    description = "A client-side URL transfer library, supporting HTTP, FTP and more",
    homepage = "https://curl.se",
    ["default-features"] = { "ssl" },
    features = {
        ssl = { description = "TLS support via OpenSSL" },
        http2 = { description = "HTTP/2 support" },
        brotli = { description = "Brotli content encoding" },
    },
})
port("sqlite3", {
    version = "3.45.0",
    description = "SQLite is a software library that implements a self-contained SQL database engine",
})
port("boost-filesystem", {
    version = "1.84.0",
    description = "Boost filesystem module: portable path manipulation",
})

write(root .. "/versions/l-/libcurl.json", vim.json.encode({
    versions = {
        { ["version-string"] = "8.7.1", ["port-version"] = 0, ["git-tree"] = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" },
        { ["version-semver"] = "8.6.0", ["port-version"] = 1, ["git-tree"] = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" },
        { ["version-semver"] = "8.5.0", ["port-version"] = 0, ["git-tree"] = "cccccccccccccccccccccccccccccccccccccccc" },
    },
}))

write(project .. "/vcpkg.json", vim.json.encode({
    name = "demo-app",
    version = "1.2.3",
    ["builtin-baseline"] = "0123456789abcdef0123456789abcdef01234567",
    dependencies = {
        "fmt",
        { name = "libcurl", features = { "ssl", "http2" } },
        { name = "sqlite3", ["default-features"] = false, platform = "!windows" },
    },
    overrides = { { name = "zlib", version = "1.3.1" } },
}))

write(project .. "/vcpkg_installed/vcpkg/status", table.concat({
    "Package: fmt",
    "Version: 10.2.1",
    "Architecture: x64-linux",
    "",
}, "\n"))

vim.env.VCPKG_ROOT = root
vim.cmd("cd " .. vim.fn.fnameescape(project))

local vcpkg = require("orchlaunch.vcpkg")
local menu = require("orchlaunch.ui.menu")
local screens = require("orchlaunch.ui.vcpkg_menu").screens

vcpkg.reset_catalogue()
local manifest = assert(vcpkg.load(project .. "/vcpkg.json"))

local dependency
for _, candidate in ipairs(vcpkg.dependencies(manifest)) do
    if candidate.name == "libcurl" then
        dependency = candidate
    end
end

local function mount(items, title)
    -- Same width the module's `open_screen` uses; the probe mounts builders
    -- directly so it has to pass it.
    menu.open({ title = title, items = items, width = 84, footer = "<CR> select · <Esc> back · q close" })
end

if shot == "main" then
    mount(screens.main(manifest), "vcpkg manifest")
elseif shot == "deps" then
    mount(screens.dependencies(manifest), "vcpkg — dependencies")
elseif shot == "port" then
    mount(screens.port(manifest, "libcurl"), "vcpkg — libcurl")
elseif shot == "features" then
    mount(screens.features("libcurl", { ssl = true }), "vcpkg — libcurl features")
elseif shot == "dep" then
    mount(screens.dependency(manifest, dependency), "vcpkg — libcurl")
elseif shot == "override" then
    mount(screens.overrides(manifest), "vcpkg — overrides")
elseif shot == "fields" then
    mount(screens.fields(manifest), "vcpkg — manifest fields")
end

-- Findings out before the first yield: a killed server takes them with it.
write("/tmp/probe-vcpkg-" .. shot .. ".txt", ("shot=%s backend=%s\n"):format(shot, menu.backend()))
vim.cmd("redraw!")
vim.defer_fn(function()
    vim.cmd("qa!")
end, 7000)
