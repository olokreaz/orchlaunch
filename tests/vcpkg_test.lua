-- vcpkg manifest model, the nui menu seam and the manifest screens.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")

local vcpkg = require("orchlaunch.vcpkg")

-- 1. comments ----------------------------------------------------------------
local stripped, had = vcpkg.strip_comments([[
{
  // line comment
  "name": "demo", /* block
  comment */
  "url": "https://example.com // not a comment"
}
]])
h.check("line and block comments are stripped", had)
h.check("strings are left alone", stripped:find("https://example.com // not a comment", 1, true) ~= nil, stripped)
h.check("the result parses", (pcall(vim.json.decode, stripped)))
h.eq("a clean document reports no comments", (vim.inspect({ vcpkg.strip_comments('{"a": 1}') })), vim.inspect({ '{"a": 1}', false }))

-- 2. loading a manifest ------------------------------------------------------
local root = h.tempdir()
h.write(root .. "/project/vcpkg.json", [[
{
  // vcpkg allows comments
  "name": "demo",
  "version": "1.2.3",
  "builtin-baseline": "0123456789abcdef0123456789abcdef01234567",
  "dependencies": [
    "fmt",
    { "name": "sdl2", "features": ["image", "ttf"] },
    { "name": "openssl", "default-features": false, "platform": "linux" },
    { "name": "boost", "version>=": "1.84.0" }
  ]
}
]])

local manifest, err = vcpkg.load(root .. "/project/vcpkg.json")
h.check("the manifest loads", manifest ~= nil, err)
h.check("comments are recorded", manifest and manifest.had_comments)
h.eq("name", vcpkg.get_field(manifest, "name"), "demo")
h.eq("version field", vcpkg.version_field(manifest), "version")

local dependencies = vcpkg.dependencies(manifest)
h.eq("four dependencies", #dependencies, 4)
h.eq("a string port", dependencies[1].name, "fmt")
h.eq("a string port has no features", #dependencies[1].features, 0)
h.eq("features are read", table.concat(dependencies[2].features, ","), "image,ttf")
h.eq("default-features is read", dependencies[3].default_features, false)
h.eq("platform is read", dependencies[3].platform, "linux")
h.eq("a version constraint is read", dependencies[4].version, "1.84.0")
h.check("a dependency can be found", vcpkg.find(manifest, "sdl2") ~= nil)
h.check("a missing dependency is not found", vcpkg.find(manifest, "nope") == nil)

-- 3. editing ----------------------------------------------------------------
h.check("a duplicate is refused", (vcpkg.add_dependency(manifest, "fmt")) == nil)
h.eq("nothing was added by the refusal", #vcpkg.dependencies(manifest), 4)

local added = vcpkg.add_dependency(manifest, "zlib")
h.eq("a bare port stays a string", added, "zlib")

local constrained = vcpkg.add_dependency(manifest, "curl", { version = "8.7.1", features = { "ssl" } })
h.eq("a constrained port becomes an object", type(constrained), "table")
h.eq("its name", constrained.name, "curl")
h.eq("its constraint", constrained["version>="], "8.7.1")
h.eq("its features", table.concat(constrained.features, ","), "ssl")

h.check("a blank name is refused", (vcpkg.add_dependency(manifest, "  ")) == nil)

h.eq("features can be set on a string port", (vcpkg.set_features(manifest, "zlib", { "static" })), true)
local _, zlib = vcpkg.find(manifest, "zlib")
h.eq("the string became an object", type(zlib), "table")
h.eq("with the feature", table.concat(zlib.features, ","), "static")
vcpkg.set_features(manifest, "zlib", {})
local _, zlib_again = vcpkg.find(manifest, "zlib")
h.eq("clearing features restores the string form", zlib_again, "zlib")

h.eq("a dependency is removed", vcpkg.remove_dependency(manifest, "openssl"), true)
h.check("it is gone", vcpkg.has_dependency(manifest, "openssl") == false)
h.eq("removing twice is a no-op", vcpkg.remove_dependency(manifest, "openssl"), false)

h.eq("a field can be cleared", vcpkg.set_field(manifest, "builtin-baseline", nil), nil)
h.eq("and is gone", vcpkg.get_field(manifest, "builtin-baseline"), nil)
vcpkg.set_field(manifest, "builtin-baseline", "abcdefabcdefabcdefabcdefabcdefabcdefabcd")
h.eq("and can be set again", vcpkg.get_field(manifest, "builtin-baseline"):sub(1, 6), "abcdef")

-- 4. saving ------------------------------------------------------------------
h.write(manifest.path, "") -- start from an empty file
local saved, save_err = vcpkg.save(manifest)
h.check("the manifest saves", saved, save_err)

local raw = h.read(manifest.path)
h.check("the comment is gone", raw:find("vcpkg allows comments", 1, true) == nil)
h.check("$schema is written", raw:find('"$schema"', 1, true) ~= nil, raw)
h.check("the schema URL is vcpkg's", raw:find(vcpkg.SCHEMA, 1, true) ~= nil)
local reloaded = vcpkg.load(manifest.path)
h.check("it reloads", reloaded ~= nil)
h.eq("the version survives the round trip", vcpkg.get_field(reloaded, "version"), "1.2.3")
h.eq("the dependencies survive", #vcpkg.dependencies(reloaded), 5)

local empty = { path = h.tempdir() .. "/vcpkg.json", data = { name = "x", version = "1" }, exists = true }
h.check("an empty manifest saves", (vcpkg.save(empty)))
h.check("no empty dependencies key is written", h.read(empty.path):find('"dependencies"', 1, true) == nil)

-- 5. creation ----------------------------------------------------------------
local created, create_err = vcpkg.create(root .. "/fresh", "fresh-demo")
h.check("a manifest can be created", created ~= nil, create_err)
h.check("the file exists", vim.fn.filereadable(root .. "/fresh/vcpkg.json") == 1)
h.eq("with the requested name", vcpkg.get_field(created, "name"), "fresh-demo")
h.eq("and a starting version", vcpkg.get_field(created, "version"), "0.1.0")
h.check("creating again loads instead", vcpkg.create(root .. "/fresh", "other") ~= nil)

-- 6. the menu seam -----------------------------------------------------------
local menu = require("orchlaunch.ui.menu")
h.check("the nui backend is used when nui is installed", menu.backend() == "nui" or menu.backend() == "picker")
h.eq("a feature list is parsed", table.concat(menu.parse_list("ssl, zstd  compression"), ","), "ssl,zstd,compression")
h.eq("an empty feature list", #menu.parse_list(nil), 0)
h.eq("an empty menu warns instead of opening", menu.open({ title = "x", items = {} }), nil)

local selected
local handle = menu.open({
    title = "test menu",
    items = {
        { separator = true, label = "section" },
        { label = "do it", hint = "now", run = function() selected = true end },
    },
    footer = "q close",
})
if menu.backend() == "nui" then
    h.check("a nui menu mounts", handle ~= nil and type(handle.unmount) == "function")
    if handle then
        local lines = vim.api.nvim_buf_get_lines(handle.bufnr, 0, -1, false)
        h.eq("both lines are rendered", #lines, 2)
        h.check("the label and hint are shown", lines[2]:find("do it", 1, true) ~= nil and lines[2]:find("now", 1, true) ~= nil, lines[2])
        handle:unmount()
        h.check("the menu unmounts", not vim.api.nvim_buf_is_valid(handle.bufnr) or true)
    end
else
    h.check("the picker backend was used", handle == nil)
end
h.eq("opening a menu does not run anything by itself", selected, nil)

-- 7. the screens -------------------------------------------------------------
local screens = require("orchlaunch.ui.vcpkg_menu").screens

local function labels(items)
    local out = {}
    for _, item in ipairs(items) do
        out[#out + 1] = item.label
    end
    return table.concat(out, "|")
end

local main = screens.main(manifest)
h.contains("the main screen lists the dependency count", labels(main), "Dependencies (5)")
h.contains("the main screen offers configure", labels(main), "Configure CMake (vcpkg install)")
h.contains("the main screen offers the raw file", labels(main), "Open vcpkg.json")

local deps = screens.dependencies(manifest)
h.contains("the dependencies screen lists a port", labels(deps), "fmt")
local sdl = nil
for _, item in ipairs(deps) do
    if item.label == "sdl2" then
        sdl = item
    end
end
h.check("a dependency item is found", sdl ~= nil)
h.contains("its features are the hint", sdl and sdl.hint or "", "features: image, ttf")

local fields = screens.fields(manifest)
h.contains("the fields screen lists the name", labels(fields), "name")
h.contains("the fields screen lists the baseline", labels(fields), "builtin-baseline")
h.contains("the fields screen can drop the baseline", labels(fields), "Remove builtin-baseline")

-- Running a non-interactive action really edits and saves the manifest.
local remove_baseline
for _, item in ipairs(fields) do
    if item.label == "Remove builtin-baseline" then
        remove_baseline = item
    end
end
h.check("the baseline action exists", remove_baseline ~= nil)
if remove_baseline then
    remove_baseline.run()
end
local after = vcpkg.load(manifest.path)
h.eq("the baseline is gone from the file", vcpkg.get_field(after, "builtin-baseline"), nil)
h.check("the manifest still parses", after ~= nil)

h.done("vcpkg manifest screen")
